import SwiftUI
import AppKit
import Combine

struct AnalysisView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openWindow) private var openWindow
    @SceneStorage("analysis.inspectorVisible") private var showInspector = true
    @SceneStorage("analysis.configWidth") private var configWidth = 265.0

    @State private var channels: [AnalysisChannel] = [AnalysisChannel()]
    @State private var shown = CaptureSnapshot(series: [])
    @State private var streamReader: StreamingCaptureReader? = nil
    @State private var visibleRows: [UUID: [Double]] = [:]
    @State private var fftBins: [SpectrumBin] = []
    @State private var waveMetrics: WaveMeasurements?
    @State private var active = false
    @State private var freeze = false
    @State private var offline = false
    @State private var play = false
    @State private var position = 1.0
    @State private var speed = 1.0
    @State private var zoom = 1.0
    @State private var cursorA = 0.25
    @State private var cursorB = 0.75
    @State private var window = SpectrumWindow.hann
    @State private var psd = false
    @State private var selected: UUID?
    @State private var notice = ""
    @State private var mode = "wave"
    @State private var archiveFiles: [URL] = []
    @State private var segmentFiles: [URL] = []
    @State private var recording = false
    @State private var recordStatus = ""
    @State private var mqtt: [DeviceMQTTEvent] = []

    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    private var series: CaptureSeries? { shown.series.first { $0.id == selected } ?? shown.series.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Professional Data Analysis").font(.title2.bold())
                    Text("RX 软件波形/FFT/协议分析 · 支持跨文件磁盘流式回放与串口 Modbus RTU 静默分帧")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("离线正弦示例") { demo() }.actionStyle()
                Button(active ? "停止采集" : "开始采集") {
                    if active {
                        app.stopCapture(); active = false
                        if !offline && !freeze { shown = app.captureSnapshot() }
                    } else { start() }
                }.actionStyle(prominent: true)
            }.glassGroup()

            Picker("工作区", selection: $mode) {
                Text("波形 / FFT").tag("wave")
                Text("协议解析").tag("protocol")
                Text("MQTT 消息").tag("mqtt")
            }.pickerStyle(.segmented)

            if mode == "protocol" {
                ProtocolAnalysisView()
            } else if mode == "mqtt" {
                mqttPanel
            } else {
                HSplitView {
                    configuration
                        .frame(minWidth: 220, idealWidth: configWidth, maxWidth: 340)
                        .background(GeometryReader { p in
                            Color.clear.onChange(of: p.size.width) { _, w in
                                if w.isFinite && w >= 220 && w <= 340 { configWidth = w }
                            }
                        })
                    charts.frame(minWidth: 360)
                }
            }
            if !notice.isEmpty {
                Text(notice).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(10)
        .inspector(isPresented: $showInspector) { inspector }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { openWindow(id: "analysis") } label: { Label("独立窗口", systemImage: "macwindow") }
                Button { showInspector.toggle() } label: { Label("测量检查器", systemImage: "sidebar.trailing") }
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .onAppear {
            active = app.captureActive
            if active { shown = app.captureSnapshot() }
            archiveFiles = app.captureArchive.files()
            segmentFiles = app.captureSegmentArchive.files()
        }
        .onReceive(timer) { _ in
            if mode == "mqtt" { mqtt = app.mqttAnalysisEvents }
            let wasActive = active; active = app.captureActive; recording = app.captureRecording; recordStatus = app.captureRecordStatus
            if !offline && !freeze && (active || wasActive) {
                let next = app.captureSnapshot()
                if next.series != shown.series || next.captureID != shown.captureID { shown = next }
            }
            if offline && play {
                let duration: Double
                if let reader = streamReader {
                    duration = reader.totalDurationSeconds
                } else {
                    duration = shown.series.map { Double($0.samples.count) / $0.channel.rate }.max() ?? 0
                }
                position = min(1, position + 0.25 * speed / max(0.25, duration))
                if position >= 1 { play = false }
            }
        }
        .onChange(of: shown) { _, _ in refreshDerived() }
        .onChange(of: position) { _, _ in refreshWindowOrDerived() }
        .onChange(of: zoom) { _, _ in refreshWindowOrDerived() }
        .onChange(of: window) { _, _ in refreshDerived() }
        .onChange(of: selected) { _, _ in refreshDerived() }
        .onChange(of: freeze) { _, value in if !value && !offline { shown = app.captureSnapshot() } }
    }

    private var configuration: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("采集通道").font(.headline)
                ForEach($channels) { $c in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            TextField("名称", text: $c.name)
                            Button(role: .destructive) {
                                let id = c.id; channels.removeAll { $0.id == id }
                            } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("删除通道")
                        }
                        Picker("设备", selection: $c.device) {
                            Text("选择已就绪设备").tag("")
                            if !c.device.isEmpty && !app.readyDevices.contains(where: { $0.id == c.device }) {
                                Text(c.device + "（未就绪）").tag(c.device)
                            }
                            ForEach(app.readyDevices) { d in Text(d.name).tag(d.id) }
                        }
                        Picker("格式", selection: $c.encoding) {
                            ForEach(SampleEncoding.allCases) { Text($0.rawValue).tag($0) }
                        }
                        if c.encoding == .adcReference {
                            TextField("ADC 通道索引（0～7）", text: $c.field)
                            Text("参考帧序号不连续、CRC 错误或采样率不匹配时停止该通道。").font(.caption)
                        }
                        if c.encoding == .jsonField || c.encoding == .ndjson || c.encoding == .jsonStream {
                            TextField("JSON 键 / $.a[0].b / $['k']", text: $c.field)
                            Text(c.encoding == .jsonStream ? "支持拼接/跨包多行 JSON 对象流与噪声恢复。" : c.encoding == .ndjson ? "每行一个 JSON；支持分包和粘包。" : "每次接收须包含完整 JSON 对象。").font(.caption)
                        }
                        if app.devices.first(where: { $0.id == c.device })?.transport == .mqtt {
                            TextField("精确 Topic", text: $c.topic)
                        }
                        TextField("采样率 Hz", value: $c.rate, format: .number)
                        TextField("单位", text: $c.unit)
                        TextField("缩放系数", value: $c.scale, format: .number)
                        Picker("触发", selection: $c.edge) { ForEach(TriggerEdge.allCases) { Text($0.rawValue).tag($0) } }
                        if c.edge != .rolling {
                            TextField("触发电平", value: $c.level, format: .number)
                            Text("触发后保留 256 个样本并停止该通道。").font(.caption)
                        }
                    }.padding(8).panel(cornerRadius: 10)
                }.disabled(active)

                Button("添加通道") {
                    var c = AnalysisChannel(); c.name = "CH\(channels.count + 1)"; channels.append(c)
                }.disabled(active || channels.count >= 8)

                HStack {
                    Button("保存采集工程") { saveProject() }
                    Button("打开采集工程") { loadProject() }.disabled(active)
                }

                Divider()
                Text("跨文件回放与采集归档").font(.headline)
                Button("跨文件磁盘流式回放") { openStreamingPlayback() }.actionStyle(prominent: true).disabled(segmentFiles.isEmpty)
                Button("合并连续磁盘分段（≤32768）") { joinSegments() }.disabled(segmentFiles.isEmpty)

                Button(recording ? "停止分段记录" : "开始分段记录") {
                    if recording { app.stopCaptureRecording() }
                    else if !app.startCaptureRecording() { notice = "当前没有采集或上一记录仍在落盘" }
                    recording = app.captureRecording
                }.disabled(!active && !recording)
                Text(recordStatus).font(.caption).foregroundStyle(.secondary)
                Button("刷新记录列表") {
                    segmentFiles = app.captureSegmentArchive.files()
                    archiveFiles = app.captureArchive.files()
                }
                Text("磁盘分段（\(segmentFiles.count) 份）").font(.caption.bold())
                ForEach(segmentFiles, id: \.self) { url in
                    Button { load(url) } label: { Text(url.lastPathComponent).font(.caption).lineLimit(1) }.buttonStyle(.plain)
                }
                Button("保存当前快照") {
                    do { try app.captureArchive.save(shown); archiveFiles = app.captureArchive.files(); notice = "快照已归档" }
                    catch { notice = error.localizedDescription }
                }.disabled(shown.series.isEmpty)
                Button("导入 JSON 快照") {
                    let p = NSOpenPanel(); p.allowsMultipleSelection = false
                    if p.runModal() == .OK, let url = p.url { load(url) }
                }
                ForEach(archiveFiles, id: \.self) { url in
                    Button { load(url) } label: { Text(url.lastPathComponent).font(.caption).lineLimit(1) }.buttonStyle(.plain)
                }
                Menu("导出数据") {
                    ForEach(["json", "csv", "bgw"], id: \.self) { f in Button(f.uppercased()) { export(f) } }
                }.disabled(shown.series.isEmpty)
            }.padding(8)
        }
    }

    private var charts: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("冻结显示", isOn: $freeze).disabled(offline)
                Button("显示当前采集") {
                    streamReader = nil; offline = false; freeze = false; play = false; position = 1; shown = app.captureSnapshot()
                }.disabled(!offline)
                if let reader = streamReader {
                    GlassBadge(text: "磁盘流式回放 · \(reader.segments.count) 分段 · LRU \(reader.cachedSegmentCount)/\(StreamingCaptureReader.maxCachedSegments)", color: .teal, icon: "externaldrive")
                }
                Spacer()
            }
            if offline {
                HStack {
                    Button(play ? "暂停回放" : "播放") { if position >= 1 { position = 0 }; play.toggle() }
                    Picker("速度", selection: $speed) {
                        ForEach([0.5, 1, 2, 4], id: \.self) { Text("\($0, format: .number)×").tag($0) }
                    }.frame(width: 110)
                }
            }
            HStack {
                Text("位置").font(.caption)
                Slider(value: $position, in: 0...1).accessibilityLabel("时间轴位置")
                Text("缩放").font(.caption)
                Slider(value: $zoom, in: 1...16).accessibilityLabel("波形缩放")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(shown.series) { s in
                        let v = visible(s)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Button("\(s.channel.name) · \(s.channel.source) · \(s.channel.unit)") { selected = s.id }
                                    .buttonStyle(.plain).font(.headline)
                                Spacer()
                                Text("Fs \(s.channel.rate, format: .number) Hz · \(v.count) 样本 · \(s.stopped ? "已停止" : "实时")")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            PlotCanvas(values: v, color: .accentColor, cursors: s.id == series?.id ? [cursorA, cursorB] : [])
                                .frame(height: 135)
                                .accessibilityLabel("\(s.channel.name) 波形，\(v.count) 样本")
                            if let error = s.error { Text(error).font(.caption).foregroundStyle(.orange) }
                            if !v.isEmpty {
                                let startSec = Double(s.first) / s.channel.rate
                                let endSec = Double(s.first + UInt64(max(0, v.count - 1))) / s.channel.rate
                                Text("\(startSec, format: .number) – \(endSec, format: .number) s · Y \(v.min() ?? 0, format: .number) … \(v.max() ?? 0, format: .number) \(s.channel.unit)")
                                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }.padding(8).panel(cornerRadius: 10)
                    }
                    if let s = series {
                        let bins = fftBins
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("FFT · \(s.channel.name)").font(.headline)
                                Spacer()
                                Picker("窗函数", selection: $window) { ForEach(SpectrumWindow.allCases) { Text($0.rawValue).tag($0) } }
                                Toggle("PSD", isOn: $psd)
                            }
                            PlotCanvas(values: bins.map { psd ? $0.psd : $0.amplitude }, color: .teal, cursors: [cursorA])
                                .frame(height: 140)
                                .accessibilityLabel("FFT 频谱，\(bins.count) 频点")
                            Text("0–\(s.channel.rate / 2, format: .number) Hz · \(psd ? s.channel.unit + "²/Hz" : s.channel.unit + " peak") · 不可识别已混叠信号")
                                .font(.caption).foregroundStyle(.secondary)
                            if let peak = bins.dropFirst().max(by: { $0.amplitude < $1.amplitude }), peak.amplitude > 0 {
                                Text("最大非 DC 频点：\(peak.hz, format: .number) Hz").font(.caption.monospacedDigit())
                            }
                            if !bins.isEmpty {
                                let bin = bins[min(bins.count - 1, Int(Double(bins.count - 1) * cursorA))]
                                Text("频谱光标：\(bin.hz, format: .number) Hz · \(psd ? bin.psd : bin.amplitude, format: .number)").font(.caption.monospacedDigit())
                            }
                        }.padding(8).panel(cornerRadius: 10)
                    }
                    if shown.series.isEmpty {
                        ContentUnavailableView("等待采集", systemImage: "waveform", description: Text("配置设备和采样格式，或点击「离线正弦示例」。"))
                    }
                }
            }
        }.padding(8)
    }

    private var inspector: some View {
        StudioInspectorContainer(title: "测量检查器", subtitle: series?.channel.name) {
            if let s = series {
                let v = visible(s)
                InspectorSectionHeader(title: "通道来源", systemImage: "antenna.radiowaves.left.and.right")
                InspectorMetricRow(label: "来源", value: s.channel.source, monospaced: false)
                InspectorMetricRow(label: "设备", value: s.channel.device, monospaced: false)
                InspectorMetricRow(label: "Nyquist", value: "\(s.channel.rate / 2) Hz")
                if let reader = streamReader, let total = reader.totalSamplesByChannel[s.id] {
                    InspectorMetricRow(label: "跨文件总样本", value: "\(total)")
                }

                Divider()
                InspectorSectionHeader(title: "时域统计", systemImage: "function")
                if let m = waveMetrics {
                    measurement("最小", m.min, s.channel.unit)
                    measurement("最大", m.max, s.channel.unit)
                    measurement("平均", m.mean, s.channel.unit)
                    measurement("RMS", m.rms, s.channel.unit)
                    measurement("峰峰值", m.peakToPeak, s.channel.unit)
                    if let f = m.frequency { measurement("频率估计", f, "Hz") }
                    if let p = m.period { measurement("周期估计", p, "s") }
                }

                Divider()
                InspectorSectionHeader(title: "双光标测量", systemImage: "ruler")
                Slider(value: $cursorA, in: 0...1).accessibilityLabel("光标 A")
                Slider(value: $cursorB, in: 0...1).accessibilityLabel("光标 B")
                if !v.isEmpty {
                    let a = Int(Double(v.count - 1) * cursorA)
                    let b = Int(Double(v.count - 1) * cursorB)
                    let dt = Double(b - a) / s.channel.rate
                    measurement("Δt", dt, "s")
                    if abs(dt) > 1e-12 { measurement("1/|Δt|", 1.0 / abs(dt), "Hz") }
                    measurement("ΔY", v[b] - v[a], s.channel.unit)
                }
                if let task = shown.automationTask {
                    Divider()
                    InspectorSectionHeader(title: "关联自动化任务", systemImage: "checklist")
                    Text(task.uuidString).font(.caption2.monospaced()).textSelection(.enabled)
                }
            } else {
                Text("选择任一通道以查看统计与光标测量。").font(.caption).foregroundStyle(.secondary)
            }
            Text("频率为均值上升穿越估计，采样率必须由固件实际提供。").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var mqttPanel: some View {
        List(mqtt.reversed()) { row in
            VStack(alignment: .leading) {
                Text(row.event.topic).font(.headline).textSelection(.enabled)
                Text("\(row.device) · QoS \(row.event.qos) · \(row.event.payloadBytes) B · Retain \(row.event.retain ? "yes" : "no") · DUP \(row.event.duplicate ? "yes" : "no")").font(.caption)
                Text(row.event.timestamp, style: .time).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func measurement(_ label: String, _ x: Double, _ unit: String) -> some View {
        InspectorMetricRow(label: label, value: String(format: "%.6g", x) + " " + unit)
    }

    private func visible(_ s: CaptureSeries) -> [Double] { visibleRows[s.id] ?? [] }

    private func computeVisible(_ s: CaptureSeries) -> [Double] {
        if streamReader != nil { return s.samples }
        let count = s.samples.count; guard count > 0 else { return [] }
        let end = max(0, min(count, Int(Double(count) * position)))
        let n = max(1, Int(Double(count) / zoom))
        return Array(s.samples[max(0, end - n)..<end])
    }

    private func refreshWindowOrDerived() {
        if let reader = streamReader {
            if let snap = try? reader.snapshotWindow(position: position, zoom: zoom) {
                shown = snap
                return
            }
        }
        refreshDerived()
    }

    private func refreshDerived() {
        let rows = Dictionary(uniqueKeysWithValues: shown.series.map { ($0.id, computeVisible($0)) })
        visibleRows = rows
        guard let s = series, let v = rows[s.id] else { fftBins = []; waveMetrics = nil; return }
        var n = 1; while n * 2 <= min(2048, v.count) { n *= 2 }
        fftBins = FFTAnalysis.spectrum(Array(v.suffix(n)), rate: s.channel.rate, window: window)
        waveMetrics = WaveMeasurements.measure(v, rate: s.channel.rate)
    }

    private func start() {
        do {
            try app.startCapture(channels)
            streamReader = nil; active = true; offline = false; freeze = false; play = false; zoom = 1; position = 1
            shown = app.captureSnapshot(); notice = "已开始接收采集，不发送指令"
        } catch { notice = error.localizedDescription }
    }

    private func demo() {
        streamReader = nil
        var c = AnalysisChannel(); c.device = "OFFLINE-SINE"; c.name = "离线正弦"; c.source = "数学模拟（非硬件）"; c.rate = 1024; c.unit = "V"
        let samples = (0..<2048).map { 2 * sin(2 * Double.pi * 64 * Double($0) / c.rate) }
        shown = CaptureSnapshot(series: [CaptureSeries(channel: c, first: 0, samples: samples, stopped: true)])
        offline = true; position = 1; play = false; selected = c.id; notice = "已载入 64 Hz 数学正弦示例"
    }

    private func load(_ url: URL) {
        do {
            streamReader = nil
            shown = try CaptureArchive.load(url)
            offline = true; play = false; position = 1; selected = nil; notice = "离线快照：不访问设备"
        } catch { notice = error.localizedDescription }
    }

    private func openStreamingPlayback() {
        do {
            let reader = try StreamingCaptureReader.open(urls: segmentFiles, expectedCaptureID: shown.captureID)
            streamReader = reader
            offline = true; play = false; position = 1; zoom = 1; selected = nil
            shown = try reader.snapshotWindow(position: position, zoom: zoom)
            let maxSamples = reader.totalSamplesByChannel.values.max() ?? 0
            notice = "跨文件磁盘流式回放就绪：\(reader.segments.count) 个连续分段，单通道最高 \(maxSamples) 样本（LRU 按需读取）"
        } catch { notice = error.localizedDescription }
    }

    private func saveProject() {
        do {
            let project = EmbeddedCaptureProject(channels: channels)
            guard project.valid else { throw EmbeddedError.invalid("先选择有效设备及通道") }
            let p = NSSavePanel(); p.nameFieldStringValue = "capture-project.json"
            if p.runModal() == .OK, let u = p.url {
                try JSONEncoder().encode(project).write(to: u, options: .atomic)
                notice = "配置已保存，不启动采集"
            }
        } catch { notice = error.localizedDescription }
    }

    private func loadProject() {
        let p = NSOpenPanel()
        if p.runModal() == .OK, let u = p.url {
            do {
                channels = try EmbeddedCaptureProject.decode(EmbeddedProjectScan.readBounded(u, max: 1024 * 1024)).channels
                notice = "配置已载入；开始采集时重新绑定会话"
            } catch { notice = error.localizedDescription }
        }
    }

    private func joinSegments() {
        do {
            streamReader = nil
            let partsAll = try segmentFiles.map { try CaptureArchive.load($0) }
            guard let run = shown.captureID ?? partsAll.first?.captureID else { throw EmbeddedError.invalid("没有采集任务") }
            let parts = partsAll.filter { $0.captureID == run }
            shown = try CaptureJoin.merge(parts); offline = true; play = false; position = 1; selected = nil
            notice = "连续分段已合并，离线回放"
        } catch { notice = error.localizedDescription }
    }

    private func export(_ format: String) {
        do {
            let data: Data
            switch format {
            case "csv": data = Data(shown.csv().utf8)
            case "bgw": data = try shown.binary()
            default: data = try JSONEncoder().encode(shown)
            }
            let p = NSSavePanel(); p.nameFieldStringValue = "capture.\(format)"
            if p.runModal() == .OK, let url = p.url {
                try data.write(to: url, options: .atomic); notice = "导出成功"
            }
        } catch { notice = error.localizedDescription }
    }
}

private struct PlotCanvas: View {
    let values: [Double]
    let color: Color
    let cursors: [Double]
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            guard w > 0, h > 0 else { return }
            var grid = Path()
            for i in 0...4 {
                let y = h * CGFloat(i) / 4
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: w, y: y))
            }
            context.stroke(grid, with: .color(.secondary.opacity(0.2)), lineWidth: 0.5)

            if let dec = WaveformDecimator.decimate(values, maxBuckets: max(16, min(1600, Int(w)))),
               !dec.columns.isEmpty {
                let range = max(1e-12, dec.max - dec.min)
                let flat = dec.max == dec.min
                var path = Path()
                for (i, col) in dec.columns.enumerated() {
                    let x = w * CGFloat(col.xFraction)
                    let y1 = flat ? h / 2 : h * CGFloat(1 - (col.minVal - dec.min) / range)
                    let y2 = flat ? h / 2 : h * CGFloat(1 - (col.maxVal - dec.min) / range)
                    if i == 0 { path.move(to: CGPoint(x: x, y: y1)) } else { path.addLine(to: CGPoint(x: x, y: y1)) }
                    if y2 != y1 { path.addLine(to: CGPoint(x: x, y: y2)) }
                }
                context.stroke(path, with: .color(color), lineWidth: 1.25)
            }

            for (i, c) in cursors.enumerated() {
                var p = Path()
                p.move(to: CGPoint(x: w * CGFloat(c), y: 0))
                p.addLine(to: CGPoint(x: w * CGFloat(c), y: h))
                context.stroke(p, with: .color(i == 0 ? .orange : .purple), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct ProtocolAnalysisView: View {
    @EnvironmentObject var app: AppState
    @State private var device = ""
    @State private var topic = ""
    @State private var rtuSilenceMs = 25.0
    @State private var live = false
    @State private var showLive = false
    @State private var liveFrames: [AnalyzedFrame] = []
    @State private var liveSummary = ""
    private let timer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    @State private var config = BinaryFrameConfig()
    @State private var header = "A5 5A"; @State private var footer = ""; @State private var input = "A5 5A 01 02 03 04"
    @State private var frames: [AnalyzedFrame] = []; @State private var parser = BinaryFrameParser(config: BinaryFrameConfig()); @State private var note = ""; @State private var mode = "custom"
    @State private var fieldOffset = 2; @State private var fieldWidth = 2; @State private var fieldOrder = AnalysisByteOrder.little

    var body: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("协议配置 / 离线字节输入").font(.headline)
                    Picker("协议", selection: $mode) {
                        Text("自定义").tag("custom")
                        Text("Modbus RTU").tag("rtu")
                        Text("Modbus TCP").tag("tcp")
                    }
                    if mode == "custom" {
                        TextField("帧头 HEX", text: $header)
                        TextField("帧尾 HEX", text: $footer)
                        Toggle("动态长度", isOn: $config.dynamic)
                        if config.dynamic {
                            TextField("长度字段偏移", value: $config.lengthOffset, format: .number)
                            Picker("长度字段字节数", selection: $config.lengthWidth) { Text("1").tag(1); Text("2").tag(2) }
                            TextField("总长度调整量", value: $config.lengthAdjustment, format: .number)
                            Picker("长度字节序", selection: $config.order) { ForEach(AnalysisByteOrder.allCases) { Text($0.rawValue).tag($0) } }
                        } else {
                            TextField("固定帧长", value: $config.fixedLength, format: .number)
                        }
                        Picker("CRC", selection: $config.crc) { ForEach(AnalysisCRC.allCases) { Text($0.rawValue).tag($0) } }
                        Picker("CRC 字节序", selection: $config.crcOrder) { ForEach(AnalysisByteOrder.allCases) { Text($0.rawValue).tag($0) } }
                        Button("应用配置 / 重置解析器") { apply() }
                    }
                    if mode == "rtu" {
                        TextField("串口 RTU 静默间隔 (ms, 2–500)", value: $rtuSilenceMs, format: .number)
                        Text("串口 RTU 按波特率 T3.5 与主机 USB 抖动余量取大值执行静默分帧（主机侧定时，不等同于硬件 UART 定时器）；UDP/MQTT 使用显式消息边界。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("实时帧解析").font(.headline)
                    Picker("设备", selection: $device) {
                        Text("选择设备").tag("")
                        ForEach(app.readyDevices) { d in Text(d.name).tag(d.id) }
                    }.disabled(live)
                    if app.engine.universalConfiguration(device)?.kind == .mqtt {
                        TextField("精确 Topic", text: $topic).disabled(live)
                    }
                    Button(live ? "停止实时解析" : "开始实时解析") {
                        if live {
                            app.stopLiveProtocol(); live = false
                        } else if let c = (mode == "custom" ? configuration() : BinaryFrameConfig()),
                                  app.startLiveProtocol(device: device, topic: topic, config: c, mode: mode, rtuSilenceMs: rtuSilenceMs) {
                            live = true; showLive = true
                        } else {
                            note = "配置或设备无效（TCP 仅支持 TCP 会话，RTU 支持串口/UDP/MQTT）"
                        }
                    }.disabled(!live && device.isEmpty)
                    Toggle("显示实时结果", isOn: $showLive)
                    TextField("输入 HEX 字节", text: $input, axis: .vertical).lineLimit(3...8)
                    Button("送入离线解析器") { feed() }.actionStyle(prominent: true)
                    Divider()
                    Text("字段提取").font(.headline)
                    TextField("偏移", value: $fieldOffset, format: .number)
                    TextField("宽度（1–8）", value: $fieldWidth, format: .number)
                    Picker("字节序", selection: $fieldOrder) { ForEach(AnalysisByteOrder.allCases) { Text($0.rawValue).tag($0) } }
                }.padding(12)
            }.frame(minWidth: 300)

            VStack(alignment: .leading) {
                Text(showLive ? liveSummary : note).font(.callout).textSelection(.enabled)
                List(showLive ? liveFrames : frames) { f in
                    VStack(alignment: .leading) {
                        Text(f.reason).foregroundStyle(f.valid ? Color.primary : .red).font(.headline)
                        Text(f.bytes.prefix(256).map { String(format: "%02X", $0) }.joined(separator: " "))
                            .font(.caption.monospaced()).textSelection(.enabled)
                        if let signed = ProtocolNumber.signed(f.bytes, offset: fieldOffset, width: fieldWidth, order: fieldOrder),
                           let unsigned = ProtocolNumber.unsigned(f.bytes, offset: fieldOffset, width: fieldWidth, order: fieldOrder) {
                            Text("signed \(signed) · unsigned \(unsigned)").font(.caption.monospacedDigit())
                        }
                    }
                }
            }.padding(8).frame(minWidth: 300)
        }
        .onReceive(timer) { _ in
            if app.liveProtocol?.active == true {
                app.flushLiveProtocolSilence()
            }
            live = app.liveProtocol?.active == true
            if showLive {
                liveFrames = app.liveProtocol?.frames ?? []
                liveSummary = app.liveProtocol?.summary ?? "尚未解析"
            }
        }
    }

    private func hex(_ s: String) -> [UInt8]? {
        guard s.utf8.count <= 524288 else { return nil }
        let chars = s.filter { !$0.isWhitespace }
        guard chars.count <= 262144, chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []; var i = chars.startIndex
        while i < chars.endIndex {
            let e = chars.index(i, offsetBy: 2)
            guard let v = UInt8(chars[i..<e], radix: 16) else { return nil }
            out.append(v); i = e
        }
        return out
    }

    private func configuration() -> BinaryFrameConfig? {
        guard let h = hex(header), let f = hex(footer) else { return nil }
        var c = config; c.header = h; c.footer = f; return c.valid ? c : nil
    }

    private func apply() {
        guard let c = configuration() else { note = "配置无效"; return }
        parser = BinaryFrameParser(config: c); frames = []; note = "已重置"
    }

    private func feed() {
        showLive = false
        guard let b = hex(input) else { note = "非法 HEX"; return }
        if mode == "custom" {
            frames.append(contentsOf: parser.feed(Data(b)))
            frames = Array(frames.suffix(100))
            note = "有效 \(parser.validCount) · 异常 \(parser.errors) · 跳过字节 \(parser.discarded)"
        } else {
            let m = mode == "rtu" ? ModbusAnalysis.rtu(Data(b)) : ModbusAnalysis.tcp(Data(b))
            let reason = m.map {
                let exc = $0.exception ? " · EXC \($0.exceptionDescription ?? "未知")" : ""
                return "Unit \($0.unit) · FC \($0.function) (\($0.functionName))\(exc) · Tx \($0.transaction.map { String($0) } ?? "—")"
            } ?? "无效 Modbus 帧"
            frames = [AnalyzedFrame(bytes: b, valid: m != nil, reason: reason)]; note = reason
        }
    }
}
