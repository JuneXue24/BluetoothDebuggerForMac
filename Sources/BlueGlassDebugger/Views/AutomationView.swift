import SwiftUI
import AppKit

struct AutomationView: View {
    @EnvironmentObject private var app: AppState
    @State private var project = AutoProject.templates[0]
    @State private var targets = Set<String>()
    @State private var selectedStep: UUID?
    @State private var selectedResult: String?
    @State private var confirmation = false
    @State private var dangerConfirmation = false
    @State private var pendingProject: AutoProject?
    @State private var pendingTargets = Set<String>()
    @State private var notice = ""
    @SceneStorage("automation.inspectorVisible") private var showInspector = true
    private var currentIndex: Int? { project.steps.firstIndex { $0.id == selectedStep } }
    private var safetyAssessment: SafetyAssessment { CommandSafetyGuard.assess(project: project) }
    private var hasNonVirtualTarget: Bool { targets.contains { id in app.devices.first(where: { $0.id == id })?.transport != .virtualSim } }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            header
            HSplitView {
                VStack(alignment:.leading,spacing:8) {
                    Text("测试序列").font(.headline)
                    TextField("工程名称",text:$project.name)
                    Toggle("仅允许虚拟设备",isOn:$project.virtualOnly)
                    List(selection:$selectedStep) {
                        ForEach(Array(project.steps.enumerated()),id:\.element.id) { i, step in
                            HStack { Text("\(i+1)").monospacedDigit().foregroundStyle(.secondary); Text(step.kind.label); Spacer(); Text(step.text).lineLimit(1).foregroundStyle(.secondary) }.tag(step.id)
                        }
                    }
                    HStack {
                        Button { if project.steps.count < 100 { let s = AutoStep(); project.steps.append(s); selectedStep = s.id } } label: { Label("添加",systemImage:"plus") }.disabled(project.steps.count >= 100)
                        Button { move(-1) } label: { Image(systemName:"arrow.up") }.accessibilityLabel("上移步骤").disabled(currentIndex == nil || currentIndex == 0)
                        Button { move(1) } label: { Image(systemName:"arrow.down") }.accessibilityLabel("下移步骤").disabled(currentIndex == nil || currentIndex == project.steps.count-1)
                        Button(role:.destructive) { if let i = currentIndex { project.steps.remove(at:i); selectedStep = nil } } label: { Image(systemName:"trash") }.accessibilityLabel("删除步骤").disabled(currentIndex == nil)
                    }.buttonStyle(.bordered)
                    Text("移动或删除后请检查分支及循环的行号。每设备最多 500 步、单次运行最长 300 秒。").font(.caption).foregroundStyle(.secondary)
                }.padding(10).frame(minWidth:220,idealWidth:260)
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        if let i = currentIndex { editor($project.steps[i],index:i) } else { Text("选择步骤以编辑").foregroundStyle(.secondary) }
                        Divider()
                        Text("目标设备").font(.headline)
                        Menu("选择设备分组") { ForEach(app.workspace.groups) { group in Button(group.name) { targets = Set(group.devices) } } }
                        ForEach(app.readyDevices,id:\.id) { d in
                            Toggle(isOn:Binding(get:{targets.contains(d.id)},set:{ if $0 { targets.insert(d.id) } else { targets.remove(d.id) } })) { Text(app.workspace.aliases[d.id] ?? d.name) }
                        }
                        let missing = targets.subtracting(Set(app.readyDevices.map(\.id)))
                        if !missing.isEmpty { Text("\(missing.count) 个已选设备未就绪").foregroundStyle(.orange); Button("移除未就绪目标") { targets.subtract(missing) } }
                        Text("已选 \(targets.count) 台（最多 16 台）").font(.caption)
                        if let err = project.validation() { Text(err).foregroundStyle(.orange).font(.caption) }
                        if safetyAssessment.isHighRisk {
                            GlassBadge(text: safetyAssessment.summary, color: .red, icon: "exclamationmark.shield.fill")
                        }
                        Text("断言读取透传字节流，不等同于业务应答；真实设备需自行定义帧边界及指令安全条件。").font(.caption).foregroundStyle(.secondary)
                    }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(minWidth:260,idealWidth:330)
                results.frame(minWidth:280,idealWidth:360)
            }
            if !app.automationError.isEmpty { Text(app.automationError).foregroundStyle(.red).font(.callout) }
            if !notice.isEmpty { Text(notice).font(.callout).foregroundStyle(.secondary) }
        }.padding(16)
        .inspector(isPresented: $showInspector) {
            StudioInspectorContainer(title: "自动化安全检查器", subtitle: project.name) {
                InspectorSectionHeader(title: "运行状态", systemImage: "play.circle")
                InspectorMetricRow(label: "状态", value: app.automationRunning ? (app.automationPaused ? "已暂停" : "运行/清理中") : "空闲", monospaced: false)
                InspectorMetricRow(label: "步骤数", value: "\(project.steps.count) / 100")
                InspectorMetricRow(label: "已选目标", value: "\(targets.count) / 16")
                InspectorMetricRow(label: "仅限虚拟设备", value: project.virtualOnly ? "是" : "否", monospaced: false)
                Divider()
                InspectorSectionHeader(title: "危险指令互锁", systemImage: "shield.lefthalf.filled")
                Text(safetyAssessment.summary).font(.caption).foregroundStyle(safetyAssessment.isHighRisk ? .red : .secondary)
                if let r = app.automationReport {
                    Divider()
                    InspectorSectionHeader(title: "最近报告关联", systemImage: "waveform.path.ecg")
                    InspectorMetricRow(label: "通过", value: "\(r.passed)/\(r.results.count)")
                    InspectorMetricRow(label: "关联波形通道", value: "\(r.waveforms?.count ?? 0)")
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showInspector.toggle() } label: { Label("检查器", systemImage: "sidebar.trailing") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .onAppear { if selectedStep == nil { selectedStep = project.steps.first?.id } }
        .confirmationDialog("确认启动测试？",isPresented:$confirmation,titleVisibility:.visible) {
            Button("启动 \(pendingTargets.count) 台设备") {
                if let p = pendingProject {
                    let nonVirtual = pendingTargets.contains { id in app.devices.first(where: { $0.id == id })?.transport != .virtualSim }
                    if nonVirtual && CommandSafetyGuard.assess(project: p).isHighRisk {
                        dangerConfirmation = true
                        return
                    }
                    _ = app.startAutomation(p, devices: pendingTargets, confirmedDangerous: false)
                }
                pendingProject = nil; pendingTargets.removeAll()
            }
            Button("取消",role:.cancel) { pendingProject = nil; pendingTargets.removeAll() }
        } message: { Text("运行会锁定目标连接和步骤。真实设备的指令可能触发物理动作，请确保安全。停止不能撤回已提交的数据。") }
        .confirmationDialog("二次确认：检测到高危控制关键词",isPresented:$dangerConfirmation,titleVisibility:.visible) {
            Button("我已核对物理安全，继续执行",role:.destructive) {
                if let p = pendingProject { _ = app.startAutomation(p, devices: pendingTargets, confirmedDangerous: true) }
                pendingProject = nil; pendingTargets.removeAll()
            }
            Button("取消执行",role:.cancel) { pendingProject = nil; pendingTargets.removeAll() }
        } message: { Text(pendingProject.map { CommandSafetyGuard.assess(project: $0).summary } ?? "") }
    }
    private var header: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("Automation & Test Engine").font(.title2.bold())
            HStack {
                Menu("测试模板") { ForEach(Array(AutoProject.templates.enumerated()),id:\.offset) { _,p in Button(p.name) { project = p; selectedStep = p.steps.first?.id } } }
                Button("导入工程",action:importProject); Button("导出工程") { exportProject() }
                Spacer()
                if app.automationRunning {
                    Button(app.automationPaused ? "继续" : "暂停") { app.automationPaused ? app.resumeAutomation() : app.pauseAutomation() }.actionStyle()
                    Button("取消任务",role:.destructive) { app.cancelAutomation() }.actionStyle(tint:.red)
                } else {
                    Button { pendingProject = project; pendingTargets = targets; confirmation = true } label: { Label("启动测试",systemImage:"play.fill") }.actionStyle(prominent:true).disabled(project.validation() != nil || targets.isEmpty || targets.count > 16)
                }
            }.glassGroup()
        }
    }
    private func editor(_ s: Binding<AutoStep>,index:Int) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text("步骤 \(index+1)").font(.headline)
            Picker("类型",selection:s.kind) { ForEach(AutoKind.allCases) { Text($0.label).tag($0) } }
            if [.send,.expect].contains(s.wrappedValue.kind) {
                Picker("编码",selection:s.encoding) { ForEach(AutoEncoding.allCases) { Text($0.rawValue.uppercased()).tag($0) } }
                TextField("内容（支持 ${变量名}）",text:s.text,axis:.vertical).lineLimit(2...5)
            }
            if s.wrappedValue.kind == .expect { Toggle("精确字节匹配（JSON 始终完整匹配）",isOn:s.exact); TextField("捕获变量（可选）",text:s.name) }
            if s.wrappedValue.kind == .checksum { Stepper("帧字节数：\(s.wrappedValue.count)",value:s.count,in:2...4096); TextField("捕获变量（可选，HEX）",text:s.name) }
            if [.variable,.branch].contains(s.wrappedValue.kind) { TextField("变量名称",text:s.name); TextField("值（支持变量替换）",text:s.text) }
            if [.branch,.repeatSteps].contains(s.wrappedValue.kind) { TextField("跳转行号（从 1 开始）",value:s.target,format:.number) }
            if s.wrappedValue.kind == .repeatSteps { Stepper("执行次数：\(s.wrappedValue.count)",value:s.count,in:2...20) }
            TextField(s.wrappedValue.kind == .delay ? "延时（ms）" : "超时（ms）",value:s.timeoutMS,format:.number)
        }.textFieldStyle(.roundedBorder)
    }
    private var results: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack { Text("运行结果").font(.headline); Spacer(); Text(app.automationRunning ? (app.automationPaused ? "已暂停" : "运行/清理中") : "空闲").font(.caption) }
            if !app.archivedReports.isEmpty { Menu("历史报告（本机）") { ForEach(app.archivedReports,id:\.task) { report in Menu(report.project+" · "+String(report.task.uuidString.prefix(8))) { ForEach(["html","csv","json"],id:\.self) { format in Button(format.uppercased()) { exportReport(report,format:format) } } } } } }
            if let report = app.automationReport {
                Text("\(report.passed)/\(report.results.count) 通过 · \(report.results.map(\.elapsed).max() ?? 0, specifier:"%.2f") s").monospacedDigit()
                List(selection:$selectedResult) {
                    ForEach(report.results) { r in VStack(alignment:.leading) { Text(app.workspace.aliases[r.device] ?? r.device).lineLimit(1); Text("\(r.status.rawValue) · 步骤 \(r.step) · \(r.reason)").font(.caption).foregroundStyle(.secondary) }.tag(r.device) }
                }.frame(minHeight:100,idealHeight:150)
                if let r = report.results.first(where:{$0.device == selectedResult}) ?? report.results.first {
                    Text("步骤时间轴").font(.headline)
                    List(r.trace) { trace in VStack(alignment:.leading) { Text("\(trace.elapsed,specifier:"%.2f") s · #\(trace.step) · \(trace.status)").font(.caption.monospacedDigit()); Text(trace.detail).font(.caption) } }
                }
                Menu("导出测试报告") { ForEach(["html","csv","json"],id:\.self) { format in Button(format.uppercased()) { exportReport(report,format:format) } } }.disabled(app.automationRunning)
            } else { Text("尚未启动测试").foregroundStyle(.secondary); Spacer() }
        }.padding(10)
    }
    private func move(_ delta:Int) { if let i = currentIndex, project.steps.indices.contains(i+delta) { project.steps.swapAt(i,i+delta) } }
    private func importProject() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = false; p.canChooseDirectories = false
        guard p.runModal() == .OK, let url = p.url else { return }
        do { let f = try FileHandle(forReadingFrom:url); defer { try? f.close() }; let d = try f.read(upToCount:1024*1024+1) ?? Data(); project = try AutoProject.decode(d); selectedStep = project.steps.first?.id; targets.removeAll(); notice = "工程已导入，未发送指令" } catch { notice = error.localizedDescription }
    }
    private func save(_ data:Data,name:String) { let p = NSSavePanel(); p.nameFieldStringValue = name; guard p.runModal() == .OK, let url = p.url else { return }; do { try data.write(to:url,options:.atomic); notice = "已导出 \(url.lastPathComponent)" } catch { notice = error.localizedDescription } }
    private func exportProject() { if let e = project.validation() { notice = e; return }; do { save(try JSONEncoder().encode(project),name:"automation-project.json") } catch { notice = error.localizedDescription } }
    private func exportReport(_ report:AutoReport,format:String) {
        do { let d:Data; switch format { case "html": d = Data(report.html().utf8); case "csv": d = Data(report.csv().utf8); default: d = try JSONEncoder().encode(report) }; save(d,name:"automation-report.\(format)") } catch { notice = error.localizedDescription }
    }
}
