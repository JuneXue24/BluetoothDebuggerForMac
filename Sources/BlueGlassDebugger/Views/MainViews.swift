import SwiftUI
import AppKit

struct MainShellView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        NavigationSplitView {
            List(selection: Binding<MainTab?>(get: { app.selectedTab }, set: {
                if let tab = $0 { app.selectedTab = tab }
            })) {
                ForEach(MainTab.SidebarGroup.allCases) { group in
                    Section(group.rawValue) {
                        ForEach(MainTab.allCases.filter { $0.sidebarGroup == group }) { tab in
                            Label(tab.rawValue, systemImage: tab.icon)
                                .help(tab.subtitle)
                                .tag(tab)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("蓝牙调试器")
            .navigationSplitViewColumnWidth(min: 196, ideal: 224, max: 270)
            .safeAreaInset(edge: .bottom) { connection }
        } detail: {
            VStack(spacing: 0) {
                if app.previousCrashReport != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("检测到上次异常退出诊断记录（未自动恢复任何发送任务）。").font(.caption)
                        Spacer()
                        Button("查看诊断") { app.selectedTab = .settings }.buttonStyle(.bordered).controlSize(.small)
                        Button("忽略") { app.dismissCrashReport() }.buttonStyle(.plain).font(.caption)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(Color.orange.opacity(0.12))
                }
                contentRouter
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 20).padding(.vertical, 14)
            }
            .navigationTitle(app.selectedTab.rawValue)
            .navigationSubtitle("\(app.selectedTab.subtitle) · \(app.connectionBanner)")
            .toolbar {
                ToolbarItem(placement: .status) {
                    Label(app.bluetoothStatusText, systemImage: app.isBluetoothReady ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                        .font(.callout).foregroundStyle(.secondary).labelStyle(.titleAndIcon).help(app.bluetoothStatusText)
                        .accessibilityLabel("蓝牙状态：\(app.bluetoothStatusText)")
                }
                ToolbarItem(placement: .automatic) {
                    Menu {
                        Button("独立调试工作台") { openWindow(id: "workspace") }
                        Button("独立数据分析") { openWindow(id: "analysis") }
                        Button("独立 STM32 工程") { openWindow(id: "embedded") }
                    } label: {
                        Label("独立窗口", systemImage: "macwindow.badge.plus")
                    }
                    .help("打开多窗口分屏视图")
                }
                if app.selectedTab == .devices {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            app.isScanning ? app.stopScan() : app.startScan()
                        } label: {
                            Label(app.isScanning ? "停止扫描" : "扫描设备", systemImage: app.isScanning ? "stop.fill" : "arrow.clockwise")
                        }.labelStyle(.titleAndIcon).keyboardShortcut("r")
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .preferredColorScheme(app.settings.appearanceMode == .system ? nil : app.settings.appearanceMode == .dark ? .dark : .light)
        .onChange(of: app.selectedTab) { _, _ in app.refreshProjectTxTimer() }
        .onChange(of: app.chatAutoScroll) { _, value in app.settings.autoScrollMessages = value }
        .onChange(of: app.chatRxEncoding) { _, value in app.settings.defaultRxEncoding = value }
        .onChange(of: app.chatTxEncoding) { _, value in app.settings.defaultTxEncoding = value }
        .onChange(of: app.settings) { _, _ in app.saveStore() }
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: app.connectedDevice == nil ? "link.badge.plus" : "link")
                    .foregroundStyle(app.connectedDevice == nil ? Color.secondary : .green)
                Text(verbatim: app.connectedDevices.isEmpty ? "未连接设备" : "已连接 \(app.connectedDevices.count) 台")
                    .font(.headline).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .help(app.connectedDevices.isEmpty ? "未连接设备" : "已连接 \(app.connectedDevices.count) 台")
            }
            HStack {
                rate("发送", app.txRateBps)
                Spacer()
                rate("接收", app.rxRateBps)
            }
            if !app.connectedDevices.isEmpty {
                PrimaryDevicePicker()
                Button("全部断开") { app.disconnect() }.actionStyle(tint: .red)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }
    private func rate(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            Text("\(value) B/s").monospacedDigit()
        }.font(.caption)
    }
    @ViewBuilder
    private var contentRouter: some View {
        switch app.selectedTab {
        case .devices:
            DevicesView()
        case .chat:
            ChatView()
        case .buttons:
            ButtonPadView()
        case .projects:
            if app.isInCanvasView {
                ControlCanvasView()
            } else if app.isEditingPacketConfig {
                PacketConfigView()
            } else {
                ProjectsView()
            }
        case .automation:
            AutomationView()
        case .universal:
            UniversalTransportView()
        case .analysis:
            AnalysisView()
        case .embedded:
            EmbeddedView()
        case .workspace:
            WorkspaceView()
        case .gatt:
            GATTExplorerView(engine: app.engine)
        case .settings:
            SettingsView()
        }
    }
}

// MARK: - 1. 设备连接页

struct DevicesView: View {
    @EnvironmentObject var app: AppState
    @State private var query = ""
    @State private var scope: Transport?
    @State private var strongest = false

    private var matches: [DiscoveredBluetoothDevice] {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        let results = app.filteredDevices.filter { device in
            (scope == nil || scope == device.transport) && words.allSatisfy { word in
                [device.name, device.address, device.id].contains { $0.localizedCaseInsensitiveContains(String(word)) }
            }
        }
        if !strongest { return results }
        return results.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return DeviceRow.strength(lhs) > DeviceRow.strength(rhs)
        }
    }

