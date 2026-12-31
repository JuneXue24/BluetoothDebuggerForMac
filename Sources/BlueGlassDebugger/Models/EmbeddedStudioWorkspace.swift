import Foundation

// MARK: - Task 13: SmartLock Protocol Profile (Honest Schema, No Fabricated Firmware Commands)

struct SmartLockTelemetryBinding: Codable, Equatable, Identifiable {
    var id = UUID()
    var label: String
    var jsonPath: String
    var unit: String
    var readOnly: Bool = true
}

struct SmartLockProfile: Codable, Equatable {
    var version = 1
    var profileName = "SmartLock 参考调试配置（仅模板，未假定固件指令）"
    var target: STM32Target = .f401re
    var blePresetName = "Ai-Thinker Combo"
    var mqttBrokerPlaceholder = "127.0.0.1"
    var mqttPort = 8883
    var mqttUseTLS = true
    var mqttStatusTopic = ""   // User MUST enter actual verified topic
    var mqttCommandTopic = ""  // User MUST enter actual verified topic
    var receiveOnlyMode = true
    var blockDangerousAutomation = true
    var dangerousKeywords: [String] = ["UNLOCK", "OPEN_LOCK", "ERASE", "FLASH_WRITE", "FORMAT", "FACTORY_RESET", "ENROLL", "DELETE_USER"]
    var telemetryBindings: [SmartLockTelemetryBinding] = [
        SmartLockTelemetryBinding(label: "电池电量（参考路径）", jsonPath: "$.battery", unit: "%"),
        SmartLockTelemetryBinding(label: "状态码（参考路径）", jsonPath: "$.state", unit: "code"),
        SmartLockTelemetryBinding(label: "温度/传感器（参考路径）", jsonPath: "$.sensor", unit: "raw")
    ]
    var moduleFramePreset = "通用二进制帧（须按指纹/RFID 模块手册填写帧头/长度/校验）"
    var firmwareVerified = false
    var verificationNote = "未包含任何虚构的门锁开锁、录入或 Flash 擦写指令；实机连接前请核对真实固件协议文档。"

    var valid: Bool {
        version == 1 &&
        !profileName.isEmpty && profileName.utf8.count <= 128 &&
        (1...65535).contains(mqttPort) &&
        telemetryBindings.count <= 16 &&
        dangerousKeywords.count <= 32
    }
}

// MARK: - Task 14: W25Q64 JEDEC Standard Spec & Bounded Resource Transfer Container

enum W25Q64Spec {
    // Public Winbond W25Q64FV/JV JEDEC standard datasheet parameters (no proprietary board partition map assumed).
    static let capacityBytes: UInt32 = 8 * 1024 * 1024   // 64 Mbit = 8 MiB
    static let pageSize: UInt32 = 256
    static let sectorSize: UInt32 = 4096                 // 4 KiB minimum erase sector
    static let block32KSize: UInt32 = 32 * 1024
    static let block64KSize: UInt32 = 64 * 1024
    static let jedecManufacturerID: UInt8 = 0xEF
    static let jedecMemoryType: UInt8 = 0x40
    static let jedecCapacityID: UInt8 = 0x17
    static let referenceOpcodes: [(code: String, name: String, note: String)] = [
        ("0x9F", "Read JEDEC ID", "标准只读识别命令 (返回 EF 40 17)"),
        ("0x05", "Read Status Register-1", "只读 BUSY/WEL 状态"),
        ("0x03", "Read Data", "标准低速读（仅作固件对照，上位机不直接操作 SPI）"),
        ("0x0B", "Fast Read", "高速读（含 1 dummy byte）")
    ]
}

struct W25Q64ResourceChunk: Equatable {
    let chunkIndex: UInt16
    let totalChunks: UInt16
    let targetOffset: UInt32
    let payload: Data
    let wireFrame: [UInt8]
}

struct W25Q64ResourcePackage: Equatable {
    static let magic: [UInt8] = [0x57, 0x32, 0x35, 0x52] // "W25R"
    static let maxChunkPayload = 1024

    let name: String
    let targetOffset: UInt32
    let totalBytes: UInt32
    let crc32: UInt32
    let sectorAligned: Bool
    let chunks: [W25Q64ResourceChunk]

