import SwiftUI
import AppKit
import Combine
import Security

struct UniversalTransportView: View {
    @EnvironmentObject var app: AppState
    @State private var config = UniversalConfig()
    @State private var profiles:[UniversalConfig] = []
    @State private var password = ""
    @State private var ports:[String] = []
    @State private var notice = ""
    @State private var runtimeFilter=""
    @State private var confirm = false
    @State private var intent:UniversalConfig?
    @State private var pendingPassword = ""
    @State private var payload = ""
    @State private var encoding = AutoEncoding.utf8
    @State private var confirmSend = false
    @State private var confirmClear = false
    @State private var clearIntent: (String,UUID,String)?
    @State private var sendData:Data?
    @State private var sendGeneration:UUID?
    @State private var sendID:String?
    @SceneStorage("universal.inspectorVisible") private var showInspector = true
    private let poll = Timer.publish(every:2,on:.main,in:.common).autoconnect()
    private var id:String { app.engine.universalID(config) }
    private var detail:DeviceDetails { app.deviceDetails[id] ?? DeviceDetails() }
    private var active:Bool { detail.phase != .closed }
    private var ready:Bool { detail.ready }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("Universal Communication Studio").font(.title2.bold())
            HStack {
                Button("新建") { config = UniversalConfig(); password = "" }.actionStyle()
                Button("保存配置") { saveProfile() }.actionStyle().disabled(app.engine.isUniversalChild(id))
                Spacer()
                if active { Button("断开 / 取消",role:.destructive) { app.disconnect(deviceID:id) }.actionStyle(tint:.red) }
                else { Button("打开连接") { intent = config; pendingPassword = config.kind == .mqtt ? password : ""; confirm = true }.actionStyle(prominent:true).disabled(config.validation() != nil) }
            }.glassGroup()
            HSplitView {
                VStack(alignment:.leading,spacing:8) {
                    Text("连接配置").font(.headline)
                    List(profiles,id:\.id) { p in Button { config = p; password = "" } label: { VStack(alignment:.leading) { Text(p.name); Text(p.kind.rawValue+" · "+p.label).font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain) }
                    Button("删除此配置与 Keychain 密码",role:.destructive) { if !active { TransportSecrets.delete(config.id); profiles.removeAll{$0.id == config.id}; persist(); config = UniversalConfig(); password = "" } }.disabled(active || !profiles.contains{$0.id == config.id})
                    Divider(); Text("当前会话").font(.headline)
                    List(app.devices.filter{$0.transport.isUniversal}) { d in Button { if let p = profiles.first(where:{ app.engine.universalID($0) == d.id }) { config = p; password = "" } else if let p = app.engine.universalConfiguration(d.id) { config = p; password = "" } } label: { VStack(alignment:.leading) { Text(d.name); Text(app.deviceDetails[d.id]?.status ?? "未连接").font(.caption).foregroundStyle(.secondary) } }.buttonStyle(.plain) }
                }.padding(8).frame(minWidth:190,idealWidth:220)
                ScrollView { VStack(alignment:.leading,spacing:12) {
                    Form {
                        TextField("名称",text:$config.name)
                        if config.simulationSource != nil {Text("来源：Renode（用户标注）").font(.caption).foregroundStyle(.secondary);Button("清除仿真标记"){config.simulationSource=nil}}
                        Picker("协议",selection:Binding(get:{config.kind},set:{k in config.kind = k; password = ""; if k == .mqtt { config.port = 8883; config.tls = true } else if k != .serial { config.port = 9000 } })) { ForEach(UniversalKind.allCases) { Text($0.rawValue).tag($0) } }
                        if config.kind == .serial { serialFields } else { networkFields }
                    }.formStyle(.grouped).disabled(active)
                    if let error = config.validation() { Text(error).font(.caption).foregroundStyle(.orange) }
                    if config.kind == .mqtt { HStack { Button("保存密码至 Keychain") { notice = TransportSecrets.save(password,id:config.id) == errSecSuccess ? "Keychain 保存成功" : "Keychain 保存失败" }; Button("读取密码") { if let v = TransportSecrets.load(config.id) { password = v; notice = "已读取 Keychain" } else { notice = "未找到 Keychain 密码" } }; Button("清除密码") { TransportSecrets.delete(config.id); password = "" } }.buttonStyle(.bordered).disabled(active) }
                    if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
                }.padding(8) }.frame(minWidth:330,idealWidth:460)
            }
            if !app.serialHotplugNotice.isEmpty {
                GlassBadge(text: "串口热插拔：\(app.serialHotplugNotice)", color: .teal, icon: "cable.connector")
            }
        }.padding(10)
        .inspector(isPresented: $showInspector) {
            StudioInspectorContainer(title: "会话检查器", subtitle: config.name) {
                InspectorSectionHeader(title: "传输状态", systemImage: "network")
                InspectorMetricRow(label: "状态", value: detail.status, monospaced: false)
                InspectorMetricRow(label: "协议", value: config.kind.rawValue)
                if config.kind == .tcpServer && config.tcpMultiClient == true {
                    InspectorMetricRow(label: "客户端数", value: String(app.engine.universalChildIDs(id).count))
                }
                InspectorMetricRow(label: "已发送", value: "\(detail.txBytes) B")
                InspectorMetricRow(label: "已接收", value: "\(detail.rxBytes) B")
                InspectorMetricRow(label: "待发送", value: "\(detail.pendingBytes) B")
                if let error = detail.error { Text(error).font(.caption).foregroundStyle(.orange) }
                if ready && config.kind == .mqtt {
                    Divider()
                    InspectorSectionHeader(title: "MQTT 动态订阅", systemImage: "arrow.triangle.branch")
                    HStack {
                        Button("订阅") { notice = app.engine.universalSubscription(id, enabled: true) ? "已请求订阅操作" : "设备忙或未就绪" }
                        Button("取消订阅") { notice = app.engine.universalSubscription(id, enabled: false) ? "已请求取消订阅操作" : "设备忙或未就绪" }
                    }
                    Text("Broker 已确认订阅（仅本次会话）").font(.caption.bold())
                    ForEach(app.engine.universalConfirmedFilters(id), id: \.self) { filter in
                        HStack {
                            Text(filter).font(.caption.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button("取消") { notice = app.engine.universalSubscription(id, enabled: false, filter: filter) ? "等待 UNSUBACK" : "订阅变更被拒绝" }
                        }
                    }
                    TextField("新增 Topic Filter", text: $runtimeFilter)
                    Button("动态订阅") { notice = app.engine.universalSubscription(id, enabled: true, filter: runtimeFilter) ? "等待 SUBACK" : "订阅变更被拒绝" }
                        .disabled(!MQTT311.validFilter(runtimeFilter))
                    Button("清除发布 Topic 的 Retain", role: .destructive) {
                        if let g = detail.generation, let c = app.engine.universalConfiguration(id) { clearIntent = (id, g, c.publishTopic); confirmClear = true }
                    }.disabled(detail.pendingBytes > 0)
                }
                Divider()
                InspectorSectionHeader(title: "手动发送", systemImage: "paperplane")
                Picker("编码", selection: $encoding) { ForEach(AutoEncoding.allCases) { Text($0.rawValue.uppercased()).tag($0) } }
                TextField("发送内容", text: $payload, axis: .vertical).lineLimit(2...5)
                Button("确认发送") {
                    if let d = encoding.bytes(payload), !d.isEmpty, d.count <= 16384, let g = detail.generation {
                        sendData = d; sendGeneration = g; sendID = id; confirmSend = true
                    }
                }.actionStyle(prominent: true).disabled(!ready || encoding.bytes(payload)?.isEmpty != false || payload.utf8.count > 65536)
                Button("打开统一工作台") { if !app.workspace.tabs.contains(id) { app.workspace.tabs.append(id) }; app.choosePrimary(id); app.selectedTab = .workspace }.disabled(!ready)
                Button("打开自动化测试") { app.selectedTab = .automation }.disabled(!ready)
                Text("写入成功仅表示传输层接受，MQTT QoS 1 等待 Broker PUBACK；断线不自动重连。").font(.caption2).foregroundStyle(.secondary)
                Divider()
                InspectorSectionHeader(title: "最近收发", systemImage: "text.alignleft")
                ForEach(Array(app.chatLogs.filter { $0.deviceID == id }.suffix(20).reversed())) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.isOutgoing ? "TX" : "RX").font(.caption2.bold())
                        Text(String(data: row.rawData, encoding: .utf8) ?? row.rawData.prefix(256).map { String(format: "%02X", $0) }.joined(separator: " "))
                            .font(.caption.monospaced()).lineLimit(3).textSelection(.enabled)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showInspector.toggle() } label: { Label("会话检查器", systemImage: "sidebar.trailing") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .onAppear { if let prepared=app.pendingUniversalConfig{config=prepared;password="";app.pendingUniversalConfig=nil}; ports = app.pollSerialHotplug().current; if let d = UserDefaults.standard.data(forKey:"universal.profiles.v1"),d.count <= 1024*1024,let saved = try? JSONDecoder().decode([UniversalConfig].self,from:d) { profiles = Array(saved.filter{$0.validation() == nil}.prefix(128)) } }
        .onReceive(poll) { _ in let delta = app.pollSerialHotplug(); if delta.current != ports { ports = delta.current } }
        .confirmationDialog("显式打开连接？",isPresented:$confirm,titleVisibility:.visible) {
            Button("确认连接") { if let p = intent { notice = app.engine.openUniversal(p,password:pendingPassword) ?? "已请求连接" }; intent = nil; pendingPassword = ""; password = "" }
            Button("取消",role:.cancel) { intent = nil; pendingPassword = "" }
        } message: { Text(intent?.kind == .mqtt && intent?.tls == false ? "未启用 TLS，用户名、密码及消息会以明文传输。请仅用于受信网络。遗嘱/Retain 可能产生持久业务影响。" : "连接可能打开物理串口或网络监听；MQTT 会按配置订阅并注册遗嘱。仅连接授权设备。") }
        .confirmationDialog("确认清除 Broker 保留消息？",isPresented:$confirmClear,titleVisibility:.visible) {
            Button("清除",role:.destructive) { if let x=clearIntent {notice=app.engine.clearUniversalRetained(x.0,generation:x.1) ? "已请求清除；等待 PUBACK" : "会话变化或设备忙，未发送"};clearIntent=nil }
            Button("取消",role:.cancel){clearIntent=nil}
        } message: {Text("Topic: \(clearIntent?.2 ?? "")。将发送零长度 QoS 1 Retain 消息，可能影响订阅设备。不会自动重试。") }
        .confirmationDialog("发送至当前会话？",isPresented:$confirmSend,titleVisibility:.visible) {
            Button("发送") { if let d = sendData, let id = sendID, let generation = sendGeneration, app.engine.readyGenerations()[id] == generation { app.sendRaw(d,recordInChat:true,targets:[id]) } else { notice = "会话已变化，未发送" }; sendData = nil; sendID = nil; sendGeneration = nil }
            Button("取消",role:.cancel) { sendData = nil; sendID = nil; sendGeneration = nil }
        } message: { Text("真实设备可能执行物理动作，请核对内容及目标。") }
    }
    @ViewBuilder private var serialFields:some View {
        Picker("串口",selection:$config.path) { Text("选择设备").tag(""); if !config.path.isEmpty && !ports.contains(config.path) { Text(config.path+"（未连接）").tag(config.path) }; ForEach(ports,id:\.self) { Text($0).tag($0) } }
        Picker("波特率",selection:$config.baud) { ForEach([9600,19200,38400,57600,115200,230400],id:\.self) { Text(String($0)).tag($0) } }
        Picker("数据位",selection:$config.bits) { Text("7").tag(7); Text("8").tag(8) }; Picker("停止位",selection:$config.stops) { Text("1").tag(1); Text("2").tag(2) }
        Picker("校验",selection:$config.parity) { ForEach(["none","even","odd"],id:\.self) { Text($0).tag($0) } }; Picker("流控",selection:$config.flow) { ForEach(["none","hardware","software"],id:\.self) { Text($0).tag($0) } }
        Toggle("DTR",isOn:$config.dtr); Toggle("RTS",isOn:$config.rts); Text("打开或设置控制线可能导致 MCU 复位；驱动必须已安装。") .font(.caption).foregroundStyle(.secondary)
    }
    @ViewBuilder private var networkFields:some View {
        TextField(config.kind == .tcpServer ? "本地监听地址" : "主机 / IPv4 / IPv6",text:$config.host); TextField("端口",value:$config.port,format:.number)
        if config.kind == .tcpServer { Toggle("多客户端独立会话",isOn:Binding(get:{config.tcpMultiClient==true},set:{config.tcpMultiClient=$0}));if config.tcpMultiClient==true{Stepper("客户端上限 \(config.tcpMaxClients ?? 4)",value:Binding(get:{config.tcpMaxClients ?? 4},set:{config.tcpMaxClients=$0}),in:1...8);Text("监听器不可发送，每个客户端独立会话。默认仅本地回环。断开监听器将断开其所有客户端。") .font(.caption).foregroundStyle(.secondary)}else{Text("单客户端；60 秒无客户端则取消。默认仅本地回环。") .font(.caption).foregroundStyle(.secondary)} }
        if config.kind == .udp {
            Toggle("IPv4 广播（显式启用）",isOn:Binding(get:{config.udpBroadcast == true},set:{config.udpBroadcast = $0}))
            if config.isBroadcast { TextField("本地端口（0=自动）",value:Binding(get:{config.udpLocalPort ?? 0},set:{config.udpLocalPort = $0}),format:.number); Text("请填写授权网络的 IPv4 广播地址。任何接入方都可能发回数据，禁止自动化断言。") .font(.caption).foregroundStyle(.secondary) }
            else { Text("连接式 UDP 单播，不保证到达。") .font(.caption).foregroundStyle(.secondary) }
        }
        if config.kind == .mqtt {
            Toggle("TLS（系统证书验证）",isOn:$config.tls); TextField("Client ID",text:$config.clientID); TextField("用户名",text:$config.username); SecureField("密码（不进入普通配置）",text:$password)
            TextField("发布 Topic",text:$config.publishTopic); TextField("订阅 Topic Filter",text:$config.subscribeTopic)
            TextField("额外 Filter（每行一个）",text:Binding(get:{(config.additionalSubscriptions ?? []).joined(separator:"\n")},set:{config.additionalSubscriptions=$0.split(separator:"\n").map(String.init)}),axis:.vertical)
            Text("最多 16 个 Filter，整体订阅/取消；多 Filter 或通配符禁用自动化断言。") .font(.caption).foregroundStyle(.secondary); Picker("QoS",selection:$config.qos) { Text("0").tag(0); Text("1").tag(1) }; Toggle("Retain",isOn:$config.retain); TextField("遗嘱 Topic（空=关闭）",text:$config.willTopic); TextField("遗嘱内容",text:$config.willMessage)
            Text("MQTT 3.1.1，Clean Session，30 秒 Keep Alive。订阅收到的 payload 进入原终端；不自动重发。Retain 开启或未订阅时禁止自动化测试。") .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func saveProfile() { guard config.validation() == nil else { return }; if let i = profiles.firstIndex(where:{$0.id == config.id}) { profiles[i] = config } else if profiles.count < 128 { profiles.append(config) } else { notice = "配置已达上限"; return }; persist() }
    private func persist() { do { let d = try JSONEncoder().encode(profiles); guard d.count <= 1024*1024 else { notice = "配置过大"; return }; UserDefaults.standard.set(d,forKey:"universal.profiles.v1"); notice = "已保存非密码配置" } catch { notice = error.localizedDescription } }
}
