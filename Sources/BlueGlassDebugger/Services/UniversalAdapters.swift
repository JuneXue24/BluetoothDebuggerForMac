import Foundation
import Network
import Security
import Darwin

// All callbacks are delivered on the main queue; no automatic reconnect.
protocol TransportAdapter: AnyObject {
    var onReady: (() -> Void)? { get set }
    var onData: ((Data) -> Void)? { get set }
    var onClosed: ((String) -> Void)? { get set }
    var onStatus: ((String) -> Void)? { get set }
    var adapterKind: String { get }
    var maxWriteLength: Int { get }
    var canSendNow: Bool { get }
    func start()
    func send(_ data: Data, completion: @escaping (Bool,String) -> Void)
    func close()
}
extension TransportAdapter {
    var adapterKind: String { "Universal" }
    var maxWriteLength: Int { 16384 }
    var canSendNow: Bool { true }
}
final class NetworkTransport: TransportAdapter {
    var onReady: (() -> Void)?; var onData: ((Data) -> Void)?; var onClosed: ((String) -> Void)?; var onStatus: ((String) -> Void)?
    var onPublication: ((MQTTAnalysisEvent,Data)->Void)?
    private let config: UniversalConfig; private var accepted: NWConnection?; private var password: String; private var connection: NWConnection?; private var listener: NWListener?
    private var closed = false; private var ready = false; private var startedIO = false; private var mqtt = MQTTStream(); private var packetID: UInt16 = 0
    private var awaiting: (UInt16,(Bool,String)->Void)?; private var clearDeadline:TimeInterval?; private var control: (UInt16,UInt8)?; private var brokerAccepted = false; private var subscriptionState = MQTTSubscriptionState()
    private var heartbeat: DispatchSourceTimer?; private var pingAt: TimeInterval?; private var controlAt: TimeInterval?; private var lastTraffic = ProcessInfo.processInfo.systemUptime
    init(_ config: UniversalConfig,password:String,accepted:NWConnection?=nil) { self.config = config; self.password = password; self.accepted=accepted }
    var controlIdle: Bool { control == nil && awaiting == nil }
    var permitsAutomation: Bool { config.kind != .mqtt || (controlIdle && subscriptionState.permitsAutomation(topic:config.subscribeTopic,retain:config.retain)) }
    var confirmedFilters:[String]{subscriptionState.confirmed.sorted()}
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func nextID() -> UInt16 { packetID = packetID == UInt16.max ? 1 : packetID+1; return packetID }
    func start() {
        if let c=accepted {accepted=nil;attach(c);return}
        guard let port = NWEndpoint.Port(rawValue:UInt16(config.port)) else { terminate("端口无效"); return }
        if config.kind == .tcpServer {
            do {
                let parameters = NWParameters.tcp; parameters.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(config.host),port:port)
                let l = try NWListener(using:parameters); listener = l
                l.stateUpdateHandler = { [weak self] state in guard let self, !self.closed else { return }; switch state { case .ready: self.onStatus?("正在监听，等待一个客户端"); case .failed(let e): self.terminate(e.localizedDescription); default: break } }
                l.newConnectionHandler = { [weak self] c in guard let self, !self.closed, self.connection == nil else { c.cancel(); return }; self.attach(c); self.listener?.cancel(); self.listener = nil }
                l.start(queue:.main)
            } catch { terminate(error.localizedDescription) }; return
        }
        let parameters: NWParameters
        if config.kind == .udp { parameters = .udp }
        else if config.kind == .mqtt && config.tls { parameters = NWParameters(tls:NWProtocolTLS.Options(),tcp:NWProtocolTCP.Options()) }
        else { parameters = .tcp }
        attach(NWConnection(host:NWEndpoint.Host(config.host),port:port,using:parameters))
    }
    private func attach(_ c:NWConnection) {
        connection = c; c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, !self.closed, self.connection === c else { return }
            switch state {
            case .ready:
                guard !self.startedIO else { return }; self.startedIO = true
                if self.config.kind == .mqtt { do { let frame = try MQTT311.connect(self.config,password:self.password); self.password = ""; self.raw(frame) { [weak self] ok,_ in if !ok { self?.terminate("MQTT CONNECT 发送失败") } }; self.startHeartbeat() } catch { self.terminate(error.localizedDescription) } }
                else { self.ready = true; self.onReady?() }; self.receiveNext()
            case .failed(let e): self.terminate(e.localizedDescription)
            case .waiting(let e):
                if self.startedIO {
                    self.terminate("网络路径中断；须手动重新连接：\(e.localizedDescription)")
                } else if self.config.simulationSource == "renode" {
                    let diag = RenodeConfig.diagnoseError(e.localizedDescription, endpoint: RenodeConfig(host: self.config.host, port: self.config.port))
                    self.terminate(diag)
                } else {
                    self.onStatus?("等待网络：\(e.localizedDescription)")
                }
            case .cancelled: self.terminate("连接已取消")
            default: break
            }
        }; c.start(queue:.main)
    }
    private func receiveNext() {
        guard !closed, let c = connection else { return }
        let callback: (Data?,NWConnection.ContentContext?,Bool,NWError?) -> Void = { [weak self, weak c] data,_,complete,error in
            guard let self, let c, !self.closed, self.connection === c else { return }
            if let data, !data.isEmpty { if self.config.kind == .mqtt { self.consume(data) } else { self.onData?(data) } }
            guard !self.closed else { return }; if let error { self.terminate(error.localizedDescription) } else if complete && self.config.kind != .udp { self.terminate("远端关闭连接") } else { self.receiveNext() }
        }
        if config.kind == .udp { c.receiveMessage(completion:callback) } else { c.receive(minimumIncompleteLength:1,maximumLength:16384,completion:callback) }
    }
    private func raw(_ data:Data, _ completion:@escaping (Bool,String)->Void) {
        guard !closed, let c = connection else { completion(false,"无连接"); return }; lastTraffic = now
        c.send(content:data,contentContext:.defaultMessage,isComplete:true,completion:.contentProcessed { [weak self] error in guard let self, !self.closed else { return }; completion(error == nil,error?.localizedDescription ?? "系统接受写入（非业务确认）") })
    }
    private func consume(_ data:Data) {
        do { for f in try mqtt.feed(data) {
            switch f.type {
            case 2:
                guard !brokerAccepted, f.header == 0x20, f.body.count == 2, f.body.first == 0, f.body.last == 0 else { terminate("MQTT CONNACK 拒绝或格式错误"); return }; brokerAccepted = true; changeSubscription(true)
            case 9,11:
                guard let pending = control, f.type == pending.1, MQTT311.word(f.body,0) == pending.0, subscriptionState.acknowledge(f,qos:config.qos) else { terminate("MQTT 订阅确认失败"); return }
                control = nil; controlAt = nil; onStatus?("已确认 \(subscriptionState.confirmed.count) 个 Filter")
                if !ready { ready = true; onReady?() }
            case 3:
                guard brokerAccepted else { throw MQTTError.invalid }; let p = try MQTT311.publication(f); if let id = p.id { raw(try MQTT311.packet(0x40,MQTT311.word(id))) { [weak self] ok,_ in if !ok { self?.terminate("PUBACK 发送失败") } } }; onPublication?(MQTTAnalysisEvent(topic:p.topic,qos:Int((f.header>>1)&3),retain:f.header&1 != 0,duplicate:f.header&8 != 0,payloadBytes:p.payload.count),p.payload); onData?(p.payload)
            case 4:
                guard f.header == 0x40, f.body.count == 2, let a = awaiting, MQTT311.word(f.body,0) == a.0 else { throw MQTTError.invalid }; awaiting = nil; clearDeadline=nil; a.1(true,"Broker PUBACK（非业务确认）")
            case 13: guard f.header == 0xD0, f.body.isEmpty, pingAt != nil else { throw MQTTError.invalid }; pingAt = nil
            default: throw MQTTError.invalid
            }
        } } catch { terminate(error.localizedDescription) }
    }
    @discardableResult func changeSubscription(_ enable:Bool,filter:String?=nil) -> Bool {
        guard !closed, brokerAccepted, control == nil, awaiting == nil else{return false}
        let filters:[String]
        if let filter {filters=[filter]}else if enable{filters=config.subscriptionFilters.filter{!subscriptionState.confirmed.contains($0)}}else{filters=confirmedFilters}
        let id=nextID();guard subscriptionState.begin(id:id,enable:enable,filters:filters)else{return false}
        do {let p=try enable ? MQTT311.subscribe(filters,qos:config.qos,id:id) : MQTT311.unsubscribe(filters,id:id);control=(id,enable ? 9:11);controlAt=now;raw(p){[weak self] ok,_ in if !ok{self?.terminate("MQTT 订阅命令失败")}};return true}catch{terminate(error.localizedDescription);return false}
    }
    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue:.main); heartbeat = timer; timer.schedule(deadline:.now()+1,repeating:1)
        timer.setEventHandler { [weak self] in guard let self, !self.closed else { return }; if let t=self.clearDeadline,self.now>=t {self.terminate("Retain 清除确认超时，结果未知");return}; if let t = self.controlAt, self.now-t > 8 { self.terminate("MQTT 订阅确认超时"); return }; if let t = self.pingAt, self.now-t > 10 { self.terminate("MQTT 心跳超时"); return }; if self.brokerAccepted, self.pingAt == nil, self.now-self.lastTraffic >= 15 { self.pingAt = self.now; self.raw(Data([0xC0,0])) { [weak self] ok,_ in if !ok { self?.terminate("心跳写入失败") } } } }; timer.resume()
    }
    func clearRetained(completion:@escaping(Bool,String)->Void)->Bool {
        guard config.kind == .mqtt,ready,!closed,controlIdle else{return false}
        do {let id=nextID();let packet=try MQTT311.publish(config.publishTopic,payload:Data(),qos:1,retain:true,id:id);awaiting=(id,completion);clearDeadline=now+5;raw(packet){[weak self] ok,_ in if !ok {self?.terminate("Retain 清除提交失败，结果未知")}};return true} catch {return false}
    }
    func send(_ data:Data,completion:@escaping (Bool,String)->Void) {
        guard ready, !closed else { completion(false,"未就绪"); return }
        if config.kind != .mqtt { raw(data,completion); return }
        guard awaiting == nil, control == nil else { completion(false,"MQTT 控制操作忙"); return }
        do { let id = nextID(); let p = try MQTT311.publish(config.publishTopic,payload:data,qos:config.qos,retain:config.retain,id:id); if config.qos == 1 { awaiting = (id,completion); raw(p) { [weak self] ok,_ in if !ok { self?.terminate("MQTT PUBLISH 写入失败") } } } else { raw(p,completion) } } catch { completion(false,error.localizedDescription) }
    }
    private func terminate(_ reason:String) { guard !closed else { return }; closed = true; ready = false; password = ""; heartbeat?.cancel(); heartbeat = nil; awaiting = nil; control = nil; accepted?.cancel();accepted=nil;connection?.cancel(); listener?.cancel(); connection = nil; listener = nil; onClosed?(reason) }
    func close() {
        // Graceful MQTT DISCONNECT where possible, otherwise the broker may publish Will.
        guard !closed else { return }
        if config.kind == .mqtt, brokerAccepted, let c = connection {
            closed = true; ready = false; password = ""; heartbeat?.cancel(); heartbeat = nil; awaiting = nil; control = nil; connection = nil; listener?.cancel(); listener = nil
            c.send(content:Data([0xE0,0]),contentContext:.defaultMessage,isComplete:true,completion:.contentProcessed { _ in c.cancel() })
            DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { c.cancel() }
            onClosed?("手动断开；已请求 MQTT DISCONNECT，不能保证 Broker 已收到")
        } else { terminate("手动断开；已提交数据不可撤回") }
    }
}