    /// Packages a user-provided binary resource into bounded reference transfer envelopes.
    /// Does NOT issue Flash erase/program commands or assume any board partition table.
    static func build(name: String, data: Data, targetOffset: UInt32, chunkSize: Int = 512) throws -> Self {
        guard !name.isEmpty, name.utf8.count <= 128 else { throw EmbeddedError.invalid("资源名称无效") }
        guard !data.isEmpty, data.count <= Int(W25Q64Spec.capacityBytes) else {
            throw EmbeddedError.invalid("资源大小须在 1 B ～ 8 MiB (W25Q64 容量) 之间")
        }
        guard UInt64(targetOffset) + UInt64(data.count) <= UInt64(W25Q64Spec.capacityBytes) else {
            throw EmbeddedError.invalid("目标偏移 + 资源长度超出 W25Q64 8 MiB 地址空间")
        }
        let step = max(64, min(maxChunkPayload, chunkSize))
        let totalChunksInt = (data.count + step - 1) / step
        guard totalChunksInt <= Int(UInt16.max) else { throw EmbeddedError.invalid("分片数量超限") }

        let totalCRC = AnalysisCRC.ieee32.checksum([UInt8](data))
        var built: [W25Q64ResourceChunk] = []
        built.reserveCapacity(totalChunksInt)

        for idx in 0..<totalChunksInt {
            let lo = idx * step
            let hi = min(data.count, lo + step)
            let slice = data[lo..<hi]
            let chunkOffset = targetOffset + UInt32(lo)
            // Envelope payload: "W25R"(4) + chunkIndex(LE16) + totalChunks(LE16) + offset(LE32) + totalCRC32(LE32) + data
            var body = Self.magic
            func put16(_ v: UInt16) { body.append(UInt8(v & 0xFF)); body.append(UInt8(v >> 8)) }
            func put32(_ v: UInt32) { for s in 0..<4 { body.append(UInt8((v >> (8 * s)) & 0xFF)) } }
            put16(UInt16(idx))
            put16(UInt16(totalChunksInt))
            put32(chunkOffset)
            put32(totalCRC)
            body.append(contentsOf: slice)
            guard let wire = EmbeddedCode.frame(body) else {
                throw EmbeddedError.invalid("W25Q64 分片封装超出参考帧上限")
            }
            built.append(W25Q64ResourceChunk(
                chunkIndex: UInt16(idx),
                totalChunks: UInt16(totalChunksInt),
                targetOffset: chunkOffset,
                payload: Data(slice),
                wireFrame: wire
            ))
        }
        return Self(
            name: name,
            targetOffset: targetOffset,
            totalBytes: UInt32(data.count),
            crc32: totalCRC,
            sectorAligned: targetOffset % W25Q64Spec.sectorSize == 0,
            chunks: built
        )
    }

    /// Reassemble and verify CRC32 from received W25R wire frames.
    static func verifyAndReassemble(_ wireFrames: [[UInt8]]) throws -> (offset: UInt32, data: Data, crc32: UInt32) {
        guard !wireFrames.isEmpty else { throw EmbeddedError.invalid("无 W25Q64 分片数据") }
        var parser = BinaryFrameParser(config: EmbeddedCode.config())
        var decoded: [(idx: UInt16, total: UInt16, offset: UInt32, crc: UInt32, data: Data)] = []
        for frame in wireFrames {
            let parsed = parser.feed(Data(frame))
            guard parsed.count == 1, parsed[0].valid else { throw EmbeddedError.invalid("参考帧校验失败") }
            let body = Array(parsed[0].bytes.dropFirst(4).dropLast(2))
            guard body.count >= 16, Array(body.prefix(4)) == Self.magic,
                  let idx = ProtocolNumber.unsigned(body, offset: 4, width: 2, order: .little),
                  let total = ProtocolNumber.unsigned(body, offset: 6, width: 2, order: .little),
                  let offset = ProtocolNumber.unsigned(body, offset: 8, width: 4, order: .little),
                  let crc = ProtocolNumber.unsigned(body, offset: 12, width: 4, order: .little) else {
                throw EmbeddedError.invalid("W25R 头部格式无效")
            }
            decoded.append((UInt16(idx), UInt16(total), UInt32(offset), UInt32(crc), Data(body.dropFirst(16))))
        }
        decoded.sort { $0.idx < $1.idx }
        let expectedTotal = Int(decoded[0].total)
        let expectedCRC = decoded[0].crc
        let baseOffset = decoded[0].offset
        guard decoded.count == expectedTotal,
              decoded.allSatisfy({ Int($0.total) == expectedTotal && $0.crc == expectedCRC }) else {
            throw EmbeddedError.invalid("W25Q64 分片数量或总校验不一致")
        }
        var out = Data()
        var cursor = baseOffset
        for (i, item) in decoded.enumerated() {
            guard Int(item.idx) == i, item.offset == cursor else {
                throw EmbeddedError.invalid("W25Q64 分片序号或偏移不连续")
            }
            out.append(item.data)
            cursor += UInt32(item.data.count)
        }
        guard AnalysisCRC.ieee32.checksum([UInt8](out)) == expectedCRC else {
            throw EmbeddedError.invalid("W25Q64 重组数据 CRC32 校验失败")
        }
        return (baseOffset, out, expectedCRC)
    }
}

// MARK: - Tasks 15 & 16: External Interface / Resource Format Read-Only Verifier

