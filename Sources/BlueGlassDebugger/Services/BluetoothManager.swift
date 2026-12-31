import Foundation
import Combine
import CoreBluetooth
import IOBluetooth
import Network

final class BluetoothEngine: NSObject, ObservableObject {
    var onDevicesUpdated: (([DiscoveredBluetoothDevice]) -> Void)?
    var onConnectionChanged: ((DiscoveredBluetoothDevice?, String) -> Void)?
    var onMQTTPublication: ((String,UUID,MQTTAnalysisEvent,Data)->Void)?
    var onDataReceived: ((String, Data) -> Void)?
    var onBluetoothStateChanged: ((String, Bool) -> Void)?
    var onDetailsChanged: (([String: DeviceDetails]) -> Void)?
    var onWriteProgress: ((String, Int) -> Void)?
    var onDelivery: ((String, DeliveryEvent) -> Void)?
    @Published private(set) var explorer: [String: GATTExplorerState] = [:]
    private var explorerCache: [String: GATTExplorerState] = [:]
    private var explorerPublishPending = false
    private var connectionStarts: [String: TimeInterval] = [:]
    private var lastRSSIPoll: TimeInterval = 0
    private var pendingRSSI = Set<String>()
    private var universalAdapters: [String:TransportAdapter] = [:]
    private var universalQueues: [String:MessageQueue] = [:]
    private var universalConfigs: [String:UniversalConfig] = [:]
    private var universalChildParents:[String:String]=[:]
    func universalChildIDs(_ parent:String)->[String]{universalChildParents.filter{$0.value==parent}.map(\.key).sorted()}
    func isUniversalChild(_ id:String)->Bool{universalChildParents[id] != nil}
    func universalConfiguration(_ id:String) -> UniversalConfig? { universalConfigs[id] }
    func universalID(_ c:UniversalConfig) -> String { "TRANSPORT-"+c.id.uuidString }
    func openUniversal(_ c:UniversalConfig,password:String) -> String? {
        if let error = c.validation() { return error }
        let id = universalID(c)
        if c.kind == .serial && universalAdapters.keys.contains(where:{ universalConfigs[$0]?.kind == .serial && universalConfigs[$0]?.path == c.path }) { return "串口已被其他会话打开" }
        if c.kind == .mqtt && universalAdapters.keys.contains(where:{ key in guard let other = universalConfigs[key], other.kind == .mqtt else { return false }; return other.host.caseInsensitiveCompare(c.host) == .orderedSame && other.port == c.port && other.clientID == c.clientID }) { return "同一 Broker 与 Client ID 已存在活动会话" }
        guard sessions[id] == nil, universalAdapters.count < 16, universalConfigs[id] != nil || universalConfigs.count < 128 else { return "会话已存在或达到连接/配置上限" }
        let transport:Transport = c.kind == .serial ? .serial : c.kind == .mqtt ? .mqtt : c.kind == .udp ? .udp : .tcp
        universalConfigs[id] = c
        discoveredMap[id] = DiscoveredBluetoothDevice(id:id,name:c.name,address:c.label,rssi:0,transport:transport,isPaired:false)
        if order[id] == nil { order[id] = order.count }
        sessions[id] = DeviceSession(); let generation = sessions[id]!.generation
        let adapter:TransportAdapter
        if c.kind == .serial { adapter = SerialTransport(c) } else if c.isBroadcast { adapter = BroadcastTransport(c) } else if c.kind == .tcpServer && c.tcpMultiClient == true { adapter=MultiTCPListener(c) } else { adapter = NetworkTransport(c,password:password) }
        universalAdapters[id] = adapter; universalQueues[id] = MessageQueue()
        if let listener=adapter as? MultiTCPListener {listener.onAccept={[weak self] socket in guard let self,self.sessions[id]?.generation==generation else{socket.cancel();return};self.acceptTCP(socket,parent:id,configuration:c)}}
        adapter.onReady = { [weak self] in
            guard let self, self.sessions[id]?.generation == generation else { return }
            if c.kind == .tcpServer && c.tcpMultiClient == true { self.phase(id,.awaitingProfile); self.update(id){$0.status="监听就绪 · 请选择独立客户端";$0.error=nil};self.setConnected(id,true,"监听器就绪");return }
            self.phase(id,.ready); self.update(id) { $0.status = "通信就绪"; $0.error = nil; $0.writeLimit = 16384; $0.writeMode = c.kind.rawValue }; self.setConnected(id,true,"\(c.name) 已就绪")
        }
        if let mqtt = adapter as? NetworkTransport,c.kind == .mqtt { mqtt.onPublication = { [weak self] event,data in guard let self,self.readyGenerations()[id] == generation else{return};self.onMQTTPublication?(id,generation,event,data) } }
        adapter.onData = { [weak self] data in guard let self, self.sessions[id]?.generation == generation else { return }; self.receive(data,id:id) }
        adapter.onStatus = { [weak self] status in guard let self, self.sessions[id]?.generation == generation else { return }; self.update(id) { $0.status = status } }
        adapter.onClosed = { [weak self] reason in guard let self, self.sessions[id]?.generation == generation else { return }; self.finish(id,reason,error:reason) }
        phase(id,.connecting,timeout:c.kind == .tcpServer ? 60 : 15); update(id) { $0.status = "连接中"; $0.error = nil }; emitDevices(); adapter.start(); return nil
    }
    private func acceptTCP(_ socket:NWConnection,parent:String,configuration:UniversalConfig){
        guard sessions[parent]?.phase == .awaitingProfile,universalChildIDs(parent).count < (configuration.tcpMaxClients ?? 4),universalAdapters.count<16,universalConfigs.count<128 else{socket.cancel();return}
        var config=UniversalConfig();config.kind = .tcpClient;config.transientPeer=true;config.name=String(configuration.name.prefix(64))+" / "+String(describing:socket.endpoint);config.host=configuration.host;config.port=configuration.port
        let id=universalID(config);universalChildParents[id]=parent;universalConfigs[id]=config;discoveredMap[id]=DiscoveredBluetoothDevice(id:id,name:config.name,address:String(describing:socket.endpoint),rssi:0,transport:.tcp,isPaired:false);order[id]=order.count;sessions[id]=DeviceSession();let generation=sessions[id]!.generation
        let adapter=NetworkTransport(config,password:"",accepted:socket);universalAdapters[id]=adapter;universalQueues[id]=MessageQueue()
        adapter.onReady={[weak self] in guard let self,self.sessions[id]?.generation==generation else{return};self.phase(id,.ready);self.update(id){$0.status="TCP 客户端已就绪";$0.writeLimit=16384;$0.writeMode="tcpAccepted"};self.setConnected(id,true,"客户端已连接")}
        adapter.onData={[weak self] data in guard let self,self.sessions[id]?.generation==generation else{return};self.receive(data,id:id)}
        adapter.onStatus={[weak self] status in guard let self,self.sessions[id]?.generation==generation else{return};self.update(id){$0.status=status}}
        adapter.onClosed={[weak self] reason in guard let self,self.sessions[id]?.generation==generation else{return};self.finish(id,reason,error:reason)}
        phase(id,.connecting,timeout:15);emitDevices();adapter.start()
    }
    func clearUniversalRetained(_ id:String,generation:UUID)->Bool {
        guard readyGenerations()[id]==generation, automationOwners[id]==nil, universalQueues[id]?.isEmpty==true, let adapter=universalAdapters[id] as? NetworkTransport, universalConfigs[id]?.kind == .mqtt else{return false}
        let token=UUID();automationOwners[id]=token;retainedClearOwners[id]=token
        let ok=adapter.clearRetained { [weak self] success,reason in guard let self,self.readyGenerations()[id]==generation else{return};if self.automationOwners[id]==token{self.automationOwners.removeValue(forKey:id);self.retainedClearOwners.removeValue(forKey:id)};self.update(id){$0.status=success ? "Retain 清除已获 Broker PUBACK（非业务确认）" : reason} }
        if !ok{automationOwners.removeValue(forKey:id);retainedClearOwners.removeValue(forKey:id)};return ok
    }
    func universalSubscription(_ id:String,enabled:Bool,filter:String?=nil) -> Bool {
        guard readyGenerations()[id] != nil,automationOwners[id] == nil, universalQueues[id]?.isEmpty == true, let a = universalAdapters[id] as? NetworkTransport, universalConfigs[id]?.kind == .mqtt else { return false }; return a.changeSubscription(enabled,filter:filter)
    }
    func universalConfirmedFilters(_ id:String)->[String]{(universalAdapters[id] as? NetworkTransport)?.confirmedFilters ?? []}
    private func flushUniversal(_ id:String) {
        guard var q = universalQueues[id] else { return }; let events = q.drainEvents(); universalQueues[id] = q; update(id) { $0.pendingBytes = q.pending }; report(id,events)
    }
    private func pumpUniversal(_ id:String) {
        guard let adapter = universalAdapters[id], let generation = readyGenerations()[id], var q = universalQueues[id] else { return }
        let chunk = q.next(limit:65536,now:now); universalQueues[id] = q; flushUniversal(id); guard let chunk else { return }
        armWriteTimeout(id)
        adapter.send(chunk.data) { [weak self] success,reason in DispatchQueue.main.async {
            guard let self, self.readyGenerations()[id] == generation, var current = self.universalQueues[id] else { return }
            self.writeDeadlines.removeValue(forKey:id)?.cancel(); let bytes = current.acknowledge(success:success,reason:reason); self.universalQueues[id] = current
            if bytes > 0 { self.written(id,bytes) }; self.flushUniversal(id); self.pumpUniversal(id)
        } }
    }
    private var automationOwners: [String:UUID] = [:]
    private var retainedClearOwners: [String:UUID] = [:]
    func universalAllowsAutomation(_ id:String) -> Bool { universalConfigs[id]?.isBroadcast != true && ((universalAdapters[id] as? NetworkTransport)?.permitsAutomation ?? true) }
    func automationIdle(_ id: String) -> Bool { (bleSessions[id]?.queue.isEmpty ?? true) && bleSessions[id]?.direct == nil && (sppQueues[id]?.isEmpty ?? true) && (universalQueues[id]?.isEmpty ?? true) && ((universalAdapters[id] as? NetworkTransport)?.controlIdle ?? true) }
    func reserveAutomation(_ task: UUID, targets: [String:UUID]) -> Bool {
        guard !targets.isEmpty, targets.allSatisfy({ readyGenerations()[$0.key] == $0.value && automationOwners[$0.key] == nil && automationIdle($0.key) }) else { return false }
        for id in targets.keys { automationOwners[id] = task }; return true
    }
    func releaseAutomation(_ task: UUID) { automationOwners = automationOwners.filter { $0.value != task } }
    private var sessions: [String: DeviceSession] = [:]
    private var deadlines: [String: DispatchWorkItem] = [:]
    private var writeDeadlines: [String: DispatchWorkItem] = [:]
    private var sppQueues: [String: MessageQueue] = [:]
    private var sppAdapters: [String: SPPRFCOMMTransportAdapter] = [:]
    private var detailRefreshPending = false
    private var queueTimer: Timer?
    private var centralManager: CBCentralManager?
    private var blePeripherals: [String: CBPeripheral] = [:]
    private final class BLESession {
        let peripheral: CBPeripheral
        var write: CBCharacteristic?
        var notify: CBCharacteristic?
        var uartAdapter: BLEUARTTransportAdapter?
        var pendingServices = Set<ObjectIdentifier>()
        var pendingIncluded = Set<ObjectIdentifier>()
        var discoveredServices: [CBService] = []
        var discoveryGate = ServiceDiscoveryGate<ObjectIdentifier>()
        var didDiscoverServices = false
        var pendingDescriptors = Set<ObjectIdentifier>()
        var characteristics: [String: CBCharacteristic] = [:]
        var descriptors: [String: CBDescriptor] = [:]
        var retiringNotifications = Set<ObjectIdentifier>()
        var direct: DirectGATTOperation?
        var directDeadline: DispatchWorkItem?
        var queue = MessageQueue()
        init(_ p: CBPeripheral) { peripheral = p }
    }
    /// Unified read-only lookup across BLE UART, Classic SPP, and Universal TransportAdapters.
    func activeTransportAdapter(for id: String) -> TransportAdapter? {
        if let u = universalAdapters[id] { return u }
        if let b = bleSessions[id]?.uartAdapter { return b }
        if let s = sppAdapters[id] { return s }
        return nil
    }
    private var bleSessions: [String: BLESession] = [:]
    private var inquiry: IOBluetoothDeviceInquiry?
    private var classicDevices: [String: IOBluetoothDevice] = [:]
    private var channels: [String: IOBluetoothRFCOMMChannel] = [:]
    private var connecting = Set<String>()
    private var disconnecting = Set<String>()
    private var details: [String: DeviceDetails] = [:]
    private var profiles: [String: UARTProfile] = [:]
    private let simID = "VIRTUAL-MCU-SIM"
    private var simConnections = Set<String>()
    private var simTimer: Timer?
    private var simModels: [String: SimDeviceModel] = [:]
    var simPacketProvider: (() -> PacketDefinition?)?
    private var discoveredMap: [String: DiscoveredBluetoothDevice] = [:]
    private(set) var isScanning = false
    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "UARTProfiles.v1"), let saved = try? JSONDecoder().decode([String: UARTProfile].self, from: data) { profiles = saved }
        let sim = DiscoveredBluetoothDevice(id: simID, name: "Virtual-STM32 模拟调试器", address: "SIM:00:A5:5A:01:FF", rssi: -32, transport: .virtualSim, isPaired: true)
        discoveredMap[simID] = sim
        let sim2 = DiscoveredBluetoothDevice(id: "VIRTUAL-MCU-SIM-2", name: "Virtual-STM32 模拟调试器 B", address: "SIM:00:A5:5A:02:FF", rssi: -34, transport: .virtualSim, isPaired: true)
        discoveredMap[sim2.id] = sim2
        order[simID] = 0; order[sim2.id] = 1
        emitDevices()
        queueTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            for id in Array(self.bleSessions.keys) { self.pump(id) }
            for id in Array(self.sppQueues.keys) { self.pumpSPP(id) }
            for id in Array(self.universalQueues.keys) { self.pumpUniversal(id) }
            self.pollExplorerRSSI()
        }
        #if !UI_TEST
        centralManager = CBCentralManager(delegate: self, queue: nil)
        loadPairedClassicDevices()
        #endif
    }
    private func update(_ id: String, _ change: (inout DeviceDetails) -> Void) {
        let old = details[id] ?? DeviceDetails(); var d = old; change(&d); details[id] = d
        // State changes must be published synchronously; counters/GATT can coalesce.
        if details[id]?.phase != old.phase || details[id]?.ready != old.ready || details[id]?.generation != old.generation { onDetailsChanged?(details) }
        else if !detailRefreshPending {
            detailRefreshPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
                guard let self else { return }; self.detailRefreshPending = false; self.onDetailsChanged?(self.details)
            }
        }
    }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func readyGenerations() -> [String: UUID] { sessions.compactMapValues { $0.phase == .ready ? $0.generation : nil } }
    private func phase(_ id: String, _ next: SessionPhase, timeout: TimeInterval? = nil) {
        guard var session = sessions[id] else { return }
        deadlines.removeValue(forKey: id)?.cancel()
        session.transition(next, now: now, timeout: timeout); sessions[id] = session
        update(id) { $0.phase = next; $0.generation = session.generation; $0.ready = next == .ready }
        if let timeout {
            let generation = session.generation
            let work = DispatchWorkItem { [weak self] in
                guard let self, let current = self.sessions[id], current.generation == generation, current.phase == next, current.expired(at: self.now) else { return }
                if next == .disconnecting { self.fail(id, "系统尚未确认断开；为避免旧回调污染新会话，请等待系统确认或重启蓝牙") }
                else { self.fail(id, "\(next.rawValue) 超时"); self.disconnect(id: id) }
            }
            deadlines[id] = work; DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
        }
    }
    private func armWriteTimeout(_ id: String) {
        writeDeadlines.removeValue(forKey: id)?.cancel()
        let generation = sessions[id]?.generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sessions[id]?.generation == generation else { return }
            self.fail(id, "写入回调超时，停止会话；不自动重发"); self.disconnect(id: id)
        }
        writeDeadlines[id] = work; DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
    private func report(_ id: String, _ events: [DeliveryEvent]) { for event in events { onDelivery?(id, event) } }
    private func flushBLE(_ id: String, _ s: BLESession) {
        report(id, s.queue.drainEvents()); update(id) { $0.pendingBytes = s.queue.pending }
    }
    private func flushSPP(_ id: String, _ q: inout MessageQueue) {
        let events = q.drainEvents(); sppQueues[id] = q
        report(id, events); update(id) { $0.pendingBytes = q.pending }
    }
    func cancel(task: UUID, device: String? = nil) {
        for id in Array(universalQueues.keys) where device == nil || device == id { universalQueues[id]?.cancel(task:task); flushUniversal(id) }
        for (id, s) in bleSessions where device == nil || device == id { s.queue.cancel(task: task); flushBLE(id, s) }
        for id in Array(sppQueues.keys) where device == nil || device == id { if var q = sppQueues[id] { q.cancel(task: task); flushSPP(id, &q) } }
    }
    func setSimFault(_ fault: SimFault, id: String) { simModels[id]?.fault = fault }
    func simFault(id: String) -> SimFault { simModels[id]?.fault ?? .none }
    private func setConnected(_ id: String, _ value: Bool, _ message: String) {
        if var d = discoveredMap[id] { d.isConnected = value; discoveredMap[id] = d }
        emitDevices(); onConnectionChanged?(value ? discoveredMap[id] : nil, message)
    }
    private func receive(_ data: Data, id: String) {
        guard details[id]?.ready == true, !data.isEmpty else { return }
        update(id) { $0.rxBytes += data.count }; onDataReceived?(id, data)
    }
    private func written(_ id: String, _ count: Int) {
        update(id) { $0.txBytes += count }; onWriteProgress?(id, count)
    }
    private func fail(_ id: String, _ message: String) { update(id) { $0.error = message }; updateExplorer(id) { $0.status = message; $0.log("",message) } }
    func loadPairedClassicDevices() {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return }
        for dev in paired {
            guard let addr = dev.addressString, !addr.isEmpty else { continue }
            let id = "SPP-\(addr)"
            classicDevices[id] = dev
            let item = DiscoveredBluetoothDevice(
                id: id,
                name: dev.name ?? "未知经典蓝牙设备",
                address: addr,
                rssi: Int(dev.rawRSSI()),
                transport: .classicSPP,
                isPaired: true,
                isConnected: discoveredMap[id]?.isConnected == true
            )
            if order[id] == nil { order[id] = order.count }
            discoveredMap[id] = item
        }
        emitDevices()
    }

    func startScan() {
        isScanning = true
        loadPairedClassicDevices()

        // 1. BLE 扫描
        if let cm = centralManager, cm.state == .poweredOn {
            cm.scanForPeripherals(withServices: nil, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: true
            ])
        }

        // 2. Classic SPP 扫描
        inquiry?.stop()
        let inq = IOBluetoothDeviceInquiry(delegate: self)
        inq?.inquiryLength = 8
        inq?.updateNewDeviceNames = true
        inquiry = inq
        inq?.start()

        emitDevices()
    }

    func stopScan() {
        isScanning = false
        centralManager?.stopScan()
        inquiry?.stop()
    }

    func connect(device: DiscoveredBluetoothDevice) {
        let id = device.id
        guard !device.transport.isUniversal else { return } // New sessions require explicit configuration and confirmation.
        guard !connecting.contains(id), !disconnecting.contains(id), discoveredMap[id]?.isConnected != true else { return }
        connecting.insert(id)
        connectionStarts[id] = now
        updateExplorer(id) { $0.resetTree(); $0.status = "连接中"; $0.connectionMS = nil }
        sessions[id] = DeviceSession(); phase(id, .connecting, timeout: 15)
        update(id) { $0.status = "连接中"; $0.error = nil; $0.ready = false; $0.services = []; $0.profile = profiles[id] }
        switch device.transport {
        case .virtualSim:
            connecting.remove(id); simConnections.insert(id)
            simModels[id] = SimDeviceModel(phase: id == simID ? 0 : 1.7); phase(id, .ready)
            update(id) { $0.status = "模拟器就绪"; $0.ready = true }
            setupVirtualGATT(id); setConnected(id, true, "模拟器已连接"); startSimLoop()
        case .ble:
            guard let p = blePeripherals[id], let cm = centralManager, cm.state == .poweredOn else { finish(id, "BLE 不可用"); return }
            bleSessions[id] = BLESession(p); cm.connect(p, options: nil)
        case .serial,.tcp,.udp,.mqtt: return
        case .classicSPP:
            guard let dev = classicDevices[id], let record = dev.getServiceRecord(for: IOBluetoothSDPUUID(uuid16: 0x1101)) else { finish(id, "未找到 SPP 服务，请先配对"); return }
            var cid: BluetoothRFCOMMChannelID = 0
            guard record.getRFCOMMChannelID(&cid) == kIOReturnSuccess else { finish(id, "未找到 RFCOMM 通道"); return }
            var ch: IOBluetoothRFCOMMChannel?
            let result = dev.openRFCOMMChannelAsync(&ch, withChannelID: cid, delegate: self)
            if result == kIOReturnSuccess, let ch { channels[id] = ch; sppQueues[id] = MessageQueue() }
            else { finish(id, "SPP 打开失败: \(result)") }
        }
    }
    func disconnect(id: String) {
        if let adapter = universalAdapters[id] { adapter.close(); return }
        guard !disconnecting.contains(id) else { return }
        if let s = bleSessions[id] {
            s.directDeadline?.cancel(); s.direct = nil
            updateExplorer(id) { $0.busy = false; $0.status = "断开中" }
            disconnecting.insert(id); connecting.remove(id); phase(id, .disconnecting, timeout: 8)
            writeDeadlines.removeValue(forKey: id)?.cancel(); s.queue.clear(reason: "连接取消或断开"); flushBLE(id, s)
            update(id) { $0.status = "断开中" }
            centralManager?.cancelPeripheralConnection(s.peripheral)
        } else if let ch = channels[id] {
            disconnecting.insert(id); connecting.remove(id); phase(id, .disconnecting, timeout: 8)
            if var q = sppQueues[id] { q.clear(reason: "连接取消或断开"); flushSPP(id, &q) }
            writeDeadlines.removeValue(forKey: id)?.cancel()
            update(id) { $0.status = "断开中" }; ch.close()
        } else if simConnections.remove(id) != nil {
            simModels.removeValue(forKey: id); if simConnections.isEmpty { stopSimLoop() }; finish(id, "已断开")
        }
    }
    func disconnect() {
        for id in Set(bleSessions.keys).union(channels.keys).union(simConnections).union(universalAdapters.keys) { disconnect(id: id) }
    }
    private func finish(_ id: String, _ message: String, error: String? = nil) {
        for child in universalChildIDs(id){disconnect(id:child)}
        if let owner=retainedClearOwners.removeValue(forKey:id),automationOwners[id]==owner{automationOwners.removeValue(forKey:id)}
        if let adapter = universalAdapters.removeValue(forKey:id) { adapter.onClosed = nil; adapter.close() }
        if var q = universalQueues.removeValue(forKey:id) { q.clear(reason:message+"；在途结果未知"); report(id,q.drainEvents()) }
        deadlines.removeValue(forKey: id)?.cancel(); writeDeadlines.removeValue(forKey: id)?.cancel()
        bleSessions[id]?.directDeadline?.cancel(); pendingRSSI.remove(id); connectionStarts.removeValue(forKey: id)
        updateExplorer(id) { $0.resetTree(); $0.status = message; $0.writeWithResponseLimit = nil; $0.writeWithoutResponseLimit = nil; if let error { $0.log("", error) } }
        if let s = bleSessions[id] { s.uartAdapter?.onClosed = nil; s.uartAdapter?.terminate(message); s.uartAdapter = nil; s.queue.clear(reason: message); flushBLE(id, s) }
        if let sppAdapter = sppAdapters.removeValue(forKey: id) { sppAdapter.onClosed = nil; sppAdapter.handleChannelClosed(reason: message) }
        if var q = sppQueues.removeValue(forKey: id) { q.clear(reason: message); report(id, q.drainEvents()) }
        connecting.remove(id); disconnecting.remove(id); bleSessions.removeValue(forKey: id); channels.removeValue(forKey: id); sessions.removeValue(forKey: id)
        update(id) { $0.ready = false; $0.phase = .closed; $0.generation = nil; $0.status = message; $0.pendingBytes = 0; if let error { $0.error = error }; $0.services = []; $0.writeLimit = nil; $0.writeMode = nil }
        setConnected(id, false, message)
        if universalChildParents.removeValue(forKey:id) != nil {universalConfigs.removeValue(forKey:id);discoveredMap.removeValue(forKey:id);order.removeValue(forKey:id);details.removeValue(forKey:id);explorerCache.removeValue(forKey:id);onDetailsChanged?(details);emitDevices()}
    }
    // Returns accepted targets, not a remote application acknowledgement.
    @discardableResult func send(_ data: Data, to targets: [String], task: UUID? = nil, messageIDs: [String: UUID] = [:]) -> [String: String] {
        var result: [String: String] = [:]
        let initial = readyGenerations().filter { targets.contains($0.key) }
        for id in Set(targets).sorted() {
            if task != nil && initial.contains(where: { readyGenerations()[$0.key] != $0.value }) { result[id] = "任务目标会话已变化，取消本次发送"; continue }
            guard automationOwners[id] == nil || automationOwners[id] == task else { result[id] = "自动化任务独占设备，未提交"; continue }
            let mid = messageIDs[id] ?? UUID()
            guard sessions[id]?.phase == .ready, initial[id] == sessions[id]?.generation, !data.isEmpty else { result[id] = "设备未就绪"; continue }
            if simConnections.contains(id) {
                if simModels[id]?.fault == .disconnect { result[id] = "模拟断线"; disconnect(id: id); continue }
                written(id, data.count); result[id] = "模拟器已接收"
                if data.first != PacketCodec.headByte, let echo = simModels[id]?.response(Data("[MCU Echo] ".utf8) + data) { receive(echo, id: id) }
            } else if universalAdapters[id] != nil, var q = universalQueues[id] {
                guard data.count <= 16384, q.enqueue(data,id:mid,task:task,now:now,ttl:task == nil ? 5 : 0.75) else { result[id] = "发送队列已满或消息过大"; continue }
                universalQueues[id] = q; result[id] = "已加入发送队列"; pumpUniversal(id)
            } else if let s = bleSessions[id], s.write != nil {
                guard s.direct == nil else { result[id] = "GATT 操作忙碌，本条透传未排队"; continue }
                guard s.queue.enqueue(data, id: mid, task: task, now: now, ttl: task == nil ? 5 : 0.75) else { result[id] = "发送队列已满或消息过大"; continue }
                result[id] = "已加入发送队列"; pump(id)
            } else if let ch = channels[id], ch.isOpen(), var q = sppQueues[id] {
                guard q.enqueue(data, id: mid, task: task, now: now, ttl: task == nil ? 5 : 0.75) else { result[id] = "发送队列已满或消息过大"; continue }
                sppQueues[id] = q; result[id] = "已加入发送队列"; pumpSPP(id)
            } else { result[id] = "无有效通道" }
        }
        return result
    }
    private func pump(_ id: String) {
        guard let s = bleSessions[id], let adapter = s.uartAdapter, let generation = readyGenerations()[id], s.direct == nil else { return }
        s.queue.expire(now: now)
        while adapter.canSendNow {
            let limit = adapter.maxWriteLength
            guard let chunk = s.queue.next(limit: limit, now: now) else { break }
            if adapter.usesAck { armWriteTimeout(id) }
            adapter.send(chunk.data) { [weak self] success, reason in
                guard let self, self.readyGenerations()[id] == generation, let session = self.bleSessions[id] else { return }
                if adapter.usesAck { self.writeDeadlines.removeValue(forKey: id)?.cancel() }
                let count = session.queue.acknowledge(success: success, reason: reason)
                if !success { self.fail(id, reason) } else if count > 0 { self.written(id, count) }
                self.flushBLE(id, session)
                if adapter.usesAck { self.pump(id) }
            }
            if adapter.usesAck { break }
        }
        flushBLE(id, s)
    }
    private func pumpSPP(_ id: String) {
        guard let generation = readyGenerations()[id], let adapter = sppAdapters[id], var q = sppQueues[id] else { return }
        q.expire(now: now)
        guard adapter.canSendNow, let chunk = q.next(limit: adapter.maxWriteLength, now: now) else { flushSPP(id, &q); return }
        flushSPP(id, &q)
        armWriteTimeout(id)
        adapter.send(chunk.data) { [weak self] success, reason in
            guard let self, self.readyGenerations()[id] == generation, var current = self.sppQueues[id] else { return }
            self.writeDeadlines.removeValue(forKey: id)?.cancel()
            let n = current.acknowledge(success: success, reason: reason)
            self.flushSPP(id, &current)
            if n > 0 { self.written(id, n) }
            DispatchQueue.main.async { [weak self] in self?.pumpSPP(id) }
        }
    }
    private func find(_ profile: UARTProfile, in s: BLESession) -> (CBCharacteristic, CBCharacteristic)? {
        guard let su = UARTProfile.normalize(profile.service), let tx = UARTProfile.normalize(profile.tx), let rx = UARTProfile.normalize(profile.rx) else { return nil }
        let matches = s.discoveredServices.filter { UARTProfile.normalize($0.uuid.uuidString) == su }
        guard matches.count == 1, let service = matches.first else { return nil }
        let cs = service.characteristics ?? []
        let ns = cs.filter { UARTProfile.normalize($0.uuid.uuidString) == tx && ($0.properties.contains(.notify) || $0.properties.contains(.indicate)) }
        let ws = cs.filter { UARTProfile.normalize($0.uuid.uuidString) == rx && ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)) }
        if ns.count == 1, ws.count == 1 { return (ws[0], ns[0]) }
        return nil
    }
    @discardableResult func applyProfile(_ profile: UARTProfile, to id: String) -> Bool {
        guard automationOwners[id] == nil else { fail(id,"自动化运行中，禁止切换透传配置"); return false }
        guard let s = bleSessions[id], !disconnecting.contains(id), s.didDiscoverServices, s.pendingServices.isEmpty, s.pendingIncluded.isEmpty, s.pendingDescriptors.isEmpty, s.direct == nil, s.peripheral.state == .connected, [.discovering, .awaitingProfile, .ready].contains(sessions[id]?.phase ?? .closed), let (w,n) = find(profile, in: s) else { fail(id, "UUID 未发现或 TX/RX 属性不匹配"); return false }
        guard s.queue.isEmpty, s.direct == nil, s.retiringNotifications.isEmpty, sessions[id]?.phase != .subscribing else { fail(id, "请等待发送队列清空后再切换通道"); return false }
        phase(id, .subscribing, timeout: 10)
        update(id) { $0.ready = false; $0.status = "订阅通知中"; $0.profile = profile; $0.error = nil; $0.writeMode = w.properties.contains(.write) ? "Write with response" : "Write without response"; $0.writeLimit = s.peripheral.maximumWriteValueLength(for: w.properties.contains(.write) ? .withResponse : .withoutResponse) }
        if let old = s.notify, old !== n, old.isNotifying { s.retiringNotifications.insert(ObjectIdentifier(old)); s.peripheral.setNotifyValue(false, for: old) }
        s.write = w; s.notify = n; profiles[id] = profile
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "UARTProfiles.v1") }
        if n.isNotifying { markReady(id, s) } else { s.peripheral.setNotifyValue(true, for: n) }
        return true
    }
    private func markReady(_ id: String, _ s: BLESession) {
        guard !disconnecting.contains(id), s.notify?.isNotifying == true, let writeChar = s.write else { return }
        let link = CoreBluetoothWriteLink(peripheral: s.peripheral, characteristic: writeChar)
        let adapter = BLEUARTTransportAdapter(link: link, usesAck: writeChar.properties.contains(.write))
        adapter.onData = { [weak self] data in self?.receive(data, id: id) }
        adapter.onFlowControlReady = { [weak self] in self?.pump(id) }
        s.uartAdapter = adapter
        phase(id, .ready)
        adapter.start()
        update(id) { $0.ready = true; $0.status = "透传就绪"; $0.error = nil }; publishGATT(id, s)
    }
    private func publishGATT(_ id: String, _ s: BLESession) {
        let services = s.discoveredServices.map { svc in
            GATTServiceInfo(uuid: svc.uuid.uuidString, characteristics: (svc.characteristics ?? []).map { c in
                let props: [(CBCharacteristicProperties,String)] = [(.read,"Read"),(.write,"Write"),(.writeWithoutResponse,"WriteNoResponse"),(.notify,"Notify"),(.indicate,"Indicate"),(.broadcast,"Broadcast")]
                return GATTCharacteristicInfo(uuid: c.uuid.uuidString, properties: props.filter { c.properties.contains($0.0) }.map { $0.1 }.joined(separator: " · "), writable: c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse), notifiable: c.properties.contains(.notify) || c.properties.contains(.indicate), notifying: c.isNotifying)
            })
        }
        update(id) { $0.services = services }; refreshExplorerTree(id, s)
    }
    private func discoveryComplete(_ id: String, _ s: BLESession) {
        publishGATT(id, s)
        updateExplorer(id) { $0.status = "GATT 浏览就绪" }
        if let saved = profiles[id] { if applyProfile(saved, to: id) { return } }
        else { for p in [UARTProfile.combo, .nordic, .ffe] where find(p, in: s) != nil { if applyProfile(p, to: id) { return } } }
        phase(id, .awaitingProfile)
        update(id) { $0.status = "已连接，请选择透传 UUID"; $0.ready = false }
    }
    // MARK: - Virtual MCU Waveform & Protocol Generator

    private func startSimLoop() {
        stopSimLoop()
        simTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, !self.simConnections.isEmpty else { return }
            for id in self.simConnections.sorted() where self.automationOwners[id] == nil {
            guard let phase = self.simModels[id]?.tick(), var rxDef = self.simPacketProvider?() else { continue }
            // 为 RX 变量填充平滑测试信号（正弦、余弦、锯齿、开关脉冲）
            for i in rxDef.booleans.indices {
                rxDef.booleans[i].value = (Int(phase) + i) % 4 < 2 ? 1 : 0
            }
            for i in rxDef.bytes.indices {
                rxDef.bytes[i].value = (50 + sin(phase + Double(i)) * 45.0).rounded()
            }
            for i in rxDef.shorts.indices {
                rxDef.shorts[i].value = (cos(phase * 0.8 + Double(i)) * 1200.0).rounded()
            }
            for i in rxDef.ints.indices {
                rxDef.ints[i].value = (sin(phase * 0.5 + Double(i)) * 5000.0).rounded()
            }
            for i in rxDef.floats.indices {
                let v = i % 2 == 0
                    ? sin(phase) * 45.0 + 50.0
                    : cos(phase * 1.5) * 45.0 + 50.0
                rxDef.floats[i].value = v
            }
            let frame = PacketCodec.encode(rxDef)
            if let output = self.simModels[id]?.response(frame) { self.receive(output, id: id) }
            }
        }
    }

    private func stopSimLoop() {
        simTimer?.invalidate()
        simTimer = nil
    }

    private var pendingRefresh = false
    private var order = [String: Int]()
    private var lastSnapshot = [DiscoveredBluetoothDevice]()

    // Batch duplicate advertisements so the UI does not redraw per packet.
    private func scheduleRefresh() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
            self?.pendingRefresh = false
            self?.emitDevices()
        }
    }

    private func emitDevices() {
        let sorted = discoveredMap.values.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            if (lhs.transport == .virtualSim) != (rhs.transport == .virtualSim) { return lhs.transport == .virtualSim }
            if lhs.isPaired != rhs.isPaired { return lhs.isPaired }
            return (order[lhs.id] ?? -1) < (order[rhs.id] ?? -1)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastSnapshot != sorted else { return }
            self.lastSnapshot = sorted
            self.onDevicesUpdated?(sorted)
        }
    }
}


