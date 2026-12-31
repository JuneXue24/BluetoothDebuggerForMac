import Foundation

enum SessionPhase: String, Codable { case connecting, discovering, subscribing, awaitingProfile, ready, disconnecting, closed }
struct DeviceSession {
    let generation = UUID()
    var phase: SessionPhase = .connecting
    var deadline: TimeInterval?
    mutating func transition(_ next: SessionPhase, now: TimeInterval, timeout: TimeInterval? = nil) {
        phase = next; deadline = timeout.map { now + $0 }
    }
    func expired(at now: TimeInterval) -> Bool { deadline.map { now >= $0 } ?? false }
}
struct SendSnapshot {
    let id = UUID()
    let payload: Data
    let targets: [String: UUID]
    let interval: TimeInterval
    func isValid(_ current: [String: UUID]) -> Bool {
        !targets.isEmpty && targets.allSatisfy { current[$0.key] == $0.value }
    }
}
enum DeliveryState: String, Codable { case queued, submitted, failed, cancelled, expired }
struct DeliveryEvent: Codable, Equatable {
    let id: UUID
    let state: DeliveryState
    let sent: Int
    let total: Int
    let reason: String
}
struct MessageQueue {
    struct Message {
        let id: UUID
        let task: UUID?
        let data: Data
        let expires: TimeInterval
        var sent = 0
        var cancelled = false
    }
    struct Chunk { let id: UUID; let data: Data }
    private var messages: [Message] = []
    private(set) var inFlight = 0
    private(set) var events: [DeliveryEvent] = []
    var pending: Int { messages.reduce(0) { $0 + $1.data.count - $1.sent } }
    var isEmpty: Bool { messages.isEmpty }
    mutating func enqueue(_ data: Data, id: UUID, task: UUID?, now: TimeInterval, ttl: TimeInterval = 5) -> Bool {
        guard !data.isEmpty, data.count <= 65536 - pending, messages.count < 256, ttl > 0 else { return false }
        messages.append(Message(id: id, task: task, data: data, expires: now + ttl)); return true
    }
    private mutating func complete(_ index: Int, _ state: DeliveryState, _ reason: String) {
        let m = messages.remove(at: index)
        events.append(DeliveryEvent(id: m.id, state: state, sent: m.sent, total: m.data.count, reason: reason))
    }
    mutating func expire(now: TimeInterval) {
        for i in messages.indices.reversed() where messages[i].expires <= now && !(i == 0 && inFlight > 0) {
            complete(i, .expired, "发送期限已过")
        }
    }
    mutating func next(limit: Int, now: TimeInterval) -> Chunk? {
        expire(now: now)
        guard inFlight == 0, limit > 0, let m = messages.first else { return nil }
        let data = Data(m.data.dropFirst(m.sent).prefix(limit)); inFlight = data.count
        return Chunk(id: m.id, data: data)
    }
    @discardableResult mutating func acknowledge(success: Bool, reason: String = "") -> Int {
        guard inFlight > 0, !messages.isEmpty else { return 0 }
        let n = inFlight; inFlight = 0
        if success { messages[0].sent += n }
        if messages[0].cancelled { complete(0, .cancelled, "任务取消；已提交字节无法撤回") }
        else if !success { complete(0, .failed, reason) }
        else if messages[0].sent == messages[0].data.count { complete(0, .submitted, "已提交传输层，非设备业务确认") }
        return success ? n : 0
    }
    mutating func cancel(task: UUID) {
        for i in messages.indices.reversed() where messages[i].task == task {
            if i == 0 && inFlight > 0 { messages[i].cancelled = true }
            else { complete(i, .cancelled, "任务取消") }
        }
    }
    mutating func clear(reason: String) {
        inFlight = 0
        while !messages.isEmpty { complete(0, .cancelled, reason) }
    }
    mutating func drainEvents() -> [DeliveryEvent] { defer { events.removeAll() }; return events }
}

enum SimFault: String, CaseIterable, Identifiable { case none = "正常", drop = "丢包", corrupt = "错误校验", disconnect = "下次发送断线"; var id: Self { self } }
struct SimDeviceModel {
    var phase: Double
    var fault: SimFault = .none
    mutating func tick() -> Double { phase += 0.14; return phase }
    func response(_ data: Data) -> Data? {
        if fault == .drop { return nil }
        if fault == .corrupt, data.count > 2 { var bad = data; bad[bad.count - 2] ^= 1; return bad }
        return data
    }
}

struct DeviceDecoder {
    private var decoder = PacketCodec.StreamDecoder()
    private(set) var latest: PacketDefinition?
    private(set) var histories: [UUID: [Double]] = [:]
    private(set) var errors = 0
    private(set) var frames = 0
    mutating func feed(_ data: Data, definition: PacketDefinition, record: Bool) -> (valid: Int, errors: Int) {
        var packet = latest ?? definition
        var samples: [PacketDefinition] = []
        let result = decoder.feed(data, definition: &packet) { samples.append($0) }
        if result.validFrames > 0 { latest = packet }
        frames += result.validFrames; errors += result.errorFrames
        if record {
            for frame in samples {
                for variable in frame.allVariables {
                    histories[variable.id, default: []].append(variable.value)
                    if let count = histories[variable.id]?.count, count > 600 { histories[variable.id]?.removeFirst(count - 600) }
                }
            }
        }
        return (result.validFrames, result.errorFrames)
    }
}
