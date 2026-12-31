import SwiftUI
import AppKit

struct DeviceDetailsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let device: DiscoveredBluetoothDevice
    @State private var service = ""
    @State private var tx = ""
    @State private var rx = ""
    @State private var initialized = false
    @State private var simFault: SimFault = .none
    @State private var showExplorer = false
    private var current: DiscoveredBluetoothDevice { app.devices.first { $0.id == device.id } ?? device }
    private var info: DeviceDetails { app.deviceDetails[device.id] ?? DeviceDetails() }
    private var selectedService: GATTServiceInfo? { info.services.first { $0.uuid == service } }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(current.name).font(.title2.bold()).textSelection(.enabled)
                    Text(info.status).foregroundStyle(info.ready ? Color.green : .secondary)
                }
                Spacer()
                if device.transport == .ble || device.transport == .virtualSim { Button("GATT 浏览器") { showExplorer = true }.actionStyle() }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    GroupBox("设备信息") {
                        VStack(alignment: .leading, spacing: 8) {
                            value("协议", current.transport.rawValue)
                            value(current.transport == .ble ? "系统设备 UUID（非 MAC）" : "设备地址", current.transport == .ble ? current.id : current.address)
                            value("RSSI", (-126 ... -1).contains(current.rssi) ? "\(current.rssi) dBm" : "未知")
                            value("状态", info.status)
                            if let limit = info.writeLimit { value("单次写入上限", "\(limit) B") }
                            if let mode = info.writeMode { value("写入模式", mode) }
                            value("收发 / 排队", "TX \(info.txBytes) B · RX \(info.rxBytes) B · 待发 \(info.pendingBytes) B")
                            if let error = info.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if device.transport == .ble {
                        GroupBox("透传参数") {
                            VStack(alignment: .leading, spacing: 10) {
                                Menu("载入 UUID 预设") {
                                    Button("Combo / 截图中的 UUID") { load(.combo) }
                                    Button("Nordic UART") { load(.nordic) }
                                    Button("FFE0 / FFE1") { load(.ffe) }
                                }
                                Text("TX：模块 → Mac（Notify / Indicate）\nRX：Mac → 模块（Write / Write Without Response）").font(.caption).foregroundStyle(.secondary)
                                if !info.services.isEmpty {
                                    Picker("服务", selection: $service) {
                                        Text("手动输入或选择").tag("")
                                        if !service.isEmpty && selectedService == nil { Text(service).tag(service) }
                                        ForEach(info.services) { Text($0.uuid).tag($0.uuid) }
                                    }
                                    if let svc = selectedService {
                                        Picker("TX 特征", selection: $tx) {
                                            Text("请选择").tag("")
                                            if !tx.isEmpty && !svc.characteristics.contains(where: { $0.uuid == tx && $0.notifiable }) { Text(tx).tag(tx) }
                                            ForEach(svc.characteristics.filter(\.notifiable)) { Text($0.uuid).tag($0.uuid) }
                                        }
                                        Picker("RX 特征", selection: $rx) {
                                            Text("请选择").tag("")
                                            if !rx.isEmpty && !svc.characteristics.contains(where: { $0.uuid == rx && $0.writable }) { Text(rx).tag(rx) }
                                            ForEach(svc.characteristics.filter(\.writable)) { Text($0.uuid).tag($0.uuid) }
                                        }
                                    }
                                }
                                uuidField("Service UUID", $service)
                                uuidField("TX UUID", $tx)
                                uuidField("RX UUID", $rx)
                                Button("应用透传参数") { _ = app.applyProfile(UARTProfile(service: service, tx: tx, rx: rx), deviceID: device.id) }
                                    .actionStyle(tint: .blue, prominent: true)
                                    .disabled(!current.isConnected || info.services.isEmpty || [service,tx,rx].contains { UARTProfile.normalize($0) == nil })
                                if !current.isConnected { Text("请先连接设备；扫描广播不会提供完整 GATT 特征信息。").font(.caption).foregroundStyle(.secondary) }
                                if let profile = info.profile {
                                    Divider(); Text("当前已配置参数").font(.headline)
                                    value("Service", profile.service); value("TX", profile.tx); value("RX", profile.rx)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        GroupBox("GATT 服务与特征") {
                            VStack(alignment: .leading, spacing: 10) {
                                if !info.advertisedServices.isEmpty { value("广播服务", info.advertisedServices.joined(separator: "\n")) }
                                if info.services.isEmpty { Text("尚未发现服务").foregroundStyle(.secondary) }
                                ForEach(info.services) { svc in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(svc.uuid).font(.system(.body, design: .monospaced).bold()).textSelection(.enabled)
                                        ForEach(svc.characteristics) { c in
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(c.uuid).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                                Text(c.properties + (c.notifying ? " · 已订阅" : "")).font(.caption).foregroundStyle(.secondary)
                                            }.padding(.leading, 12)
                                        }
                                        Divider()
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        if device.transport == .virtualSim && info.ready {
                            Picker("模拟故障", selection: $simFault) { ForEach(SimFault.allCases) { Text($0.rawValue).tag($0) } }.onChange(of: simFault) { _, value in app.setSimFault(value, deviceID: device.id) }
                        }
                        Text(device.transport == .classicSPP ? "经典蓝牙串口使用 RFCOMM / SPP，不使用 BLE GATT 特征 UUID。" : device.transport.isUniversal ? "串口与网络连接不使用 GATT。" : "虚拟设备仅用于模拟测试。").foregroundStyle(.secondary)
                    }
                }.padding(2)
            }
            HStack {
                Button(info.canCancel ? "取消连接 / 发现" : current.isConnected ? "断开此设备" : "连接此设备") {
                    if current.isConnected || info.canCancel { app.disconnect(deviceID: device.id) } else { app.connect(device: current) }
                }.disabled(info.phase == .disconnecting)
                Spacer()
                Button("复制详细信息") {
                    let values = [current.name,current.id,info.status,"Service: \(service)","TX: \(tx)","RX: \(rx)"] + info.services.flatMap { svc in [svc.uuid] + svc.characteristics.map { "  \($0.uuid) \($0.properties)" } }
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(values.joined(separator: "\n"), forType: .string)
                }
            }
        }.padding(22).frame(minWidth: 590, idealWidth: 680, minHeight: 560, idealHeight: 720)
            .sheet(isPresented: $showExplorer) {
                VStack(spacing: 8) {
                    HStack { Spacer(); Button("完成") { showExplorer = false }.keyboardShortcut(.defaultAction) }.padding(8)
                    GATTExplorerView(engine: app.engine, initialDevice: device.id).environmentObject(app)
                }.frame(minWidth: 1000, minHeight: 650)
            }
            .onAppear { simFault = app.simFault(deviceID: device.id); if let profile = info.profile { load(profile); initialized = true } }
            .onChange(of: info.profile) { _, profile in if !initialized, let profile, service.isEmpty && tx.isEmpty && rx.isEmpty { load(profile); initialized = true } }
    }
    private func load(_ profile: UARTProfile) { service = profile.service; tx = profile.tx; rx = profile.rx }
    private func uuidField(_ title: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(title).font(.caption).foregroundStyle(.secondary); TextField(title, text: text).font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder) }
    }
    private func value(_ title: String, _ text: String) -> some View {
        HStack(alignment: .top) { Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 138, alignment: .leading); Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
    }
}

