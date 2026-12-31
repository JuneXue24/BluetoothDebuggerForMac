import Foundation

struct TerminalPreferences: Codable, Equatable {
    var tx = DataTextEncoding.utf8
    var rx = DataTextEncoding.utf8
    var crlf = false
    var history: [String] = []
    var favorites: [String] = []
    mutating func remember(_ value: String) {
        history.removeAll { $0 == value }; history.insert(value, at: 0)
        history = Array(history.prefix(100))
    }
}
struct WorkspaceGroup: Codable, Identifiable, Equatable {
    var id = UUID(); var name: String; var devices: [String]
}
struct WorkspacePreferences: Codable {
    var terminals: [String: TerminalPreferences] = [:]
    var aliases: [String: String] = [:]
    var groups: [WorkspaceGroup] = []
    var tabs: [String] = []
    var layout = "单栏"
    var shortcut = "k"
}
struct WorkspaceTarget: Equatable {
    let device: String; let generation: UUID
    static func snapshot(_ ids: [String], ready: [String: UUID]) -> [Self] {
        Set(ids).sorted().compactMap { id in ready[id].map { Self(device: id, generation: $0) } }
    }
    func valid(_ ready: [String: UUID]) -> Bool { ready[device] == generation }
}
enum WorkspaceExport {
    static func csvCell(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = trimmed.first.map { "=+-@".contains($0) } == true ? "'" + input : input
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    static func matches(_ text: String, query: String, regex: Bool) -> Bool {
        guard !query.isEmpty else { return true }
        if !regex { return text.localizedCaseInsensitiveContains(query) }
        guard query.count <= 128, let pattern = try? NSRegularExpression(pattern: query) else { return false }
        let bounded = String(text.prefix(4096))
        return pattern.firstMatch(in: bounded, range: NSRange(bounded.startIndex..., in: bounded)) != nil
    }
}

// A submission result is not a remote application acknowledgement.
struct WorkspaceReceipt: Codable, Equatable {
    let device: String
    let messageID: UUID
    var status: String
    var terminal: Bool = false
}
struct WorkspaceBatch: Codable, Identifiable {
    let id: UUID
    let date: Date
    var receipts: [WorkspaceReceipt]
    mutating func update(_ message: UUID, status: String, terminal: Bool) {
        guard let i = receipts.firstIndex(where: { $0.messageID == message }), !receipts[i].terminal else { return }
        receipts[i].status = status; receipts[i].terminal = terminal
    }
}
enum WorkspaceReplay {
    static func prefix<T>(_ rows: [T], through fraction: Double, date: (T) -> Date) -> [T] {
        guard fraction.isFinite, let first = rows.first, let last = rows.last else { return [] }
        let cutoff = date(first).addingTimeInterval(max(0, date(last).timeIntervalSince(date(first))) * min(1, max(0, fraction)))
        return rows.filter { date($0) <= cutoff }
    }
}

// Restored pending operations must never resume automatically.
extension WorkspaceBatch {
    mutating func interruptAfterRestart() {
        for i in receipts.indices where !receipts[i].terminal {
            receipts[i].status = "应用重启：结果未知"; receipts[i].terminal = true
        }
    }
}

struct WorkspaceLeases {
    private(set) var owners: [String: UUID] = [:]
    mutating func acquire(_ devices: [String], task: UUID) -> Bool {
        let ids = Set(devices)
        guard !ids.isEmpty, ids.count <= 128, ids.allSatisfy({ owners[$0] == nil }) else { return false }
        for id in ids { owners[id] = task }; return true
    }
    mutating func release(_ task: UUID) { owners = owners.filter { $0.value != task } }
}
extension WorkspaceReceipt {
    // Only pre-enqueue failures are safe to retry. Never retry ambiguous writes.
    var retryable: Bool { terminal && ["会话失效：未提交", "取消：未提交", "设备未就绪", "无有效通道", "发送队列已满或消息过大", "GATT 操作忙碌，本条透传未排队"].contains(status) }
}
enum WorkspaceShortcut {
    static let allowed = ["k", "j", "u"]
    static func sanitized(_ value: String) -> String { allowed.contains(value) ? value : "k" }
}
