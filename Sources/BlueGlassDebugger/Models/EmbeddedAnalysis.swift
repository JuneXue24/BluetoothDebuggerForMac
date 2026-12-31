import Foundation
import CoreFoundation

// Deliberately bounded JSONPath subset: $.member[0].member or $['key-name'][0]["sub"]. No predicates/wildcards.
enum EmbeddedJSONPath {
    static func number(_ data:Data,path:String)->Double? {
        guard data.count<=131072,path.utf8.count<=128 else{return nil}
        guard var current=try? JSONSerialization.jsonObject(with:data) else{return nil}
        if !path.hasPrefix("$"){guard let d=current as? [String:Any],let v=d[path] else{return nil};current=v}
        else {var rest=path.dropFirst();var steps=0
            while !rest.isEmpty {steps+=1;guard steps<=16 else{return nil}
                if rest.first=="." {rest=rest.dropFirst();let name=rest.prefix(while:{$0.isASCII && ($0.isLetter || $0.isNumber || $0=="_" || $0=="-")});guard !name.isEmpty,let d=current as? [String:Any],let v=d[String(name)]else{return nil};current=v;rest=rest.dropFirst(name.count)}
                else if rest.first=="[",let end=rest.firstIndex(of:"]"){
                    let raw=rest[rest.index(after:rest.startIndex)..<end]
                    if raw.count >= 2, (raw.first == "'" && raw.last == "'") || (raw.first == "\"" && raw.last == "\"") {
                        let key = String(raw.dropFirst().dropLast())
                        guard !key.isEmpty, let d=current as? [String:Any], let v=d[key] else { return nil }
                        current=v
                    } else {
                        guard !raw.isEmpty,raw.allSatisfy({$0.isASCII && $0.isNumber}),let i=Int(raw),let a=current as? [Any],a.indices.contains(i)else{return nil}
                        current=a[i]
                    }
                    rest=rest[rest.index(after:end)...]
                }
                else{return nil}
            }
        }
        guard let n=current as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite else{return nil};return n.doubleValue
    }
}

/// Bounded streaming JSON object extractor with noise skipping, string/escape tracking,
/// nesting-depth cap, and automatic recovery from malformed or oversized objects.
struct StreamingJSONParser {
    static let maxObjectBytes = 16384
    static let maxDepth = 32
    static let maxFramesPerFeed = 256

    private var buffer = Data()
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var dropping = false
    private(set) var errors = 0
    private(set) var discardedBytes = 0
    private(set) var validObjects = 0

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        depth = 0
        inString = false
        escaped = false
        dropping = false
    }

    mutating func flushBoundary() {
        if !buffer.isEmpty || depth > 0 || dropping {
            errors += 1
            discardedBytes += buffer.count
            reset()
        }
    }

    mutating func feed(_ data: Data, boundary: Bool = false) -> [Data] {
        guard data.count <= 131072 else {
            errors += 1
            discardedBytes += buffer.count + data.count
            reset()
            return []
        }
        var results: [Data] = []
        for byte in data {
            if dropping {
                discardedBytes += 1
                if byte == 0x0A || byte == 0x7D {
                    dropping = false
                    depth = 0
                    inString = false
                    escaped = false
                    buffer.removeAll(keepingCapacity: true)
                }
                continue
            }
            if depth == 0 {
                if byte == 0x7B { // '{'
                    buffer.removeAll(keepingCapacity: true)
                    buffer.append(byte)
                    depth = 1
                    inString = false
                    escaped = false
                } else if byte != 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D {
                    discardedBytes += 1
                }
                continue
            }
            if buffer.count >= Self.maxObjectBytes {
                errors += 1
                discardedBytes += buffer.count + 1
                buffer.removeAll(keepingCapacity: true)
                depth = 0
                inString = false
                escaped = false
                dropping = true
                continue
            }
            buffer.append(byte)
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C { // '\'
                    escaped = true
                } else if byte == 0x22 { // '"'
                    inString = false
                }
                continue
            }
            switch byte {
            case 0x22: // '"'
                inString = true
            case 0x7B, 0x5B: // '{' or '['
                depth += 1
                if depth > Self.maxDepth {
                    errors += 1
                    discardedBytes += buffer.count
                    buffer.removeAll(keepingCapacity: true)
                    depth = 0
                    dropping = true
                }
            case 0x7D, 0x5D: // '}' or ']'
                depth -= 1
                if depth == 0 {
                    let candidate = buffer
                    buffer.removeAll(keepingCapacity: true)
                    if byte == 0x7D,
                       (try? JSONSerialization.jsonObject(with: candidate)) is [String: Any] {
                        validObjects += 1
                        if results.count < Self.maxFramesPerFeed {
                            results.append(candidate)
                        } else {
                            errors += 1
                        }
                    } else {
                        errors += 1
                        discardedBytes += candidate.count
                    }
                } else if depth < 0 {
                    errors += 1
                    discardedBytes += buffer.count
                    reset()
                }
            default:
                break
            }
        }
        if boundary && (!buffer.isEmpty || depth > 0) {
            flushBoundary()
        }
        return results
    }
}