extension BluetoothEngine: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let ready = central.state == .poweredOn
        if !ready { for id in Array(bleSessions.keys) { finish(id, "BLE 不可用") } }
        let message: String
        switch central.state { case .poweredOn: message = "蓝牙已就绪"; case .poweredOff: message = "系统蓝牙已关闭"; case .unauthorized: message = "请授权蓝牙权限"; default: message = "蓝牙不可用或初始化中" }
        onBluetoothStateChanged?(message, ready)
    }
    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let id = p.identifier.uuidString
        if bleSessions[id] == nil { blePeripherals[id] = p }
        let name = [advertisementData[CBAdvertisementDataLocalNameKey] as? String, p.name, discoveredMap[id]?.name].compactMap { $0 }.first { !$0.isEmpty } ?? "未知 BLE 设备"
        discoveredMap[id] = DiscoveredBluetoothDevice(id: id, name: name, address: id, rssi: RSSI.intValue == 127 ? -99 : RSSI.intValue, transport: .ble, isPaired: false, isConnected: discoveredMap[id]?.isConnected == true)
        if order[id] == nil { order[id] = order.count }
        if let advertised = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            let list = advertised.map { $0.uuidString }.sorted()
            if details[id]?.advertisedServices != list { update(id) { $0.advertisedServices = list } }
        }
        updateExplorer(id) { state in
            state.recordSignal(RSSI.intValue)
            var ad = AdvertisementSnapshot(); ad.localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ad.services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString).sorted()
            if let data = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] { ad.serviceData = Dictionary(uniqueKeysWithValues: data.map { ($0.key.uuidString, $0.value) }) }
            ad.manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            ad.txPower = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
            ad.connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
            ad.observed = Date(); state.advertisement = ad
        }
        scheduleRefresh()
    }
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p, sessions[id]?.phase == .connecting, !disconnecting.contains(id) else { central.cancelPeripheralConnection(p); return }
        connecting.remove(id); p.delegate = self; phase(id, .discovering, timeout: 12)
        updateExplorer(id) { $0.connectionMS = connectionStarts[id].map { (now - $0) * 1000 }; $0.status = "发现服务与描述符"; $0.writeWithResponseLimit = p.maximumWriteValueLength(for: .withResponse); $0.writeWithoutResponseLimit = p.maximumWriteValueLength(for: .withoutResponse) }
        update(id) { $0.status = "发现 GATT 服务中" }; setConnected(id, true, "BLE 已连接"); p.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        let id = p.identifier.uuidString; guard bleSessions[id]?.peripheral === p else { return }; finish(id, "连接失败", error: error?.localizedDescription)
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        let id = p.identifier.uuidString; guard bleSessions[id]?.peripheral === p else { return }; finish(id, "已断开", error: error?.localizedDescription)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        let id = p.identifier.uuidString; guard let s = bleSessions[id], s.peripheral === p, sessions[id]?.phase == .discovering, !disconnecting.contains(id) else { return }
        if let error { fail(id, error.localizedDescription); disconnect(id: id); return }
        let services = p.services ?? []; s.didDiscoverServices = true
        if services.isEmpty { discoveryComplete(id, s) }
        for svc in services { discoverService(p, s, svc) }
    }
    private func discoverService(_ p: CBPeripheral, _ s: BLESession, _ svc: CBService) {
        let key = ObjectIdentifier(svc)
        guard s.discoveryGate.admit(key) else {
            if !s.discoveryGate.seen.contains(key) { updateExplorer(p.identifier.uuidString) { $0.log(svc.uuid.uuidString,"服务发现达到 128 个实例上限") } }
            return
        }
        s.discoveredServices.append(svc); s.pendingServices.insert(key); s.pendingIncluded.insert(key)
        p.discoverCharacteristics(nil, for: svc); p.discoverIncludedServices(nil, for: svc)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverIncludedServicesFor svc: CBService, error: Error?) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id), sessions[id]?.phase == .discovering, s.pendingIncluded.remove(ObjectIdentifier(svc)) != nil else { return }
        if let error { updateExplorer(id) { $0.status = "部分服务发现失败"; $0.log(svc.uuid.uuidString, "Included Services: \(error.localizedDescription)") } }
        else { for child in svc.includedServices ?? [] { discoverService(p, s, child) } }
        if s.pendingServices.isEmpty && s.pendingIncluded.isEmpty && s.pendingDescriptors.isEmpty { discoveryComplete(id, s) }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
        let id = p.identifier.uuidString; guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id) else { return }
        guard sessions[id]?.phase == .discovering, s.pendingServices.contains(ObjectIdentifier(svc)) else { return }
        if let error { fail(id, error.localizedDescription); disconnect(id: id); return }
        s.pendingServices.remove(ObjectIdentifier(svc))
        let chars = svc.characteristics ?? []
        for c in chars { s.pendingDescriptors.insert(ObjectIdentifier(c)) }
        publishGATT(id, s)
        for c in chars { p.discoverDescriptors(for: c) }
        if s.pendingServices.isEmpty && s.pendingIncluded.isEmpty && s.pendingDescriptors.isEmpty { discoveryComplete(id, s) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        let id = p.identifier.uuidString; guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id) else { return }; publishGATT(id, s)
        if s.retiringNotifications.remove(ObjectIdentifier(c)) != nil {
            if let error { fail(id,"旧透传通知未能取消: " + error.localizedDescription); disconnect(id:id) }
            return
        }
        if let op = s.direct, op.characteristic === c, op.kind == .notify {
            endDirect(id, s, error: error?.localizedDescription); return
        }
        guard s.notify === c, !disconnecting.contains(id) else { return }
        if let error { fail(id, error.localizedDescription); disconnect(id: id) }
        else if c.isNotifying, sessions[id]?.phase == .subscribing { markReady(id, s) } else if !c.isNotifying { fail(id, "通知已停止"); disconnect(id: id) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        let id = p.identifier.uuidString; guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id) else { return }
        guard let key = s.characteristics.first(where: { $0.value === c })?.key else { return }
        if let error { updateExplorer(id) { $0.log(key, error.localizedDescription) } }
        else { updateExplorer(id) { $0.value(c.value, for: key) } }
        if let op = s.direct, op.kind == .read, op.characteristic === c { endDirect(id, s, error: error?.localizedDescription) }
        if s.notify === c, error == nil, let data = c.value {
            if let adapter = s.uartAdapter { adapter.handleNotification(data) } else { receive(data, id: id) }
        }
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        let id = p.identifier.uuidString; guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id) else { return }
        if let op = s.direct, op.kind == .write, op.characteristic === c { completeDirectWrite(id, s, op, error: error?.localizedDescription); return }
        guard s.write === c, s.queue.inFlight > 0 else { return }
        if let adapter = s.uartAdapter, adapter.hasInFlightWrite {
            adapter.handleWriteComplete(error: error?.localizedDescription)
            return
        }
        writeDeadlines.removeValue(forKey: id)?.cancel()
        let count = s.queue.acknowledge(success: error == nil, reason: error?.localizedDescription ?? "")
        if let error { fail(id, "写入失败: " + error.localizedDescription) } else { written(id, count) }
        flushBLE(id, s); pump(id)
    }
    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id) else { return }
        // In-flight callbacks cannot be safely attributed after service invalidation.
        if s.queue.inFlight > 0 || s.direct != nil || sessions[id]?.phase == .subscribing || sessions[id]?.phase == .discovering { fail(id, "GATT 服务失效，需重新连接"); disconnect(id: id); return }
        s.queue.clear(reason: "GATT 服务变化"); flushBLE(id, s)
        // Reconnect explicitly to avoid stale subscriptions and outstanding descriptor callbacks.
        updateExplorer(id) { $0.resetTree(); $0.status = "GATT 服务已失效，请重新连接" }
        fail(id, "GATT 服务已失效，请重新连接"); disconnect(id: id)
    }
    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p else { return }
        if let adapter = s.uartAdapter { adapter.handleReadyToSendWithoutResponse() } else { pump(id) }
    }
}

