import Foundation
import SwiftUI
import AppKit

struct PersistedStore: Codable {
    var settings: AppSettings
    var quickButtons: [QuickControlButton]
    var projects: [DebugProject]
}

@MainActor
final class AppState: ObservableObject {
    // Independent Embedded Studio project management, diagnostics & resource budgets.
    @Published var embeddedProjects: [EmbeddedStudioProject] = []
    @Published private(set) var recentDiagnostics: [DiagnosticEntry] = []
    @Published var previousCrashReport: String? = nil
    @Published private(set) var serialHotplugNotice = ""
    private var serialPortMonitor = SerialPortMonitor()
    private var waveRefreshPending = false

    private var appSupportRoot: URL { storeURL.deletingLastPathComponent() }
    var embeddedProjectStore: EmbeddedProjectStore {
        EmbeddedProjectStore(folder: appSupportRoot.appendingPathComponent("EmbeddedProjects"))
    }
    lazy var diagnostics = AppDiagnostics(folder: appSupportRoot.appendingPathComponent("Diagnostics"))

    func recordDiagnostic(_ severity: DiagnosticSeverity, subsystem: String, message: String, hint: String? = nil) {
        diagnostics.record(severity, subsystem: subsystem, message: message, hint: hint)
        recentDiagnostics = diagnostics.snapshot()
    }
    func dismissCrashReport() {
        diagnostics.clearCrashBreadcrumb()
        previousCrashReport = nil
    }
    func saveEmbeddedProject(_ project: EmbeddedStudioProject) throws {
        try embeddedProjectStore.save(project)
        embeddedProjects = embeddedProjectStore.loadAll()
        recordDiagnostic(.info, subsystem: "Embedded", message: "保存嵌入式工程：\(project.name)")
    }
    func deleteEmbeddedProject(id: UUID) {
        embeddedProjectStore.delete(id: id)
        embeddedProjects = embeddedProjectStore.loadAll()
    }
    func resourceBudgetSnapshot() -> ResourceBudgetSnapshot {
        ResourceBudgetController.snapshot(
            rootDir: appSupportRoot,
            inMemoryLogRows: chatLogs.count,
            inMemoryLogBytes: chatLogBytes,
            activeSessions: connectedDevices.count
        )
    }
    @discardableResult func purgeSafeCaches(subdirs: [String]) -> Int {
        let count = ResourceBudgetController.purgeCaches(rootDir: appSupportRoot, subdirs: subdirs)
        archivedReports = reportArchive.load()
        recordDiagnostic(.info, subsystem: "Storage", message: "已清理 \(count) 个缓存文件（保留配置与工程）")
        return count
    }
    func pollSerialHotplug() -> SerialHotplugDelta {
        let delta = serialPortMonitor.update(ports: SerialTransport.ports())
        if delta.changed {
            var parts: [String] = []
            if !delta.added.isEmpty { parts.append("插入：" + delta.added.joined(separator: ", ")) }
            if !delta.removed.isEmpty { parts.append("拔出：" + delta.removed.joined(separator: ", ")) }
            serialHotplugNotice = parts.joined(separator: " · ")
            recordDiagnostic(.info, subsystem: "Serial", message: "串口热插拔变化：\(serialHotplugNotice)")
        }
        return delta
    }

    // Shared receive-only acquisition; no write authority or automatic reconnect.
    private var captureBank = CaptureBank()
    var pendingUniversalConfig:UniversalConfig?
    private(set) var liveProtocol:LiveProtocolAnalysis?
    func startLiveProtocol(device:String,topic:String,config:BinaryFrameConfig,mode:String="custom",rtuSilenceMs:Double=25)->Bool {
        guard liveProtocol?.active != true,["custom","tcp","rtu"].contains(mode),mode != "custom" || config.valid,let generation=engine.readyGenerations()[device],let transport=devices.first(where:{$0.id==device})?.transport else{return false}
        if transport == .mqtt && !MQTT311.validTopic(topic){return false}
        if mode=="tcp" && transport != .tcp{return false}
        if mode=="rtu" && ![Transport.udp, .mqtt, .serial].contains(transport){return false}
        let silence: TimeInterval?
        if mode == "rtu" && transport == .serial {
            let uc = engine.universalConfiguration(device)
            let timing = ModbusRTUTiming(baud: uc?.baud ?? 115200, bits: uc?.bits ?? 8, stops: uc?.stops ?? 1, parity: uc?.parity ?? "none", usbJitterMarginSeconds: max(0.002, min(0.5, rtuSilenceMs / 1000.0)))
            silence = timing.effectiveSilenceSeconds
        } else {
            silence = nil
        }
        liveProtocol=LiveProtocolAnalysis(device:device,generation:generation,topic:topic,config:config,mode:mode,rtuSilenceInterval:silence)
        return true
    }
    func flushLiveProtocolSilence(){liveProtocol?.flushSilent(now:autoNow)}
    func stopLiveProtocol(){liveProtocol?.stop()}

    private var captureRecorder:CaptureRecorder?
    private var recordingRequested=false
    private var lastRecordTime=0.0
    var captureRecording:Bool {recordingRequested && captureRecorder?.hasFailed != true}
    var captureRecordStatus:String {captureRecorder?.state ?? "未启用记录"}
    var captureSegmentArchive:CaptureArchive {CaptureArchive(folder:storeURL.deletingLastPathComponent().appendingPathComponent("CaptureSegments"))}
    func startCaptureRecording()->Bool {if captureRecorder?.hasFailed==true && captureRecorder?.isBusy != true{recordingRequested=false};guard captureBank.active,!recordingRequested,captureRecorder?.isBusy != true else{return false};captureRecorder=CaptureRecorder(archive:captureSegmentArchive);recordingRequested=true;lastRecordTime=autoNow;captureRecorder?.offer(captureBank.snapshot());return true}
    func stopCaptureRecording(){guard recordingRequested else{return};recordingRequested=false;captureRecorder?.offer(captureBank.snapshot())}
    private func recordCaptureIfDue(){guard recordingRequested else{return};if captureRecorder?.hasFailed==true{recordingRequested=false;return};if autoNow-lastRecordTime>=2{lastRecordTime=autoNow;captureRecorder?.offer(captureBank.snapshot())}}
    private func invalidateCapture(_ ready:[String:UUID]){let old=captureBank.active;captureBank.invalidate(ready);if old && !captureBank.active{stopCaptureRecording()}}