struct NDJSONBuffer {
    private var line=Data();private var dropping=false;private(set)var errors=0
    mutating func feed(_ data:Data,boundary:Bool=false)->[Data]{guard data.count<=131072 else{line.removeAll();dropping=true;errors+=1;if boundary{dropping=false};return []};var result=[Data]()
        func finish(){if !dropping && !line.isEmpty {if result.count<4096{result.append(line)}else{errors+=1}};line.removeAll(keepingCapacity:true);dropping=false}
        for b in data {if b==10{finish()}else if !dropping{if line.count>=16384{line.removeAll();dropping=true;errors+=1}else{line.append(b)}}};if boundary{finish()};return result
    }
}

/// Modbus over Serial Line V1.02 character/silence timing with explicit host USB jitter margin.
struct ModbusRTUTiming: Codable, Equatable {
    var baud: Int = 115200
    var bits: Int = 8
    var stops: Int = 1
    var parity: String = "none"
    var usbJitterMarginSeconds: Double = 0.025

    var bitsPerChar: Double {
        1.0 + Double(max(7, min(8, bits))) + (parity == "none" ? 0.0 : 1.0) + Double(max(1, min(2, stops)))
    }
    var charSeconds: Double { bitsPerChar / Double(max(300, baud)) }
    var specT15Seconds: Double { baud <= 19200 ? 1.5 * charSeconds : 0.00075 }
    var specT35Seconds: Double { baud <= 19200 ? 3.5 * charSeconds : 0.00175 }
    /// Host-observed silence interval; accounts for macOS USB-Serial bulk transfer coalescing.
    var effectiveSilenceSeconds: Double {
        let clampedMargin = min(0.5, max(0.002, usbJitterMarginSeconds.isFinite ? usbJitterMarginSeconds : 0.025))
        return max(specT35Seconds, clampedMargin)
    }
}

// TCP MBAP length provides framing.
// RTU supports either explicit datagram boundaries (UDP/MQTT) or host-timed silence intervals (serial).
struct ModbusStream {
    enum Mode: String, Equatable { case tcp, rtuExplicitBoundary, rtuSilenceInterval }
    let mode: Mode
    var tcp: Bool { mode == .tcp }
    let silenceInterval: TimeInterval
    private var buffer = Data()
    private var lastByteTime: TimeInterval?
    private(set) var failed = 0
    private(set) var valid = 0
    private(set) var silenceFlushes = 0

    init(tcp: Bool) {
        self.mode = tcp ? .tcp : .rtuExplicitBoundary
        self.silenceInterval = 0
    }

    init(rtuSilenceInterval: TimeInterval) {
        self.mode = .rtuSilenceInterval
        self.silenceInterval = min(1.0, max(0.00175, rtuSilenceInterval.isFinite ? rtuSilenceInterval : 0.025))
    }