    var body: some View {
        let devices = matches
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                Picker("协议", selection: $scope) {
                    Text("全部").tag(nil as Transport?)
                    ForEach([Transport.ble, .classicSPP, .virtualSim], id: \.self) { t in
                        Text(t.rawValue).tag(Optional(t))
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 262)
                if app.isScanning { ProgressView().controlSize(.small).accessibilityLabel("正在扫描") }
                Text("\(devices.count) 台设备").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Menu {
                    Picker("排序", selection: $strongest) {
                        Text("发现顺序").tag(false)
                        Text("信号从强到弱").tag(true)
                    }
                    Divider()
                    Toggle("使用设置中的名称过滤", isOn: $app.settings.filterDevicesEnabled)
                } label: {
                    Label("排序与过滤", systemImage: app.settings.filterDevicesEnabled ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }.fixedSize()
            }
            if app.settings.filterDevicesEnabled {
                HStack {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    TextField("名称关键词，以空格分隔", text: $app.settings.filterKeywords)
                        .textFieldStyle(.roundedBorder)
                    Button("关闭过滤") { app.settings.filterDevicesEnabled = false }
                }
            }
            List(devices) { dev in
                DeviceRow(dev: dev)
                    .listRowInsets(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .panel(cornerRadius: 18)
            .overlay {
                if devices.isEmpty {
                    ContentUnavailableView {
                        Label("没有匹配的设备", systemImage: "magnifyingglass")
                    } actions: {
                        Button("清除筛选") { query = ""; scope = nil; app.settings.filterDevicesEnabled = false }
                    }
                }
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "搜索设备名或地址")
    }
}

private struct DeviceRow: View {
    @EnvironmentObject var app: AppState
    let dev: DiscoveredBluetoothDevice
    @State private var showDetails = false

    static func strength(_ d: DiscoveredBluetoothDevice) -> Int {
        d.transport != .virtualSim && (-126 ... -1).contains(d.rssi) ? d.rssi : -200
    }
    private var symbol: String {
        if dev.transport == .virtualSim { return "cpu" }
        let name = dev.name.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods") { return "airpods" }
        if name.contains("iphone") { return "iphone" }
        if name.contains("watch") { return "applewatch" }
        if name.contains("ipad") { return "ipad" }
        return "dot.radiowaves.left.and.right"
    }
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2)
                .foregroundStyle(dev.transport.badgeColor)
                .frame(width: 40, height: 40)
                .background(dev.transport.badgeColor.opacity(0.10), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: dev.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).help(dev.name)
                HStack(spacing: 8) {
                    Text(dev.transport.rawValue).fontWeight(.medium)
                    Text(verbatim: dev.transport == .ble ? dev.id : dev.address)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if let detail = app.deviceDetails[dev.id], detail.status != "未连接" { Text(detail.status).foregroundStyle(detail.ready ? Color.green : .secondary) }
                    else if dev.isConnected { Label("已连接", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    else if dev.isPaired && dev.transport != .virtualSim { Text("已配对") }
                }.font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if Self.strength(dev) > -200 {
                HStack(spacing: 6) {
                    HStack(alignment: .bottom, spacing: 2) {
                        ForEach(0..<4, id: \.self) { i in
                            Capsule().fill(dev.rssi >= [-126,-82,-68,-54][i] ? Color.secondary : Color.secondary.opacity(0.18))
                                .frame(width: 3, height: CGFloat(5 + i * 3))
                        }
                    }
                    Text("\(dev.rssi) dBm").monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary).frame(width: 94)
            }
            Button { showDetails = true } label: { Label("详细信息", systemImage: "info.circle") }.labelStyle(.iconOnly).help("详细信息 · UUID 与 GATT").accessibilityLabel("详细信息")
            Button(app.deviceDetails[dev.id]?.canCancel == true ? "取消" : dev.isConnected ? "断开" : "连接") {
                if dev.isConnected || app.deviceDetails[dev.id]?.canCancel == true { app.disconnect(deviceID: dev.id) } else if dev.transport.isUniversal { app.selectedTab = .universal } else { app.connect(device: dev) }
            }
            .buttonStyle(.bordered).tint(dev.isConnected ? Color.red : .accentColor)
            .buttonBorderShape(.capsule).fixedSize().frame(width: 74)
            .accessibilityLabel((dev.isConnected ? "断开 " : "连接 ") + dev.name)
            .disabled(app.deviceDetails[dev.id]?.phase == .disconnecting)
        }
        .sheet(isPresented: $showDetails) { DeviceDetailsView(device: dev).environmentObject(app) }
        .contextMenu {
            Button("详细信息") { showDetails = true }
            Button("复制设备名称") { copy(dev.name) }
            Button(dev.transport == .ble ? "复制设备 UUID" : "复制设备地址") { copy(dev.transport == .ble ? dev.id : dev.address) }
        }
    }
    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

// MARK: - 2. 对话模式 (串口终端)

struct ChatView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(spacing: 12) {
            ChatTargetBar()
            HStack(spacing: 12) {
                Picker("接收编码", selection: $app.chatRxEncoding) {
                    ForEach(DataTextEncoding.allCases) { Text($0.rawValue).tag($0) }
                }.frame(width: 155)

                Picker("发送编码", selection: $app.chatTxEncoding) {
                    ForEach(DataTextEncoding.allCases) { Text($0.rawValue).tag($0) }
                }.frame(width: 155)

                Toggle("附带 \\r\\n", isOn: $app.settings.appendCRLF)
                Toggle("定时发送", isOn: Binding(
                    get: { app.chatTimedSendEnabled },
                    set: { app.toggleChatTimedSend($0) }
                ))
                if !app.chatTimedSendEnabled {
                    TextField("ms", value: $app.chatTimedPeriodMs, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 64)
                }
                Spacer()
                Menu("日志") {
                    Button("导出当前筛选记录（JSONL）") { app.exportCommunicationLogs() }
                    Toggle("本地持续记录（含原始数据）", isOn: $app.persistCommunicationLogs)
                    Button("清空显示记录") { app.clearChatLogs() }
                }
                    .actionStyle(tint: LiquidPalette.coral)
            }
            .padding(12)
            .panel(cornerRadius: 16)

            if !app.journalError.isEmpty { Text("日志写入失败：" + app.journalError).font(.caption).foregroundStyle(.red) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(app.chatLogs.filter { app.logFilter == nil || $0.deviceID == app.logFilter }) { item in
                            HStack(alignment: .top, spacing: 10) {
                                GlassBadge(
                                    text: item.isOutgoing ? "TX" : "RX",
                                    color: item.isOutgoing ? LiquidPalette.sapphire : LiquidPalette.teal
                                )
                                Text(item.timestamp, style: .time)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.deviceName + " · " + String(item.deviceID.suffix(6))).font(.caption.bold()).textSelection(.enabled)
                                    Text((item.isOutgoing ? app.chatTxEncoding : app.chatRxEncoding).decode(item.rawData)).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                                    if !item.delivery.isEmpty { Text(item.delivery).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill((item.isOutgoing ? LiquidPalette.sapphire : LiquidPalette.teal).opacity(0.08))
                            )
                            .id(item.id)
                        }
                    }
                    .padding(12)
                }
                .panel(cornerRadius: 20)
                .overlay {
                    if app.chatLogs.isEmpty {
                        ContentUnavailableView("暂无收发记录", systemImage: "bubble.left.and.bubble.right",
                            description: Text(app.connectedDevice == nil ? "请先连接设备或虚拟单片机。" : "发送指令后，收发数据会显示在这里。"))
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: app.chatLogs.last?.id) { _, _ in
                    if app.chatAutoScroll, let last = app.chatLogs.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            HStack(spacing: 10) {
                TextField("输入要发送的文本或 HEX (例如 A5 01 01 5A)...", text: $app.chatInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5, design: .monospaced))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .panel(cornerRadius: 14)
                    .onSubmit { if app.canSendChat { app.sendChatMessage() } }

                Button {
                    app.sendChatMessage()
                } label: {
                    Label(app.groupMode ? "群发" : "发送", systemImage: "paperplane.fill")
                }
                .disabled(!app.canSendChat || app.chatInput.isEmpty)
                .actionStyle(tint: LiquidPalette.sapphire, prominent: true)
            }
        }
    }
}

// MARK: - 3. 按钮控制模式 (支持按下发送 / 松开发送)

struct ButtonPadView: View {
    @EnvironmentObject var app: AppState
    @State private var editingButton: QuickControlButton? = nil

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Toggle("编辑模式", isOn: $app.isEditingQuickButtons)
                    .toggleStyle(.switch)
                Spacer()
                Button {
                    let btn = QuickControlButton(
                        title: "按钮\(app.quickButtons.count + 1)",
                        pressPayload: "CMD_\(app.quickButtons.count + 1)",
                        releasePayload: ""
                    )
                    app.quickButtons.append(btn)
                    app.saveStore()
                } label: {
                    Label("添加按钮", systemImage: "plus.circle.fill")
                }
                .actionStyle(tint: LiquidPalette.teal, prominent: true)
            }
            .padding(14)
            .panel(cornerRadius: 18)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 16)], spacing: 16) {
                    ForEach(app.quickButtons) { btn in
                        QuickPadTile(
                            button: btn,
                            isEditMode: app.isEditingQuickButtons,
                            onPressDown: { app.quickPress(btn) },
                            onReleaseUp: { app.quickRelease(btn) },
                            onEdit: { editingButton = btn },
                            onDelete: {
                                app.quickButtons.removeAll { $0.id == btn.id }
                                app.saveStore()
                            }
                        )
                    }
                }
                .padding(8)
                .glassGroup()
            }
        }
        .sheet(item: $editingButton) { target in
            QuickButtonEditorSheet(button: target) { updated in
                if let idx = app.quickButtons.firstIndex(where: { $0.id == updated.id }) {
                    app.quickButtons[idx] = updated
                    app.saveStore()
                }
            }
        }
    }
}