    private(set) var mqttAnalysisEvents: [DeviceMQTTEvent] = []
    var captureActive: Bool { captureBank.active }
    var captureArchive: CaptureArchive { CaptureArchive(folder:storeURL.deletingLastPathComponent().appendingPathComponent("Captures")) }
    func startCapture(_ configs:[AnalysisChannel]) throws {
        guard !captureBank.active else {throw AnalysisError.invalid("已有采集运行，请先停止")}
        let ready=engine.readyGenerations();var bound=configs
        for i in bound.indices {guard let g=ready[bound[i].device],let d=devices.first(where:{$0.id==bound[i].device}) else{throw AnalysisError.invalid("所有采集目标必须就绪")};bound[i].generation=g;bound[i].source=d.transport == .virtualSim ? "内置虚拟设备" : engine.universalConfiguration(d.id)?.simulationSource=="renode" ? "Renode（用户标注，未自动验证）" : d.transport.rawValue+" RX";if d.transport == .mqtt && !MQTT311.validTopic(bound[i].topic) {throw AnalysisError.invalid("MQTT 采集必须指定精确 Topic")}}
        try captureBank.start(bound,automationTask:automationRunning ? automation?.task : nil)
    }
    func stopCapture(){stopCaptureRecording();captureBank.stop()}
    func captureSnapshot()->CaptureSnapshot{invalidateCapture(engine.readyGenerations());return captureBank.snapshot()}
    private func receiveMQTT(_ id:String,_ generation:UUID,_ event:MQTTAnalysisEvent,_ data:Data){
        guard engine.readyGenerations()[id]==generation else{return}
        mqttAnalysisEvents.append(DeviceMQTTEvent(device:id,generation:generation,event:event));if mqttAnalysisEvents.count>200{mqttAnalysisEvents.removeFirst(mqttAnalysisEvents.count-200)}
        if !event.retain && !event.duplicate {captureBank.receive(device:id,generation:generation,data:data,topic:event.topic,messageBoundary:true);liveProtocol?.receive(device:id,generation:generation,data:data,topic:event.topic,messageBoundary:true);recordCaptureIfDue()}
        if !event.retain,!event.duplicate,engine.universalConfiguration(id)?.subscribeTopic==event.topic { automation?.receive(device:id,generation:generation,data:data,now:autoNow) }
    }
    // Single application-level run; all windows share the same ownership and results.
    @Published private(set) var automationResults: [AutoResult] = []
    @Published private(set) var automationRunning = false
    @Published private(set) var automationPaused = false
    @Published private(set) var automationError = ""
    private var automation: AutomationEngine?
    private var automationTimer: Timer?
    private var automationCleaned = Set<String>()
    private var autoNow: Double { ProcessInfo.processInfo.systemUptime }
    @Published private(set) var archivedReports: [AutoReport] = []
    private lazy var reportArchive = AutoReportArchive(folder:storeURL.deletingLastPathComponent().appendingPathComponent("AutomationReports"))
    var automationReport: AutoReport? {
        automation.map { run in
            let snap = captureBank.snapshot()
            let matched = snap.automationTask == run.task
            let waves: [AutoWaveAttachment]? = matched ? EmbeddedWaveEvidence.summarize(snap, task: run.task).map {
                AutoWaveAttachment(channel: $0.channel, name: $0.name ?? $0.source, source: $0.source, rate: $0.rate, unit: $0.unit, sampleCount: $0.sampleCount, min: $0.min, max: $0.max, rms: $0.rms, peakHz: $0.peakHz, fftPoints: $0.fftPoints, error: $0.error, previewSamples: $0.previewSamples, spectrumHz: $0.spectrumHz, spectrumAmp: $0.spectrumAmp)
            } : nil
            return AutoReport(task: run.task, project: run.project.name, results: run.results, captureID: matched ? snap.captureID : nil, waveforms: (waves?.isEmpty == false) ? waves : nil)
        }
    }
    @discardableResult func startAutomation(_ project: AutoProject, devices ids: Set<String>, confirmedDangerous: Bool = false) -> Bool {
        guard !automationRunning else { automationError = "已有运行任务"; return false }
        let ready = engine.readyGenerations().filter { ids.contains($0.key) }
        guard ready.count == ids.count, !ids.isEmpty, !chatTimedSendEnabled, !projectSending, !pressedTargets.values.contains(where: { ids.contains($0.0) }) else { automationError = "全部目标须就绪；请先停止定时/控件输出"; return false }
        if ids.contains(where:{!engine.universalAllowsAutomation($0)}) { automationError = "广播、MQTT Retain、未订阅或控制操作中的连接不允许自动化断言"; return false }
        if project.virtualOnly && !ids.allSatisfy({ id in devices.contains { $0.id == id && $0.transport == .virtualSim } }) { automationError = "该模板仅允许虚拟设备"; return false }
        let hasNonVirtual = ids.contains { id in devices.first(where: { $0.id == id })?.transport != .virtualSim }
        if hasNonVirtual && !confirmedDangerous {
            let safety = CommandSafetyGuard.assess(project: project)
            if safety.isHighRisk {
                automationError = safety.summary
                recordDiagnostic(.warning, subsystem: "Automation", message: "高危指令互锁拦截：\(project.name)", hint: "请确认物理安全后通过二次确认启动")
                return false
            }
        }
        do {
            let run = try AutomationEngine(project:project,targets:ready,now:autoNow)
            guard workspaceLeases.acquire(Array(ids),task:run.task) else { automationError = "设备已被其他任务占用"; return false }
            guard engine.reserveAutomation(run.task,targets:ready) else { workspaceLeases.release(run.task); automationError = "设备存在未完成发送/GATT 操作"; return false }
            automation = run; automationCleaned.removeAll(); automationError = ""; automationRunning = true; automationPaused = false; publishAutomation()
            let runID = run.task
            automationTimer = Timer.scheduledTimer(withTimeInterval:0.05,repeats:true) { [weak self] _ in Task { @MainActor in guard let self, self.automation?.task == runID else { return }; self.automationTick() } }
            return true
        } catch { automationError = error.localizedDescription; return false }
    }
    private func publishAutomation() { let rows = automation?.results ?? []; if automationResults != rows { automationResults = rows } }
    func pauseAutomation() { guard automationRunning else { return }; automation?.pause(now:autoNow); automationPaused = true }
    func resumeAutomation() { guard automationRunning else { return }; automation?.resume(now:autoNow); automationPaused = false }
    func cancelAutomation() { automation?.cancel(now:autoNow); publishAutomation(); automationTick() }
    func automationTick() {
        guard automationRunning, let task = automation?.task else { return }
        let effects = automation?.tick(now:autoNow,ready:engine.readyGenerations()) ?? []
        for effect in effects {
            guard automation?.accepts(effect) == true, engine.readyGenerations()[effect.device] == effect.generation else { continue }
            appendChatLog(isOutgoing:true,data:effect.data,deviceID:effect.device,delivery:"自动化待提交",messageID:effect.message)
            let status = engine.send(effect.data,to:[effect.device],task:task,messageIDs:[effect.device:effect.message])[effect.device] ?? "未提交"
            if status != "已加入发送队列" { automation?.delivery(device:effect.device,message:effect.message,success:status == "模拟器已接收",reason:status,now:autoNow) }
            if let i = chatLogs.firstIndex(where: { $0.id == effect.message }), chatLogs[i].delivery == "自动化待提交" { chatLogs[i].delivery = status; journalRecord(deviceID:effect.device,direction:"TX-status",id:effect.message,data:nil,status:status) }
        }
        for row in automation?.results ?? [] where row.status != .running && !automationCleaned.contains(row.device) {
            automationCleaned.insert(row.device); engine.cancel(task:task,device:row.device)
        }
        publishAutomation()
        // Retain ownership until already submitted/in-flight chunks have drained.
        if automation?.finished == true, (automation?.results ?? []).allSatisfy({ engine.automationIdle($0.device) }) {
            #if !UI_TEST
            if let report = automationReport { do { try reportArchive.save(report); archivedReports = reportArchive.load() } catch { automationError = "报告保存失败："+error.localizedDescription } }
            #endif
            engine.releaseAutomation(task); workspaceLeases.release(task); automationTimer?.invalidate(); automationTimer = nil; automationRunning = false; automationPaused = false
        }
    }
    @Published var workspace = WorkspacePreferences() {
        didSet { if let data = try? JSONEncoder().encode(workspace) { UserDefaults.standard.set(data, forKey: "workspace.v1") } }
    }
    @Published var workspaceBatches: [WorkspaceBatch] = [] {
        didSet {
            #if !UI_TEST
            if let data = try? JSONEncoder().encode(workspaceBatches), data.count <= 4 * 1024 * 1024 { UserDefaults.standard.set(data, forKey: "workspace.batches.v1") }
            #endif
        }
    }
    func loadTerminalHistory(_ id: String, completion: @escaping ([ChatLogEntry]) -> Void) {
        journal.readHistory(deviceID: id) { records in
            var rows: [ChatLogEntry] = []; var indices: [UUID: Int] = [:]
            for record in records {
                if let data = record.data, record.direction == "TX" || record.direction == "RX" {
                    indices[record.messageID] = rows.count
                    rows.append(ChatLogEntry(id: record.messageID, timestamp: record.timestamp, isOutgoing: record.direction == "TX", rawData: data, deviceID: id, deviceName: id, delivery: record.status))
                } else if let i = indices[record.messageID] { rows[i].delivery = record.status }
            }
            let snapshot = rows
            DispatchQueue.main.async { completion(snapshot) }
        }
    }
    private var workspaceLeases = WorkspaceLeases()
    func beginWorkspaceBatch(_ id: UUID, devices: [String]) -> Bool {
        guard workspaceLeases.acquire(devices, task: id) else { return false }
        let ready = engine.readyGenerations().filter { devices.contains($0.key) }
        if !ready.isEmpty && !engine.reserveAutomation(id,targets:ready) { workspaceLeases.release(id); return false }
        if workspaceBatches.count >= 50 {
            guard let i = workspaceBatches.firstIndex(where: { $0.receipts.allSatisfy(\.terminal) }) else { engine.releaseAutomation(id); workspaceLeases.release(id); return false }
            workspaceBatches.remove(at: i)
        }
        workspaceBatches.append(WorkspaceBatch(id: id, date: Date(), receipts: Set(devices).sorted().map { WorkspaceReceipt(device: $0, messageID: UUID(), status: "未提交") }))
        return true
    }
    func workspaceCanSubmit(_ task: UUID, device: String) -> Bool {
        workspaceLeases.owners[device] == task && workspaceBatches.first(where: { $0.id == task })?.receipts.contains(where: { $0.device == device && !$0.terminal && $0.status == "未提交" }) == true
    }
    func finishWorkspaceBatch(_ id: UUID, cancelled: Bool) {
        if cancelled { engine.cancel(task: id) }
        if let batch = workspaceBatches.first(where: { $0.id == id }) {
            for receipt in batch.receipts where receipt.status == "未提交" { updateWorkspaceReceipt(receipt.messageID,status:cancelled ? "取消：未提交" : "会话失效：未提交",terminal:true) }
        }
        releaseWorkspaceIfComplete(id)
    }
    private func releaseWorkspaceIfComplete(_ id: UUID) {
        if workspaceBatches.first(where: { $0.id == id })?.receipts.allSatisfy(\.terminal) == true { engine.releaseAutomation(id); workspaceLeases.release(id) }
    }
    func updateWorkspaceReceipt(_ message: UUID, status: String, terminal: Bool) {
        guard let i = workspaceBatches.firstIndex(where: { $0.receipts.contains { $0.messageID == message } }) else { return }
        workspaceBatches[i].update(message, status: status, terminal: terminal)
        releaseWorkspaceIfComplete(workspaceBatches[i].id)
    }
    var workspacePalettePending = false
    @Published var selectedTab: MainTab = .devices
    @Published var bluetoothStatusText: String = "正在初始化蓝牙..."
    @Published var isBluetoothReady: Bool = false
    @Published var isScanning: Bool = false
    @Published var devices: [DiscoveredBluetoothDevice] = []
    @Published var deviceDetails: [String: DeviceDetails] = [:]
    @Published var primaryDeviceID: String? = nil {
        didSet { if oldValue != primaryDeviceID { stopProjectTxTimer(); restorePrimaryWave() } }
    }
    @Published var groupMode = false
    @Published var groupTargets = Set<String>()
    @Published var logFilter: String? = nil
    @Published var sendSummary = ""
    var connectedDevices: [DiscoveredBluetoothDevice] { devices.filter { $0.isConnected } }
    var readyDevices: [DiscoveredBluetoothDevice] { devices.filter { deviceDetails[$0.id]?.ready == true } }
    var connectedDevice: DiscoveredBluetoothDevice? { readyDevices.first { $0.id == primaryDeviceID } }
    var chatTargets: [String] { groupMode ? groupTargets.sorted() : primaryDeviceID.map { [$0] } ?? [] }
    var canSendChat: Bool { !SendTargets.resolve(Set(chatTargets), ready: Set(readyDevices.map(\.id))).isEmpty }
    private var timedSnapshot: SendSnapshot?
    private var projectTask: UUID?
    private var projectGeneration: UUID?
    @Published var projectSending = false
    @Published var persistCommunicationLogs = false { didSet { UserDefaults.standard.set(persistCommunicationLogs, forKey: "workspace.journal.enabled") } }
    @Published var journalError = ""
    private lazy var journal = CommunicationJournal(folder: storeURL.deletingLastPathComponent().appendingPathComponent("Logs")) { [weak self] message in
        DispatchQueue.main.async { self?.journalError = message }
    }
    private var deviceDecoders: [String: DeviceDecoder] = [:]
    private var txHistories: [String: [UUID: [Double]]] = [:]
    private var pressedTargets: [UUID: (String, UUID, Data?)] = [:]
    @Published var connectionBanner: String = "未连接设备"