extension BluetoothEngine: IOBluetoothDeviceInquiryDelegate, IOBluetoothRFCOMMChannelDelegate {
    func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard let device, let addr = device.addressString, !addr.isEmpty else { return }
        let id = "SPP-" + addr; classicDevices[id] = device
        discoveredMap[id] = DiscoveredBluetoothDevice(id: id, name: device.name ?? "经典蓝牙设备", address: addr, rssi: Int(device.rawRSSI()), transport: .classicSPP, isPaired: device.isPaired(), isConnected: discoveredMap[id]?.isConnected == true)
        if order[id] == nil { order[id] = order.count }; scheduleRefresh()
    }
    func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) { }
    func rfcommChannelOpenComplete(_ ch: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let ch, let addr = ch.getDevice()?.addressString else { return }; let id = "SPP-" + addr
            guard self.channels[id] === ch else { ch.close(); return }
            guard !self.disconnecting.contains(id) else { ch.close(); return }
            self.connecting.remove(id)
            if error == kIOReturnSuccess {
                let adapter = SPPRFCOMMTransportAdapter(link: IOBluetoothRFCOMMLink(ch))
                adapter.onData = { [weak self] data in self?.receive(data, id: id) }
                self.sppAdapters[id] = adapter
                self.phase(id, .ready)
                adapter.start()
                self.update(id) { $0.status = "SPP 就绪"; $0.ready = true; $0.writeLimit = Int(ch.getMTU()); $0.writeMode = "RFCOMM" }
                self.setConnected(id, true, "SPP 已连接")
            }
            else { self.finish(id, "SPP 连接失败", error: String(error)) }
        }
    }
    func rfcommChannelWriteComplete(_ ch: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        completeSPP(ch, refcon: refcon, status: error, bytesWritten: nil)
    }
    func rfcommChannelWriteComplete(_ ch: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn, bytesWritten length: Int) {
        completeSPP(ch, refcon: refcon, status: error, bytesWritten: length)
    }
    private func completeSPP(_ ch: IOBluetoothRFCOMMChannel?, refcon: UnsafeMutableRawPointer?, status: IOReturn, bytesWritten: Int?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let ch, let addr = ch.getDevice()?.addressString else { return }
            let id = "SPP-" + addr
            guard self.channels[id] === ch, let adapter = self.sppAdapters[id] else { return }
            adapter.handleWriteComplete(refcon: refcon, status: status, bytesWritten: bytesWritten)
        }
    }
    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data pointer: UnsafeMutableRawPointer!, length: Int) {
        guard let pointer, length > 0 else { return }; let data = Data(bytes: pointer, count: length)
        DispatchQueue.main.async { [weak self] in
            guard let self, let ch, let addr = ch.getDevice()?.addressString else { return }; let id = "SPP-" + addr
            guard self.channels[id] === ch else { return }
            if let adapter = self.sppAdapters[id] { adapter.handleIncomingData(data) } else { self.receive(data, id: id) }
        }
    }
    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let ch, let addr = ch.getDevice()?.addressString else { return }; let id = "SPP-" + addr
            if self.channels[id] === ch { self.finish(id, "SPP 已断开") }
        }
    }
}