private struct QuickPadTile: View {
    let button: QuickControlButton
    let isEditMode: Bool
    let onPressDown: () -> Void
    let onReleaseUp: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var isPressed = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(button.title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Spacer()
                if isEditMode {
                    Button(action: onDelete) {
                        Image(systemName: "trash.fill").foregroundStyle(LiquidPalette.coral)
                    }.buttonStyle(.plain)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 3) {
                Text("按下  \(button.pressPayload.isEmpty ? "无" : button.pressPayload)")
                Text("松开  \(button.releasePayload.isEmpty ? "无" : button.releasePayload)")
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(height: 118)
        .panel(cornerRadius: 20, tint: button.accentColor, interactive: true)
        .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1.0)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.72), value: isPressed)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if isEditMode { return }
                    if !isPressed {
                        isPressed = true
                        onPressDown()
                    }
                }
                .onEnded { _ in
                    if isEditMode {
                        onEdit()
                    } else if isPressed {
                        isPressed = false
                        onReleaseUp()
                    }
                }
        )
    }
}

private struct QuickButtonEditorSheet: View {
    @Environment(\.dismiss) var dismiss
    @State var button: QuickControlButton
    let onSave: (QuickControlButton) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("设置按钮").font(.title3.bold())
            TextField("按钮显示名称", text: $button.title).textFieldStyle(.roundedBorder)
            TextField("按钮按下时发送的数据", text: $button.pressPayload).textFieldStyle(.roundedBorder)
            TextField("按钮松开时发送的数据", text: $button.releasePayload).textFieldStyle(.roundedBorder)
            Toggle("按 HEX 十六进制解析", isOn: $button.isHex)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    onSave(button)
                    dismiss()
                }
                .actionStyle(tint: LiquidPalette.sapphire, prominent: true)
            }
        }
        .padding(22)
        .frame(width: 380)
    }
}

// MARK: - 4. 专业调试：工程列表页

