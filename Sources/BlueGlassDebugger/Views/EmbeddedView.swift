import SwiftUI
import AppKit
import CryptoKit

struct EmbeddedView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("embedded.inspectorVisible") private var showInspector = true
    @SceneStorage("embedded.navWidth") private var navWidth = 205.0

    @State private var project = EmbeddedStudioProject()
    @State private var scan: EmbeddedProjectScan?
    @State private var firmware: FirmwareInfo?
    @State private var selection = "项目概览"
    @State private var codeKind = "protocol"
    @State private var codePreview = ""
    @State private var busy = false
    @State private var notice = ""
    @State private var w25Package: W25Q64ResourcePackage?
    @State private var w25OffsetHex = "000000"
    @State private var studio407Audit = ExternalInterfaceAudit.stm32f407StudioDefault
    @State private var ui401Audit = ExternalInterfaceAudit.stm32f401UIDefault
    @State private var selectedDMARequests = Set<String>(["USART1_TX", "USART1_RX"])
    @State private var renodeBinaryPath: String? = nil

    private let pages = ["项目概览", "外设与 DMA", "固件信息", "参考驱动生成", "SmartLock / W25Q64", "Renode 与第三方核验", "证据关联"]

    private var usartDescriptors: [STM32USARTDescriptor] { STM32HardwareDB.usarts(for: project.target) }
    private var activeUSART: STM32USARTDescriptor? { STM32HardwareDB.usartDescriptor(target: project.target, name: project.selectedUSART) }
    private var allDMAs: [STM32DMAMapping] { STM32HardwareDB.allDMAMappings(for: project.target) }
    private var activeDMAConflicts: [STM32DMAConflict] {
        let chosen = allDMAs.filter { !$0.alternate && selectedDMARequests.contains($0.request) }
        return STM32HardwareDB.detectDMAConflicts(chosen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("STM32 Embedded Studio").font(.title2.bold())
                    Text("只读工程检查 · F401RE / F407VG 严格硬件隔离 · 不执行外部构建或自动烧录")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("保存工程") { saveCurrentProject() }.actionStyle()
                Button("导入工程目录（只读）") { chooseProjectDirectory() }.actionStyle(prominent: true).disabled(busy)
                Button("检查固件") { chooseFirmware() }.actionStyle().disabled(busy)
            }.glassGroup()

            HSplitView {
                navigatorSidebar
                    .frame(minWidth: 180, idealWidth: navWidth, maxWidth: 300)
                    .background(GeometryReader { p in
                        Color.clear.onChange(of: p.size.width) { _, w in
                            if w.isFinite && w >= 180 && w <= 300 { navWidth = w }
                        }
                    })

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch selection {
                        case "外设与 DMA": peripheralAndDMAPanel
                        case "固件信息": firmwarePanel
                        case "参考驱动生成": generatorPanel
                        case "SmartLock / W25Q64": smartLockAndW25Panel
                        case "Renode 与第三方核验": simulationAndExternalPanel
                        case "证据关联": evidencePanel
                        default: overviewPanel
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 400)
            }

            if !notice.isEmpty {
                Text(notice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(10)
        .inspector(isPresented: $showInspector) { chipInspector }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { openWindow(id: "embedded") } label: { Label("独立窗口", systemImage: "macwindow") }
                Button { showInspector.toggle() } label: { Label("芯片检查器", systemImage: "sidebar.trailing") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .onAppear {
            renodeBinaryPath = RenodeConfig.detectLocalBinary()
            if project.toolchainPath.isEmpty {
                project.toolchainPath = UserDefaults.standard.string(forKey: "embedded.toolchain.path") ?? ""
            }
            if let first = app.embeddedProjects.first, project.rootPath == nil && scan == nil {
                project = first
            }
        }
        .onChange(of: project.target) { _, newTarget in
            if !newTarget.usarts.contains(project.selectedUSART) {
                project.selectedUSART = "USART1"
            }
            project.selectedPinOptionID = STM32HardwareDB.usartDescriptor(target: newTarget, name: project.selectedUSART)?.pinOptions.first?.id
            project.smartLock.target = newTarget
            codePreview = ""
        }
        .onChange(of: project.selectedUSART) { _, newUSART in
            project.selectedPinOptionID = STM32HardwareDB.usartDescriptor(target: project.target, name: newUSART)?.pinOptions.first?.id
            codePreview = ""
        }
    }

    // MARK: - Xcode-Style Navigator

    private var navigatorSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("工程工作区").font(.headline)
                Spacer()
                Button {
                    project = EmbeddedStudioProject(name: "STM32 工程 \(app.embeddedProjects.count + 1)")
                    scan = nil; firmware = nil; codePreview = ""; notice = "已新建空白嵌入式工程"
                } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
                .accessibilityLabel("新建嵌入式工程")
            }

            if !app.embeddedProjects.isEmpty {
                Picker("已保存工程", selection: Binding(
                    get: { project.id },
                    set: { id in if let found = app.embeddedProjects.first(where: { $0.id == id }) { project = found; codePreview = ""; notice = "已切换工程：\(found.name)" } }
                )) {
                    if !app.embeddedProjects.contains(where: { $0.id == project.id }) {
                        Text(project.name + "（未保存）").tag(project.id)
                    }
                    ForEach(app.embeddedProjects) { p in
                        Text(p.name).tag(p.id)
                    }
                }
                .labelsHidden()
            }

            List(selection: Binding<String?>(get: { selection }, set: { if let v = $0 { selection = v } })) {
                ForEach(pages, id: \.self) { page in
                    Text(page).tag(page)
                }
            }
            .listStyle(.sidebar)

            HStack(spacing: 6) {
                Button("导入 .bgemb") { importProjectFile() }.controlSize(.small)
                Button("导出") { exportProjectFile() }.controlSize(.small)
                if app.embeddedProjects.contains(where: { $0.id == project.id }) {
                    Button(role: .destructive) {
                        app.deleteEmbeddedProject(id: project.id)
                        notice = "已删除保存的嵌入式工程"
                    } label: { Image(systemName: "trash") }
                    .controlSize(.small)
                    .accessibilityLabel("删除当前工程")
                }
            }

            if busy { ProgressView().controlSize(.small).accessibilityLabel("正在只读扫描工程") }
        }
        .padding(8)
    }

    // MARK: - 1. Overview

    private var overviewPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("项目概览").font(.headline)
            Form {
                TextField("工程名称", text: $project.name)
                Picker("目标 MCU", selection: $project.target) {
                    ForEach(STM32Target.allCases) { Text($0.rawValue).tag($0) }
                }
                TextField("本地工具链路径（仅记录，不执行）", text: $project.toolchainPath)
                TextField("工程备注", text: $project.notes, axis: .vertical).lineLimit(2...4)
            }.formStyle(.grouped)

            HStack {
                Button("保存工具链路径") {
                    UserDefaults.standard.set(String(project.toolchainPath.prefix(4096)), forKey: "embedded.toolchain.path")
                    notice = "工具链路径已保存（仅记录，不执行编译）"
                }.disabled(project.toolchainPath.isEmpty)
                Button("保存当前嵌入式工程") { saveCurrentProject() }.actionStyle(prominent: true)
            }

            if let scan {
                VStack(alignment: .leading, spacing: 6) {
                    Text("只读扫描结果：\(project.rootPath ?? "")").font(.subheadline.bold()).textSelection(.enabled)
                    Text("框架候选：" + (scan.kinds.isEmpty ? "未识别" : scan.kinds.joined(separator: " · "))).font(.callout)
                    Text("MCU 候选：" + (scan.targets.isEmpty ? "未确认，须人工选择" : scan.targets.map(\.rawValue).joined(separator: ", "))).font(.caption)
                    Text("\(scan.files.count) 个相关文件\(scan.truncated ? "（已达扫描上限）" : "")").font(.caption).foregroundStyle(.secondary)
                    DisclosureGroup("工程配置字段 (\(scan.config.count))") {
                        ForEach(Array(scan.config.enumerated()), id: \.offset) { _, row in
                            Text(row).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    DisclosureGroup("源码与产物清单 (\(scan.files.count))") {
                        ForEach(scan.files, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
                    }
                }.padding(10).panel(cornerRadius: 12)
            } else {
                ContentUnavailableView("尚未只读扫描目录", systemImage: "folder", description: Text("点击顶部「导入工程目录（只读）」识别 Keil uvprojx / CubeIDE .ioc / CMSIS / SPL 结构。"))
            }
        }
    }

    // MARK: - 2. F401/F407 Peripherals & DMA Database

    private var peripheralAndDMAPanel: some View {
        let limits = STM32HardwareDB.clockLimits(for: project.target)
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(project.target.rawValue) 外设资源与 DMA 映射数据库").font(.headline)
            Text("参考手册：\(project.target.reference) · 封装 \(limits.packageName) · SYSCLK ≤ \(limits.sysclkMaxMHz) MHz · APB1 ≤ \(limits.apb1MaxMHz) MHz · APB2 ≤ \(limits.apb2MaxMHz) MHz")
                .font(.caption).foregroundStyle(.secondary)

            if project.target == .f407vg {
                GlassBadge(text: "注意：F407 64 KiB CCM (0x10000000–0x1000FFFF) 不可用于 DMA 缓冲", color: .orange, icon: "exclamationmark.triangle")
            } else {
                GlassBadge(text: "F401RET6 无 CCM / 无 USART3 / UART4 / UART5 / CAN / DAC / ETH / FSMC", color: .blue, icon: "info.circle")
            }

            Text("USART / UART 引脚复用与 DMA 映射").font(.subheadline.bold())
            ForEach(usartDescriptors) { u in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(u.id).font(.headline)
                        GlassBadge(text: "\(u.bus) ≤ \(u.maxBusMHz) MHz", color: u.bus == "APB2" ? .teal : .blue)
                        Spacer()
                        Text(u.irqName).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    ForEach(u.pinOptions) { pin in
                        Text("• \(pin.label) — \(pin.note)").font(.caption)
                    }
                    Text("TX DMA: " + u.txDMA.map(\.summary).joined(separator: " | ")).font(.caption.monospaced())
                    Text("RX DMA: " + u.rxDMA.map(\.summary).joined(separator: " | ")).font(.caption.monospaced())
                }.padding(10).panel(cornerRadius: 10)
            }

            Divider()
            Text("DMA Stream 冲突检测器（勾选计划同时启用的默认请求）").font(.subheadline.bold())
            let uniqueRequests = Array(Set(allDMAs.filter { !$0.alternate }.map(\.request))).sorted()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(uniqueRequests, id: \.self) { req in
                    Toggle(req, isOn: Binding(
                        get: { selectedDMARequests.contains(req) },
                        set: { if $0 { selectedDMARequests.insert(req) } else { selectedDMARequests.remove(req) } }
                    )).toggleStyle(.checkbox).font(.caption.monospaced())
                }
            }
            if activeDMAConflicts.isEmpty {
                GlassBadge(text: "当前勾选组合无默认 DMA Stream 冲突", color: .green, icon: "checkmark.circle")
            } else {
                ForEach(activeDMAConflicts) { conflict in
                    GlassBadge(text: conflict.description, color: .red, icon: "xmark.octagon")
                }
            }
        }
    }

    // MARK: - 3. Firmware Info

    private var firmwarePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("固件只读分析 (ELF / AXF / HEX / BIN)").font(.headline)
            if let f = firmware {
                VStack(alignment: .leading, spacing: 6) {
                    InspectorMetricRow(label: "格式", value: f.format, monospaced: false)
                    InspectorMetricRow(label: "文件大小", value: "\(f.size) B")
                    InspectorMetricRow(label: "数据字节", value: "\(f.dataBytes) B")
                    InspectorMetricRow(label: "开始地址", value: address(f.start))
                    InspectorMetricRow(label: "结束地址（不含）", value: address(f.endExclusive))
                    InspectorMetricRow(label: "入口地址", value: address(f.entry))
                    Text(f.notes).font(.caption).foregroundStyle(.secondary)
                    if let sha = project.firmwareSHA256 {
                        Text("SHA-256: " + sha).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }.padding(12).panel(cornerRadius: 12)
            } else {
                ContentUnavailableView("未选择固件文件", systemImage: "doc.badge.gearshape", description: Text("点击顶部「检查固件」选择 ARM ELF32 LE、Intel HEX 或 BIN 文件。"))
            }
        }
    }

    // MARK: - 4. Reference Code Generation (C99 / SPL USART / SPL DMA / FreeRTOS)

    private var generatorPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("STM32 参考驱动与协议代码生成").font(.headline)
            HStack {
                Picker("USART/UART", selection: $project.selectedUSART) {
                    ForEach(project.target.usarts, id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 180)
                if let u = activeUSART {
                    Picker("引脚复用", selection: Binding(
                        get: { project.selectedPinOptionID ?? u.pinOptions.first?.id ?? "" },
                        set: { project.selectedPinOptionID = $0; codePreview = "" }
                    )) {
                        ForEach(u.pinOptions) { Text($0.label).tag($0.id) }
                    }
                }
                TextField("波特率", value: $project.baudRate, format: .number).textFieldStyle(.roundedBorder).frame(width: 100)
            }

            Picker("生成模板", selection: $codeKind) {
                Text("bg_embedded.h (C99 协议)").tag("protocol")
                Text("USART SPL 参考驱动").tag("usart")
                Text("DMA SPL 收发参考驱动").tag("dma")
                Text("FreeRTOS 通信任务模板").tag("rtos")
                Text("板级接入清单").tag("guide")
            }.pickerStyle(.segmented)

            HStack {
                Button("生成预览") { generateSelectedCode() }.actionStyle(prominent: true)
                Button("导出当前文件") { exportGeneratedCode() }.actionStyle()
                Button("复制代码") {
                    if codePreview.isEmpty { generateSelectedCode() }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(codePreview, forType: .string)
                    notice = "已复制生成代码至剪贴板"
                }
            }.glassGroup()

            Text("生成代码为参考驱动与协议模板：请结合真实工程的时钟树 (HSE/PLL)、原理图引脚复用、NVIC 优先级与 FreeRTOSConfig.h 复核后再编译烧录。")
                .font(.caption).foregroundStyle(.secondary)

            ScrollView {
                Text(codePreview.isEmpty ? "点击「生成预览」查看对应目标型号 (\(project.target.rawValue) / \(project.selectedUSART)) 的参考源码。" : codePreview)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(minHeight: 280)
            .panel(cornerRadius: 10)
        }
    }

    // MARK: - 5. SmartLock Profile & W25Q64 Resource Container

    private var smartLockAndW25Panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SmartLock 专用协议配置（安全互锁 · 不虚构指令）").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                Text(project.smartLock.verificationNote).font(.caption).foregroundStyle(.orange)
                Toggle("只读遥测模式（禁止由此模板发起写入）", isOn: $project.smartLock.receiveOnlyMode)
                Toggle("启用自动化高危关键词拦截（UNLOCK / ERASE / FLASH 等）", isOn: $project.smartLock.blockDangerousAutomation)
                TextField("MQTT 状态 Topic（留空，须按真实固件填写）", text: $project.smartLock.mqttStatusTopic).textFieldStyle(.roundedBorder)
                TextField("MQTT 指令 Topic（留空，须按真实固件填写）", text: $project.smartLock.mqttCommandTopic).textFieldStyle(.roundedBorder)
                Text("参考只读 NDJSON 路径（需与真实固件字段一致）：").font(.caption.bold())
                ForEach(project.smartLock.telemetryBindings) { b in
                    Text("• \(b.label)：\(b.jsonPath) (\(b.unit))").font(.caption.monospaced())
                }
                HStack {
                    Button("前往通用通信（BLE/MQTT）") { app.selectedTab = .universal }.actionStyle()
                    Button("前往自动化测试") { app.selectedTab = .automation }.actionStyle()
                    Button("前往只读数据分析") { app.selectedTab = .analysis }.actionStyle()
                }
            }.padding(10).panel(cornerRadius: 12)

            Divider()
            Text("W25Q64 资源接口与分片传输容器（JEDEC 8 MiB / 4 KiB 扇区）").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                Text("标准参数：容量 8 MiB (0x000000–0x7FFFFF)，Page 256 B，Sector 4 KiB，JEDEC ID 0xEF 0x40 0x17。仅构建参考传输分片容器 (W25R + CRC32)，不假定分区表或发送裸擦写指令。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("目标偏移 (HEX): 0x")
                    TextField("000000", text: $w25OffsetHex).textFieldStyle(.roundedBorder).frame(width: 110).font(.body.monospaced())
                    Button("选择资源文件打包校验") { buildW25Package() }.actionStyle(prominent: true)
                }
                if let pkg = w25Package {
                    InspectorMetricRow(label: "资源名", value: pkg.name, monospaced: false)
                    InspectorMetricRow(label: "目标偏移", value: String(format: "0x%06X", pkg.targetOffset))
                    InspectorMetricRow(label: "扇区对齐 (4 KiB)", value: pkg.sectorAligned ? "已对齐" : "未对齐（提醒：多数固件擦除需 4 KiB 对齐）", monospaced: false)
                    InspectorMetricRow(label: "总大小 / 分片", value: "\(pkg.totalBytes) B / \(pkg.chunks.count) 片")
                    InspectorMetricRow(label: "总 CRC32", value: String(format: "0x%08X", pkg.crc32))
                }
            }.padding(10).panel(cornerRadius: 12)
        }
    }

    // MARK: - 6. Renode & Third-Party Verification (Tasks 15, 16, 17)

    private var simulationAndExternalPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renode 仿真接入与异常诊断").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("本机 Renode 状态：")
                    if let path = renodeBinaryPath {
                        GlassBadge(text: "已检测到：\(path)", color: .green, icon: "checkmark.circle")
                    } else {
                        GlassBadge(text: "未在本机检测到 renode 可执行文件（不自动启动）", color: .orange, icon: "exclamationmark.triangle")
                    }
                }.font(.caption)

                HStack {
                    Picker("回环主机", selection: $project.renode.host) {
                        Text("127.0.0.1").tag("127.0.0.1")
                        Text("::1").tag("::1")
                        Text("localhost").tag("localhost")
                    }.frame(width: 180)
                    TextField("端口", value: $project.renode.port, format: .number).textFieldStyle(.roundedBorder).frame(width: 90)
                    TextField("UART 节点", text: $project.renode.uartSymbol).textFieldStyle(.roundedBorder).frame(width: 160)
                }

                Text(project.renode.rescSnippet ?? "端点配置无效（仅允许回环地址和 1024–65535 端口）")
                    .font(.caption.monospaced()).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading).panel(cornerRadius: 8)

                HStack {
                    Button("复制 .resc 命令") {
                        if let s = project.renode.rescSnippet {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(s, forType: .string)
                            notice = "已复制 Renode Socket UART 命令"
                        }
                    }.disabled(!project.renode.valid)

                    Button("准备本机 Renode TCP 配置") {
                        var c = UniversalConfig()
                        c.kind = .tcpClient
                        c.host = project.renode.host
                        c.port = project.renode.port
                        c.name = "Renode UART（用户标注）"
                        c.simulationSource = "renode"
                        app.pendingUniversalConfig = c
                        app.selectedTab = .universal
                    }.actionStyle(prominent: true).disabled(!project.renode.valid)
                }
                Link("Renode 官方 UART 集成文档", destination: URL(string: "https://renode.readthedocs.io/en/latest/host-integration/uart.html")!)
            }.padding(10).panel(cornerRadius: 12)

            Divider()
            Text("第三方外部接口核验（诚实披露，严禁虚构）").font(.headline)
            auditCard(audit: studio407Audit) { inspectExternal(label: "STM32F407 Studio 外部接口") { studio407Audit = $0 } }
            auditCard(audit: ui401Audit) { inspectExternal(label: "STM32F401-UI 资源格式") { ui401Audit = $0 } }
        }
    }

    private func auditCard(audit: ExternalInterfaceAudit, onInspect: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(audit.projectLabel).font(.subheadline.bold())
                Spacer()
                GlassBadge(text: audit.status.rawValue, color: audit.status == .unverified ? .orange : .blue)
            }
            if let path = audit.inspectedPath {
                Text("检查路径：\(path)").font(.caption2.monospaced()).textSelection(.enabled)
            }
            ForEach(audit.findings, id: \.self) { line in
                Text("• " + line).font(.caption)
            }
            Text(audit.disclaimer).font(.caption2).foregroundStyle(.secondary)
            Button("选择本地目录或样本执行只读核验", action: onInspect).controlSize(.small)
        }.padding(10).panel(cornerRadius: 10)
    }

    // MARK: - 7. Evidence Correlation

    private var evidencePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("固件与测试证据关联").font(.headline)
            TextField("固件版本（手动录入）", text: $project.firmwareVersion).textFieldStyle(.roundedBorder)
            Picker("数据来源（人工标注）", selection: $project.provenance) {
                Text("离线").tag("offline")
                Text("仿真").tag("simulation")
                Text("真实硬件").tag("hardware")
            }.pickerStyle(.segmented)
            if let r = app.automationReport {
                Text("当前自动化任务：\(r.task.uuidString) · 关联波形通道 \(r.waveforms?.count ?? 0) 个").font(.caption).textSelection(.enabled)
            }
            Text("导出 manifest 关联当前报告任务、匹配采集 ID、波形统计与 Hann FFT 峰值预览；不会宣称已验证板上运行固件。").font(.caption).foregroundStyle(.secondary)
            Button("导出证据 manifest (JSON)") {
                do {
                    let r = app.automationReport
                    let c = app.captureSnapshot()
                    let m = EmbeddedArtifactManifest(
                        name: String(project.name.prefix(128)),
                        target: project.target,
                        source: project.provenance,
                        firmwareVersion: project.firmwareVersion,
                        firmwareSHA256: project.firmwareSHA256,
                        reportID: r?.task,
                        captureID: r != nil && c.automationTask == r?.task ? c.captureID : nil,
                        waveforms: r.map { EmbeddedWaveEvidence.summarize(c, task: $0.task) }
                    )
                    guard m.valid else { throw EmbeddedError.invalid("证据字段无效") }
                    try save(JSONEncoder().encode(m), name: "embedded-evidence.json")
                } catch { notice = error.localizedDescription }
            }.actionStyle(prominent: true)
        }
    }

    // MARK: - Unified Right Inspector

    private var chipInspector: some View {
        let limits = STM32HardwareDB.clockLimits(for: project.target)
        return StudioInspectorContainer(title: "芯片与工程检查器", subtitle: project.target.rawValue) {
            InspectorSectionHeader(title: "硬件规格", systemImage: "cpu")
            Picker("目标型号", selection: $project.target) {
                ForEach(STM32Target.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
            InspectorMetricRow(label: "封装", value: limits.packageName)
            InspectorMetricRow(label: "SYSCLK 上限", value: "\(limits.sysclkMaxMHz) MHz")
            InspectorMetricRow(label: "APB1 / APB2", value: "\(limits.apb1MaxMHz) / \(limits.apb2MaxMHz) MHz")
            InspectorMetricRow(label: "Flash", value: "\(project.target.flashKiB) KiB")
            InspectorMetricRow(label: "DMA SRAM", value: "\(limits.dmaAccessibleSRAMKiB) KiB")
            InspectorMetricRow(label: "CCM", value: "\(limits.ccmKiB) KiB")
            InspectorMetricRow(label: "参考手册", value: project.target.reference, monospaced: false)

            Divider()
            InspectorSectionHeader(title: "外设子集", systemImage: "rectangle.connected.to.line.below")
            Text(project.target.resources.joined(separator: " · "))
                .font(.caption).textSelection(.enabled)
            if let ccm = limits.ccmRangeHex {
                Text("CCM 警告：\(ccm)").font(.caption).foregroundStyle(.orange)
            }
            Text("请始终核对板级原理图与封装引脚定义。").font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - Actions

    private func address(_ value: UInt64?) -> String { value.map { String(format: "0x%08llX", $0) } ?? "未知" }

    private func saveCurrentProject() {
        do {
            try app.saveEmbeddedProject(project)
            notice = "嵌入式工程已保存：\(project.name)"
        } catch {
            notice = error.localizedDescription
        }
    }

    private func generateSelectedCode() {
        do {
            switch codeKind {
            case "usart": codePreview = try EmbeddedCode.usartSPLDriver(target: project.target, usart: project.selectedUSART, pinOptionID: project.selectedPinOptionID, baud: project.baudRate)
            case "dma": codePreview = try EmbeddedCode.dmaSPLDriver(target: project.target, usart: project.selectedUSART)
            case "rtos": codePreview = try EmbeddedCode.freeRTOSCommTemplate(target: project.target, usart: project.selectedUSART)
            case "guide": codePreview = try EmbeddedCode.boardGuide(target: project.target, usart: project.selectedUSART)
            default: codePreview = try EmbeddedCode.header(target: project.target, usart: project.selectedUSART)
            }
            notice = "已生成 \(project.target.rawValue) / \(project.selectedUSART) 参考模板"
        } catch {
            notice = error.localizedDescription
        }
    }

    private func exportGeneratedCode() {
        generateSelectedCode()
        guard !codePreview.isEmpty else { return }
        let fileName: String
        switch codeKind {
        case "usart": fileName = "bg_usart_spl_ref.h"
        case "dma": fileName = "bg_dma_spl_ref.h"
        case "rtos": fileName = "bg_freertos_comm_ref.h"
        case "guide": fileName = "board-integration.md"
        default: fileName = "bg_embedded.h"
        }
        do { try save(Data(codePreview.utf8), name: fileName) } catch { notice = error.localizedDescription }
    }

    private func buildW25Package() {
        guard let offset = UInt32(w25OffsetHex.trimmingCharacters(in: .whitespacesAndNewlines), radix: 16) else {
            notice = "目标偏移须为有效十六进制数"; return
        }
        let p = NSOpenPanel(); p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            let data = try EmbeddedProjectScan.readBounded(u, max: Int(W25Q64Spec.capacityBytes))
            let pkg = try W25Q64ResourcePackage.build(name: u.lastPathComponent, data: data, targetOffset: offset)
            w25Package = pkg
            project.w25q64Offset = offset
            notice = "W25Q64 参考传输容器已构建（\(pkg.chunks.count) 分片，CRC32 \(String(format: "0x%08X", pkg.crc32))）"
        } catch { notice = error.localizedDescription }
    }

    private func inspectExternal(label: String, apply: @escaping (ExternalInterfaceAudit) -> Void) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            let audit = try ExternalInterfaceAudit.inspectLocal(u, projectLabel: label)
            apply(audit)
            notice = "已完成 \(label) 本地只读检查"
        } catch { notice = error.localizedDescription }
    }

    private func chooseProjectDirectory() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let url = p.url else { return }
        busy = true
        Task {
            do {
                let result = try await Task.detached { try EmbeddedProjectScan.scan(url) }.value
                scan = result
                project.rootPath = url.path
                if project.name == "STM32 Embedded Project" { project.name = url.lastPathComponent }
                if result.targets.count == 1, let t = result.targets.first { project.target = t }
                selection = "项目概览"
                notice = "只读扫描完成"
            } catch { notice = error.localizedDescription }
            busy = false
        }
    }

    private func chooseFirmware() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        busy = true
        Task {
            do {
                let result = try await Task.detached {
                    let d = try EmbeddedProjectScan.readBounded(u, max: 16 * 1024 * 1024)
                    let f = try FirmwareInfo.inspect(data: d, extensionName: u.pathExtension)
                    return (f, SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined())
                }.value
                firmware = result.0
                project.firmwarePath = u.path
                project.firmwareSHA256 = result.1
                selection = "固件信息"
                notice = "固件只读检查完成"
            } catch { notice = error.localizedDescription }
            busy = false
        }
    }

    private func importProjectFile() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        do {
            let data = try EmbeddedProjectScan.readBounded(u, max: 1024 * 1024)
            project = try EmbeddedStudioProject.decode(data)
            notice = "已导入嵌入式工程（未自动执行任何操作）"
        } catch { notice = error.localizedDescription }
    }

    private func exportProjectFile() {
        do {
            guard project.valid else { throw EmbeddedError.invalid("工程参数无效") }
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try save(enc.encode(project), name: "\(project.name).bgemb.json")
        } catch { notice = error.localizedDescription }
    }

    private func save(_ data: Data, name: String) throws {
        let p = NSSavePanel(); p.nameFieldStringValue = name
        if p.runModal() == .OK, let u = p.url {
            try data.write(to: u, options: .atomic)
            notice = "已导出 \(u.lastPathComponent)"
        }
    }
}