    private mutating func inspect(_ b: Data) -> AnalyzedFrame {
        let m = tcp ? ModbusAnalysis.tcp(b) : ModbusAnalysis.rtu(b)
        if m == nil { failed += 1 } else { valid += 1 }
        return AnalyzedFrame(
            bytes: Array(b),
            valid: m != nil,
            reason: m.map {
                let exc = $0.exception ? " · EXC \($0.exceptionDescription ?? "0x\(String(format: "%02X", $0.payload.first ?? 0))")" : ""
                return "Unit \($0.unit) · FC \($0.function) (\($0.functionName))\(exc) · Tx \($0.transaction.map(String.init) ?? "—")"
            } ?? "Modbus invalid frame"
        )
    }

    mutating func feed(_ data: Data, boundary: Bool) -> [AnalyzedFrame] {
        feed(data, now: nil, boundary: boundary)
    }

    mutating func feed(_ data: Data, now: TimeInterval?, boundary: Bool = false) -> [AnalyzedFrame] {
        guard data.count <= 131072 else { buffer.removeAll(); lastByteTime = nil; failed += 1; return [] }
        var out = [AnalyzedFrame]()
        switch mode {
        case .rtuExplicitBoundary:
            if boundary && !data.isEmpty { out.append(inspect(data)) }
            return out
        case .rtuSilenceInterval:
            if let now, let last = lastByteTime, !buffer.isEmpty, now - last >= silenceInterval {
                out.append(inspect(buffer))
                buffer.removeAll(keepingCapacity: true)
                silenceFlushes += 1
            }
            if !data.isEmpty {
                if buffer.count + data.count > 256 {
                    failed += 1
                    out.append(AnalyzedFrame(bytes: Array((buffer + data).prefix(256)), valid: false, reason: "Modbus RTU 帧超长 (>256 B)；缓冲重置"))
                    buffer.removeAll(keepingCapacity: true)
                    lastByteTime = nil
                } else {
                    buffer.append(data)
                    lastByteTime = now ?? lastByteTime
                }
            }
            if boundary && !buffer.isEmpty {
                out.append(inspect(buffer))
                buffer.removeAll(keepingCapacity: true)
                lastByteTime = nil
            }
            return out
        case .tcp:
            buffer.append(data); let b = [UInt8](buffer); var i = 0
            while b.count - i >= 6 {
                let n = Int(b[i + 4]) * 256 + Int(b[i + 5])
                guard b[i + 2] == 0, b[i + 3] == 0, (2...254).contains(n) else {
                    failed += 1
                    out.append(AnalyzedFrame(bytes: Array(b[i..<min(b.count, i + 6)]), valid: false, reason: "Invalid MBAP; stream reset"))
                    i = b.count; break
                }
                guard b.count - i >= n + 6 else { break }
                let f = inspect(Data(b[i..<i + n + 6]))
                if out.count < 256 { out.append(f) }
                i += n + 6
            }
            buffer = Data(b.dropFirst(i))
            if boundary && !buffer.isEmpty { failed += 1; buffer.removeAll() }
            return out
        }
    }