struct ProjectsView: View {
    @EnvironmentObject var app: AppState
    @State private var showCreate = false
    @State private var newName = "新调试工程"

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("我的工程")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    newName = "调试工程 \(app.projects.count + 1)"
                    showCreate = true
                } label: {
                    Label("新建调试工程", systemImage: "plus.rectangle.on.folder.fill")
                }
                .actionStyle(tint: LiquidPalette.sapphire, prominent: true)
            }
            .padding(14)
            .panel(cornerRadius: 18)

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16)], spacing: 16) {
                    ForEach(app.projects) { proj in
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "slider.horizontal.below.square.filled.and.square")
                                    .font(.title2)
                                    .foregroundStyle(LiquidPalette.cyan)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(proj.name).font(.system(size: 16, weight: .bold, design: .rounded))
                                    Text("控件 \(proj.widgets.count) 个 · TX \(proj.txPacket.totalPacketLength)B · RX \(proj.rxPacket.totalPacketLength)B")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }

                            HStack(spacing: 10) {
                                Button {
                                    app.openProjectCanvas(proj)
                                } label: {
                                    Label("进入调试", systemImage: "play.fill")
                                }
                                .actionStyle(tint: LiquidPalette.teal, prominent: true)

                                Button {
                                    app.openProjectPacketConfig(proj)
                                } label: {
                                    Label("通信设置", systemImage: "shippingbox.fill")
                                }
                                .actionStyle(tint: LiquidPalette.sapphire)

                                Spacer()
                                Button {
                                    app.projects.removeAll { $0.id == proj.id }
                                    app.saveStore()
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(LiquidPalette.coral)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(18)
                        .panel(cornerRadius: 22)
                    }
                }
                .padding(4)
            }
        }
        .sheet(isPresented: $showCreate) {
            VStack(alignment: .leading, spacing: 14) {
                Text("添加调试工程").font(.title3.bold())
                TextField("工程名称", text: $newName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { showCreate = false }
                    Button("确定") {
                        app.projects.insert(DebugProject(name: newName), at: 0)
                        app.saveStore()
                        showCreate = false
                    }
                    .actionStyle(tint: LiquidPalette.sapphire, prominent: true)
                }
            }
            .padding(22)
            .frame(width: 340)
        }
    }
}

// MARK: - 5. 数据包结构设置 + 协议说明 + STM32 C代码生成

struct PacketConfigView: View {
    @EnvironmentObject var app: AppState
    @State private var selectedDir: PacketDirection = .tx
    @State private var newVarName: String = ""
    @State private var newVarType: PacketVariableType = .float
    @State private var showCCode = false

    @ViewBuilder var body: some View {
        if let idx = app.activeProjectIndex {
            let proj = app.projects[idx]
            let currentDef = selectedDir == .tx ? proj.txPacket : proj.rxPacket
            VStack(spacing: 14) {
                // 顶栏
                HStack(spacing: 12) {
                    Button { app.exitProjectSubView() } label: {
                        Label("返回工程", systemImage: "chevron.left")
                    }
                    .actionStyle(tint: LiquidPalette.sapphire)

                    Text("\(proj.name) — 数据包与通信设置")
                        .font(.system(size: 16, weight: .bold, design: .rounded))

                    Spacer()

                    Button { showCCode = true } label: {
                        Label("协议说明 / 生成 C 代码", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    .actionStyle(tint: LiquidPalette.violet)

                    Button {
                        app.openProjectCanvas(app.projects[idx])
                    } label: {
                        Label("进入可视化画布", systemImage: "play.fill")
                    }
                    .actionStyle(tint: LiquidPalette.teal, prominent: true)
                }
                .padding(14)
                .panel(cornerRadius: 18)

                // 通信模式配置
                HStack(spacing: 16) {
                    Picker("通信模式", selection: $app.projects[idx].transMode) {
                        ForEach(CommTransMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)

                    if app.projects[idx].transMode == .sendAlways {
                        HStack {
                            Text("发送间隔(ms):")
                            TextField("100", value: $app.projects[idx].transPeriodMs, format: .number)
                                .textFieldStyle(.roundedBorder).frame(width: 72)
                        }
                    } else if app.projects[idx].transMode == .sendOnControl {
                        HStack {
                            Text("间隔(ms):")
                            TextField("50", value: $app.projects[idx].controlPeriodMs, format: .number)
                                .textFieldStyle(.roundedBorder).frame(width: 60)
                            Text("额外重发:")
                            TextField("2", value: $app.projects[idx].repeatTimes, format: .number)
                                .textFieldStyle(.roundedBorder).frame(width: 50)
                        }
                    }
                    Spacer()
                }
                .padding(14)
                .panel(cornerRadius: 18)

                // TX / RX 切换与可视化字节结构条
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Picker("", selection: $selectedDir) {
                            ForEach(PacketDirection.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)

                        Spacer()
                        Text("总长度 \(currentDef.totalPacketLength) 字节 (包头1 + 原数据\(currentDef.payloadByteLength) + 校1 + 尾1)")
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(LiquidPalette.cyan)
                    }

                    // 帧结构色块预览
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            frameBlock("包头 0xA5", "1B", .gray)
                            if currentDef.boolByteCount > 0 {
                                frameBlock("Bool×\(currentDef.booleans.count)", "\(currentDef.boolByteCount)B", PacketVariableType.bool.accentColor)
                            }
                            if !currentDef.bytes.isEmpty {
                                frameBlock("Byte×\(currentDef.bytes.count)", "\(currentDef.bytes.count)B", PacketVariableType.byte.accentColor)
                            }
                            if !currentDef.shorts.isEmpty {
                                frameBlock("Short×\(currentDef.shorts.count)", "\(currentDef.shorts.count * 2)B", PacketVariableType.short.accentColor)
                            }
                            if !currentDef.ints.isEmpty {
                                frameBlock("Int×\(currentDef.ints.count)", "\(currentDef.ints.count * 4)B", PacketVariableType.int.accentColor)
                            }
                            if !currentDef.floats.isEmpty {
                                frameBlock("Float×\(currentDef.floats.count)", "\(currentDef.floats.count * 4)B", PacketVariableType.float.accentColor)
                            }
                            frameBlock("校验和", "1B", LiquidPalette.amber)
                            frameBlock("包尾 0x5A", "1B", .gray)
                        }
                    }

                    // 添加变量栏
                    HStack(spacing: 10) {
                        TextField("输入新变量名称", text: $newVarName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                        Picker("类型", selection: $newVarType) {
                            ForEach(PacketVariableType.allCases) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 170)
                        Button {
                            let name = newVarName.trimmingCharacters(in: .whitespaces).isEmpty
                                ? "\(newVarType.shortTag)_\(currentDef.variables(for: newVarType).count + 1)"
                                : newVarName
                            if selectedDir == .tx {
                                app.projects[idx].txPacket.addVariable(name: name, type: newVarType)
                            } else {
                                app.projects[idx].rxPacket.addVariable(name: name, type: newVarType)
                            }
                            newVarName = ""
                            app.saveStore()
                        } label: {
                            Label("添加变量", systemImage: "plus.circle.fill")
                        }
                        .actionStyle(tint: newVarType.accentColor, prominent: true)
                        Spacer()
                    }

                    // 变量列表
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                            ForEach(currentDef.allVariables) { v in
                                HStack {
                                    GlassBadge(text: v.type.shortTag, color: v.type.accentColor)
                                    Text(v.name).font(.system(size: 13, weight: .semibold))
                                    Spacer()
                                    Button {
                                        if selectedDir == .tx {
                                            app.projects[idx].txPacket.removeVariable(id: v.id)
                                        } else {
                                            app.projects[idx].rxPacket.removeVariable(id: v.id)
                                        }
                                        app.saveStore()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }.buttonStyle(.plain)
                                }
                                .padding(10)
                                .panel(cornerRadius: 12, tint: v.type.accentColor)
                            }
                        }
                    }
                }
                .padding(16)
                .panel(cornerRadius: 20)
            }
            .sheet(isPresented: $showCCode) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("协议说明 & 单片机 C 代码参考").font(.title3.bold())
                    Text("帧格式：[0xA5] + [Bool(LSB打包)] + [Byte] + [Short(LE)] + [Int(LE)] + [Float(LE)] + [校验和(原数据累加&0xFF)] + [0x5A]")
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        Text(app.generateSTM32CCode(for: app.projects[idx]))
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Spacer()
                        Button("复制代码") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(app.generateSTM32CCode(for: app.projects[idx]), forType: .string)
                        }
                        Button("关闭") { showCCode = false }
                            .actionStyle(tint: LiquidPalette.sapphire, prominent: true)
                    }
                }
                .padding(20)
                .frame(width: 620, height: 420)
            }
        } else {
            ContentUnavailableView("未选择工程", systemImage: "shippingbox")
        }
    }

    private func frameBlock(_ title: String, _ size: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.system(size: 11.5, weight: .bold))
            Text(size).font(.system(size: 10, design: .monospaced)).opacity(0.8)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(color.opacity(0.16)))
    }
}

