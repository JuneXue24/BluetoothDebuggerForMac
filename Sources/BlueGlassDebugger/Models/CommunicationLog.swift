import Foundation

struct CommunicationRecord: Codable, Equatable {
    let timestamp: Date
    let deviceID: String
    let direction: String
    let messageID: UUID
    let data: Data?
    let status: String
}

// Optional journal: bounded by two rotating files. Serial queue keeps disk IO off UI.
final class CommunicationJournal {
    private let folder: URL
    private let queue = DispatchQueue(label: "BluetoothDebugger.journal")
    private let limit: UInt64
    private let pendingLock = NSLock()
    private var pendingBytes = 0
    private var pendingCount = 0
    private var overflowReported = false
    private let onError: (String) -> Void
    init(folder: URL, limit: UInt64 = 8 * 1024 * 1024, onError: @escaping (String) -> Void = { _ in }) {
        self.folder = folder; self.limit = limit; self.onError = onError
    }
    func append(_ record: CommunicationRecord) {
        let weight = (record.data?.count ?? 0) + 512
        pendingLock.lock()
        if pendingCount >= 2048 || weight > 4 * 1024 * 1024 - pendingBytes {
            let report = !overflowReported; overflowReported = true; pendingLock.unlock()
            if report { onError("日志积压超限，部分记录未保存") }; return
        }
        pendingCount += 1; pendingBytes += weight; pendingLock.unlock()
        queue.async { [self] in
            defer { pendingLock.lock(); pendingCount -= 1; pendingBytes -= weight; if pendingCount == 0 { overflowReported = false }; pendingLock.unlock() }
            do {
                var data = try JSONEncoder().encode(record); data.append(10)
                guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
                let fm = FileManager.default; try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let current = folder.appendingPathComponent("communication.jsonl"), previous = folder.appendingPathComponent("communication.previous.jsonl")
                let size = (try? fm.attributesOfItem(atPath: current.path)[.size] as? NSNumber)?.uint64Value ?? 0
                if size + UInt64(data.count) > limit {
                    if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
                    if fm.fileExists(atPath: current.path) { try fm.moveItem(at: current, to: previous) }
                }
                if !fm.fileExists(atPath: current.path) { _ = fm.createFile(atPath: current.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                let handle = try FileHandle(forWritingTo: current); defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: data)
            } catch { onError(error.localizedDescription) }
        }
    }
    func readHistory(deviceID: String, completion: @escaping ([CommunicationRecord]) -> Void) {
        queue.async { [self] in
            var rows: [CommunicationRecord] = []
            for name in ["communication.previous.jsonl", "communication.jsonl"] {
                let url = folder.appendingPathComponent(name)
                guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value, size <= limit, let data = try? Data(contentsOf: url) else { continue }
                for line in data.split(separator: 10) {
                    if let row = try? JSONDecoder().decode(CommunicationRecord.self, from: Data(line)), row.deviceID == deviceID { rows.append(row) }
                }
            }
            var kept: [CommunicationRecord] = []; var bytes = 0
            for row in rows.suffix(2000).reversed() {
                let size = row.data?.count ?? 0
                if size > 4 * 1024 * 1024 - bytes { break }
                bytes += size; kept.append(row)
            }
            completion(Array(kept.reversed()))
        }
    }
    func flush() { queue.sync {} }
    static func export(_ records: [CommunicationRecord], to url: URL) throws {
        let encoder = JSONEncoder(); var data = Data()
        for record in records { data.append(try encoder.encode(record)); data.append(10) }
        try data.write(to: url, options: .atomic)
    }
}
