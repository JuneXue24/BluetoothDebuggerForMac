import SwiftUI
import AppKit
import Charts
import UniformTypeIdentifiers

struct GATTExplorerView: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var engine: BluetoothEngine
    var initialDevice: String? = nil
    @State private var deviceID: String? = nil
    @State private var nodeID: String? = nil
    @State private var query = ""
    @State private var uuidQuery = ""
    @State private var inspect = true
    @State private var encoding = GATTEncoding.hex
    @State private var payload = ""
    @State private var response = true
    @State private var repeats = 10
    @State private var confirmation: WriteIntent?
    @State private var profile = UARTProfile.combo
    @State private var profileStatus = ""
    @State private var expanded = Set<String>()
    @State private var simFault = SimFault.none
    private struct WriteIntent: Identifiable { let id = UUID(); let device: String; let epoch: UUID; let key: String; let data: Data; let response: Bool; let repeats: Int; var descriptor = false }
    private var devices: [DiscoveredBluetoothDevice] { app.devices.filter { $0.transport == .ble || $0.transport == .virtualSim } }
    private var device: DiscoveredBluetoothDevice? { devices.first { $0.id == deviceID } }
    private var state: GATTExplorerState { deviceID.flatMap { engine.explorer[$0] } ?? .empty }
    private var node: GATTNode? { state.nodes.first { $0.id == nodeID } }
    private var detail: DeviceDetails { deviceID.flatMap { app.deviceDetails[$0] } ?? DeviceDetails() }
    private var operational: Bool { device?.isConnected == true && [.ready,.awaitingProfile].contains(detail.phase) && !state.busy }
    private var visibleNodes: [GATTNode] {
        if query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return state.nodes }
        let matching = state.nodes.filter { $0.matches(query) }.map(\.id)
        return state.nodes.filter { n in matching.contains { $0 == n.id || $0.hasPrefix(n.id + "/") || n.id.hasPrefix($0 + "/") } }
    }
    var body: some View {
        HSplitView {
            VStack(alignment:.leading,spacing:8) {
                Text("设备").font(.headline)
                List(selection:$deviceID) {
                    ForEach(devices) { d in
                        VStack(alignment:.leading,spacing:4) { Text(d.name).fixedSize(horizontal:false,vertical:true); Text(d.isConnected ? "已连接" : d.transport.rawValue).font(.caption).foregroundStyle(.secondary) }.tag(d.id)
                    }
                }.listStyle(.sidebar)
                if let device {
                    Button(detail.canCancel ? "取消连接" : device.isConnected ? "断开" : "连接") {
                        if detail.canCancel || device.isConnected { app.disconnect(deviceID:device.id) } else { app.connect(device:device) }
                    }.actionStyle(prominent:!device.isConnected).disabled(detail.phase == .disconnecting)
                }
            }.frame(minWidth:155,idealWidth:185,maxWidth:255).padding(5)
            VStack(alignment:.leading,spacing:8) {
                HStack { Text("GATT 属性树").font(.headline); Spacer(); Text("\(state.nodes.count)").foregroundStyle(.secondary).monospacedDigit() }
                TextField("搜索 UUID、名称、属性",text:$query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:6) {
                        ForEach(visibleNodes.filter { $0.kind == .service }) { svc in serviceTree(svc) }
                        if state.nodes.isEmpty { Text("连接后发现 GATT 属性。扫描广播可在检查器查看。" ).font(.callout).foregroundStyle(.secondary).padding(10) }
                        else if visibleNodes.isEmpty { Text("无匹配属性").foregroundStyle(.secondary) }
                    }.padding(6)
                }.panel(cornerRadius:12)
            }.padding(6).frame(minWidth:230,idealWidth:290)
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    if let node { attribute(node) } else { ContentUnavailableView("选择 GATT 属性",systemImage:"point.3.connected.trianglepath.dotted",description:Text("可查看服务、特征值、描述符及实时数据。")) }
                    Divider(); Text("实时属性事件").font(.headline)
                    ForEach(Array(state.events.suffix(40).reversed())) { e in
                        VStack(alignment:.leading,spacing:2) { Text(e.date,style:.time).font(.caption).monospacedDigit().foregroundStyle(.secondary); Text(e.node + " · " + e.detail).font(.callout).textSelection(.enabled) }
                    }
                }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(minWidth:240,idealWidth:390)
        }
        .inspector(isPresented:$inspect) { inspector.inspectorColumnWidth(min:240,ideal:280,max:380) }
        .toolbar {
            ToolbarItemGroup(placement:.primaryAction) {
                Button { app.isScanning ? app.stopScan() : app.startScan() } label: { Label(app.isScanning ? "停止扫描" : "扫描",systemImage:app.isScanning ? "stop.fill" : "magnifyingglass") }.keyboardShortcut("r",modifiers:[.command,.shift])
                Button { if let id = deviceID { engine.explorerRediscover(id,epoch:state.epoch) } } label: { Label("重新发现（重连）",systemImage:"arrow.clockwise") }.disabled(!operational).help("断开后手动重新连接，清理旧属性缓存；虚拟设备直接刷新")
                Button { inspect.toggle() } label: { Label("检查器",systemImage:"sidebar.trailing") }.keyboardShortcut("i",modifiers:[.command,.option])
            }
        }
        .onAppear { if deviceID == nil { deviceID = initialDevice ?? devices.first?.id }; loadProfile() }
        .onChange(of:deviceID) { _,_ in nodeID = nil; expanded = []; payload = ""; loadProfile() }
        .onChange(of:state.epoch) { _,_ in nodeID = nil; expanded = []; payload = ""; confirmation = nil }
        .confirmationDialog("确认向目标 GATT 属性写入数据？",isPresented:Binding(get:{confirmation != nil},set:{if !$0 { confirmation = nil }}),titleVisibility:.visible,presenting:confirmation) { intent in
            Button("确认写入 \(intent.repeats) 次",role:.destructive) { if intent.descriptor { engine.explorerWriteDescriptor(intent.device,epoch:intent.epoch,key:intent.key,data:intent.data) } else { engine.explorerWrite(intent.device,epoch:intent.epoch,key:intent.key,data:intent.data,response:intent.response,repeatCount:intent.repeats) }; confirmation = nil }
            Button("取消",role:.cancel) { confirmation = nil }
        } message: { intent in Text("每次 \(intent.data.count) B。请只对已授权测试设备操作，勿对门锁控制特征进行吞吐压力测试。") }
    }
    private func isExpanded(_ id: String) -> Binding<Bool> { Binding(get:{ !query.isEmpty || expanded.contains(id) },set:{ if $0 { expanded.insert(id) } else { expanded.remove(id) } }) }
    private func selectRow(_ n: GATTNode) -> some View {
        Button { nodeID = n.id; payload = ""; response = n.properties.contains("Write") } label: {
            VStack(alignment:.leading,spacing:3) { Text(n.name).font(.callout.weight(nodeID == n.id ? .semibold : .regular)).fixedSize(horizontal:false,vertical:true); if n.name != n.uuid { Text(n.uuid).font(.caption2.monospaced()).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }; if !n.properties.isEmpty { Text(n.properties.joined(separator:" · ")).font(.caption2).foregroundStyle(.secondary) } }
                .frame(maxWidth:.infinity,alignment:.leading).padding(5).background(nodeID == n.id ? Color.accentColor.opacity(0.15) : Color.clear,in:RoundedRectangle(cornerRadius:6))
        }.buttonStyle(.plain).accessibilityLabel(n.name + " " + n.uuid)
    }
    private func serviceTree(_ svc: GATTNode) -> some View {
        DisclosureGroup(isExpanded:isExpanded(svc.id)) {
            ForEach(visibleNodes.filter { $0.parent == svc.id }) { c in
                if visibleNodes.contains(where:{$0.parent == c.id}) {
                    DisclosureGroup(isExpanded:isExpanded(c.id)) { ForEach(visibleNodes.filter{$0.parent == c.id}) { d in selectRow(d) } } label: { selectRow(c) }
                } else { selectRow(c).padding(.leading,12) }
            }
        } label: { selectRow(svc) }
    }
    private func attribute(_ n: GATTNode) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(n.name).font(.title2.bold()).textSelection(.enabled)
            Text(n.uuid).font(.system(.body,design:.monospaced)).textSelection(.enabled)
            Text(n.kind.rawValue + " · " + n.properties.joined(separator:" · ")).foregroundStyle(.secondary)
            if n.kind == .service && !n.includedServiceKeys.isEmpty {
                Text("Included Services").font(.headline)
                ForEach(Array(Set(n.includedServiceKeys)).sorted(),id: \.self) { key in
                    if let child = state.nodes.first(where: { $0.id == key }) { Button(child.name + " · " + key) { nodeID = key }.buttonStyle(.link) }
                }
            }
            if n.kind != .service {
                Picker("值编码",selection:$encoding) { ForEach(GATTEncoding.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                Text(n.value.map { encoding.decode($0) } ?? n.valueText ?? "尚未读取值").font(.system(.body,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(10).panel(cornerRadius:10)
                if let date = n.updated { Text("更新：\(date.formatted(date:.omitted,time:.standard))").font(.caption).foregroundStyle(.secondary) }
                HStack {
                    if n.readable || n.kind == .descriptor { Button("读取") { if let id = deviceID { engine.explorerRead(id,epoch:state.epoch,key:n.id) } }.actionStyle().disabled(!operational || n.notifying) }
                    if n.notifiable { Button(n.notifying ? "取消订阅" : "订阅 Notify / Indicate") { if let id = deviceID { engine.explorerNotify(id,epoch:state.epoch,key:n.id,enabled:!n.notifying) } }.actionStyle().disabled(!operational) }
                    if state.busy { Button("取消并断开") { if let id = deviceID { engine.explorerCancel(id) } }.actionStyle(tint:.red) }
                }.glassGroup()
                if n.notifying { Text("已订阅；为避免通知与读取回调混淆，暂停主动读取。").font(.caption).foregroundStyle(.secondary) }
                if n.kind == .descriptor {
                    Text("远端权限不可预知；仅开放 2901 用户描述符写入，CCCD 必须使用通知订阅接口。").font(.caption).foregroundStyle(.secondary)
                    if UARTProfile.normalize(n.uuid) == UARTProfile.normalize("2901") {
                        TextField("UTF-8 用户描述（1～64 B）",text:$payload)
                        Button("申请写入描述符") {
                            if let id = deviceID { confirmation = WriteIntent(device:id,epoch:state.epoch,key:n.id,data:Data(payload.utf8),response:true,repeats:1,descriptor:true) }
                        }.disabled(!operational || !GATTExplorerState.permitsDescriptorWrite(n,data:Data(payload.utf8)))
                    }
                }
                if n.writable {
                    Text("写入数据").font(.headline)
                    TextEditor(text:$payload).font(.system(.body,design:.monospaced)).frame(minHeight:70).border(Color.secondary.opacity(0.2))
                    Picker("写入模式",selection:$response) { if n.properties.contains("Write") { Text("有响应").tag(true) }; if n.properties.contains("WriteNoResponse") { Text("无响应").tag(false) } }
                    Button("写入") { prepare(n, count:1) }.actionStyle(prominent:true).disabled(!canWrite(n))
                    if n.properties.contains("Write") {
                        Stepper("测试次数：\(repeats)",value:$repeats,in:2...20)
                        Button("吞吐测试（有响应）") { prepare(n,count:repeats,forceResponse:true) }.actionStyle().disabled(!operational || encoding.encode(payload)?.isEmpty != false)
                        Text("限 20 次 / 16 KiB；仅测 GATT 写回调速率，不是设备业务应答或空口速率。").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func canWrite(_ n: GATTNode) -> Bool { operational && payload.utf8.count <= 65536 && n.properties.contains(response ? "Write" : "WriteNoResponse") && encoding.encode(payload)?.isEmpty == false }
    private func prepare(_ n: GATTNode,count:Int,forceResponse:Bool = false) { guard let id = deviceID, payload.utf8.count <= 65536, let data = encoding.encode(payload), !data.isEmpty else { return }; confirmation = WriteIntent(device:id,epoch:state.epoch,key:n.id,data:data,response:forceResponse || response,repeats:count) }
    private var inspector: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                Text("设备检查器").font(.headline)
                if let device { Text(device.name).font(.title3.bold()).textSelection(.enabled); Text(device.id).font(.caption.monospaced()).textSelection(.enabled) }
                Text(state.status).font(.callout).textSelection(.enabled)
                LabeledContent("连接阶段",value:detail.phase.rawValue)
                LabeledContent("透传",value:detail.ready ? "就绪" : "未就绪")
                Text("TX \(detail.txBytes) B · RX \(detail.rxBytes) B · 待发 \(detail.pendingBytes) B").font(.caption.monospacedDigit()).textSelection(.enabled)
                if detail.phase == .awaitingProfile { Text("GATT 可独立读写；透传尚未匹配，请核对 TX 通知与 RX 写入属性。" ).font(.caption).foregroundStyle(.secondary) }
                if detail.phase == .disconnecting { Text("等待系统断开确认，暂不允许重连。" ).font(.caption).foregroundStyle(.secondary) }
                if state.busy { Button("取消 GATT 操作并断开") { if let id = deviceID { engine.explorerCancel(id) } }.actionStyle(tint:.red) }
                if let error = detail.error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
                LabeledContent("连接耗时",value:metric(state.connectionMS)); LabeledContent("最近 GATT 回调耗时",value:metric(state.operationMS))
                LabeledContent("有响应写入上限",value:state.writeWithResponseLimit.map { "\($0) B" } ?? "—")
                LabeledContent("无响应写入上限",value:state.writeWithoutResponseLimit.map { "\($0) B" } ?? "—")
                if let b = state.benchmark { Text("\(b.completed ? "完成" : "未完成") · \(b.bytes) B · \(b.bytesPerSecond.formatted(.number.precision(.fractionLength(1)))) B/s").monospacedDigit().textSelection(.enabled) }
                Divider(); Text("RSSI 历史").font(.headline)
                if let last = state.signal.last { Text("\(last.dbm) dBm").font(.title3.monospacedDigit()); Chart(state.signal) { p in LineMark(x:.value("时间",p.date),y:.value("dBm",p.dbm)); PointMark(x:.value("时间",p.date),y:.value("dBm",p.dbm)).symbolSize(8) }.chartYScale(domain: -126 ... 0).frame(height:125).accessibilityLabel("信号强度历史图") }
                else { Text("尚无有效 RSSI").foregroundStyle(.secondary) }
                Divider(); advertisement
                if device?.transport == .ble { Divider(); profileEditor }
                if let device, device.transport == .virtualSim && detail.ready { Divider(); Picker("模拟故障",selection:$simFault) { ForEach(SimFault.allCases) { Text($0.rawValue).tag($0) } }.onChange(of:simFault) { _,value in app.setSimFault(value,deviceID:device.id) } }
                Divider()
                DisclosureGroup("标准 UUID 查询（离线子集）") {
                    TextField("名称或 UUID",text:$uuidQuery).textFieldStyle(.roundedBorder)
                    ForEach(AssignedBluetoothNumbers.names.keys.sorted().filter { key in uuidQuery.isEmpty || key.localizedCaseInsensitiveContains(uuidQuery) || (AssignedBluetoothNumbers.names[key] ?? "").localizedCaseInsensitiveContains(uuidQuery) }.prefix(30).map { $0 },id:\.self) { key in
                        Text(key + " · " + (AssignedBluetoothNumbers.names[key] ?? "")).font(.caption).textSelection(.enabled)
                    }
                    Text("显示前 30 条；完整清单请查阅官方数据库。").font(.caption).foregroundStyle(.secondary)
                    Link("Bluetooth SIG Assigned Numbers",destination:URL(string:"https://www.bluetooth.com/specifications/assigned-numbers/")!)
                }
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    private func metric(_ x: Double?) -> String { x.map { $0.formatted(.number.precision(.fractionLength(1))) + " ms" } ?? "—" }
    private var advertisement: some View {
        let ad = state.advertisement
        return VStack(alignment:.leading,spacing:6) {
            Text("最近广播").font(.headline)
            if let date = ad.observed { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }
            LabeledContent("名称",value:ad.localName ?? "—")
            LabeledContent("可连接",value:ad.connectable.map { $0 ? "是" : "否" } ?? "未知")
            LabeledContent("广播 TX Power",value:ad.txPower.map { "\($0) dBm" } ?? "—")
            ForEach(ad.services,id:\.self) { uuid in Text((AssignedBluetoothNumbers.name(uuid) ?? "未知服务") + " · " + uuid).font(.caption).textSelection(.enabled) }
            if let manufacturer = ad.manufacturer { Text("Manufacturer Data").font(.subheadline.bold()); if let company = ad.companyID { Text(String(format:"0x%04X",company) + " · " + (AssignedBluetoothNumbers.company(company) ?? "未知厂商")) }; Text(GATTEncoding.hex.decode(manufacturer)).font(.caption.monospaced()).textSelection(.enabled) }
            ForEach(ad.serviceData.keys.sorted(),id:\.self) { key in Text("Service Data · " + key).font(.caption.bold()); Text(GATTEncoding.hex.decode(ad.serviceData[key] ?? Data())).font(.caption.monospaced()).textSelection(.enabled) }
        }
    }
    private var profileEditor: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("UART 透传配置").font(.headline)
            Menu("选择预设") { Button("安信可 Combo") { profile = .combo }; Button("Nordic UART") { profile = .nordic }; Button("HM-10 (FFE0 / FFE1)") { profile = .ffe } }
            TextField("Service UUID",text:$profile.service).textFieldStyle(.roundedBorder)
            TextField("TX · 模块 → Mac",text:$profile.tx).textFieldStyle(.roundedBorder)
            TextField("RX · Mac → 模块",text:$profile.rx).textFieldStyle(.roundedBorder)
            Button("保存 / 应用") { if let id = deviceID { profileStatus = engine.saveExplorerProfile(profile,id:id) ? "已提交配置" : "参数无效、忙碌或未匹配" } }.actionStyle(prominent:true).disabled(ProfileFile(profile:profile).validated() == nil)
            HStack { Button("导入") { importProfile() }; Button("导出") { exportProfile() }.disabled(ProfileFile(profile:profile).validated() == nil) }
            Text(profileStatus).font(.caption).foregroundStyle(.secondary)
            Text("导入只载入编辑器；需手动保存。连接后只自动匹配已知且唯一的服务和特征。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func loadProfile() { profile = deviceID.flatMap { engine.explorerProfile($0) } ?? .combo; profileStatus = ""; simFault = deviceID.map { app.simFault(deviceID:$0) } ?? .none }
    private func importProfile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0; guard size > 0 && size <= 65536 else { profileStatus = "配置大小无效"; return }; let data = try Data(contentsOf:url); guard data.count <= 65536, let validated = try JSONDecoder().decode(ProfileFile.self,from:data).validated() else { profileStatus = "不支持的配置格式"; return }; profile = validated; profileStatus = "已导入，尚未应用" }
        catch { profileStatus = error.localizedDescription }
    }
    private func exportProfile() {
        guard let validated = ProfileFile(profile:profile).validated() else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "UARTProfile.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]; try encoder.encode(ProfileFile(profile:validated)).write(to:url,options:.atomic); profileStatus = "已导出" } catch { profileStatus = error.localizedDescription }
    }
}
