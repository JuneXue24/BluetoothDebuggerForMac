import Foundation

// Versioned, flat sequence: bounded backward repeat and forward conditional branch.
enum AutoKind: String, Codable, CaseIterable, Identifiable {
    case send, delay, expect, variable, branch, repeatSteps, checksum, sessionEnd
    var id: Self { self }
    var label: String { switch self { case .send: return "发送"; case .delay: return "延时"; case .expect: return "接收断言"; case .variable: return "设置变量"; case .branch: return "条件跳转"; case .repeatSteps: return "循环"; case .checksum: return "SUM8 校验"; case .sessionEnd: return "等待会话失效" } }
}
enum AutoEncoding: String, Codable, CaseIterable, Identifiable {
    case utf8, hex, json
    var id: Self { self }
    func bytes(_ text: String) -> Data? {
        switch self {
        case .utf8: return Data(text.utf8)
        case .hex:
            let a = Array(text.filter { !$0.isWhitespace }); guard a.count % 2 == 0 else { return nil }
            var out = Data(); for i in stride(from: 0, to: a.count, by: 2) { guard a[i...i+1].allSatisfy({ $0.isASCII && $0.isHexDigit }), let b = UInt8(String(a[i...i+1]),radix:16) else { return nil }; out.append(b) }; return out
        case .json:
            let d = Data(text.utf8); return (try? JSONSerialization.jsonObject(with:d,options:.fragmentsAllowed)) == nil ? nil : d
        }
    }
    func canonicalJSON(_ d: Data) -> Data? {
        guard let obj = try? JSONSerialization.jsonObject(with:d,options:.fragmentsAllowed) else { return nil }
        return try? JSONSerialization.data(withJSONObject:obj,options:[.fragmentsAllowed,.sortedKeys])
    }
}
struct AutoStep: Codable, Identifiable, Equatable {
    var id = UUID(); var kind: AutoKind = .send; var text = ""; var encoding: AutoEncoding = .utf8
    var timeoutMS = 2000; var name = ""; var target = 1; var count = 2; var exact = false
}
struct AutoProject: Codable, Equatable {
    var version = 1; var name = "UART Echo"; var virtualOnly = true; var steps: [AutoStep] = []
    static func step(_ kind: AutoKind, _ text: String = "", encoding: AutoEncoding = .utf8, ms: Int = 2000, exact: Bool = false) -> AutoStep {
        AutoStep(kind:kind,text:text,encoding:encoding,timeoutMS:ms,exact:exact)
    }
    static var templates: [AutoProject] { [
        AutoProject(name:"UART 透传 Echo（虚拟）",steps:[step(.send,"PING"),step(.expect,"[MCU Echo] PING",exact:true)]),
        AutoProject(name:"SUM8 两字节数据包（外部接收样例）",virtualOnly:false,steps:[step(.checksum,"",ms:5000)]),
        AutoProject(name:"SmartLock 模拟状态（仅 Echo，非开锁）",steps:[step(.send,"STATUS"),step(.expect,"[MCU Echo] STATUS",exact:true)]),
        AutoProject(name:"LCD 模拟指令（仅 Echo，非屏幕验证）",steps:[step(.send,"LCD_TEST"),step(.expect,"[MCU Echo] LCD_TEST",exact:true)]),
        AutoProject(name:"BLE 会话失效观察（手动断开，不自动重连）",virtualOnly:false,steps:[step(.sessionEnd,"",ms:15000)]),
        AutoProject(name:"MQTT 自有 Echo 测试（需自行配置 Broker 回显 Topic）",virtualOnly:false,steps:[step(.send,"{\"probe\":\"ping\"}",encoding:.json),step(.expect,"{\"probe\":\"ping\"}",encoding:.json,ms:5000,exact:true)])
    ] }
    static func validName(_ name: String) -> Bool { !name.isEmpty && name.utf8.count <= 32 && name.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 } }
    func validation() -> String? {
        guard version == 1, !name.isEmpty, name.utf8.count <= 256, (1...100).contains(steps.count), Set(steps.map(\.id)).count == steps.count else { return "工程版本、名称、步骤数量或 ID 无效" }
        for (i,s) in steps.enumerated() {
            guard s.text.utf8.count <= 8192, s.name.utf8.count <= 32, (20...30000).contains(s.timeoutMS) else { return "步骤 \(i+1)：文本或时间越界" }
            switch s.kind {
            case .send,.expect:
                if !s.text.contains("${") { guard let d = s.encoding.bytes(s.text), !d.isEmpty, d.count <= 4096 else { return "步骤 \(i+1)：数据格式无效" } }
                if !s.name.isEmpty && !Self.validName(s.name) { return "步骤 \(i+1)：变量名称无效" }
            case .variable: if !Self.validName(s.name) { return "步骤 \(i+1)：变量名称无效" }
            case .branch: if !Self.validName(s.name) || !(s.target > i+1 && s.target <= steps.count+1) { return "步骤 \(i+1)：只允许向前分支" }
            case .repeatSteps: if !(s.target >= 1 && s.target <= i && (2...20).contains(s.count)) { return "步骤 \(i+1)：循环目标或次数无效" }
            case .checksum: if !(2...4096).contains(s.count) { return "SUM8 帧长度无效" }; if !s.name.isEmpty && !Self.validName(s.name) { return "变量名称无效" }
            case .sessionEnd: if i != steps.count-1 { return "等待断线必须为末步" }
            default: break
            }
        }; return nil
    }
    static func decode(_ d: Data) throws -> Self {
        guard d.count <= 1024*1024 else { throw AutoError.invalid("工程文件过大") }
        let p = try JSONDecoder().decode(Self.self,from:d); if let error = p.validation() { throw AutoError.invalid(error) }; return p
    }
}
enum AutoError: LocalizedError { case invalid(String); var errorDescription: String? { switch self { case .invalid(let s): return s } } }
enum AutoStatus: String, Codable { case running, passed, failed, cancelled }
struct AutoTrace: Codable, Equatable, Identifiable {
    var id = UUID(); let step: Int; let elapsed: Double; let status: String; let detail: String
}
struct AutoResult: Codable, Equatable, Identifiable {
    var id: String { device }; let device: String; let generation: UUID; var status = AutoStatus.running
    var reason = ""; var trace: [AutoTrace] = []; var elapsed = 0.0; var step = 1
}
struct AutoSend: Equatable { let device: String; let generation: UUID; let task: UUID; let message: UUID; let data: Data }

