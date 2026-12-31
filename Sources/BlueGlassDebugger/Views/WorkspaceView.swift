import SwiftUI
import Combine
import AppKit

extension Notification.Name { static let workspacePalette = Notification.Name("workspace.palette") }
struct WorkspaceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    @State private var selected: String? = nil
    @State private var inspector = true
    @State private var palette = false
    @State private var groupName = ""
    @State private var targets = Set<String>()
    @State private var payload = ""
    @State private var interval = 200
    @State private var running: Task<Void, Never>?
    @State private var lastData: Data?
    @State private var notice = ""
    @State private var batchID: UUID?
    @State private var showHistory = false
    @State private var confirmRetry = false
    @SceneStorage("workspace.sidebarWidth") private var sidebarWidth = 220.0
    @SceneStorage("workspace.inspectorVisible") private var savedInspector = true
    @SceneStorage("workspace.horizontalWidth") private var horizontalWidth = 320.0
    @SceneStorage("workspace.verticalHeight") private var verticalHeight = 210.0
    @Environment(\.controlActiveState) private var activeState
    private var retryIDs: [String] { app.workspaceBatches.first(where: { $0.id == batchID })?.receipts.filter(\.retryable).map(\.device) ?? [] }
    var body: some View {
        HSplitView {
            VStack(alignment: .leading) {
                Text("设备与分组").font(.headline)
                List(app.devices) { dev in
                    HStack {
                        Toggle("", isOn: Binding(get: { targets.contains(dev.id) }, set: { if $0 { targets.insert(dev.id) } else { targets.remove(dev.id) } })).labelsHidden().accessibilityLabel("选择 \(dev.name)")
                        Button(app.workspace.aliases[dev.id] ?? dev.name) { open(dev.id) }.buttonStyle(.plain)
                        Spacer(); Image(systemName: dev.isConnected ? "checkmark.circle" : "circle").foregroundStyle(.secondary)
                    }
                }
                TextField("分组名称", text: $groupName)
                Button("保存所选分组") { app.workspace.groups.append(WorkspaceGroup(name: groupName, devices: targets.sorted())); groupName = "" }.disabled(groupName.isEmpty || targets.isEmpty)
                ForEach(app.workspace.groups) { group in
                    HStack { Button(group.name) { targets = Set(group.devices) }; Spacer(); Button(role: .destructive) { app.workspace.groups.removeAll { $0.id == group.id } } label: { Image(systemName: "trash") }.accessibilityLabel("删除分组") }
                }
            }.padding().frame(minWidth: 180, idealWidth: sidebarWidth)
            .background(GeometryReader { proxy in Color.clear.onChange(of: proxy.size.width) { _, width in if width.isFinite && width >= 180 && width <= 600 { sidebarWidth = width } } })
            VStack {
                HStack {
                    ScrollView(.horizontal) { HStack { ForEach(app.workspace.tabs, id: \.self) { id in HStack { Button(app.workspace.aliases[id] ?? app.devices.first(where: {$0.id == id})?.name ?? id) { selected = id }.actionStyle(prominent: selected == id); Button { app.workspace.tabs.removeAll { $0 == id }; if selected == id { selected = app.workspace.tabs.first } } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("关闭设备标签页") } } } }
                    Picker("布局", selection: $app.workspace.layout) { ForEach(["单栏", "横向", "纵向"], id: \.self) { Text($0) } }.fixedSize()
                }
                if let id = selected ?? app.workspace.tabs.first {
                    let other = app.workspace.tabs.first { $0 != id }
                    if app.workspace.layout == "横向", let other { HSplitView { TerminalPane(deviceID: id).id(id).frame(minWidth: 180, idealWidth: horizontalWidth).background(GeometryReader { p in Color.clear.onChange(of: p.size.width) { _, w in if w.isFinite && w >= 180 { horizontalWidth = w } } }); TerminalPane(deviceID: other).id(other) } }
                    else if app.workspace.layout == "纵向", let other { VSplitView { TerminalPane(deviceID: id).id(id).frame(minHeight: 150, idealHeight: verticalHeight).background(GeometryReader { p in Color.clear.onChange(of: p.size.height) { _, h in if h.isFinite && h >= 150 { verticalHeight = h } } }); TerminalPane(deviceID: other).id(other) } }
                    else { TerminalPane(deviceID: id).id(id) }
                } else { ContentUnavailableView("请选择设备", systemImage: "terminal") }
                Divider()
                HStack { TextField("群发 UTF-8 指令", text: $payload); Stepper("间隔 \(interval) ms", value: $interval, in: 100...5000, step: 100).fixedSize(); Button("群发") { if let data = DataTextEncoding.utf8.encode(payload) { launch(data, ids: Array(targets)) } }.actionStyle(prominent: true).disabled(running != nil || targets.isEmpty || payload.isEmpty); Button("取消") { running?.cancel(); if let id = batchID { app.finishWorkspaceBatch(id,cancelled:true) } }.disabled(running == nil && !(app.workspaceBatches.first(where: { $0.id == batchID })?.receipts.contains(where: { !$0.terminal }) ?? false)) }
                Text(notice).font(.caption)
                Button("群发任务历史") { showHistory = true }
                if let batch = app.workspaceBatches.first(where: { $0.id == batchID }) {
                    Text("已结束 \(batch.receipts.filter(\.terminal).count)/\(batch.receipts.count) · 非远端业务确认").font(.caption)
                    ScrollView { VStack(alignment:.leading) {
                        ForEach(batch.receipts, id: \.messageID) { receipt in
                            HStack { Text(app.workspace.aliases[receipt.device] ?? receipt.device).lineLimit(1); Spacer(); Text(receipt.status).textSelection(.enabled) }.font(.caption)
                        }
                    }}.frame(maxHeight: 100)
                }
            }.padding().frame(minWidth: 440)
        }
        .inspector(isPresented: $inspector) {
            Form { Picker("指令面板快捷键", selection: $app.workspace.shortcut) { ForEach(WorkspaceShortcut.allowed, id: \.self) { Text("⌘" + $0.uppercased()).tag($0) } }; if let id = selected ?? app.workspace.tabs.first { TextField("设备别名", text: Binding(get: { app.workspace.aliases[id] ?? "" }, set: { app.workspace.aliases[id] = $0 })); Text(id).textSelection(.enabled); Text(app.deviceDetails[id]?.ready == true ? "通信就绪" : "未就绪"); if app.devices.first(where:{$0.id == id})?.transport.isUniversal == true { Button("打开通用通信检查器") { app.selectedTab = .universal } } else { Button("打开 GATT 浏览器") { app.choosePrimary(id); app.selectedTab = .gatt } } }; Button("重试明确未提交的设备") { confirmRetry = true }.disabled(running != nil || lastData == nil || retryIDs.isEmpty) }.padding().inspectorColumnWidth(min: 180, ideal: 220, max: 320)
        }
        .toolbar { Button { palette = true } label: { Label("指令面板", systemImage: "command") }; Button { openWindow(id: "workspace") } label: { Label("独立窗口", systemImage: "macwindow") }; Button { inspector.toggle() } label: { Label("检查器", systemImage: "sidebar.right") } }
        .onReceive(NotificationCenter.default.publisher(for: .workspacePalette)) { _ in presentPendingPalette() }
        .sheet(isPresented: $palette) { VStack { Text("指令面板").font(.headline); Button("设备连接") { app.selectedTab = .devices; palette = false }; Button("GATT 浏览器") { app.selectedTab = .gatt; palette = false }; Button("关闭") { palette = false } }.padding(30) }
         .sheet(isPresented: $showHistory) { VStack { Text("群发任务历史").font(.headline); List(Array(app.workspaceBatches.reversed())) { batch in Section(batch.date.formatted()) { Text(batch.id.uuidString).font(.caption).textSelection(.enabled); ForEach(batch.receipts, id: \.messageID) { receipt in VStack(alignment:.leading) { Text("\(receipt.device): \(receipt.status)"); Text(receipt.messageID.uuidString).font(.caption).textSelection(.enabled) } }; if batch.receipts.contains(where: { !$0.terminal }) { Button("取消此任务", role:.destructive) { app.finishWorkspaceBatch(batch.id,cancelled:true) } } } }; Button("关闭") { showHistory = false } }.padding().frame(minWidth: 480, minHeight: 360) }
         .onAppear { inspector = savedInspector; presentPendingPalette() }
        .onChange(of: activeState) { _, _ in presentPendingPalette() }
        .onChange(of: inspector) { _, value in savedInspector = value }
        .confirmationDialog("仅重试明确未提交的设备？",isPresented:$confirmRetry) {
            Button("确认重试") { if let data = lastData { launch(data,ids:retryIDs) } }
        } message: { Text("使用新的连接快照和消息 ID；已提交或结果未知的消息不会重试。") }
        .onDisappear { running?.cancel(); if let id = batchID { app.finishWorkspaceBatch(id,cancelled:true) } }
    }
    private func presentPendingPalette() { if activeState == .key && app.workspacePalettePending { app.workspacePalettePending = false; palette = true } }
    private func open(_ id: String) { if !app.workspace.tabs.contains(id) { app.workspace.tabs.append(id) }; selected = id }
    private func launch(_ data: Data, ids: [String]) {
        guard running == nil, !data.isEmpty, data.count <= 65536 else { return }
        let snapshot = WorkspaceTarget.snapshot(ids, ready: app.engine.readyGenerations()); let delay = interval; let taskID = UUID()
        guard app.beginWorkspaceBatch(taskID, devices: ids) else { notice = "设备被其他工作台任务占用或历史容量已满"; return }; batchID = taskID; lastData = data
        running = Task { @MainActor in
            defer {
                app.finishWorkspaceBatch(taskID,cancelled:Task.isCancelled)
                running = nil
            }
            for target in snapshot {
                if Task.isCancelled { app.engine.cancel(task: taskID); break }
                guard app.workspaceCanSubmit(taskID, device: target.device), target.valid(app.engine.readyGenerations()) else { continue }
                app.sendRaw(data, recordInChat: true, targets: [target.device], task: taskID)
                do { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) } catch { app.engine.cancel(task: taskID); break }
            }
            notice = "提交结束；实际写入结果请查看终端日志。"
        }
    }
}
struct TerminalPane: View {
    @EnvironmentObject var app: AppState
    let deviceID: String
    @State private var input = ""
    @State private var query = ""
    @State private var regex = false
    @State private var paused: [ChatLogEntry]? = nil
    @State private var visible: [ChatLogEntry] = []
    @State private var error = ""
    @State private var replayFraction = 1.0
    @State private var playing = false
    @State private var loadingHistory = false
    @State private var speed = 1.0
    private let playbackTimer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    private var prefs: Binding<TerminalPreferences> { Binding(get: { app.workspace.terminals[deviceID] ?? TerminalPreferences() }, set: { app.workspace.terminals[deviceID] = $0 }) }
    private var rows: [ChatLogEntry] { (paused.map { WorkspaceReplay.prefix($0, through: replayFraction, date: { $0.timestamp }) } ?? visible).filter { WorkspaceExport.matches(($0.isOutgoing ? prefs.wrappedValue.tx : prefs.wrappedValue.rx).decode($0.rawData), query: query, regex: regex) } }
    var body: some View {
        VStack(alignment: .leading) {
            HStack { TextField("搜索", text: $query); Toggle("正则", isOn: $regex); Button(paused == nil ? "暂停" : "继续") { playing = false; paused = paused == nil ? visible : nil; replayFraction = 1 }; Menu("导出") { ForEach(["txt", "csv", "jsonl"], id: \.self) { format in Button(format.uppercased()) { export(format) } } } }
            Toggle("保存通信日志", isOn: $app.persistCommunicationLogs).help("全局开关；历史按设备筛选，默认关闭")
            Button("读取磁盘历史") { playing = false; loadingHistory = true; app.loadTerminalHistory(deviceID) { rows in loadingHistory = false; paused = rows; replayFraction = 1; error = "已读取 \(rows.count) 条记录" } }.disabled(loadingHistory)
            if paused != nil { HStack { Text("历史时间轴"); Slider(value: $replayFraction, in: 0...1).accessibilityLabel("历史回放进度"); Button(playing ? "暂停回放" : "播放") { if replayFraction >= 1 { replayFraction = 0 }; playing.toggle() }; Picker("速度", selection: $speed) { ForEach([0.5, 1.0, 2.0, 4.0], id: \.self) { Text("\($0)x").tag($0) } } } }
            List(rows) { row in HStack(alignment: .top) { Text(row.isOutgoing ? "TX" : "RX").foregroundStyle(row.isOutgoing ? Color.blue : Color.green); VStack(alignment: .leading) { Text((row.isOutgoing ? prefs.wrappedValue.tx : prefs.wrappedValue.rx).decode(row.rawData)).font(.system(.body, design: .monospaced)).textSelection(.enabled).foregroundStyle(query.isEmpty ? Color.primary : Color.orange); Text(row.delivery).font(.caption).foregroundStyle(.secondary) }; Spacer(); Text(row.timestamp, style: .time).font(.caption) } }
            HStack { Picker("TX", selection: prefs.tx) { ForEach(DataTextEncoding.allCases) { Text($0.rawValue).tag($0) } }; Picker("RX", selection: prefs.rx) { ForEach(DataTextEncoding.allCases) { Text($0.rawValue).tag($0) } }; Toggle("CRLF", isOn: prefs.crlf) }
            HStack { TextField("输入指令", text: $input); Button("发送") { send() }.actionStyle(prominent: true).disabled(app.deviceDetails[deviceID]?.ready != true); Button { var p = prefs.wrappedValue; if !input.isEmpty && !p.favorites.contains(input) { p.favorites = Array((p.favorites + [input]).suffix(100)); prefs.wrappedValue = p } } label: { Image(systemName: "star") }.accessibilityLabel("收藏指令"); Menu("历史与收藏") { ForEach(Array(Set(prefs.wrappedValue.history + prefs.wrappedValue.favorites)).sorted(), id: \.self) { value in Button(value) { input = value } } } }
            Text(error).font(.caption).foregroundStyle(.secondary)
        }.onReceive(playbackTimer) { _ in
            guard playing, let first = paused?.first, let last = paused?.last else { return }
            replayFraction = min(1, replayFraction + 0.1 * speed / max(0.1, last.timestamp.timeIntervalSince(first.timestamp)))
            if replayFraction >= 1 { playing = false }
        }.onReceive(app.$chatLogs.throttle(for: .milliseconds(150), scheduler: RunLoop.main, latest: true)) { logs in visible = logs.filter { $0.deviceID == deviceID } }
    }
    private func send() { var p = prefs.wrappedValue; guard let data = p.tx.encode(input, appendCRLF: p.crlf), !data.isEmpty else { error = "编码无效"; return }; p.remember(input); prefs.wrappedValue = p; app.sendRaw(data, recordInChat: true, targets: [deviceID]) }
    private func export(_ format: String) {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "terminal.\(format)"; guard panel.runModal() == .OK, let url = panel.url else { return }
        let records = rows.map { CommunicationRecord(timestamp: $0.timestamp, deviceID: $0.deviceID, direction: $0.isOutgoing ? "TX" : "RX", messageID: $0.id, data: $0.rawData, status: $0.delivery) }
        do { if format == "jsonl" { try CommunicationJournal.export(records, to: url) } else { let lines = records.map { r in let fields = [ISO8601DateFormatter().string(from: r.timestamp), r.deviceID, r.direction, DataTextEncoding.hex.decode(r.data ?? Data()), r.status]; return format == "csv" ? fields.map(WorkspaceExport.csvCell).joined(separator: ",") : fields.joined(separator: "\t") }; try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }; error = "导出完成" } catch { self.error = error.localizedDescription }
    }
}
