import Foundation

// MARK: - Task 23: Dangerous Command Safety Interlock

struct SafetyFinding: Equatable, Identifiable {
    var id: String { "\(stepIndex):\(keyword)" }
    let stepIndex: Int   // 1-based
    let keyword: String
    let excerpt: String
}

struct SafetyAssessment: Equatable {
    let findings: [SafetyFinding]
    var isHighRisk: Bool { !findings.isEmpty }
    var summary: String {
        guard isHighRisk else { return "未命中已知高危指令关键词（仍须人工确认实际硬件语义）" }
        let items = findings.prefix(6).map { "步骤 #\($0.stepIndex) [\($0.keyword)]" }.joined(separator: "、")
        return "检测到高危关键词：\(items)。物理设备可能执行开锁、擦除或复位等不可逆动作，须二次确认。"
    }
}

enum CommandSafetyGuard {
    static let defaultKeywords: [String] = [
        "UNLOCK", "OPEN_LOCK", "ERASE", "CHIP_ERASE", "FLASH_WRITE",
        "FORMAT", "FACTORY_RESET", "BOOTLOADER", "WR_PROTECT", "DELETE_USER", "RESET_ALL"
    ]

    static func assess(project: AutoProject, extraKeywords: [String] = []) -> SafetyAssessment {
        let keywords = Array(Set((defaultKeywords + extraKeywords).map { $0.uppercased() }.filter { !$0.isEmpty })).sorted()
        var findings: [SafetyFinding] = []
        for (idx, step) in project.steps.enumerated() where step.kind == .send {
            let upper = step.text.uppercased()
            for kw in keywords where upper.contains(kw) {
                findings.append(SafetyFinding(stepIndex: idx + 1, keyword: kw, excerpt: String(step.text.prefix(48))))
            }
        }
        return SafetyAssessment(findings: findings)
    }

    static func assessPayload(_ text: String, extraKeywords: [String] = []) -> [String] {
        let upper = text.uppercased()
        let keywords = Array(Set((defaultKeywords + extraKeywords).map { $0.uppercased() }.filter { !$0.isEmpty })).sorted()
        return keywords.filter { upper.contains($0) }
    }
}

// MARK: - Task 24: Configuration Compatibility & Safe Migration

struct MigrationReport: Equatable {
    let sourceVersion: String
    let migrated: Bool
    let backupPath: String?
    let warnings: [String]
}

enum ConfigMigration {
    static let maxStoreBytes = 8 * 1024 * 1024

    /// Validates that legacy v1.1–v1.9 JSON configs remain decodable without dropping user data.
    /// Creates a timestamped backup file if `createBackup` is true and file exists.
    static func backupFile(_ url: URL) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backup = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".bak.\(stamp)")
        do {
            try fm.copyItem(at: url, to: backup)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            return backup.path
        } catch {
            return nil
        }
    }

    /// Safely decodes a Codable object with an upper byte limit so corrupt or oversized files cannot OOM.
    static func decodeBounded<T: Decodable>(_ type: T.Type, from data: Data, maxBytes: Int = maxStoreBytes) throws -> T {
        guard !data.isEmpty, data.count <= maxBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Inspects raw JSON config data for schema compatibility and reports legacy/current schema version.
    static func inspectSchema(data: Data) -> MigrationReport {
        guard data.count <= maxStoreBytes else {
            return MigrationReport(sourceVersion: "oversized", migrated: false, backupPath: nil, warnings: ["配置文件超出 \(maxStoreBytes) B 限制"])
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return MigrationReport(sourceVersion: "invalid", migrated: false, backupPath: nil, warnings: ["配置文件不是有效 JSON 对象"])
        }
        var warnings: [String] = []
        let version: String
        if let v = obj["version"] as? Int {
            version = "v\(v)"
            if v > 1 { warnings.append("配置文件版本 v\(v) 高于当前支持版本 v1") }
        } else if obj["settings"] != nil && obj["projects"] != nil {
            version = "store.legacy-v1"
        } else {
            version = "unknown-v1-compatible"
        }
        return MigrationReport(sourceVersion: version, migrated: warnings.isEmpty, backupPath: nil, warnings: warnings)
    }
}

// MARK: - Task 25: Centralized Disk & Memory Resource Budget Control

struct ResourceBucketUsage: Equatable, Identifiable {
    var id: String { name }
    let name: String
    let fileCount: Int
    let usedBytes: UInt64
    let budgetBytes: UInt64
    var ratio: Double { budgetBytes > 0 ? min(1.0, Double(usedBytes) / Double(budgetBytes)) : 0 }
    var overBudget: Bool { usedBytes > budgetBytes }
}

struct ResourceBudgetSnapshot: Equatable {
    let buckets: [ResourceBucketUsage]
    let inMemoryLogRows: Int
    let inMemoryLogBytes: Int
    let maxInMemoryLogBytes: Int
    let activeSessions: Int
    var totalDiskBytes: UInt64 { buckets.reduce(0) { $0 + $1.usedBytes } }
    var totalDiskBudget: UInt64 { buckets.reduce(0) { $0 + $1.budgetBytes } }
}