struct AutomationEngine {
    private struct Runner {
        var result: AutoResult; var pc = 0; var visits = 0; var deadline: Double?; var pending: UUID?; var buffer = Data(); var variables: [String:String] = [:]; var loops: [Int:Int] = [:]
    }
    let task: UUID; let project: AutoProject; let started: Double
    private var runners: [String:Runner]; private(set) var pausedAt: Double?
    var results: [AutoResult] { runners.values.map(\.result).sorted { $0.device < $1.device } }
    func accepts(_ send: AutoSend) -> Bool { runners[send.device]?.pending == send.message && runners[send.device]?.result.status == .running && pausedAt == nil }
    var finished: Bool { runners.values.allSatisfy { $0.result.status != .running } }
    init(project: AutoProject, task: UUID = UUID(), targets: [String:UUID], now: Double) throws {
        if let error = project.validation() { throw AutoError.invalid(error) }
        guard now.isFinite, (1...16).contains(targets.count), targets.keys.allSatisfy({ !$0.isEmpty }) else { throw AutoError.invalid("需选择 1～16 个有效会话") }
        self.project = project; self.task = task; started = now
        runners = Dictionary(uniqueKeysWithValues: targets.map { (id, gen) in (id, Runner(result: AutoResult(device:id,generation:gen))) })
    }
    private func expand(_ input: String, _ vars: [String:String]) -> String? {
        var rest = input[...]; var out = ""
        while let start = rest.range(of:"${") { out += rest[..<start.lowerBound]; let tail = rest[start.upperBound...]; guard let end = tail.firstIndex(of:"}"), let v = vars[String(tail[..<end])] else { return nil }; out += v; rest = tail[tail.index(after:end)...]; guard out.utf8.count <= 8192 else { return nil } }
        out += rest; return out.utf8.count <= 8192 ? out : nil
    }
    private func log(_ r: inout Runner, _ now: Double, _ status: String, _ detail: String) {
        r.result.elapsed = max(0,now-started); r.result.trace.append(AutoTrace(step:r.pc+1,elapsed:r.result.elapsed,status:status,detail:detail)); if r.result.trace.count > 1001 { r.result.trace.removeFirst() }
    }
    private func end(_ r: inout Runner, _ status: AutoStatus, _ reason: String, _ now: Double) {
        guard r.result.status == .running else { return }; r.result.status = status; r.result.reason = reason; r.pending = nil; r.buffer.removeAll(); log(&r,now,status.rawValue,reason)
    }
    private func advance(_ r: inout Runner, _ now: Double, _ reason: String, next: Int? = nil) {
        log(&r,now,"passed",reason); r.pc = next ?? r.pc+1; r.result.step = r.pc+1; r.deadline = nil; r.pending = nil
        if r.pc >= project.steps.count { end(&r,.passed,"序列完成",now) }
    }
    mutating func pause(now: Double) { if pausedAt == nil && !finished { pausedAt = now } }
    mutating func resume(now: Double) {
        guard let p = pausedAt else { return }; pausedAt = nil
        for id in Array(runners.keys) { guard var r = runners[id], r.pending == nil, let d = r.deadline else { continue }; r.deadline = d + max(0,now-p); runners[id] = r }
    }
    mutating func cancel(now: Double) { for id in Array(runners.keys) { if var r = runners[id] { end(&r,.cancelled,"用户取消；已提交数据无法撤回",now); runners[id] = r } } }
    mutating func receive(device: String, generation: UUID, data: Data, now: Double) {
        guard var r = runners[device], r.result.generation == generation, r.result.status == .running else { return }
        if data.count > 16384-r.buffer.count { end(&r,.failed,"接收缓存超过 16 KiB",now) } else { r.buffer.append(data) }; runners[device] = r
    }
    mutating func delivery(device: String, message: UUID, success: Bool, reason: String, now: Double) {
        guard var r = runners[device], r.pending == message, r.result.status == .running else { return }
        if success && now-started < 300 && (r.deadline ?? 0) > now { advance(&r,now,"传输层提交："+reason) } else { end(&r,.failed,"发送失败或超时："+reason,now) }; runners[device] = r
    }
    // Called on synchronous session transitions; never issues a write from a callback.
    mutating func invalidateSessions(now: Double, ready: [String:UUID]) {
        for id in Array(runners.keys) {
            guard var r = runners[id], r.result.status == .running, ready[id] != r.result.generation else { continue }
            if project.steps[r.pc].kind == .sessionEnd, let deadline = r.deadline, now < deadline, now-started < 300, ready[id] == nil { advance(&r,now,"原透传会话不再就绪；须手动重连") }
            else { end(&r,.failed,"会话失效，禁止自动恢复",now) }
            runners[id] = r
        }
    }
    mutating func tick(now: Double, ready: [String:UUID]) -> [AutoSend] {
        invalidateSessions(now:now,ready:ready)
        var sends: [AutoSend] = []
        for id in runners.keys.sorted() {
            guard var r = runners[id], r.result.status == .running else { continue }
            defer { runners[id] = r }
            guard now-started < 300 else { end(&r,.failed,"运行超过 300 秒",now); continue }
            let s = project.steps[r.pc]
            if r.pending != nil { if now >= (r.deadline ?? now) { end(&r,.failed,"写入确认超时",now) }; continue }
            if pausedAt != nil { continue }
            if r.deadline == nil { r.visits += 1; if r.visits > 500 { end(&r,.failed,"超过 500 步执行预算",now); continue }; r.deadline = now + Double(s.timeoutMS)/1000; log(&r,now,"running",s.kind.label) }
            switch s.kind {
            case .delay: if now >= r.deadline! { advance(&r,now,"延时完成") }
            case .sessionEnd: if now >= r.deadline! { end(&r,.failed,"断线等待超时",now) }
            case .variable:
                guard let v = expand(s.text,r.variables), r.variables.count < 32 || r.variables[s.name] != nil else { end(&r,.failed,"变量无效或超过 32 个",now); continue }; r.variables[s.name] = v; advance(&r,now,"变量已保存")
            case .branch:
                guard let value = r.variables[s.name], let expected = expand(s.text,r.variables) else { end(&r,.failed,"条件变量未定义",now); continue }; advance(&r,now,"条件比较",next:value == expected ? s.target-1 : r.pc+1)
            case .repeatSteps:
                let n = (r.loops[r.pc] ?? 1)+1; if n <= s.count { r.loops[r.pc] = n; advance(&r,now,"循环 \(n)/\(s.count)",next:s.target-1) } else { r.loops.removeValue(forKey:r.pc); advance(&r,now,"循环完成") }
            case .send:
                guard let text = expand(s.text,r.variables), let d = s.encoding.bytes(text), (1...4096).contains(d.count) else { end(&r,.failed,"发送数据格式无效",now); continue }
                r.buffer.removeAll(); let mid = UUID(); r.pending = mid; sends.append(AutoSend(device:id,generation:r.result.generation,task:task,message:mid,data:d))
            case .expect,.checksum:
                if now >= r.deadline! { end(&r,.failed,"接收断言超时",now); continue }
                var consumed: Data?; var matched: Data?
                if s.kind == .checksum {
                    // Explicit packet boundary: count bytes, including trailing SUM8.
                    let n = s.count; if !(2...4096).contains(n) { end(&r,.failed,"SUM8 帧长度无效",now); continue }
                    if r.buffer.count >= n { let d = Data(r.buffer.prefix(n)); if d.dropLast().reduce(UInt8(0), &+) == d.last! { consumed = d } else { end(&r,.failed,"SUM8 校验失败",now); continue } }
                } else {
                    guard let text = expand(s.text,r.variables), let expected = s.encoding.bytes(text), (1...4096).contains(expected.count) else { end(&r,.failed,"断言数据格式无效",now); continue }
                    if s.encoding == .json { if let actual = s.encoding.canonicalJSON(r.buffer), actual == s.encoding.canonicalJSON(expected) { consumed = r.buffer } }
                    else if s.exact { if r.buffer == expected { consumed = expected } else if !expected.starts(with:r.buffer) { end(&r,.failed,"精确匹配失败",now); continue } }
                    else if let range = r.buffer.range(of:expected) { consumed = Data(r.buffer.prefix(range.upperBound-r.buffer.startIndex)); matched = Data(r.buffer[range]) }
                }
                if let d = consumed {
                    if !s.name.isEmpty { let captured = matched ?? d; guard r.variables.count < 32 || r.variables[s.name] != nil, captured.count <= 4096 else { end(&r,.failed,"捕获变量超限",now); continue }; r.variables[s.name] = s.encoding == .hex || s.kind == .checksum ? captured.map { String(format:"%02X",$0) }.joined() : String(decoding:captured,as:UTF8.self) }
                    r.buffer = Data(r.buffer.dropFirst(d.count)); advance(&r,now,"接收断言通过 \(d.count) B")
                }
            }
        }; return sends
    }
}