final class SerialTransport: TransportAdapter {
    var onReady: (() -> Void)?; var onData: ((Data) -> Void)?; var onClosed: ((String) -> Void)?; var onStatus: ((String) -> Void)?
    private let config:UniversalConfig; private var fd:Int32 = -1; private var timer:DispatchSourceTimer?; private var pending:(Data,Int,(Bool,String)->Void)?; private var closed = false
    private var lastPortCheck = 0.0
    var adapterKind: String { "USB Serial" }
    private let allowDirectPath: Bool
    init(_ c:UniversalConfig, allowDirectPath: Bool = false) { config = c; self.allowDirectPath = allowDirectPath }
    static func ports() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath:"/dev")) ?? []).filter { $0.hasPrefix("cu.") }.sorted().map { "/dev/"+$0 } }
    func start() {
        guard allowDirectPath || Self.ports().contains(config.path) else { terminate("串口不存在"); return }
        fd = Darwin.open(config.path,O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { terminate("串口打开失败：\(errno)"); return }
        var t = termios(); guard tcgetattr(fd,&t) == 0 else { terminate("tcgetattr 失败"); return }; cfmakeraw(&t)
        t.c_cflag &= ~tcflag_t(CSIZE | CSTOPB | PARENB | PARODD | (CCTS_OFLOW | CRTS_IFLOW)); t.c_cflag |= tcflag_t(CLOCAL | CREAD | (config.bits == 7 ? CS7 : CS8))
        if config.stops == 2 { t.c_cflag |= tcflag_t(CSTOPB) }; if config.parity != "none" { t.c_cflag |= tcflag_t(PARENB); if config.parity == "odd" { t.c_cflag |= tcflag_t(PARODD) } }
        if config.flow == "hardware" { t.c_cflag |= tcflag_t((CCTS_OFLOW | CRTS_IFLOW)) }; if config.flow == "software" { t.c_iflag |= tcflag_t(IXON | IXOFF) }
        guard cfsetspeed(&t,speed_t(config.baud)) == 0, tcsetattr(fd,TCSANOW,&t) == 0 else { terminate("串口参数设置失败"); return }
        // Darwin ioctl request constants from ttycom.h: TIOCMBIS / TIOCMBIC.
        do {
            var set:Int32 = (config.dtr ? Int32(TIOCM_DTR) : 0) | (config.flow != "hardware" && config.rts ? Int32(TIOCM_RTS) : 0); var clear:Int32 = (config.dtr ? 0 : Int32(TIOCM_DTR)) | (config.flow != "hardware" && !config.rts ? Int32(TIOCM_RTS) : 0)
            if set != 0 && ioctl(fd,0x8004746c,&set) != 0 { onStatus?("驱动不支持设置 RTS/DTR") }; if clear != 0 && ioctl(fd,0x8004746b,&clear) != 0 { onStatus?("驱动不支持清除 RTS/DTR") }
        }
        let tick = DispatchSource.makeTimerSource(queue:.main); timer = tick; tick.schedule(deadline:.now()+0.005,repeating:.milliseconds(5)); tick.setEventHandler { [weak self] in self?.poll() }; tick.resume(); onReady?()
    }
    private func poll() {
        guard fd >= 0,!closed else { return }; let now = ProcessInfo.processInfo.systemUptime; if now-lastPortCheck >= 1 { lastPortCheck = now; if !allowDirectPath && !Self.ports().contains(config.path) { terminate("串口设备已拔出"); return } }; var buf = [UInt8](repeating:0,count:8192)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd,$0.baseAddress, $0.count) }; if n > 0 { onData?(Data(buf.prefix(n))) } else if n == 0 && allowDirectPath { terminate("串口对端已关闭"); return } else if n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { terminate("串口读取失败或已拔出：\(errno)"); return }
        if let p = pending { let w = p.0.withUnsafeBytes { Darwin.write(fd,$0.baseAddress!.advanced(by:p.1),p.0.count-p.1) }; if w > 0 { if p.1+w == p.0.count { pending = nil; p.2(true,"系统接受串口写入") } else { pending = (p.0,p.1+w,p.2) } } else if w < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { terminate("串口写入失败：\(errno)") } }
    }
    func send(_ data:Data,completion:@escaping (Bool,String)->Void) { guard fd >= 0, !closed, pending == nil, !data.isEmpty else { completion(false,"串口未就绪或忙"); return }; pending = (data,0,completion) }
    private func terminate(_ reason:String) { guard !closed else { return }; closed = true; timer?.cancel(); timer = nil; if fd >= 0 { Darwin.close(fd); fd = -1 }; pending = nil; onClosed?(reason) }
    func close() { terminate("串口已关闭") }
}

