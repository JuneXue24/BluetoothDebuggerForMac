import Foundation

enum UniversalKind: String, Codable, CaseIterable, Identifiable { case serial, tcpClient, tcpServer, udp, mqtt; var id: Self { self } }
struct UniversalConfig: Codable, Equatable {
    var id = UUID(); var kind = UniversalKind.tcpClient; var name = "新连接"; var host = "127.0.0.1"; var port = 9000
    var transientPeer: Bool?
    var simulationSource:String?
    var tcpMultiClient: Bool?; var tcpMaxClients: Int?
    var udpBroadcast: Bool?; var udpLocalPort: Int?
    var isBroadcast: Bool { kind == .udp && udpBroadcast == true }
    var path = ""; var baud = 115200; var bits = 8; var stops = 1; var parity = "none"; var flow = "none"; var dtr = false; var rts = false
    var additionalSubscriptions: [String]?
    var subscriptionFilters: [String] { [subscribeTopic] + (additionalSubscriptions ?? []) }
    var tls = true; var clientID = "BlueGlass-" + String(UUID().uuidString.prefix(12)); var username = ""; var publishTopic = "debug/tx"; var subscribeTopic = "debug/rx"; var qos = 0; var retain = false; var willTopic = ""; var willMessage = ""
    var label: String { kind == .serial ? path : "\(host):\(port)" }
    func validation() -> String? {
        if let simulationSource,simulationSource != "renode" || kind != .tcpClient || !["127.0.0.1","::1","localhost"].contains(host) {return "仿真来源标记仅用于本机 Renode TCP 端点"}
        if transientPeer == true { return "已接受的 TCP 客户端是临时会话，不能主动重新连接或保存" }
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.utf8.count <= 128 else { return "名称无效" }
        if kind == .serial {
            guard path.hasPrefix("/dev/cu."), !path.dropFirst(8).contains("/"), [9600,19200,38400,57600,115200,230400].contains(baud), [7,8].contains(bits), [1,2].contains(stops), ["none","even","odd"].contains(parity), ["none","hardware","software"].contains(flow) else { return "串口参数无效" }; return nil
        }
        guard !host.isEmpty, host.utf8.count <= 255, !host.contains(where: { $0.isWhitespace || $0.isNewline }), (1...65535).contains(port) else { return "地址或端口无效" }
        if kind == .tcpServer && tcpMultiClient == true && !(1...8).contains(tcpMaxClients ?? 4) { return "TCP 多客户端上限为 1～8" }
        if isBroadcast {
            let parts = host.split(separator:".",omittingEmptySubsequences:false); guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }), (0...65535).contains(udpLocalPort ?? 0) else { return "广播模式仅支持 IPv4 数字地址及有效本地端口" }
        }
        if kind == .mqtt {
            guard MQTT311.validString(clientID), !clientID.isEmpty, MQTT311.validString(username), MQTT311.validTopic(publishTopic), subscriptionFilters.count <= 16, Set(subscriptionFilters).count == subscriptionFilters.count, subscriptionFilters.allSatisfy(MQTT311.validFilter), [0,1].contains(qos), (willTopic.isEmpty || MQTT311.validTopic(willTopic)), willMessage.utf8.count <= 4096, (!willTopic.isEmpty || willMessage.isEmpty) else { return "MQTT 配置无效（支持 QoS 0/1）" }
        }; return nil
    }
}
struct TransportFrame: Equatable { let generation: UUID; let message: UUID; let payload: Data }
struct MQTTFrame: Equatable { let header: UInt8; let body: Data; var type: UInt8 { header >> 4 } }
enum MQTTError: LocalizedError { case invalid; var errorDescription: String? { "MQTT 数据格式无效或超出限制" } }
// MQTT 3.1.1 bounded codec. No QoS 2 or automatic retransmit.
enum MQTT311 {
    static let maximum = 131072
    static func validString(_ s: String) -> Bool { s.utf8.count <= 65535 && !s.unicodeScalars.contains { $0.value == 0 || (0xD800...0xDFFF).contains($0.value) } }
    static func validTopic(_ s: String) -> Bool { validString(s) && !s.isEmpty && !s.contains("#") && !s.contains("+") }
    static func validFilter(_ s: String) -> Bool {
        guard validString(s), !s.isEmpty else { return false }; let levels = s.split(separator:"/",omittingEmptySubsequences:false)
        return levels.enumerated().allSatisfy { i,v in (!v.contains("#") || (v == "#" && i == levels.count-1)) && (!v.contains("+") || v == "+") }
    }
    static func word(_ n: UInt16) -> Data { Data([UInt8(n >> 8),UInt8(n & 255)]) }
    static func word(_ d: Data, _ i: Int) -> UInt16? { guard i >= 0, i+2 <= d.count else { return nil }; return UInt16(d[d.startIndex+i]) << 8 | UInt16(d[d.startIndex+i+1]) }
    static func field(_ d: Data) throws -> Data { guard d.count <= 65535 else { throw MQTTError.invalid }; return word(UInt16(d.count))+d }
    static func string(_ s: String) throws -> Data { guard validString(s) else { throw MQTTError.invalid }; return try field(Data(s.utf8)) }
    static func packet(_ header: UInt8, _ body: Data) throws -> Data {
        guard body.count <= maximum else { throw MQTTError.invalid }; var n = body.count; var out = Data([header]); repeat { var digit = UInt8(n % 128); n /= 128; if n > 0 { digit |= 128 }; out.append(digit) } while n > 0; return out+body
    }
    static func connect(_ c: UniversalConfig, password: String) throws -> Data {
        guard c.kind == .mqtt, c.validation() == nil, password.utf8.count <= 65535, password.isEmpty || !c.username.isEmpty else { throw MQTTError.invalid }
        var flags: UInt8 = 2; if !c.username.isEmpty { flags |= 128 }; if !password.isEmpty { flags |= 64 }; if !c.willTopic.isEmpty { flags |= 4 }
        var body = try string("MQTT"); body += Data([4,flags,0,30]); body += try string(c.clientID)
        if !c.willTopic.isEmpty { body += try string(c.willTopic); body += try field(Data(c.willMessage.utf8)) }
        if !c.username.isEmpty { body += try string(c.username) }; if !password.isEmpty { body += try field(Data(password.utf8)) }; return try packet(0x10,body)
    }
    static func subscribe(_ topic: String, qos: Int, id: UInt16) throws -> Data { guard validFilter(topic), [0,1].contains(qos), id != 0 else { throw MQTTError.invalid }; return try packet(0x82,word(id)+string(topic)+Data([UInt8(qos)])) }
    static func unsubscribe(_ topic: String, id: UInt16) throws -> Data { guard validFilter(topic), id != 0 else { throw MQTTError.invalid }; return try packet(0xA2,word(id)+string(topic)) }
    static func subscribe(_ topics:[String], qos:Int, id:UInt16) throws -> Data { guard (1...16).contains(topics.count), Set(topics).count == topics.count, topics.allSatisfy(validFilter), [0,1].contains(qos), id != 0 else {throw MQTTError.invalid}; var body=word(id); for t in topics {body += try string(t); body.append(UInt8(qos))}; return try packet(0x82,body) }
    static func unsubscribe(_ topics:[String], id:UInt16) throws -> Data {guard (1...16).contains(topics.count),Set(topics).count==topics.count,topics.allSatisfy(validFilter),id != 0 else{throw MQTTError.invalid};var body=word(id);for t in topics{body += try string(t)};return try packet(0xa2,body)}
    static func validSuback(_ frame:MQTTFrame,id:UInt16,count:Int,qos:Int)->Bool {frame.header==0x90 && frame.body.count==count+2 && word(frame.body,0)==id && frame.body.dropFirst(2).allSatisfy{Int($0)<=qos}}
    static func publish(_ topic: String, payload: Data, qos: Int, retain: Bool, id: UInt16) throws -> Data {
        guard validTopic(topic), [0,1].contains(qos), qos == 0 || id != 0 else { throw MQTTError.invalid }; var body = try string(topic); if qos == 1 { body += word(id) }; body += payload; return try packet(0x30 | UInt8(qos << 1) | (retain ? 1 : 0),body)
    }
    static func publication(_ f: MQTTFrame) throws -> (topic:String,payload:Data,id:UInt16?) {
        let qos = (f.header >> 1) & 3; guard f.type == 3, qos <= 1, let n = word(f.body,0), n > 0, Int(n)+2 <= f.body.count, let topic = String(data:f.body.dropFirst(2).prefix(Int(n)),encoding:.utf8), validTopic(topic) else { throw MQTTError.invalid }
        var offset = Int(n)+2; var id:UInt16?; if qos == 1 { guard let v = word(f.body,offset), v != 0 else { throw MQTTError.invalid }; id = v; offset += 2 }; return (topic,Data(f.body.dropFirst(offset)),id)
    }
}
struct MQTTStream {
    private var buffer = Data()
    mutating func feed(_ data: Data) throws -> [MQTTFrame] {
        guard data.count <= MQTT311.maximum+5, buffer.count+data.count <= 2*(MQTT311.maximum+5) else { throw MQTTError.invalid }; buffer += data; var out:[MQTTFrame] = []
        while buffer.count >= 2 {
            let bytes = buffer; var len = 0; var scale = 1; var offset = 1; var done = false
            while offset < min(5,bytes.count) { let b = bytes[bytes.startIndex+offset]; len += Int(b & 127)*scale; offset += 1; if b & 128 == 0 { if offset > 2 && b == 0 { throw MQTTError.invalid }; done = true; break }; scale *= 128 }
            if !done { if offset == 5 { throw MQTTError.invalid }; break }; guard len <= MQTT311.maximum else { throw MQTTError.invalid }; if bytes.count < offset+len { break }
            out.append(MQTTFrame(header:bytes[bytes.startIndex],body:Data(bytes.dropFirst(offset).prefix(len)))); buffer = Data(bytes.dropFirst(offset+len))
        }; return out
    }
}
// Bounded, atomic report store. No task replay on launch.
struct AutoReportArchive {
    let folder: URL; let maxFiles = 20; let maxBytes = 4*1024*1024; let totalBytes = 12*1024*1024
    func save(_ report: AutoReport) throws {
        let d = try JSONEncoder().encode(report); guard d.count <= maxBytes, report.results.allSatisfy({$0.status != .running}) else { throw MQTTError.invalid }
        let fm = FileManager.default; try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]); let url = folder.appendingPathComponent(report.task.uuidString+".json"); try d.write(to:url,options:.atomic); try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        let files = try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey],options:[.skipsHiddenFiles]).filter { UUID(uuidString:$0.deletingPathExtension().lastPathComponent) != nil && $0.pathExtension == "json" }.sorted { ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        var bytes = 0
        for (i,f) in files.enumerated() { let size = (try? f.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? maxBytes; if i >= maxFiles || size > totalBytes - bytes { try fm.removeItem(at:f) } else { bytes += size } }
    }
    func load() -> [AutoReport] {
        let files = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey])) ?? []
        var bytes = 0
        return files.filter { $0.pathExtension == "json" && UUID(uuidString:$0.deletingPathExtension().lastPathComponent) != nil }.sorted { ((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }.prefix(maxFiles).compactMap { f in guard let size = try? f.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= maxBytes, size <= totalBytes - bytes, let d = try? Data(contentsOf:f) else { return nil }; bytes += size; return try? JSONDecoder().decode(AutoReport.self,from:d) }
    }
}