// MARK: - Explorer operations. All CoreBluetooth callbacks use the main queue.
private final class DirectGATTOperation {
    enum Kind { case read, write, notify, descriptor, descriptorWrite }
    let kind: Kind
    let key: String
    let characteristic: CBCharacteristic?
    let descriptor: CBDescriptor?
    let start: TimeInterval
    var data = Data()
    var remaining = 1
    var count = 0
    var benchmark = false
    init(_ kind: Kind, key: String, characteristic: CBCharacteristic? = nil, descriptor: CBDescriptor? = nil, start: TimeInterval) {
        self.kind = kind; self.key = key; self.characteristic = characteristic; self.descriptor = descriptor; self.start = start
    }
}
extension BluetoothEngine {
    private func updateExplorer(_ id: String, _ edit: (inout GATTExplorerState) -> Void) {
        var state = explorerCache[id] ?? GATTExplorerState(); edit(&state); explorerCache[id] = state
        guard !explorerPublishPending else { return }; explorerPublishPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }; self.explorerPublishPending = false; self.explorer = self.explorerCache
        }
    }
    private func refreshExplorerTree(_ id: String, _ s: BLESession) {
        var nodes: [GATTNode] = []; var chars: [String: CBCharacteristic] = [:]; var descs: [String: CBDescriptor] = [:]
        let previous = Dictionary(uniqueKeysWithValues: (explorerCache[id]?.nodes ?? []).map { ($0.id, $0) })
        for (si, svc) in s.discoveredServices.enumerated() {
            let sk = "s\(si)"
            var serviceNode = GATTNode(id: sk, parent: nil, uuid: svc.uuid.uuidString, kind: .service)
            serviceNode.includedServiceKeys = (svc.includedServices ?? []).compactMap { child in s.discoveredServices.firstIndex(where: { $0 === child }).map { "s\($0)" } }
            nodes.append(serviceNode)
            for (ci, c) in (svc.characteristics ?? []).enumerated() {
                let ck = "\(sk)/c\(ci)"; chars[ck] = c
                let props: [(CBCharacteristicProperties, String)] = [(.read,"Read"),(.write,"Write"),(.writeWithoutResponse,"WriteNoResponse"),(.notify,"Notify"),(.indicate,"Indicate"),(.broadcast,"Broadcast"),(.authenticatedSignedWrites,"SignedWrite"),(.extendedProperties,"Extended"),(.notifyEncryptionRequired,"NotifyEncrypted"),(.indicateEncryptionRequired,"IndicateEncrypted")]
                var node = GATTNode(id: ck, parent: sk, uuid: c.uuid.uuidString, kind: .characteristic, properties: props.filter { c.properties.contains($0.0) }.map { $0.1 }, notifying: c.isNotifying)
                if let old = previous[ck], s.characteristics[ck] === c { node.value = old.value; node.valueText = old.valueText; node.updated = old.updated }
                nodes.append(node)
                for (di, d) in (c.descriptors ?? []).enumerated() {
                    let dk = "\(ck)/d\(di)"; descs[dk] = d
                    var dn = GATTNode(id: dk, parent: ck, uuid: d.uuid.uuidString, kind: .descriptor)
                    if let old = previous[dk], s.descriptors[dk] === d { dn.value = old.value; dn.valueText = old.valueText; dn.updated = old.updated }; nodes.append(dn)
                }
            }
        }
        s.characteristics = chars; s.descriptors = descs; updateExplorer(id) { $0.nodes = nodes }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverDescriptorsFor c: CBCharacteristic, error: Error?) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p, sessions[id]?.phase == .discovering, !disconnecting.contains(id), s.pendingDescriptors.remove(ObjectIdentifier(c)) != nil else { return }
        if let error { updateExplorer(id) { $0.status = "部分描述符发现失败"; $0.log(c.uuid.uuidString, "描述符发现失败: \(error.localizedDescription)") } }
        refreshExplorerTree(id, s)
        if s.pendingServices.isEmpty && s.pendingIncluded.isEmpty && s.pendingDescriptors.isEmpty { discoveryComplete(id, s) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor d: CBDescriptor, error: Error?) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id), let op = s.direct, op.kind == .descriptor, op.descriptor === d else { return }
        if error == nil { updateExplorer(id) { $0.value(d.value as? Data, text: d.value.map { String(describing: $0) }, for: op.key) } }
        endDirect(id, s, error: error?.localizedDescription)
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor d: CBDescriptor, error: Error?) {
        let id = p.identifier.uuidString
        guard let s = bleSessions[id], s.peripheral === p, !disconnecting.contains(id), let op = s.direct, op.kind == .descriptorWrite, op.descriptor === d else { return }
        if error == nil { updateExplorer(id) { $0.value(op.data, text: String(data: op.data, encoding: .utf8), for: op.key) } }
        endDirect(id, s, error: error?.localizedDescription)
    }
    func explorerWriteDescriptor(_ id: String, epoch: UUID, key: String, data: Data) {
        guard let n = available(id,epoch,key), GATTExplorerState.permitsDescriptorWrite(n,data:data) else { rejectExplorer(id,"描述符写入策略拒绝；仅允许 2901 UTF-8（1～64 B）"); return }
        if simConnections.contains(id) {
            let fault = simModels[id]?.fault ?? .none
            if fault == .disconnect { disconnect(id:id); return }
            if fault == .drop { rejectExplorer(id,"模拟描述符写入超时"); return }
            if fault == .corrupt { rejectExplorer(id,"模拟描述符写入错误"); return }
            updateExplorer(id) { $0.value(data,text:String(data:data,encoding:.utf8),for:key); $0.status = "模拟描述符写入完成" }; return
        }
        guard let s = bleSessions[id], let d = s.descriptors[key] else { rejectExplorer(id,"描述符已失效或设备未就绪"); return }
        let op = DirectGATTOperation(.descriptorWrite,key:key,descriptor:d,start:now); op.data = data
        if beginDirect(id,s,op) { s.peripheral.writeValue(data,for:d) }
    }
    private func pollExplorerRSSI() {
        guard now - lastRSSIPoll >= 2 else { return }; lastRSSIPoll = now
        for (id,s) in bleSessions where s.peripheral.state == .connected && !disconnecting.contains(id) && !pendingRSSI.contains(id) {
            pendingRSSI.insert(id); s.peripheral.readRSSI()
        }
        for id in simConnections {
            let phase = simModels[id]?.phase ?? 0
            updateExplorer(id) { state in
                state.recordSignal(-42 + Int(5 * sin(now + phase)))
                if state.nodes.first(where:{$0.id == "s0/c0"})?.notifying == true && simModels[id]?.fault != .drop {
                    state.value(Data([UInt8(80 + Int(5 * sin(now + phase)))]),for:"s0/c0")
                }
            }
        }
    }
    func peripheral(_ p: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let id = p.identifier.uuidString; guard bleSessions[id]?.peripheral === p, !disconnecting.contains(id) else { return }; pendingRSSI.remove(id)
        if error == nil { updateExplorer(id) { $0.recordSignal(RSSI.intValue) } }
    }
    private func setupVirtualGATT(_ id: String) {
        updateExplorer(id) { state in
            state.status = "虚拟 GATT 就绪"; state.connectionMS = 0; state.writeWithResponseLimit = 20; state.writeWithoutResponseLimit = 20
            state.advertisement = AdvertisementSnapshot(localName: "Virtual STM32", services: ["180F", UARTProfile.combo.service], manufacturer: Data([0xFF,0xFF,0x53,0x49,0x4D]), connectable: true, observed: Date())
            state.nodes = [GATTNode(id:"s0",parent:nil,uuid:"180F",kind:.service), GATTNode(id:"s0/c0",parent:"s0",uuid:"2A19",kind:.characteristic,properties:["Read","Notify"],value:Data([86])), GATTNode(id:"s0/c0/d0",parent:"s0/c0",uuid:"2901",kind:.descriptor,valueText:"Simulated battery"), GATTNode(id:"s1",parent:nil,uuid:UARTProfile.combo.service,kind:.service), GATTNode(id:"s1/c0",parent:"s1",uuid:UARTProfile.combo.tx,kind:.characteristic,properties:["Notify"]), GATTNode(id:"s1/c1",parent:"s1",uuid:UARTProfile.combo.rx,kind:.characteristic,properties:["Write","WriteNoResponse"])]
        }
    }
    private func available(_ id: String, _ epoch: UUID, _ key: String) -> GATTNode? {
        guard automationOwners[id] == nil else { rejectExplorer(id,"自动化任务独占设备，GATT 操作未提交"); return nil }; return explorerCache[id]?.target(epoch:epoch,key:key,phase:sessions[id]?.phase ?? .closed)
    }
    private func rejectExplorer(_ id: String, _ text: String) { updateExplorer(id) { $0.status = text; $0.log("", text) } }
    private func beginDirect(_ id: String, _ s: BLESession, _ op: DirectGATTOperation) -> Bool {
        guard s.direct == nil, s.queue.isEmpty, sessions[id]?.phase == .ready || sessions[id]?.phase == .awaitingProfile else { rejectExplorer(id,"请等待透传队列清空与当前操作结束"); return false }
        s.direct = op; updateExplorer(id) { $0.busy = true; $0.status = "操作中" }; armDirect(id, s, op); return true
    }
    private func armDirect(_ id: String, _ s: BLESession, _ op: DirectGATTOperation) {
        s.directDeadline?.cancel(); let work = DispatchWorkItem { [weak self, weak s, weak op] in
            guard let self, let s, let op, self.bleSessions[id] === s, s.direct === op else { return }
            self.endDirect(id, s, error: "GATT 回调超时，需重连", resume: false); self.fail(id,"GATT 操作超时"); self.disconnect(id: id)
        }; s.directDeadline = work; DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
    private func endDirect(_ id: String, _ s: BLESession, error: String?, resume: Bool = true) {
        guard let op = s.direct else { return }; s.directDeadline?.cancel(); s.directDeadline = nil; s.direct = nil
        updateExplorer(id) { state in
            state.busy = false; state.status = error ?? "操作完成"; state.operationMS = (now - op.start) * 1000
            state.log(op.key, error ?? "GATT 回调完成（非业务确认）")
            if op.benchmark { state.benchmark = ThroughputResult(bytes:op.count,seconds:now-op.start,completed:error == nil) }
        }; if resume { pump(id) }
    }
    private func completeDirectWrite(_ id: String, _ s: BLESession, _ op: DirectGATTOperation, error: String?) {
        if let error { endDirect(id,s,error:error); return }
        op.count += op.data.count; op.remaining -= 1; written(id,op.data.count)
        if op.remaining > 0, let c = op.characteristic { armDirect(id,s,op); s.peripheral.writeValue(op.data,for:c,type:.withResponse) }
        else { endDirect(id,s,error:nil) }
    }
    func explorerRead(_ id: String, epoch: UUID, key: String) {
        guard let n = available(id,epoch,key), n.kind == .descriptor || (n.readable && !n.notifying) else { rejectExplorer(id,"不可读取；已订阅特征的读回调与通知无法可靠区分"); return }
        if simConnections.contains(id) { virtualOperation(id,key:key,data:nil); return }
        guard let s = bleSessions[id] else { return }
        if let c = s.characteristics[key], c.properties.contains(.read), !c.isNotifying, s.notify !== c, !s.retiringNotifications.contains(ObjectIdentifier(c)) {
            let op = DirectGATTOperation(.read,key:key,characteristic:c,start:now); if beginDirect(id,s,op) { s.peripheral.readValue(for:c) }
        } else if let d = s.descriptors[key] {
            let op = DirectGATTOperation(.descriptor,key:key,descriptor:d,start:now); if beginDirect(id,s,op) { s.peripheral.readValue(for:d) }
        }
    }
    func explorerNotify(_ id: String, epoch: UUID, key: String, enabled: Bool) {
        guard let n = available(id,epoch,key), n.notifiable else { rejectExplorer(id,"特征不支持通知"); return }
        if simConnections.contains(id) { updateExplorer(id) { st in if let i = st.nodes.firstIndex(where:{$0.id==key}) { st.nodes[i].notifying = enabled }; st.log(key,enabled ? "模拟订阅" : "模拟取消订阅") }; return }
        guard let s = bleSessions[id], let c = s.characteristics[key], s.notify !== c, !s.retiringNotifications.contains(ObjectIdentifier(c)) else { rejectExplorer(id,"透传 TX 的通知由透传会话管理"); return }
        guard enabled != c.isNotifying else { return }
        let op = DirectGATTOperation(.notify,key:key,characteristic:c,start:now); if beginDirect(id,s,op) { s.peripheral.setNotifyValue(enabled,for:c) }
    }
    func explorerWrite(_ id: String, epoch: UUID, key: String, data: Data, response: Bool, repeatCount: Int = 1) {
        guard let n = available(id,epoch,key), GATTExplorerState.permitsWrite(n,length:data.count,response:response,repeatCount:repeatCount,limit:response ? explorerCache[id]?.writeWithResponseLimit : explorerCache[id]?.writeWithoutResponseLimit) else { rejectExplorer(id,"写入权限、长度、设备状态或测试次数不符合要求"); return }
        if simConnections.contains(id) { virtualOperation(id,key:key,data:data,repeatCount:repeatCount); return }
        guard let s = bleSessions[id], let c = s.characteristics[key], s.queue.isEmpty, s.direct == nil else { rejectExplorer(id,"等待当前透传队列清空"); return }
        if !response {
            guard s.peripheral.canSendWriteWithoutResponse else { rejectExplorer(id,"系统写入流控繁忙，请稍后手动重试"); return }
            s.peripheral.writeValue(data,for:c,type:.withoutResponse); written(id,data.count); updateExplorer(id) { $0.status = "已提交系统，无响应写入并非设备确认"; $0.log(key,$0.status) }; return
        }
        let op = DirectGATTOperation(.write,key:key,characteristic:c,start:now); op.data = data; op.remaining = repeatCount; op.benchmark = repeatCount > 1
        if beginDirect(id,s,op) { s.peripheral.writeValue(data,for:c,type:.withResponse) }
    }
    private func virtualOperation(_ id: String, key: String, data: Data?, repeatCount: Int = 1) {
        let fault = simModels[id]?.fault ?? .none
        if fault == .disconnect { disconnect(id:id); return }; if fault == .drop { rejectExplorer(id,"模拟超时 / 丢包"); return }
        updateExplorer(id) { state in
            if let data { var result = data; if fault == .corrupt, !result.isEmpty { result[0] ^= 1 }; state.value(result,for:key); if state.nodes.first(where:{$0.id == "s1/c0"})?.notifying == true { state.value(result,for:"s1/c0") }; if repeatCount > 1 { state.benchmark = nil; state.log(key,"模拟执行 \(repeatCount) 次；不代表真实吞吐") } }
            else if let n = state.nodes.first(where:{$0.id==key}) { state.value(n.value,text:n.valueText,for:key) }
            state.status = "模拟操作完成"; state.operationMS = nil
        }
    }
    func explorerCancel(_ id: String) { if bleSessions[id]?.direct != nil { disconnect(id:id) } }
    func explorerRediscover(_ id: String, epoch: UUID) {
        guard automationOwners[id] == nil, explorerCache[id]?.epoch == epoch else { return }
        // Reconnect boundary deliberately prevents old notification/descriptor callbacks entering new tree.
        if simConnections.contains(id) { updateExplorer(id) { $0.resetTree() }; setupVirtualGATT(id) }
        else { disconnect(id:id); updateExplorer(id) { $0.status = "已请求断开；系统确认后重新连接以发现服务" } }
    }
}

extension BluetoothEngine {
    func explorerProfile(_ id: String) -> UARTProfile? { profiles[id] }
    @discardableResult func saveExplorerProfile(_ profile: UARTProfile, id: String) -> Bool {
        guard let validated = ProfileFile(profile:profile).validated(), discoveredMap[id]?.transport == .ble else { return false }
        if sessions[id] != nil { return applyProfile(validated,to:id) }
        profiles[id] = validated
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data,forKey:"UARTProfiles.v1") }
        update(id) { $0.profile = validated }; return true
    }
}