// MARK: - 6. 可视化自由画布 (完整实现 10 类控件 + 编辑/运行切换)

struct ControlCanvasView: View {
    @EnvironmentObject var app: AppState
    @State private var showAddWidgetMenu = false
    @State private var selectedWidgetId: UUID? = nil

    @ViewBuilder var body: some View {
        if let pIdx = app.activeProjectIndex {
            let proj = app.projects[pIdx]
            VStack(spacing: 12) {
                // 顶部控制条
                HStack(spacing: 10) {
                    Button { app.exitProjectSubView() } label: {
                        Label("返回", systemImage: "chevron.left")
                    }
                    .actionStyle(tint: LiquidPalette.sapphire)

                    Text(proj.name).font(.system(size: 15, weight: .bold, design: .rounded))
                    GlassBadge(text: "RX \(app.rxPacketRate) pkt/s", color: LiquidPalette.mint)
                    GlassBadge(text: "ERR \(app.errPacketCount)", color: app.errPacketCount > 0 ? LiquidPalette.coral : .secondary)

                    Spacer()

                    Button(app.projectSending ? "停止输出" : "启用输出") {
                        if app.projectSending { app.stopProjectTxTimer() } else { app.armProjectOutput() }
                    }.disabled(app.connectedDevice == nil).actionStyle(tint: app.projectSending ? .red : .blue)
                    Button {
                        app.isWavePaused.toggle()
                    } label: {
                        Label(app.isWavePaused ? "继续波形" : "暂停波形",
                              systemImage: app.isWavePaused ? "play.fill" : "pause.fill")
                    }
                    .actionStyle(tint: LiquidPalette.amber)

                    Button {
                        app.openProjectPacketConfig(proj)
                    } label: {
                        Label("数据包", systemImage: "shippingbox")
                    }
                    .actionStyle(tint: LiquidPalette.violet)

                    Toggle("编辑布局", isOn: $app.isCanvasEditMode)
                        .toggleStyle(.switch)

                    if app.isCanvasEditMode {
                        Menu {
                            ForEach(ControlWidgetType.allCases) { wtype in
                                Button {
                                    let sz = wtype.defaultSize
                                    let w = ControlWidgetModel(
                                        type: wtype,
                                        title: wtype.rawValue,
                                        x: 40 + Double((proj.widgets.count % 5) * 35),
                                        y: 40 + Double((proj.widgets.count % 4) * 35),
                                        width: sz.width,
                                        height: sz.height
                                    )
                                    app.projects[pIdx].widgets.append(w)
                                    app.saveStore()
                                } label: {
                                    Label(wtype.rawValue, systemImage: wtype.icon)
                                }
                            }
                        } label: {
                            Label("添加控件", systemImage: "plus.circle.fill")
                        }
                        .menuStyle(.borderlessButton)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .panel(cornerRadius: 12, tint: LiquidPalette.teal)
                    }
                }
                .padding(12)
                .panel(cornerRadius: 18)

                // 自由画布区
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        // 点阵参考背景（编辑模式可见）
                        if app.isCanvasEditMode {
                            Canvas { ctx, size in
                                let step: CGFloat = 24
                                for x in stride(from: 0, to: size.width, by: step) {
                                    for y in stride(from: 0, to: size.height, by: step) {
                                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)),
                                                 with: .color(.primary.opacity(0.18)))
                                    }
                                }
                            }
                        }