    // 速率统计 (对应 APK control_tx_rate / control_rx_rate / control_err_rate)
    @Published var txRateBps: Int = 0
    @Published var rxRateBps: Int = 0
    @Published var rxPacketRate: Int = 0
    @Published var errPacketCount: Int = 0

    // 对话模式
    @Published private(set) var chatLogs: [ChatLogEntry] = []
    private var chatLogBytes = 0
    func clearChatLogs() { chatLogs.removeAll(); chatLogBytes = 0 }
    @Published var chatInput: String = ""
    @Published var chatRxEncoding: DataTextEncoding = .utf8
    @Published var chatTxEncoding: DataTextEncoding = .utf8
    @Published var chatAutoScroll: Bool = true
    @Published var chatTimedSendEnabled: Bool = false
    @Published var chatTimedPeriodMs: Int = 500

    // 按钮控制模式 (对应 APK 按钮1~按钮6)
    @Published var quickButtons: [QuickControlButton] = []
    @Published var isEditingQuickButtons: Bool = false

    // 专业调试工程
    @Published var projects: [DebugProject] = []
    @Published var activeProjectId: UUID? = nil
    @Published var isInCanvasView: Bool = false
    @Published var isEditingPacketConfig: Bool = false
    @Published var isCanvasEditMode: Bool = false