enum ExternalVerificationStatus: String, Codable, Equatable {
    case unverified = "未核验（缺少外部项目源码或正式规范）"
    case inspectedReadOnly = "已只读检查本地样本（需人工确认协议细节）"
}

struct ExternalInterfaceAudit: Codable, Equatable {
    let projectLabel: String
    let status: ExternalVerificationStatus
    let inspectedPath: String?
    let findings: [String]
    let disclaimer: String

    static let stm32f407StudioDefault = ExternalInterfaceAudit(
        projectLabel: "STM32F407 Studio 外部接口",
        status: .unverified,
        inspectedPath: nil,
        findings: [
            "当前仓库及本机未提供 STM32F407 Studio 源码或公开接口规范。",
            "严禁虚构专属 HTTP/RPC/串口命令；当前仅支持通过通用 TCP/串口手动接入或选择本地项目目录执行只读结构检查。"
        ],
        disclaimer: "在用户提供实际外部接口文档或源码并完成联调前，此项保持未核验状态。"
    )

    static let stm32f401UIDefault = ExternalInterfaceAudit(
        projectLabel: "STM32F401-UI 资源格式",
        status: .unverified,
        inspectedPath: nil,
        findings: [
            "当前仓库及本机未提供 STM32F401-UI 资源规范或样本文件。",
            "严禁虚构图片/字库/表头格式；可选择本地资源文件或目录执行只读魔数/长度/扩展名检查。"
        ],
        disclaimer: "在用户提供实际资源格式规范或真实资源样本前，此项保持未核验状态。"
    )

    /// Read-only inspection of a user-provided local directory or resource file.
    static func inspectLocal(_ url: URL, projectLabel: String) throws -> ExternalInterfaceAudit {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let vals = try resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        var findings: [String] = []
        if vals.isDirectory == true {
            let scan = try EmbeddedProjectScan.scan(resolved)
            findings.append("只读目录扫描：\(scan.files.count) 个相关文件，识别特征：\(scan.kinds.isEmpty ? "无" : scan.kinds.joined(separator: ", "))")
            findings.append("MCU 候选：\(scan.targets.isEmpty ? "未识别" : scan.targets.map(\.rawValue).joined(separator: ", "))")
            if let firstCfg = scan.config.first { findings.append("配置摘要：\(firstCfg)") }
        } else if vals.isRegularFile == true {
            let data = try EmbeddedProjectScan.readBounded(resolved, max: 4 * 1024 * 1024)
            let magic = data.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
            findings.append("文件大小：\(data.count) B，扩展名：.\(resolved.pathExtension)")
            findings.append("前 16 字节十六进制：\(magic)")
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                findings.append("JSON 顶层键：\(obj.keys.sorted().prefix(16).joined(separator: ", "))")
            }
        } else {
            throw EmbeddedError.invalid("仅支持普通文件或目录的只读检查")
        }
        return ExternalInterfaceAudit(
            projectLabel: projectLabel,
            status: .inspectedReadOnly,
            inspectedPath: resolved.path,
            findings: findings,
            disclaimer: "仅报告真实读取到的文件结构与前导字节，不推演未声明的私有协议。"
        )
    }
}

// MARK: - Task 17: Renode Integration & Error Diagnostics

struct RenodeConfig: Codable, Equatable {
    var host: String = "127.0.0.1"
    var port: Int = 12345
    var terminalName: String = "bgTerminal"
    var uartSymbol: String = "sysbus.usart1"
    var emitPTY: Bool = false

    static let allowedHosts: Set<String> = ["127.0.0.1", "::1", "localhost"]

    var valid: Bool {
        Self.allowedHosts.contains(host) &&
        (1024...65535).contains(port) &&
        !terminalName.isEmpty && terminalName.utf8.count <= 32 &&
        terminalName.unicodeScalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) || $0.value == 95 } &&
        !uartSymbol.isEmpty && uartSymbol.utf8.count <= 64 &&
        uartSymbol.unicodeScalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) || $0.value == 95 || $0.value == 46 }
    }

    var monitorCreateCommand: String? {
        guard valid else { return nil }
        return "emulation CreateServerSocketTerminal \(port) \"\(terminalName)\" \(emitPTY ? "true" : "false")"
    }

    var monitorConnectCommand: String? {
        guard valid else { return nil }
        return "connector Connect \(uartSymbol) \(terminalName)"
    }

    var rescSnippet: String? {
        guard let create = monitorCreateCommand, let connect = monitorConnectCommand else { return nil }
        return """
        # Renode Socket UART 参考命令（需先在 Renode 中加载对应 .repl 平台并核对 UART 节点名）
        \(create)
        \(connect)
        """
    }

    static func detectLocalBinary() -> String? {
        let candidates = [
            "/opt/homebrew/bin/renode",
            "/usr/local/bin/renode",
            "/Applications/Renode.app/Contents/MacOS/macos_run.command"
        ]
        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    static func diagnoseError(_ rawError: String, endpoint: RenodeConfig) -> String {
        let lower = rawError.lowercased()
        if !endpoint.valid {
            return "Renode 端点配置无效：仅允许本机回环地址 (127.0.0.1 / ::1 / localhost) 与 1024–65535 端口。"
        }
        if lower.contains("refused") || lower.contains("econnrefused") || lower.contains("61") {
            return "本机 \(endpoint.host):\(endpoint.port) 拒绝连接：请确认 Renode 已启动并已执行 CreateServerSocketTerminal \(endpoint.port)。"
        }
        if lower.contains("reset") || lower.contains("eof") || lower.contains("远端关闭") {
            return "Renode Socket 终端已关闭：仿真可能已暂停、退出或已由其他客户端占用。"
        }
        if lower.contains("timeout") || lower.contains("超时") {
            return "Renode 连接超时：请检查仿真脚本是否已启动且未阻塞在交互提示符。"
        }
        return "Renode 连接异常：\(rawError)（本应用不会自动重启仿真或自动重连）。"
    }
}