                        ForEach(proj.widgets) { widget in
                            CanvasWidgetCard(
                                projectIndex: pIdx,
                                widget: widget,
                                isEditMode: app.isCanvasEditMode,
                                onInspect: { selectedWidgetId = widget.id }
                            )
                            .position(x: widget.x + widget.width / 2, y: widget.y + widget.height / 2)
                        }
                    }
                    .frame(minWidth: 1120, minHeight: 680)
                }
                .panel(cornerRadius: 22)
            }
            .sheet(isPresented: Binding(
                get: { selectedWidgetId != nil },
                set: { if !$0 { selectedWidgetId = nil } }
            )) {
                if let wid = selectedWidgetId,
                   let wIdx = app.projects[pIdx].widgets.firstIndex(where: { $0.id == wid }) {
                    WidgetInspectorSheet(projectIndex: pIdx, widgetIndex: wIdx)
                }
            }
        } else {
            ContentUnavailableView("未加载工程", systemImage: "waveform.path.ecg")
        }
    }
}

// MARK: - 单个画布控件渲染器 (支持 10 种控件类型)

private struct CanvasWidgetCard: View {
    @EnvironmentObject var app: AppState
    let projectIndex: Int
    let widget: ControlWidgetModel
    let isEditMode: Bool
    let onInspect: () -> Void

    @State private var dragOffset: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var stickPos: CGPoint = .zero
    @State private var editNumberText: String = ""

    private func readValue(_ link: VariableLink?) -> Double {
        guard let link else { return 0 }
        let proj = app.projects[projectIndex]
        let def = link.direction == .tx ? proj.txPacket : proj.rxPacket
        return def.value(for: link.variableId) ?? 0
    }

    private func writePrimary(_ v: Double) {
        guard let link = widget.primaryLink, link.direction == .tx else { return }
        app.updateTxVariable(link.variableId, to: v)
    }

    private func writeSecondary(_ v: Double) {
        guard let link = widget.secondaryLink, link.direction == .tx else { return }
        app.updateTxVariable(link.variableId, to: v)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: widget.type.icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(widget.accentColor)
                Text(widget.title)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Spacer()
                if isEditMode {
                    Button(action: onInspect) {
                        Image(systemName: "slider.horizontal.3").font(.caption)
                    }.buttonStyle(.plain)
                    Button {
                        app.projects[projectIndex].widgets.removeAll { $0.id == widget.id }
                        app.saveStore()
                    } label: {
                        Image(systemName: "trash.fill").font(.caption).foregroundStyle(LiquidPalette.coral)
                    }.buttonStyle(.plain)
                }
            }

            widgetBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(!isEditMode)
        }
        .padding(12)
        .frame(width: widget.width, height: widget.height)
        .panel(cornerRadius: 18, tint: isEditMode ? LiquidPalette.amber : widget.accentColor)
        .offset(dragOffset)
        .gesture(
            isEditMode
            ? DragGesture()
                .onChanged { val in dragOffset = val.translation }
                .onEnded { val in
                    if let idx = app.projects[projectIndex].widgets.firstIndex(where: { $0.id == widget.id }) {
                        app.projects[projectIndex].widgets[idx].x = max(8, (widget.x + val.translation.width).rounded())
                        app.projects[projectIndex].widgets[idx].y = max(8, (widget.y + val.translation.height).rounded())
                        app.saveStore()
                    }
                    dragOffset = .zero
                }
            : nil
        )
    }

    @ViewBuilder
    private var widgetBody: some View {
        let val = readValue(widget.primaryLink)
        switch widget.type {
        case .button:
            Text("按住触发")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(widget.accentColor.opacity(0.28)))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in if let pv = widget.pressValue { writePrimary(pv) } }
                        .onEnded { _ in if let rv = widget.releaseValue { writePrimary(rv) } }
                )

        case .toggleSwitch:
            HStack {
                Text(val == widget.onValue ? "已开启" : "已关闭")
                    .font(.system(size: 12.5, design: .monospaced))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { abs(val - widget.onValue) < 0.001 },
                    set: { writePrimary($0 ? widget.onValue : widget.offValue) }
                )).toggleStyle(.switch)
            }

        case .slider:
            VStack(spacing: 4) {
                HStack {
                    Text(String(format: "%.1f", widget.minValue)).font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f", val)).font(.system(size: 13, weight: .bold, design: .monospaced))
                    Spacer()
                    Text(String(format: "%.1f", widget.maxValue)).font(.caption2).foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { min(widget.maxValue, max(widget.minValue, val)) },
                    set: { writePrimary($0) }
                ), in: widget.minValue...max(widget.minValue + 1, widget.maxValue))
                .tint(widget.accentColor)
            }

        case .stepper:
            HStack(spacing: 8) {
                Button("−") { writePrimary(max(widget.minValue, val - widget.stepValue)) }
                    .actionStyle(tint: widget.accentColor)
                Text(String(format: "%.2f", val))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .frame(maxWidth: .infinity)
                Button("+") { writePrimary(min(widget.maxValue, val + widget.stepValue)) }
                    .actionStyle(tint: widget.accentColor, prominent: true)
            }

        case .editableText:
            HStack(spacing: 6) {
                TextField(String(format: "%.2f", val), text: $editNumberText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        if let v = Double(editNumberText) { writePrimary(v) }
                    }
                Button("设") {
                    if let v = Double(editNumberText) { writePrimary(v) }
                }
                .actionStyle(tint: widget.accentColor, prominent: true)
            }

        case .textDisplay:
            Text(String(format: "%.3f", val))
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .foregroundStyle(widget.accentColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .energyBar:
            let ratio = max(0, min(1, (val - widget.minValue) / max(0.0001, widget.maxValue - widget.minValue)))
            VStack(spacing: 6) {
                HStack {
                    Text(String(format: "%.1f%%", ratio * 100)).font(.caption.bold())
                    Spacer()
                    Text(String(format: "%.2f", val)).font(.caption.monospaced())
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule().fill(LiquidPalette.accentGradient)
                            .frame(width: g.size.width * ratio)
                    }
                }
                .frame(height: 14)
            }

        case .joystick:
            GeometryReader { geo in
                let radius = min(geo.size.width, geo.size.height) * 0.42
                let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                        .overlay(Circle().stroke(widget.accentColor.opacity(0.45), lineWidth: 1.5))
                        .frame(width: radius * 2, height: radius * 2)
                    Circle()
                        .fill(LiquidPalette.accentGradient)
                        .frame(width: 44, height: 44)
                        .shadow(color: widget.accentColor.opacity(0.6), radius: 8)
                        .offset(x: stickPos.x, y: stickPos.y)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            var dx = g.location.x - center.x
                            var dy = g.location.y - center.y
                            let dist = hypot(dx, dy)
                            if dist > radius {
                                dx = dx / dist * radius
                                dy = dy / dist * radius
                            }
                            stickPos = CGPoint(x: dx, y: dy)
                            let nx = (dx / radius + 1) / 2
                            let ny = (-dy / radius + 1) / 2
                            writePrimary(widget.minValue + nx * (widget.maxValue - widget.minValue))
                            writeSecondary(widget.minValue + ny * (widget.maxValue - widget.minValue))
                        }
                        .onEnded { _ in
                            if widget.autoCenter {
                                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.65)) { stickPos = .zero }
                                let mid = (widget.minValue + widget.maxValue) / 2
                                writePrimary(mid)
                                writeSecondary(mid)
                            }
                        }
                )
            }

        case .ytWave:
            let samples = widget.primaryLink.flatMap { app.waveHistories[$0.variableId] } ?? []
            Canvas { ctx, size in
                var grid = Path()
                for i in 1...3 {
                    let y = size.height * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                ctx.stroke(grid, with: .color(.primary.opacity(0.12)), lineWidth: 0.8)

                let tailCount = max(20, widget.maxPoints)
                let slice = samples.count > tailCount ? Array(samples.suffix(tailCount)) : samples
                guard let decimated = WaveformDecimator.decimate(slice, maxBuckets: max(16, Int(size.width))),
                      !decimated.columns.isEmpty else { return }
                let minV = min(widget.minValue, decimated.min)
                let maxV = max(widget.maxValue, decimated.max)
                let span = max(0.0001, maxV - minV)

                var path = Path()
                for (i, col) in decimated.columns.enumerated() {
                    let x = size.width * CGFloat(col.xFraction)
                    let y1 = size.height * (1.0 - CGFloat((col.minVal - minV) / span))
                    let y2 = size.height * (1.0 - CGFloat((col.maxVal - minV) / span))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y1)) } else { path.addLine(to: CGPoint(x: x, y: y1)) }
                    if y2 != y1 { path.addLine(to: CGPoint(x: x, y: y2)) }
                }
                ctx.stroke(path, with: .color(widget.accentColor), lineWidth: 2.0)
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.055)))
            .accessibilityLabel("\(widget.title) 实时波形，\(samples.count) 样本")

        case .yxWave:
            let xs = widget.primaryLink.flatMap { app.waveHistories[$0.variableId] } ?? []
            let ys = widget.secondaryLink.flatMap { app.waveHistories[$0.variableId] } ?? []
            Canvas { ctx, size in
                let count = min(xs.count, ys.count, max(10, widget.maxPoints))
                guard count > 1 else { return }
                let xSlice = Array(xs.suffix(count))
                let ySlice = Array(ys.suffix(count))
                let span = max(0.0001, widget.maxValue - widget.minValue)
                var path = Path()
                for i in 0..<count {
                    let px = size.width * CGFloat((xSlice[i] - widget.minValue) / span)
                    let py = size.height * (1.0 - CGFloat((ySlice[i] - widget.minValue) / span))
                    if i == 0 { path.move(to: CGPoint(x: px, y: py)) }
                    else { path.addLine(to: CGPoint(x: px, y: py)) }
                }
                ctx.stroke(path, with: .color(widget.accentColor), lineWidth: 2.0)
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.055)))
        }
    }
}

// MARK: - 控件属性与变量链接检查器

private struct WidgetInspectorSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) var dismiss
    let projectIndex: Int
    let widgetIndex: Int

    var body: some View {
        let proj = app.projects[projectIndex]
        let allLinks: [(String, VariableLink)] =
            proj.txPacket.allVariables.map { ("TX · \($0.name) (\($0.type.shortTag))", VariableLink(direction: .tx, variableId: $0.id)) }
            + proj.rxPacket.allVariables.map { ("RX · \($0.name) (\($0.type.shortTag))", VariableLink(direction: .rx, variableId: $0.id)) }

        VStack(alignment: .leading, spacing: 14) {
            Text("控件属性与变量链接").font(.title3.bold())
            TextField("显示名称", text: $app.projects[projectIndex].widgets[widgetIndex].title)
                .textFieldStyle(.roundedBorder)

            Picker("主链接变量 (X / 单通道)", selection: $app.projects[projectIndex].widgets[widgetIndex].primaryLink) {
                Text("不链接").tag(VariableLink?.none)
                ForEach(allLinks, id: \.1) { item in
                    Text(item.0).tag(VariableLink?.some(item.1))
                }
            }

            if app.projects[projectIndex].widgets[widgetIndex].type == .joystick
                || app.projects[projectIndex].widgets[widgetIndex].type == .yxWave {
                Picker("副链接变量 (Y 轴)", selection: $app.projects[projectIndex].widgets[widgetIndex].secondaryLink) {
                    Text("不链接").tag(VariableLink?.none)
                    ForEach(allLinks, id: \.1) { item in
                        Text(item.0).tag(VariableLink?.some(item.1))
                    }
                }
            }

            HStack {
                Text("下限:")
                TextField("0", value: $app.projects[projectIndex].widgets[widgetIndex].minValue, format: .number)
                    .textFieldStyle(.roundedBorder)
                Text("上限:")
                TextField("100", value: $app.projects[projectIndex].widgets[widgetIndex].maxValue, format: .number)
                    .textFieldStyle(.roundedBorder)
            }
            HStack {
                Text("步长:")
                TextField("1", value: $app.projects[projectIndex].widgets[widgetIndex].stepValue, format: .number)
                    .textFieldStyle(.roundedBorder)
                Toggle("松开自动归零", isOn: $app.projects[projectIndex].widgets[widgetIndex].autoCenter)
            }

            HStack {
                Spacer()
                Button("完成") {
                    app.saveStore()
                    dismiss()
                }
                .actionStyle(tint: LiquidPalette.sapphire, prominent: true)
            }
        }
        .padding(22)
        .frame(width: 440)
    }
}