enum ResourceBudgetController {
    static let logsBudget: UInt64 = 16 * 1024 * 1024            // 2 × 8 MiB rotating
    static let capturesBudget: UInt64 = 24 * 1024 * 1024        // 12 files / 24 MiB
    static let segmentsBudget: UInt64 = 24 * 1024 * 1024        // 12 files / 24 MiB
    static let reportsBudget: UInt64 = 12 * 1024 * 1024         // 20 files / 12 MiB
    static let embeddedBudget: UInt64 = 8 * 1024 * 1024         // 64 projects / 8 MiB
    static let diagnosticsBudget: UInt64 = 2 * 1024 * 1024      // 2 MiB diagnostics cap

    static func measureDirectory(_ url: URL) -> (files: Int, bytes: UInt64) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else {
            return (0, 0)
        }
        var files = 0
        var total: UInt64 = 0
        for item in items {
            if let v = try? item.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                files += 1
                total += UInt64(max(0, v.fileSize ?? 0))
            }
        }
        return (files, total)
    }

    static func snapshot(rootDir: URL, inMemoryLogRows: Int, inMemoryLogBytes: Int, activeSessions: Int) -> ResourceBudgetSnapshot {
        let specs: [(String, String, UInt64)] = [
            ("通信日志 (Logs)", "Logs", logsBudget),
            ("采集快照 (Captures)", "Captures", capturesBudget),
            ("采集分段 (CaptureSegments)", "CaptureSegments", segmentsBudget),
            ("自动化报告 (AutomationReports)", "AutomationReports", reportsBudget),
            ("嵌入式工程 (EmbeddedProjects)", "EmbeddedProjects", embeddedBudget),
            ("崩溃与诊断 (Diagnostics)", "Diagnostics", diagnosticsBudget)
        ]
        let buckets = specs.map { label, subdir, budget in
            let m = measureDirectory(rootDir.appendingPathComponent(subdir))
            return ResourceBucketUsage(name: label, fileCount: m.files, usedBytes: m.bytes, budgetBytes: budget)
        }
        return ResourceBudgetSnapshot(
            buckets: buckets,
            inMemoryLogRows: inMemoryLogRows,
            inMemoryLogBytes: inMemoryLogBytes,
            maxInMemoryLogBytes: 4 * 1024 * 1024,
            activeSessions: activeSessions
        )
    }

    /// Safely purges transient cache folders without ever touching `store.json` or `EmbeddedProjects`.
    @discardableResult
    static func purgeCaches(rootDir: URL, subdirs: [String]) -> Int {
        let allowed: Set<String> = ["Logs", "Captures", "CaptureSegments", "AutomationReports", "Diagnostics"]
        let fm = FileManager.default
        var removed = 0
        for sub in subdirs where allowed.contains(sub) {
            let dir = rootDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { continue }
            for item in items {
                if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    if (try? fm.removeItem(at: item)) != nil { removed += 1 }
                }
            }
        }
        return removed
    }
}

// MARK: - Task 36: Crash Diagnostics & Structured Error Reporting

enum DiagnosticSeverity: String, Codable, Equatable {
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
    case critical = "CRIT"
}

struct DiagnosticEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    let timestamp: Date
    let severity: DiagnosticSeverity
    let subsystem: String
    let message: String
    let recoveryHint: String?
}

final class AppDiagnostics {
    static let maxEntries = 200
    static let maxBreadcrumbBytes = 65536

    private let folder: URL
    private let lock = NSLock()
    private var entries: [DiagnosticEntry] = []

    init(folder: URL) {
        self.folder = folder
    }

    var breadcrumbURL: URL { folder.appendingPathComponent("last-crash.txt") }

    func record(_ severity: DiagnosticSeverity, subsystem: String, message: String, hint: String? = nil) {
        let entry = DiagnosticEntry(
            timestamp: Date(),
            severity: severity,
            subsystem: String(subsystem.prefix(32)),
            message: String(message.prefix(512)),
            recoveryHint: hint.map { String($0.prefix(256)) }
        )
        lock.lock()
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
        lock.unlock()
    }

    func snapshot() -> [DiagnosticEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func writeCrashBreadcrumb(_ summary: String) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let payload = Data(String(summary.prefix(Self.maxBreadcrumbBytes)).utf8)
            try payload.write(to: breadcrumbURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: breadcrumbURL.path)
        } catch {
            // Never crash while recording a crash breadcrumb.
        }
    }

    func loadPriorCrashBreadcrumb() -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: breadcrumbURL.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size > 0, size <= Self.maxBreadcrumbBytes,
              let data = try? Data(contentsOf: breadcrumbURL) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    func clearCrashBreadcrumb() {
        try? FileManager.default.removeItem(at: breadcrumbURL)
    }

    func exportBundleJSON(appVersion: String) throws -> Data {
        struct BundleDoc: Codable {
            let exportedAt: Date
            let appVersion: String
            let priorCrash: String?
            let entries: [DiagnosticEntry]
        }
        let doc = BundleDoc(
            exportedAt: Date(),
            appVersion: appVersion,
            priorCrash: loadPriorCrashBreadcrumb(),
            entries: snapshot()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc)
    }
}