// Runtime subscriptions are session-scoped. Changes commit only on matching ACK.
struct MQTTSubscriptionState {
    struct Change:Equatable {let id:UInt16;let enable:Bool;let filters:[String]}
    private(set)var confirmed=Set<String>();private(set)var pending:Change?
    mutating func begin(id:UInt16,enable:Bool,filters:[String])->Bool {
        guard pending==nil,id != 0,!filters.isEmpty,filters.count<=16,Set(filters).count==filters.count,filters.allSatisfy(MQTT311.validFilter) else{return false}
        let set=Set(filters);guard enable ? confirmed.union(set).count<=16 && confirmed.isDisjoint(with:set) : set.isSubset(of:confirmed) else{return false}
        pending=Change(id:id,enable:enable,filters:filters);return true
    }
    mutating func acknowledge(_ frame:MQTTFrame,qos:Int)->Bool {guard let p=pending,MQTT311.word(frame.body,0)==p.id else{return false};if p.enable{guard MQTT311.validSuback(frame,id:p.id,count:p.filters.count,qos:qos)else{return false};confirmed.formUnion(p.filters)}else{guard frame.header==0xb0,frame.body.count==2 else{return false};confirmed.subtract(p.filters)};pending=nil;return true}
    mutating func reset(){confirmed.removeAll();pending=nil}
    func permitsAutomation(topic:String,retain:Bool)->Bool{!retain && pending==nil && confirmed==Set([topic]) && MQTT311.validTopic(topic)}
}