struct AutoWaveAttachment: Codable, Equatable {
    let channel: UUID
    let name: String
    let source: String
    let rate: Double
    let unit: String
    let sampleCount: Int
    let min: Double?
    let max: Double?
    let rms: Double?
    let peakHz: Double?
    let fftPoints: Int
    let error: String?
    let previewSamples: [Double]?
    let spectrumHz: [Double]?
    let spectrumAmp: [Double]?
}

struct AutoReport: Codable {
    let task: UUID; let project: String; let results: [AutoResult]
    var captureID: UUID? = nil
    var waveforms: [AutoWaveAttachment]? = nil
    var firmwareVersion: String? = nil
    var firmwareSHA256: String? = nil
    var provenance: String? = nil

    var passed: Int { results.filter { $0.status == .passed }.count }
    static func escape(_ s: String) -> String { s.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;") }
    static func cell(_ s: String) -> String { WorkspaceExport.csvCell(s) }
    func csv() -> String { (["device,status,seconds,step,event,detail"] + results.flatMap { r in r.trace.map { t in [r.device,r.status.rawValue,String(t.elapsed),String(t.step),t.status,t.detail].map(Self.cell).joined(separator:",") } }).joined(separator:"\r\n") }

    private static func svgPolyline(_ values: [Double], width: Double = 560, height: Double = 120, stroke: String) -> String {
        let finite = values.filter(\.isFinite)
        guard finite.count >= 2, let lo = finite.min(), let hi = finite.max() else { return "" }
        let span = max(1e-12, hi - lo)
        let flat = hi == lo
        let pts = finite.enumerated().map { idx, v in
            let x = width * Double(idx) / Double(finite.count - 1)
            let y = flat ? height / 2.0 : height * (1.0 - (v - lo) / span)
            return String(format: "%.1f,%.1f", x, y)
        }.joined(separator: " ")
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(Int(width))\" height=\"\(Int(height))\" viewBox=\"0 0 \(Int(width)) \(Int(height))\" style=\"background:#f6f8fa;border:1px solid #d0d7de;border-radius:6px\"><polyline fill=\"none\" stroke=\"\(stroke)\" stroke-width=\"1.5\" points=\"\(pts)\"/></svg>"
    }

    func html() -> String {
        var out = "<!doctype html><html lang=zh-CN><meta charset=utf-8><title>Automation report</title><style>body{font-family:-apple-system,sans-serif;margin:20px;line-height:1.45}table{border-collapse:collapse;width:100%;margin-top:12px}th,td{border:1px solid #d0d7de;padding:6px 8px;text-align:left;font-size:13px}.card{border:1px solid #d0d7de;border-radius:8px;padding:12px;margin:12px 0}</style><h1>" + Self.escape(project) + "</h1><p>\(passed)/\(results.count) passed · Task " + Self.escape(task.uuidString) + "</p>"
        if let ver = firmwareVersion, !ver.isEmpty {
            out += "<p>Firmware: " + Self.escape(ver) + (firmwareSHA256.map { " · SHA-256: <code>" + Self.escape($0) + "</code>" } ?? "") + (provenance.map { " · Source: " + Self.escape($0) } ?? "") + "</p>"
        }
        out += "<table><tr><th>Device<th>Status<th>Seconds<th>Step<th>Event<th>Detail</tr>" + results.flatMap { r in r.trace.map { t in "<tr>" + [r.device, r.status.rawValue, String(t.elapsed), String(t.step), t.status, t.detail].map { "<td>" + Self.escape($0) + "</td>" }.joined() + "</tr>" } }.joined() + "</table>"
        if let waveforms, !waveforms.isEmpty {
            out += "<h2>关联采集波形与 FFT 频谱（Capture " + Self.escape(captureID?.uuidString ?? "—") + "）</h2>"
            for w in waveforms {
                out += "<div class=card><h3>" + Self.escape(w.name) + " (" + Self.escape(w.source) + ")</h3>"
                out += "<p>Fs: \(w.rate) Hz · Samples: \(w.sampleCount) · Unit: " + Self.escape(w.unit)
                if let lo = w.min, let hi = w.max, let rms = w.rms {
                    out += String(format: " · Min: %.4g · Max: %.4g · RMS: %.4g", lo, hi, rms)
                }
                if let pk = w.peakHz {
                    out += String(format: " · FFT Peak: %.4g Hz (%d pts)", pk, w.fftPoints)
                }
                if let err = w.error, !err.isEmpty {
                    out += " · Warning: " + Self.escape(err)
                }
                out += "</p>"
                if let pts = w.previewSamples, pts.count >= 2 {
                    out += "<div><strong>时域波形预览</strong><br>" + Self.svgPolyline(pts, stroke: "#0969da") + "</div>"
                }
                if let amps = w.spectrumAmp, amps.count >= 2 {
                    out += "<div style=\"margin-top:8px\"><strong>FFT 幅度谱预览 (0–\(w.rate / 2) Hz)</strong><br>" + Self.svgPolyline(amps, stroke: "#0e8a6d") + "</div>"
                }
                out += "</div>"
            }
        }
        out += "</html>"
        return out
    }
}