    mutating func flushIfSilent(now: TimeInterval) -> [AnalyzedFrame] {
        guard mode == .rtuSilenceInterval, !buffer.isEmpty, let last = lastByteTime, now - last >= silenceInterval else {
            return []
        }
        let frame = inspect(buffer)
        buffer.removeAll(keepingCapacity: true)
        lastByteTime = nil
        silenceFlushes += 1
        return [frame]
    }
}
struct EmbeddedCaptureProject:Codable,Equatable {
    var version=1;var name="STM32 Capture";var channels:[AnalysisChannel]
    var valid:Bool{version==1 && !name.isEmpty && name.utf8.count<=128 && (1...8).contains(channels.count) && Set(channels.map(\.id)).count==channels.count && channels.allSatisfy(\.valid)}
    static func decode(_ d:Data)throws->Self{guard d.count<=1024*1024 else{throw EmbeddedError.invalid("采集工程过大")};let p=try JSONDecoder().decode(Self.self,from:d);guard p.valid else{throw EmbeddedError.invalid("采集工程无效")};return p}
}
// Bounded continuous reconstruction of segments; no interpolation across missing samples.
enum CaptureJoin {
    static func merge(_ snapshots:[CaptureSnapshot])throws->CaptureSnapshot {guard let first=snapshots.first,let run=first.captureID,(1...12).contains(snapshots.count),snapshots.allSatisfy({$0.valid && $0.captureID==run && $0.automationTask==first.automationTask}) else{throw EmbeddedError.invalid("分段必须属于同一采集任务")};var result=[CaptureSeries]();let ids=Set(snapshots.flatMap{$0.series.map(\.id)});guard ids.count<=8 else{throw EmbeddedError.invalid("通道超限")}
        for id in ids.sorted(by:{$0.uuidString<$1.uuidString}) {let parts=snapshots.flatMap(\.series).filter{$0.id==id}.sorted{$0.first<$1.first};guard let p=parts.first,parts.allSatisfy({$0.channel==p.channel})else{throw EmbeddedError.invalid("通道配置变化")};var samples=p.samples;var end=p.first+UInt64(samples.count);var stopped=p.stopped
            for q in parts.dropFirst(){guard q.first==end,q.samples.count<=32768-samples.count else{throw EmbeddedError.invalid("分段不连续、重叠或超过32768样本；拒绝伪造连续时间轴")};samples+=q.samples;end+=UInt64(q.samples.count);stopped=q.stopped}
            result.append(CaptureSeries(channel:p.channel,first:p.first,samples:samples,stopped:stopped,error:parts.last?.error))}
        return CaptureSnapshot(created:snapshots.map(\.created).min() ?? first.created,captureID:run,automationTask:first.automationTask,series:result)
    }
}
struct EmbeddedArtifactManifest:Codable,Equatable {
    var version=1;var name:String;var target:STM32Target;var source:String;var firmwareVersion:String;var firmwareSHA256:String?;var reportID:UUID?;var captureID:UUID?;var waveforms:[EmbeddedWaveEvidence]?
    var valid:Bool{version==1 && !name.isEmpty && name.utf8.count<=128 && ["hardware","simulation","offline"].contains(source) && firmwareVersion.utf8.count<=128 && (firmwareSHA256.map{$0.count==64 && $0.allSatisfy{$0.isASCII && $0.isHexDigit}} ?? true)}
}
struct RenodeEndpoint:Equatable {
    let port:Int
    var valid:Bool{(1024...65535).contains(port)}
    var host:String{"127.0.0.1"}
    var monitorCommand:String?{valid ? "emulation CreateServerSocketTerminal \(port) \"bgTerminal\" false":nil}
}

// The reference ADC sequence is a packet counter, incremented once per frame.
// Reject gaps, duplicate packets, source-rate mismatches and CRC errors: never
// silently turn missing samples into a uniform time series.
struct ADCReferenceDecoder {
    private var parser=BinaryFrameParser(config:EmbeddedCode.config())
    private var expected:UInt32?;private var sourceChannels:Int?
    private(set)var error:String?
    mutating func feed(_ data:Data,config:AnalysisChannel,boundary:Bool)->[Double]{
        guard error==nil else{return []};guard let index=Int(config.field),(0...7).contains(index)else{error="ADC 通道索引须为 0～7";return []}
        let prev=parser.errors,discarded=parser.discarded,valid=parser.validCount;let records=parser.feed(data);if boundary{parser.endMessage()}
        guard parser.errors==prev,parser.discarded==discarded,parser.validCount-valid==records.count else{error="ADC 帧 CRC/边界异常；停止通道，须重新采集";return []}
        var out=[Double]()
        for record in records {guard record.valid,let frame=ADCReferenceFrame.decode(Array(record.bytes.dropFirst(4).dropLast(2))),index<frame.channels,Double(frame.rate)==config.rate,(sourceChannels==nil || sourceChannels==frame.channels),(expected==nil || expected==frame.sequence)else{error="ADC 采样率、通道、帧格式或序号不连续；停止通道";return out};sourceChannels=frame.channels;expected=frame.sequence &+ 1;for i in 0..<frame.frames{out.append(Double(frame.samples[i*frame.channels+index])*config.scale)}}
        return out
    }
}