// MARK: - Task 7: Persistent Independent Embedded Studio Project Store

struct EmbeddedStudioProject: Codable, Equatable, Identifiable {
    var version = 1
    var id = UUID()
    var name = "STM32 Embedded Project"
    var target: STM32Target = .f401re
    var rootPath: String? = nil
    var selectedUSART: String = "USART1"
    var selectedPinOptionID: String? = nil
    var baudRate: Int = 115200
    var firmwarePath: String? = nil
    var firmwareVersion: String = ""
    var firmwareSHA256: String? = nil
    var provenance: String = "offline"
    var toolchainPath: String = ""
    var renode: RenodeConfig = RenodeConfig()
    var captureChannels: [AnalysisChannel] = []
    var smartLock: SmartLockProfile = SmartLockProfile()
    var w25q64Offset: UInt32 = 0
    var notes: String = ""
    var updatedAt: Date = Date()

    var valid: Bool {
        version == 1 &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 128 &&
        target.usarts.contains(selectedUSART) &&
        (1200...4_500_000).contains(baudRate) &&
        ["offline", "simulation", "hardware"].contains(provenance) &&
        firmwareVersion.utf8.count <= 128 &&
        toolchainPath.utf8.count <= 4096 &&
        notes.utf8.count <= 8192 &&
        renode.valid &&
        captureChannels.count <= 8 &&
        Set(captureChannels.map(\.id)).count == captureChannels.count &&
        smartLock.valid &&
        w25q64Offset < W25Q64Spec.capacityBytes &&
        (firmwareSHA256.map { $0.count == 64 && $0.allSatisfy { $0.isASCII && $0.isHexDigit } } ?? true)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 1024 * 1024 else { throw EmbeddedError.invalid("嵌入式工程文件过大 (>1 MiB)") }
        let p = try JSONDecoder().decode(Self.self, from: data)
        guard p.valid else { throw EmbeddedError.invalid("嵌入式工程参数校验失败") }
        return p
    }
}

struct EmbeddedProjectStore {
    let folder: URL
    static let maxProjects = 64
    static let maxFileBytes = 1024 * 1024
    static let maxTotalBytes = 8 * 1024 * 1024

    func save(_ project: EmbeddedStudioProject) throws {
        guard project.valid else { throw EmbeddedError.invalid("嵌入式工程无效，拒绝保存") }
        var stamped = project
        stamped.updatedAt = Date()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(stamped)
        guard data.count <= Self.maxFileBytes else { throw EmbeddedError.invalid("单个嵌入式工程超出 1 MiB 上限") }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appendingPathComponent(stamped.id.uuidString + ".bgemb.json")
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        prune()
    }

    func loadAll() -> [EmbeddedStudioProject] {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".bgemb.json") }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        var total = 0
        var out: [EmbeddedStudioProject] = []
        for f in files.prefix(Self.maxProjects) {
            guard let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= Self.maxFileBytes,
                  size <= Self.maxTotalBytes - total,
                  let data = try? Data(contentsOf: f),
                  let project = try? EmbeddedStudioProject.decode(data) else { continue }
            total += size
            out.append(project)
        }
        return out
    }

    func delete(id: UUID) {
        let url = folder.appendingPathComponent(id.uuidString + ".bgemb.json")
        try? FileManager.default.removeItem(at: url)
    }

    private func prune() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".bgemb.json") }
            .sorted { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        var bytes = 0
        for (i, f) in files.enumerated() {
            let sz = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Self.maxFileBytes
            if i >= Self.maxProjects || sz > Self.maxTotalBytes - bytes {
                try? fm.removeItem(at: f)
            } else {
                bytes += sz
            }
        }
    }
}