struct ChatTargetBar: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("发送范围", selection: $app.groupMode) { Text("单台").tag(false); Text("群发").tag(true) }.pickerStyle(.segmented).frame(width: 200)
                    .onChange(of: app.groupMode) { _, _ in app.toggleChatTimedSend(false) }
                if app.groupMode {
                    Menu {
                        Button("选择全部就绪设备") { app.toggleChatTimedSend(false); app.groupTargets = Set(app.readyDevices.map(\.id)) }
                        Button("清空选择") { app.toggleChatTimedSend(false); app.groupTargets.removeAll() }
                        Divider()
                        ForEach(app.readyDevices) { dev in
                            Toggle(dev.name + " · " + String(dev.id.suffix(6)), isOn: Binding(get: { app.groupTargets.contains(dev.id) }, set: { selected in
                                app.toggleChatTimedSend(false)
                                if selected { app.groupTargets.insert(dev.id) } else { app.groupTargets.remove(dev.id) }
                            }))
                        }
                    } label: { Label("目标 \(app.groupTargets.count) 台", systemImage: "checklist") }
                    Text("就绪 \(SendTargets.resolve(app.groupTargets, ready: Set(app.readyDevices.map(\.id))).count) 台").font(.caption).foregroundStyle(.secondary)
                } else {
                    PrimaryDevicePicker()
                }
                Spacer()
                Picker("日志", selection: $app.logFilter) {
                    Text("全部设备").tag(nil as String?)
                    ForEach(app.devices.filter { dev in dev.isConnected || app.chatLogs.contains(where: { log in log.deviceID == dev.id }) }) { dev in Text(dev.name + " · " + String(dev.id.suffix(6))).tag(Optional(dev.id)) }
                }.frame(maxWidth: 230)
            }
            if app.groupMode {
                Text("仅向明确选中的设备发送。定时发送固定本次目标、指令、编码与间隔；断开的设备不会被其他设备替代。").font(.caption).foregroundStyle(.secondary)
            }
            if app.chatTimedSendEnabled { Text("定时任务已锁定指令、目标和间隔；关闭后可修改。已提交的字节无法撤回。").font(.caption).foregroundStyle(.secondary) }
            if !app.sendSummary.isEmpty { Text(app.sendSummary).font(.caption).foregroundStyle(.secondary) }
        }.padding(12).panel(cornerRadius: 14)
    }
}
struct PrimaryDevicePicker: View {
    @EnvironmentObject var app: AppState
    var body: some View {
        Picker("单台调试目标", selection: Binding(get: { app.primaryDeviceID }, set: { app.choosePrimary($0) })) {
            Text("未选择").tag(nil as String?)
            if let id = app.primaryDeviceID, !app.readyDevices.contains(where: { $0.id == id }) { Text("原目标未就绪 · " + String(id.suffix(6))).tag(Optional(id)) }
            ForEach(app.readyDevices) { dev in Text(dev.name + " · " + String(dev.id.suffix(6))).tag(Optional(dev.id)) }
        }.frame(maxWidth: 300)
    }
}