struct EmbeddedWaveEvidence:Codable,Equatable {
    let channel:UUID;let name:String?;let source:String;let rate:Double;let unit:String;let sampleCount:Int
    let min:Double?;let max:Double?;let rms:Double?;let peakHz:Double?;let fftPoints:Int;let error:String?
    let previewSamples:[Double]?;let spectrumHz:[Double]?;let spectrumAmp:[Double]?
    init(channel:UUID,name:String?=nil,source:String,rate:Double,unit:String,sampleCount:Int,min:Double?,max:Double?,rms:Double?,peakHz:Double?,fftPoints:Int,error:String?,previewSamples:[Double]?=nil,spectrumHz:[Double]?=nil,spectrumAmp:[Double]?=nil){
        self.channel=channel;self.name=name;self.source=source;self.rate=rate;self.unit=unit;self.sampleCount=sampleCount
        self.min=min;self.max=max;self.rms=rms;self.peakHz=peakHz;self.fftPoints=fftPoints;self.error=error
        self.previewSamples=previewSamples;self.spectrumHz=spectrumHz;self.spectrumAmp=spectrumAmp
    }
    static func summarize(_ capture:CaptureSnapshot,task:UUID)->[Self]{guard capture.valid,capture.automationTask==task else{return []};return capture.series.map{s in
        let m=WaveMeasurements.measure(s.samples,rate:s.channel.rate);var n=1;while n*2<=Swift.min(2048,s.samples.count){n*=2};let bins=FFTAnalysis.spectrum(Array(s.samples.suffix(n)),rate:s.channel.rate,window:.hann);let peak=bins.dropFirst().max{$0.amplitude<$1.amplitude}
        let preview = downsamplePreview(s.samples, maxPoints: 256)
        let specStride = Swift.max(1, bins.count / 128)
        let specBins = stride(from: 0, to: bins.count, by: specStride).map { bins[$0] }
        return Self(channel:s.id,name:s.channel.name,source:s.channel.source,rate:s.channel.rate,unit:s.channel.unit,sampleCount:s.samples.count,min:m?.min,max:m?.max,rms:m?.rms,peakHz:peak.flatMap{$0.amplitude>0 ? $0.hz:nil},fftPoints:bins.isEmpty ? 0:n,error:s.error,previewSamples:preview.isEmpty ? nil : preview,spectrumHz:specBins.isEmpty ? nil : specBins.map(\.hz),spectrumAmp:specBins.isEmpty ? nil : specBins.map(\.amplitude))
    }}
    private static func downsamplePreview(_ values: [Double], maxPoints: Int) -> [Double] {
        guard !values.isEmpty else { return [] }
        if values.count <= maxPoints { return values.filter(\.isFinite) }
        let buckets = Swift.max(2, maxPoints / 2)
        let step = Double(values.count) / Double(buckets)
        var out: [Double] = []
        out.reserveCapacity(maxPoints)
        for b in 0..<buckets {
            let lo = Int(Double(b) * step)
            let hi = Swift.min(values.count, Swift.max(lo + 1, Int(Double(b + 1) * step)))
            var bMin = Double.infinity, bMax = -Double.infinity
            for i in lo..<hi where values[i].isFinite {
                if values[i] < bMin { bMin = values[i] }
                if values[i] > bMax { bMax = values[i] }
            }
            if bMin.isFinite { out.append(bMin) }
            if bMax.isFinite && bMax != bMin { out.append(bMax) }
        }
        return Array(out.prefix(maxPoints))
    }
}