// MARK: - 7. 应用设置页

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var budget: ResourceBudgetSnapshot? = nil
    @State private var statusNotice = ""

    var body: some View {
        Form {
            Section("外观与无障碍") {
                Picker("主题", selection: $app.settings.appearanceMode) {
                    ForEach(AppAppearanceMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                LabeledContent("高对比度模式", value: contrast == .increased ? "已启用（系统）" : "标准")
                LabeledContent("降低透明度", value: reduceTransparency ? "已启用（实体控件回退）" : "标准")
            }
            Section("设备发现") {
                Toggle("启动时自动扫描", isOn: $app.settings.autoScanOnLaunch)
                Toggle("扫描时自动连接上次使用的设备", isOn: $app.settings.autoConnectLastDevice)
                Toggle("按名称过滤设备", isOn: $app.settings.filterDevicesEnabled)
                if app.settings.filterDevicesEnabled {
                    TextField("关键词", text: $app.settings.filterKeywords, prompt: Text("例如 HC-05 JDY"))
                    Text("以空格分隔，包含任一关键词即可显示。已连接设备和模拟器始终保留。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("串口终端") {
                Toggle("自动滚动到新消息", isOn: $app.chatAutoScroll)
                Toggle("发送时追加 CR 和 LF", isOn: $app.settings.appendCRLF)
            }
            Section("日志、缓存与资源控制") {
                if let b = budget {
                    LabeledContent("内存日志缓存", value: "\(b.inMemoryLogRows) 条 / \(formatBytes(UInt64(b.inMemoryLogBytes)))（上限 4 MiB）")
                    LabeledContent("磁盘总占用", value: "\(formatBytes(b.totalDiskBytes)) / \(formatBytes(b.totalDiskBudget))")
                    ForEach(b.buckets) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.name).font(.caption)
                                Spacer()
                                Text("\(item.fileCount) 文件 · \(formatBytes(item.usedBytes)) / \(formatBytes(item.budgetBytes))")
                                    .font(.caption.monospacedDigit()).foregroundStyle(item.overBudget ? .red : .secondary)
                            }
                            ProgressView(value: item.ratio).tint(item.overBudget ? .red : .accentColor)
                        }
                    }
                }
                HStack {
                    Button("刷新用量") { budget = app.resourceBudgetSnapshot() }
                    Button("清理瞬态缓存（保留配置与工程）", role: .destructive) {
                        let removed = app.purgeSafeCaches(subdirs: ["Logs", "Captures", "CaptureSegments", "AutomationReports"])
                        budget = app.resourceBudgetSnapshot()
                        statusNotice = "已安全清理 \(removed) 个瞬态缓存文件；store.json 与嵌入式工程已保留。"
                    }
                }
            }
            Section("崩溃诊断与运行日志") {
                if let crash = app.previousCrashReport {
                    Text("检测到上次异常退出记录：").font(.caption.bold()).foregroundStyle(.orange)
                    Text(crash).font(.caption.monospaced()).textSelection(.enabled).lineLimit(8)
                    Button("清除异常标记") { app.dismissCrashReport() }
                } else {
                    Text("未检测到上次异常退出记录。").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("导出诊断包 (JSON)") { exportDiagnostics() }
                    Text("最近事件 \(app.recentDiagnostics.count) 条").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(app.recentDiagnostics.suffix(8).reversed())) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("[\(entry.severity.rawValue)] \(entry.subsystem) · \(entry.timestamp.formatted(date: .omitted, time: .standard))")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        Text(entry.message).font(.caption).textSelection(.enabled)
                        if let hint = entry.recoveryHint {
                            Text("建议：\(hint)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if !statusNotice.isEmpty { Text(statusNotice).font(.caption).foregroundStyle(.secondary) }
            }
            Section("关于") {
                LabeledContent("蓝牙调试器", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0-rc.1")
                LabeledContent("构建号", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "11")
                LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "com.blueglass.btdebugger.mac")
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
        .onAppear { budget = app.resourceBudgetSnapshot() }
    }

    private func formatBytes(_ n: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(UInt64(Int64.max), n)), countStyle: .file)
    }

    private func exportDiagnostics() {
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0-rc.1"
        do {
            let data = try app.diagnostics.exportBundleJSON(appVersion: ver)
            let p = NSSavePanel()
            p.nameFieldStringValue = "BlueGlassDebugger-diagnostics.json"
            if p.runModal() == .OK, let u = p.url {
                try data.write(to: u, options: .atomic)
                statusNotice = "诊断包已导出：\(u.lastPathComponent)"
            }
        } catch {
            statusNotice = "诊断包导出失败：\(error.localizedDescription)"
        }
    }
}