    // 波形历史缓存 (按 Variable UUID 索引)
    @Published var waveHistories: [UUID: [Double]] = [:]
    @Published var isWavePaused: Bool = false

    // 应用设置
    @Published var settings: AppSettings = AppSettings()

    let engine = BluetoothEngine()
    private var statsTimer: Timer?
    private var projectTxTimer: Timer?
    private var chatSendTimer: Timer?
    private var txBytesAccum = 0
    private var rxBytesAccum = 0
    private var rxFramesAccum = 0

    private var storeURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("BlueGlassDebugger", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("store.json")
    }

    init() {
        #if UI_TEST
        projects = [Self.makeSampleProject()]
        settings.autoScanOnLaunch = false
        #else
        loadStore()
        archivedReports = reportArchive.load()
        embeddedProjects = embeddedProjectStore.loadAll()
        previousCrashReport = diagnostics.loadPriorCrashBreadcrumb()
        if previousCrashReport != nil {
            recordDiagnostic(.warning, subsystem: "Diagnostics", message: "检测到上次异常退出诊断记录；不会自动恢复任何发送任务", hint: "可在「设置 → 崩溃与诊断」查看或导出")
        }
        #endif
        if let data = UserDefaults.standard.data(forKey: "workspace.v1"), let saved = try? JSONDecoder().decode(WorkspacePreferences.self, from: data) { workspace = saved }
        #if !UI_TEST
        if let data = UserDefaults.standard.data(forKey: "workspace.batches.v1"), data.count <= 4 * 1024 * 1024, var saved = try? JSONDecoder().decode([WorkspaceBatch].self, from: data) {
            for i in saved.indices { saved[i].interruptAfterRestart() }
            workspaceBatches = Array(saved.suffix(50))
        }
        persistCommunicationLogs = UserDefaults.standard.bool(forKey: "workspace.journal.enabled")
        #endif
        setupEngineCallbacks()
        startStatsTimer()
        if settings.autoScanOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.startScan()
            }
        }
    }

    var activeProjectIndex: Int? {
        guard let id = activeProjectId else { return nil }
        return projects.firstIndex(where: { $0.id == id })
    }

    var activeProject: DebugProject? {
        guard let idx = activeProjectIndex else { return nil }
        return projects[idx]
    }

    var filteredDevices: [DiscoveredBluetoothDevice] {
        guard settings.filterDevicesEnabled else { return devices }
        let tokens = settings.keywordTokens
        guard !tokens.isEmpty else { return devices }
        return devices.filter { dev in
            if dev.transport == .virtualSim || dev.isConnected { return true }
            return tokens.contains { dev.name.localizedCaseInsensitiveContains($0) }
        }
    }

    // MARK: - Bluetooth Actions

    private func setupEngineCallbacks() {
        engine.simPacketProvider = { [weak self] in
            guard let self else { return nil }
            return MainActor.assumeIsolated { self.activeProject?.rxPacket }
        }

        engine.onBluetoothStateChanged = { [weak self] text, ready in
            self?.bluetoothStatusText = text
            self?.isBluetoothReady = ready
        }

        engine.onDevicesUpdated = { [weak self] list in
            guard let self else { return }
            self.devices = list
            self.connectionBanner = "已连接 \(self.connectedDevices.count) 台 · 透传就绪 \(self.readyDevices.count) 台"
            if self.isScanning, self.settings.autoConnectLastDevice,
               self.connectedDevices.isEmpty,
               let lastId = self.settings.lastConnectedDeviceId,
               let target = list.first(where: { $0.id == lastId && $0.transport != .virtualSim && !$0.transport.isUniversal }) {
                self.stopScan()
                self.connect(device: target)
            }
        }

        engine.onConnectionChanged = { [weak self] device, message in
            guard let self else { return }
            self.connectionBanner = message
            if let device {
                if self.primaryDeviceID == nil { self.primaryDeviceID = device.id }
                self.settings.lastConnectedDeviceId = device.id
                self.saveStore()
            }
        }
        engine.onDetailsChanged = { [weak self] details in
            guard let self else { return }
            let old = self.deviceDetails
            self.deviceDetails = details
            self.invalidateCapture(self.engine.readyGenerations());self.liveProtocol?.invalidate(self.engine.readyGenerations()); self.automation?.invalidateSessions(now:self.autoNow,ready:self.engine.readyGenerations()); self.publishAutomation()
            self.connectionBanner = "已连接 \(self.connectedDevices.count) 台 · 透传就绪 \(self.readyDevices.count) 台"
            if let snapshot = self.timedSnapshot, !snapshot.isValid(self.engine.readyGenerations()) { self.toggleChatTimedSend(false); self.sendSummary = "目标会话失效，已停止定时发送；须手动重新开启" }
            if let id = self.primaryDeviceID, let generation = self.projectGeneration, self.engine.readyGenerations()[id] != generation { self.stopProjectTxTimer() }
            for (id, info) in old where info.ready && (details[id]?.ready != true || details[id]?.generation != info.generation) {
                self.deviceDecoders.removeValue(forKey: id); self.txHistories.removeValue(forKey: id)
                if id == self.primaryDeviceID { self.restorePrimaryWave() }
            }
        }
        engine.onDelivery = { [weak self] id, event in self?.handleDelivery(id, event) }
        engine.onWriteProgress = { [weak self] _, count in self?.txBytesAccum += count }
        engine.onMQTTPublication = { [weak self] id,generation,event,data in self?.receiveMQTT(id,generation,event,data) }
        engine.onDataReceived = { [weak self] id, data in self?.handleIncomingData(data, deviceID: id) }
    }

    private var scanGeneration = 0
    func startScan() {
        guard !isScanning else { return }
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        engine.startScan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.5) { [weak self] in
            guard self?.scanGeneration == generation else { return }
            self?.stopScan()
        }
    }

    func stopScan() {
        isScanning = false
        engine.stopScan()
    }

    func connect(device: DiscoveredBluetoothDevice) {
        engine.connect(device: device)
    }

    func disconnect() { toggleChatTimedSend(false); stopProjectTxTimer(); engine.disconnect() }
    func disconnect(deviceID: String) { engine.disconnect(id: deviceID) }
    func setSimFault(_ fault: SimFault, deviceID: String) { engine.setSimFault(fault, id: deviceID) }
    func simFault(deviceID: String) -> SimFault { engine.simFault(id: deviceID) }
    func applyProfile(_ profile: UARTProfile, deviceID: String) -> Bool { engine.applyProfile(profile, to: deviceID) }
    func choosePrimary(_ id: String?) { toggleChatTimedSend(false); primaryDeviceID = id }
    func quickPress(_ button: QuickControlButton) {
        guard let id = primaryDeviceID, let generation = engine.readyGenerations()[id] else { return }
        let enc: DataTextEncoding = button.isHex ? .hex : chatTxEncoding
        pressedTargets[button.id] = (id, generation, enc.encode(button.releasePayload))
        if let data = enc.encode(button.pressPayload), !data.isEmpty { sendRaw(data, recordInChat: true, targets: [id]) }
    }
    func quickRelease(_ button: QuickControlButton) {
        guard let (id, generation, data) = pressedTargets.removeValue(forKey: button.id), engine.readyGenerations()[id] == generation, let data, !data.isEmpty else { return }
        sendRaw(data, recordInChat: true, targets: [id])
    }
    func sendRaw(_ data: Data, recordInChat: Bool = false, targets: [String]? = nil, task: UUID? = nil) {
        guard !data.isEmpty else { return }
        let requested = Array(Set(targets ?? (primaryDeviceID.map { [$0] } ?? []))).sorted()
        let ids = requested.filter { workspaceLeases.owners[$0] == nil || workspaceLeases.owners[$0] == task }
        if ids.count != requested.count { sendSummary = "目标被其他任务占用，拒绝提交" }
        guard !ids.isEmpty else { return }
        let batch = task.flatMap { taskID in workspaceBatches.first { $0.id == taskID } }
        let messageIDs = Dictionary(uniqueKeysWithValues: ids.map { id in (id, batch?.receipts.first { $0.device == id }?.messageID ?? UUID()) })
        // Create log records before writes: no-response writes can complete synchronously.
        if recordInChat {
            for id in ids { appendChatLog(isOutgoing: true, data: data, deviceID: id, delivery: "待提交", messageID: messageIDs[id]!) }
        }
        if !recordInChat { for id in ids { journalRecord(deviceID: id, direction: "TX", id: messageIDs[id]!, data: data, status: "待提交") } }
        let result = engine.send(data, to: ids, task: task, messageIDs: messageIDs)
        for id in ids { if let mid = messageIDs[id] {
            let status = result[id] ?? "未提交"
            updateWorkspaceReceipt(mid, status: status, terminal: status != "已加入发送队列")
        } }
        if !recordInChat { for id in ids { journalRecord(deviceID: id, direction: "TX-acceptance", id: messageIDs[id]!, data: nil, status: result[id] ?? "未提交") } }
        if recordInChat {
            for id in ids {
                let status = result[id] ?? "未提交"
                if let mid = messageIDs[id], let i = chatLogs.firstIndex(where: { $0.id == mid }), chatLogs[i].delivery == "待提交" {
                    chatLogs[i].delivery = status
                    journalRecord(deviceID: id, direction: "TX-status", id: mid, data: nil, status: status)
                }
            }
            let accepted = result.values.filter { $0.hasPrefix("已") || $0.hasPrefix("模拟器") }.count
            sendSummary = "已提交或入队 \(accepted)/\(ids.count) 台（非设备业务确认）"
        }
    }
    private func handleDelivery(_ id: String, _ event: DeliveryEvent) {
        if event.state != .queued { automation?.delivery(device:id,message:event.id,success:event.state == .submitted,reason:event.reason,now:autoNow) }
        let status = "\(event.state.rawValue) · \(event.sent)/\(event.total) B · \(event.reason)"
        updateWorkspaceReceipt(event.id, status: status, terminal: event.state != .queued)
        if let i = chatLogs.firstIndex(where: { $0.id == event.id }) { chatLogs[i].delivery = status }
        journalRecord(deviceID: id, direction: "TX-status", id: event.id, data: nil, status: status)
    }
    private func restorePrimaryWave() {
        let decoder = primaryDeviceID.flatMap { deviceDecoders[$0] }
        waveHistories = (primaryDeviceID.flatMap { txHistories[$0] } ?? [:]).merging(decoder?.histories ?? [:]) { _, rx in rx }
        errPacketCount = decoder?.errors ?? 0
        if let idx = activeProjectIndex, let latest = decoder?.latest { projects[idx].rxPacket = latest }
    }
    private func scheduleWaveRefresh() {
        guard !waveRefreshPending else { return }
        waveRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { [weak self] in
            guard let self else { return }
            self.waveRefreshPending = false
            self.restorePrimaryWave()
        }
    }
    private func handleIncomingData(_ data: Data, deviceID: String) {
        if let generation = engine.readyGenerations()[deviceID], engine.universalConfiguration(deviceID)?.kind != .mqtt {
            automation?.receive(device:deviceID,generation:generation,data:data,now:autoNow)
            let boundary=engine.universalConfiguration(deviceID)?.kind == .udp
            captureBank.receive(device:deviceID,generation:generation,data:data,messageBoundary:boundary);liveProtocol?.receive(device:deviceID,generation:generation,data:data,messageBoundary:boundary,now:autoNow);recordCaptureIfDue()
        }
        rxBytesAccum += data.count
        if isInCanvasView, let idx = activeProjectIndex {
            var decoder = deviceDecoders[deviceID] ?? DeviceDecoder()
            let result = decoder.feed(data, definition: projects[idx].rxPacket, record: !isWavePaused)
            deviceDecoders[deviceID] = decoder
            if deviceID == primaryDeviceID {
                rxFramesAccum += result.valid
                scheduleWaveRefresh()
            } else { appendChatLog(isOutgoing: false, data: data, deviceID: deviceID) }
            if deviceID == primaryDeviceID { journalRecord(deviceID: deviceID, direction: "RX", id: UUID(), data: data, status: "有效帧 \(result.valid)，错误 \(result.errors)") }
        } else { appendChatLog(isOutgoing: false, data: data, deviceID: deviceID) }
    }

    // MARK: - Chat Operations

    func sendChatMessage(targets: [String]? = nil) {
        let ids = targets ?? chatTargets
        guard !ids.isEmpty else { return }
        let trimmed = chatInput
        guard !trimmed.isEmpty,
              let data = chatTxEncoding.encode(trimmed, appendCRLF: settings.appendCRLF) else { return }
        sendRaw(data, recordInChat: true, targets: ids)
    }

    func appendChatLog(isOutgoing: Bool, data: Data, deviceID: String, delivery: String = "", messageID: UUID = UUID()) {
        // Incremental byte accounting; publish one bounded snapshot per received/sent record.
        if data.count <= 4 * 1024 * 1024 {
            var next = chatLogs; var remove = 0
            while remove < next.count && (next.count - remove >= 2000 || chatLogBytes > 4 * 1024 * 1024 - data.count) {
                chatLogBytes -= next[remove].rawData.count; remove += 1
            }
            if remove > 0 { next.removeFirst(remove) }
            next.append(ChatLogEntry(id:messageID,timestamp:Date(),isOutgoing:isOutgoing,rawData:data,deviceID:deviceID,deviceName:devices.first { $0.id == deviceID }?.name ?? deviceID,delivery:delivery))
            chatLogBytes += data.count; chatLogs = next
        } else { journalError = "单条日志超过内存容量，未加入显示记录" }
        journalRecord(deviceID: deviceID, direction: isOutgoing ? "TX" : "RX", id: messageID, data: data, status: delivery)
    }
    private func journalRecord(deviceID: String, direction: String, id: UUID, data: Data?, status: String) {
        guard persistCommunicationLogs else { return }
        journal.append(CommunicationRecord(timestamp: Date(), deviceID: deviceID, direction: direction, messageID: id, data: data, status: status))
    }
    func exportCommunicationLogs() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "BluetoothDebugger-logs.jsonl"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let records = chatLogs.filter { logFilter == nil || $0.deviceID == logFilter }.map { CommunicationRecord(timestamp: $0.timestamp, deviceID: $0.deviceID, direction: $0.isOutgoing ? "TX" : "RX", messageID: $0.id, data: $0.rawData, status: $0.delivery) }
        do { try CommunicationJournal.export(records, to: url); sendSummary = "已导出 \(records.count) 条记录" }
        catch { sendSummary = "导出失败：\(error.localizedDescription)" }
    }
    func toggleChatTimedSend(_ enabled: Bool) {
        chatSendTimer?.invalidate(); chatSendTimer = nil
        let previous = timedSnapshot; timedSnapshot = nil; chatTimedSendEnabled = false
        if let previous { engine.cancel(task: previous.id) }
        guard enabled else { return }
        guard !automationRunning else { sendSummary = "自动化运行中，请先结束测试"; return }
        let ready = engine.readyGenerations()
        let targets = ready.filter { chatTargets.contains($0.key) }
        guard !targets.isEmpty, targets.count == Set(chatTargets).count, let payload = chatTxEncoding.encode(chatInput, appendCRLF: settings.appendCRLF), !payload.isEmpty else { sendSummary = "请确认所有目标已就绪，且指令有效"; return }
        let snapshot = SendSnapshot(payload: payload, targets: targets, interval: min(10, max(0.02, Double(chatTimedPeriodMs) / 1000)))
        timedSnapshot = snapshot; chatTimedSendEnabled = true
        chatSendTimer = Timer.scheduledTimer(withTimeInterval: snapshot.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.timedSnapshot?.id == snapshot.id else { return }
                guard snapshot.isValid(self.engine.readyGenerations()) else { self.toggleChatTimedSend(false); return }
                self.sendRaw(snapshot.payload, recordInChat: true, targets: snapshot.targets.keys.sorted(), task: snapshot.id)
            }
        }
    }

    // MARK: - Project & Packet Engine

    func openProjectCanvas(_ project: DebugProject) {
        activeProjectId = project.id
        isEditingPacketConfig = false
        isInCanvasView = true
        deviceDecoders.removeAll(); txHistories.removeAll(); waveHistories.removeAll()
        errPacketCount = 0
        if let idx = activeProjectIndex {
            projects[idx].updatedAt = Date()
            saveStore()
        }
        // Explicitly arm periodic/control output in the canvas.
        stopProjectTxTimer()
    }

    func openProjectPacketConfig(_ project: DebugProject) {
        activeProjectId = project.id
        isInCanvasView = false
        isEditingPacketConfig = true
        stopProjectTxTimer()
    }

    func exitProjectSubView() {
        isInCanvasView = false
        isEditingPacketConfig = false
        isCanvasEditMode = false
        stopProjectTxTimer()
        saveStore()
    }

    func updateTxVariable(_ varId: UUID, to newValue: Double) {
        guard let idx = activeProjectIndex else { return }
        projects[idx].txPacket.setValue(newValue, for: varId)
        if !isWavePaused {
            var arr = waveHistories[varId] ?? []
            arr.append(newValue)
            if arr.count > 600 { arr.removeFirst(arr.count - 600) }
            waveHistories[varId] = arr
            if let id = primaryDeviceID { txHistories[id, default: [:]][varId] = arr }
        }
        // 若为「仅操作控件时发送」模式，立即触发发送并按 repeatTimes 重发
        let proj = projects[idx]
        if proj.transMode == .sendOnControl, projectSending, let target = primaryDeviceID, let generation = projectGeneration, engine.readyGenerations()[target] == generation, let oldTask = projectTask {
            let task = UUID(); projectTask = task; engine.cancel(task: oldTask)
            let frame = PacketCodec.encode(proj.txPacket)
            sendRaw(frame, recordInChat: false, targets: [target], task: task)
            let projectID = activeProjectId
            let repeats = min(20, max(0, proj.repeatTimes))
            let gap = max(0.01, Double(proj.controlPeriodMs) / 1000.0)
            if repeats > 0 {
                for k in 1...repeats {
                    DispatchQueue.main.asyncAfter(deadline: .now() + gap * Double(k)) { [weak self] in
                        guard let self, self.projectTask == task, self.engine.readyGenerations()[target] == generation, self.primaryDeviceID == target, self.activeProjectId == projectID, self.selectedTab == .projects, self.isInCanvasView else { return }
                        self.sendRaw(frame, recordInChat: false, targets: [target], task: task)
                    }
                }
            }
        }
    }

    func refreshProjectTxTimer() { if selectedTab != .projects { stopProjectTxTimer() }; if selectedTab != .chat { toggleChatTimedSend(false) } }
    func armProjectOutput() {
        stopProjectTxTimer()
        guard !automationRunning else { return }
        guard selectedTab == .projects, isInCanvasView, let id = primaryDeviceID, let generation = engine.readyGenerations()[id], let proj = activeProject, proj.transMode == .sendAlways || proj.transMode == .sendOnControl else { return }
        let task = UUID(); projectTask = task; projectGeneration = generation; projectSending = true
        guard proj.transMode == .sendAlways else { return }
        let sec = min(10.0, max(0.01, Double(proj.transPeriodMs) / 1000.0))
        projectTxTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.projectTask == task, self.engine.readyGenerations()[id] == generation, let p = self.activeProject, p.id == proj.id, self.selectedTab == .projects, self.isInCanvasView else { return }
                self.sendRaw(PacketCodec.encode(p.txPacket), recordInChat: false, targets: [id], task: task)
            }
        }
    }
    func stopProjectTxTimer() {
        projectTxTimer?.invalidate(); projectTxTimer = nil
        let task = projectTask; projectTask = nil; projectGeneration = nil; projectSending = false
        if let task { engine.cancel(task: task) }
    }

    func generateSTM32CCode(for project: DebugProject) -> String {
        var lines: [String] = []
        lines.append("// ============================================================")
        lines.append("// 蓝牙调试器 (兼容蓝牙调试器 APK 0xA5...0x5A 协议) 自动生成 C 代码")
        lines.append("// 工程: \(project.name)")
        lines.append("// 下位机接收长度(上位机TX): \(project.txPacket.totalPacketLength) 字节")
        lines.append("// 下位机发送长度(上位机RX): \(project.rxPacket.totalPacketLength) 字节")
        lines.append("// ============================================================")
        lines.append("#include <stdint.h>")
        lines.append("#include <string.h>\n")
        lines.append("#define PACK_HEAD 0xA5")
        lines.append("#define PACK_TAIL 0x5A")
        lines.append("#define MCU_RX_LEN \(project.txPacket.totalPacketLength)")
        lines.append("#define MCU_TX_LEN \(project.rxPacket.totalPacketLength)\n")

        lines.append("typedef struct {")
        for v in project.rxPacket.allVariables {
            let safe = v.name.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            lines.append("    \(v.type.cTypeName) \(safe.isEmpty ? "var" : safe); // \(v.name)")
        }
        lines.append("} McuTxPacket_t;\n")

        lines.append("uint8_t calc_checksum(const uint8_t *payload, uint16_t len) {")
        lines.append("    uint32_t sum = 0;")
        lines.append("    for (uint16_t i = 0; i < len; i++) sum += payload[i];")
        lines.append("    return (uint8_t)(sum & 0xFF);")
        lines.append("}")
        return lines.joined(separator: "\n")
    }

    // MARK: - Stats & Persistence

    private func startStatsTimer() {
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.txRateBps = self.txBytesAccum
                self.rxRateBps = self.rxBytesAccum
                self.rxPacketRate = self.rxFramesAccum
                self.txBytesAccum = 0
                self.rxBytesAccum = 0
                self.rxFramesAccum = 0
            }
        }
    }

    func saveStore() {
        #if !UI_TEST
        let store = PersistedStore(settings: settings, quickButtons: quickButtons, projects: projects)
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: storeURL, options: .atomic)
        }
        #endif
    }

    private func loadStore() {
        if let data = try? Data(contentsOf: storeURL),
           let store = try? JSONDecoder().decode(PersistedStore.self, from: data) {
            settings = store.settings
            chatAutoScroll = settings.autoScrollMessages ?? true
            quickButtons = store.quickButtons
            projects = store.projects
            chatRxEncoding = settings.defaultRxEncoding
            chatTxEncoding = settings.defaultTxEncoding
            return
        }
        // 默认预置数据（参照 APK 按钮1~6 及 PID 小车/波形示例工程）
        quickButtons = [
            QuickControlButton(title: "前进 (按钮1)", pressPayload: "F", releasePayload: "S", accentHex: "#0A84FF"),
            QuickControlButton(title: "后退 (按钮2)", pressPayload: "B", releasePayload: "S", accentHex: "#16B8FF"),
            QuickControlButton(title: "左转 (按钮3)", pressPayload: "L", releasePayload: "S", accentHex: "#2CD3B8"),
            QuickControlButton(title: "右转 (按钮4)", pressPayload: "R", releasePayload: "S", accentHex: "#6E63FF"),
            QuickControlButton(title: "加速 (按钮5)", pressPayload: "A5 01 01 5A", releasePayload: "", isHex: true, accentHex: "#FF9F1C"),
            QuickControlButton(title: "急停 (按钮6)", pressPayload: "STOP", releasePayload: "", accentHex: "#FF4D6D")
        ]
        projects = [Self.makeSampleProject()]
        saveStore()
    }

    static func makeSampleProject() -> DebugProject {
        var tx = PacketDefinition()
        let motorEn = PacketVariable(name: "电机使能", type: .bool, value: 1)
        let speedX  = PacketVariable(name: "速度X", type: .short, value: 0)
        let turnY   = PacketVariable(name: "转向Y", type: .short, value: 0)
        let kp      = PacketVariable(name: "PID_Kp", type: .float, value: 1.5)
        tx.booleans = [motorEn]
        tx.shorts = [speedX, turnY]
        tx.floats = [kp]

        var rx = PacketDefinition()
        let waveA = PacketVariable(name: "传感器A", type: .float, value: 50)
        let waveB = PacketVariable(name: "传感器B", type: .float, value: 50)
        let batt  = PacketVariable(name: "电池电量", type: .byte, value: 86)
        rx.floats = [waveA, waveB]
        rx.bytes = [batt]

        let widgets: [ControlWidgetModel] = [
            ControlWidgetModel(
                type: .joystick, title: "运动摇杆", x: 24, y: 24, width: 220, height: 235,
                primaryLink: VariableLink(direction: .tx, variableId: speedX.id),
                secondaryLink: VariableLink(direction: .tx, variableId: turnY.id),
                minValue: -100, maxValue: 100, autoCenter: true, accentHex: "#0A84FF"
            ),
            ControlWidgetModel(
                type: .ytWave, title: "Y-T 实时波形 (传感器A)", x: 264, y: 24, width: 430, height: 235,
                primaryLink: VariableLink(direction: .rx, variableId: waveA.id),
                minValue: 0, maxValue: 100, accentHex: "#2CD3B8"
            ),
            ControlWidgetModel(
                type: .toggleSwitch, title: "电机使能", x: 24, y: 278, width: 170, height: 86,
                primaryLink: VariableLink(direction: .tx, variableId: motorEn.id),
                onValue: 1, offValue: 0, accentHex: "#16B8FF"
            ),
            ControlWidgetModel(
                type: .stepper, title: "PID_Kp 微调", x: 210, y: 278, width: 230, height: 86,
                primaryLink: VariableLink(direction: .tx, variableId: kp.id),
                minValue: 0, maxValue: 50, stepValue: 0.1, accentHex: "#6E63FF"
            ),
            ControlWidgetModel(
                type: .energyBar, title: "当前电量", x: 456, y: 278, width: 238, height: 86,
                primaryLink: VariableLink(direction: .rx, variableId: batt.id),
                minValue: 0, maxValue: 100, accentHex: "#2CD3B8"
            ),
            ControlWidgetModel(
                type: .yxWave, title: "Y-X 二维轨迹 (A vs B)", x: 714, y: 24, width: 270, height: 340,
                primaryLink: VariableLink(direction: .rx, variableId: waveA.id),
                secondaryLink: VariableLink(direction: .rx, variableId: waveB.id),
                minValue: 0, maxValue: 100, maxPoints: 180, accentHex: "#38D9FF"
            )
        ]

        return DebugProject(
            name: "PID 小车与示波器（示例）",
            transMode: .sendAlways,
            transPeriodMs: 100,
            txPacket: tx,
            rxPacket: rx,
            widgets: widgets
        )
    }
}