enum TransportSecrets {
    static func query(_ id:UUID) -> [String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.blueglass.btdebugger.mqtt",kSecAttrAccount as String:id.uuidString] }
    static func save(_ password:String,id:UUID) -> OSStatus { let q = query(id); let d = Data(password.utf8); let status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:d] as CFDictionary); if status != errSecItemNotFound { return status }; var add = q; add[kSecValueData as String] = d; return SecItemAdd(add as CFDictionary,nil) }
    static func load(_ id:UUID) -> String? { var q = query(id); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; var result:CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess,let data = result as? Data else { return nil }; return String(data:data,encoding:.utf8) }
    static func delete(_ id:UUID) { SecItemDelete(query(id) as CFDictionary) }
}

// Explicit IPv4 broadcast, never selected implicitly by a unicast address.
final class BroadcastTransport: TransportAdapter {
    var onReady:(()->Void)?; var onData:((Data)->Void)?; var onClosed:((String)->Void)?; var onStatus:((String)->Void)?
    private let config:UniversalConfig; private var fd:Int32 = -1; private var destination = sockaddr_in(); private var timer:DispatchSourceTimer?; private var closed = false
    init(_ c:UniversalConfig) { config = c }
    func start() {
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); destination.sin_family = sa_family_t(AF_INET); destination.sin_port = UInt16(config.port).bigEndian
        let parsed = config.host.withCString { inet_pton(AF_INET,$0,&destination.sin_addr) }; guard parsed == 1 else { terminate("IPv4 广播地址无效"); return }
        fd = socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP); guard fd >= 0 else { terminate("UDP socket 失败"); return }
        var enabled:Int32 = 1; guard setsockopt(fd,SOL_SOCKET,SO_BROADCAST,&enabled,socklen_t(MemoryLayout<Int32>.size)) == 0, fcntl(fd,F_SETFL,O_NONBLOCK) == 0 else { terminate("广播 socket 设置失败"); return }
        var local = sockaddr_in(); local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); local.sin_family = sa_family_t(AF_INET); local.sin_port = UInt16(config.udpLocalPort ?? 0).bigEndian
        let bound = withUnsafePointer(to:&local) { $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.bind(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) } }; guard bound == 0 else { terminate("UDP 本地端口绑定失败：\(errno)"); return }
        let tick = DispatchSource.makeTimerSource(queue:.main); timer = tick; tick.schedule(deadline:.now()+0.005,repeating:.milliseconds(5)); tick.setEventHandler { [weak self] in self?.poll() }; tick.resume(); onReady?(); onStatus?("IPv4 广播就绪；接收来源不验证")
    }
    private func poll() {
        guard fd >= 0,!closed else { return }; var buffer = [UInt8](repeating:0,count:65536)
        for _ in 0..<8 {
            let n = buffer.withUnsafeMutableBytes { Darwin.recv(fd,$0.baseAddress,$0.count,0) }
            if n > 0 { onData?(Data(buffer.prefix(n))) } else if n < 0 { if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { terminate("UDP 接收失败：\(errno)") }; return } else { return }
        }
    }
    func send(_ data:Data,completion:@escaping(Bool,String)->Void) {
        guard !closed,fd >= 0,!data.isEmpty,data.count <= 16384 else { completion(false,"广播会话不可用"); return }
        let n = data.withUnsafeBytes { bytes in withUnsafePointer(to:&destination) { $0.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.sendto(fd,bytes.baseAddress,bytes.count,0,$0,socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
        completion(n == data.count,n == data.count ? "广播数据已交给系统；无远端确认" : "广播发送失败：\(errno)")
    }
    private func terminate(_ reason:String) { guard !closed else { return }; closed = true; timer?.cancel(); timer = nil; if fd >= 0 { Darwin.close(fd); fd = -1 }; onClosed?(reason) }
    func close() { terminate("广播 socket 已关闭") }
}

// Listener is control-only. Every accepted socket is handed to a separately registered session.
final class MultiTCPListener:TransportAdapter {
    var onReady:(()->Void)?;var onData:((Data)->Void)?;var onClosed:((String)->Void)?;var onStatus:((String)->Void)?
    var onAccept:((NWConnection)->Void)?
    private let config:UniversalConfig;private var listener:NWListener?;private var closed=false
    init(_ c:UniversalConfig){config=c}
    func start(){guard !closed,let port=NWEndpoint.Port(rawValue:UInt16(config.port)) else{return};do{let p=NWParameters.tcp;p.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(config.host),port:port);let l=try NWListener(using:p);listener=l;l.newConnectionHandler={[weak self] c in guard let self,!self.closed,let accept=self.onAccept else{c.cancel();return};accept(c)};l.stateUpdateHandler={[weak self] s in guard let self,!self.closed else{return};switch s{case .ready:self.onReady?();case .failed(let e):self.terminate(e.localizedDescription);case .cancelled:self.terminate("监听已取消");default:break}};l.start(queue:.main)}catch{terminate(error.localizedDescription)}}
    func send(_ data:Data,completion:@escaping(Bool,String)->Void){completion(false,"监听器不能发送，请选择具体客户端会话")}
    private func terminate(_ reason:String){guard !closed else{return};closed=true;listener?.cancel();listener=nil;onAccept=nil;onClosed?(reason)}
    func close(){terminate("多客户端监听已关闭")}
}
