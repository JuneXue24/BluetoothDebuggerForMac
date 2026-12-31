import Foundation
import CoreFoundation

enum AnalysisError: LocalizedError { case invalid(String); var errorDescription: String? { switch self {case .invalid(let reason): return reason} } }
struct SampleRing {
    private var storage: [Double]; private var head = 0
    private(set) var count = 0; private(set) var total: UInt64 = 0
    init(capacity: Int = 32768) { storage = Array(repeating: 0, count: max(1,min(32768,capacity))) }
    var capacity: Int { storage.count }
    mutating func append(_ x: Double) { guard x.isFinite, abs(x) <= 1e100 else { return }; storage[head] = x; head = (head+1)%capacity; count = min(count+1,capacity); total += 1 }
    func values() -> [Double] { let start = (head-count+capacity)%capacity; return (0..<count).map { storage[(start+$0)%capacity] } }
}
struct WaveMeasurements: Equatable {
    let min: Double, max: Double, mean: Double, rms: Double, peakToPeak: Double
    let frequency: Double?, period: Double?
    static func measure(_ x: [Double], rate: Double) -> Self? {
        guard !x.isEmpty, rate.isFinite, (0.001...1e9).contains(rate), x.allSatisfy({ $0.isFinite && abs($0) <= 1e100 }) else { return nil }
        let lo=x.min()!, hi=x.max()!, mean=x.reduce(0,+)/Double(x.count)
        let rms=sqrt(x.reduce(0){$0+$1*$1}/Double(x.count)); var crossings=[Double]()
        if x.count > 1, hi > lo { for i in 1..<x.count where x[i-1] < mean && x[i] >= mean { crossings.append(Double(i-1)+(mean-x[i-1])/(x[i]-x[i-1])) } }
        let period = crossings.count >= 2 ? (crossings.last!-crossings.first!)/Double(crossings.count-1)/rate : nil
        return Self(min:lo,max:hi,mean:mean,rms:rms,peakToPeak:hi-lo,frequency:period.map{1/$0},period:period)
    }
}
enum SpectrumWindow: String, Codable, CaseIterable, Identifiable { case rectangular, hann, hamming, blackman; var id: Self { self }
    func weights(_ n: Int) -> [Double] { (0..<n).map { i in let a = 2*Double.pi*Double(i)/Double(n); switch self { case .rectangular: return 1; case .hann: return 0.5-0.5*cos(a); case .hamming: return 0.54-0.46*cos(a); case .blackman: return 0.42-0.5*cos(a)+0.08*cos(2*a) } } }
}
struct SpectrumBin: Identifiable, Equatable { let id: Int; let hz: Double; let amplitude: Double; let psd: Double }
enum FFTAnalysis {
    // One-sided peak amplitude corrected for coherent gain, PSD in unit²/Hz.
    static func spectrum(_ x:[Double], rate:Double, window:SpectrumWindow) -> [SpectrumBin] {
        let n=x.count; guard n >= 4, n <= 16384, n & (n-1) == 0, rate.isFinite, rate >= 0.001, rate <= 1e9, x.allSatisfy({$0.isFinite && abs($0)<=1e100}) else { return [] }
        let w=window.weights(n), gain=w.reduce(0,+), energy=w.reduce(0){$0+$1*$1}; guard gain>0,energy>0 else{return []}
        var re=zip(x,w).map{$0.0*$0.1}, im=Array(repeating:0.0,count:n), j=0
        for i in 1..<n { var bit=n>>1; while j & bit != 0 { j ^= bit; bit >>= 1 }; j ^= bit; if i<j { re.swapAt(i,j); im.swapAt(i,j) } }
        var len=2
        while len<=n { let half=len/2; for base in stride(from:0,to:n,by:len) { for k in 0..<half { let a = -2*Double.pi*Double(k)/Double(len), c=cos(a), s=sin(a), u=base+k,v=u+half; let r=re[v]*c-im[v]*s, t=re[v]*s+im[v]*c; re[v]=re[u]-r; im[v]=im[u]-t; re[u]+=r; im[u]+=t } }; len *= 2 }
        return (0...n/2).map { k in let mag=hypot(re[k],im[k]), factor=(k==0 || k==n/2) ? 1.0 : 2.0; return SpectrumBin(id:k,hz:Double(k)*rate/Double(n),amplitude:factor*mag/gain,psd:factor*mag*mag/(rate*energy)) }
    }
}
enum TriggerEdge: String, Codable, CaseIterable, Identifiable { case rolling,rising,falling; var id:Self{self} }
struct WaveTrigger {
    var edge:TriggerEdge = .rolling; var level = 0.0; var post = 256
    private(set) var remaining: Int?; private(set) var stopped = false; private var previous: Double?
    init(edge:TriggerEdge = .rolling,level:Double=0,post:Int=256){self.edge=edge;self.level=level;self.post=max(0,post)}
    mutating func accept(_ x: Double) -> Bool { guard !stopped else { return false }; defer { previous=x }; guard edge != .rolling else {return true}; if let r=remaining { remaining=r-1; if r<=1 {stopped=true} } else if let p=previous, (edge == .rising ? p<level && x>=level : p>level && x<=level) { remaining=post; if post<=0 {stopped=true} }; return true }
}
enum SampleEncoding: String, Codable, CaseIterable, Identifiable { case uint8,int16LE,int16BE,jsonField,ndjson,jsonStream,adcReference; var id:Self{self} }
struct AnalysisChannel: Codable, Equatable, Identifiable {
    var id=UUID(); var name="CH"; var device=""; var generation=UUID(); var source=""; var topic=""; var encoding=SampleEncoding.int16LE; var field="value"; var rate=1000.0; var unit="count"; var scale=1.0; var edge=TriggerEdge.rolling; var level=0.0
    var valid:Bool { !device.isEmpty && !name.isEmpty && name.utf8.count<=128 && device.utf8.count<=512 && source.utf8.count<=128 && topic.utf8.count<=1024 && field.utf8.count<=128 && unit.utf8.count<=32 && rate.isFinite && (0.001...1e9).contains(rate) && scale.isFinite && abs(scale)<=1e50 && level.isFinite }
}
struct SampleDecoder {
    private var tail:UInt8?; private var ndjson=NDJSONBuffer(); private var jsonStream=StreamingJSONParser(); private var adc=ADCReferenceDecoder(); var error:String? {adc.error}
    var jsonStreamErrors: Int { jsonStream.errors }
    mutating func decode(_ data:Data, config:AnalysisChannel, messageBoundary:Bool) -> [Double] {
        guard config.valid else {tail=nil;return []};if config.encoding == .adcReference{return adc.feed(data,config:config,boundary:messageBoundary)};guard data.count<=131072 else {tail=nil;ndjson=NDJSONBuffer();jsonStream.reset();return []}
        if config.encoding == .jsonField || config.encoding == .ndjson || config.encoding == .jsonStream {
            tail=nil
            let messages: [Data]
            switch config.encoding {
            case .ndjson: messages = ndjson.feed(data,boundary:messageBoundary)
            case .jsonStream: messages = jsonStream.feed(data,boundary:messageBoundary)
            default: messages = [data]
            }
            return messages.compactMap { d in guard let n=EmbeddedJSONPath.number(d,path:config.field) else{return nil}; let v=n*config.scale;return v.isFinite && abs(v)<=1e100 ? v:nil }
        }
        if config.encoding == .uint8 {tail=nil;return data.map{Double($0)*config.scale}}
        var bytes=[UInt8](); if !messageBoundary, let t=tail {bytes.append(t)}; bytes.append(contentsOf:data); tail=nil
        if bytes.count%2 != 0 && !messageBoundary {tail=bytes.last}
        return stride(from:0,to:bytes.count/2*2,by:2).map { i in let v=config.encoding == .int16LE ? UInt16(bytes[i]) | UInt16(bytes[i+1])<<8 : UInt16(bytes[i])<<8 | UInt16(bytes[i+1]); return Double(Int16(bitPattern:v))*config.scale }
    }
}
struct CaptureSeries: Codable, Equatable, Identifiable { var id:UUID{channel.id}; let channel:AnalysisChannel; let first:UInt64; let samples:[Double]; let stopped:Bool; var error:String? = nil }
struct CaptureSnapshot: Codable, Equatable { var id=UUID(); var created=Date(); var captureID:UUID?; var automationTask:UUID?; var series:[CaptureSeries]
    var valid:Bool { series.count<=8 && Set(series.map(\.id)).count==series.count && series.allSatisfy { $0.channel.valid && $0.samples.count<=32768 && $0.first<=UInt64.max-UInt64($0.samples.count) && ($0.error?.utf8.count ?? 0)<=512 && $0.samples.allSatisfy{$0.isFinite && abs($0)<=1e100} } }
    static func csvText(_ value:String)->String {var v=value;if let first=v.trimmingCharacters(in:.whitespacesAndNewlines).first,"=+-@".contains(first){v="'"+v};return "\""+v.replacingOccurrences(of:"\"",with:"\"\"")+"\""}
    func csv() -> String { var rows=["channel_id,index,time_s,value,channel_name,device,source,rate_hz,unit,topic,capture_id,automation_task"]; for s in series {let c=s.channel;let tail=[Self.csvText(c.name),Self.csvText(c.device),Self.csvText(c.source),String(c.rate),Self.csvText(c.unit),Self.csvText(c.topic),captureID?.uuidString ?? "",automationTask?.uuidString ?? ""].joined(separator:",");for (i,v) in s.samples.enumerated(){let index=s.first+UInt64(i);rows.append("\(s.id.uuidString),\(index),\(Double(index)/c.rate),\(v),\(tail)")} };return rows.joined(separator:"\n") }
    // BGW1 + LE UInt32 metadata byte count + UTF8 JSON metadata + LE Float64 samples.
    func binary() throws -> Data { guard valid else{throw AnalysisError.invalid("invalid capture")}; let meta=try JSONEncoder().encode(BinaryMetadata(captureID:captureID,automationTask:automationTask,created:created,series:series.map{BinarySeries(channel:$0.channel,first:$0.first,count:$0.samples.count,stopped:$0.stopped)})); var n=UInt32(meta.count).littleEndian; var data=Data("BGW1".utf8); withUnsafeBytes(of:&n){data.append(contentsOf:$0)}; data+=meta; for s in series {for x in s.samples {var bits=x.bitPattern.littleEndian;withUnsafeBytes(of:&bits){data.append(contentsOf:$0)}}};return data }
    private struct BinaryMetadata:Codable {let captureID:UUID?;let automationTask:UUID?;let created:Date;let series:[BinarySeries]}
    private struct BinarySeries:Codable {let channel:AnalysisChannel;let first:UInt64;let count:Int;let stopped:Bool}
}
struct CaptureBank {
    private struct Lane { var channel:AnalysisChannel; var ring=SampleRing(); var decoder=SampleDecoder(); var trigger:WaveTrigger }
    private var lanes:[Lane]=[]; private(set) var active=false; private var task:UUID?;private var run:UUID?
    mutating func start(_ channels:[AnalysisChannel], automationTask:UUID?=nil) throws { guard !channels.isEmpty,channels.count<=8,Set(channels.map(\.id)).count==channels.count,channels.allSatisfy(\.valid) else{throw AnalysisError.invalid("invalid channels")}; lanes=channels.map{Lane(channel:$0,trigger:WaveTrigger(edge:$0.edge,level:$0.level))};task=automationTask;run=UUID();active=true }
    mutating func stop(){active=false}
    mutating func receive(device:String,generation:UUID,data:Data,topic:String?=nil,messageBoundary:Bool=false){guard active else{return};for i in lanes.indices where lanes[i].channel.device==device && lanes[i].channel.generation==generation && (lanes[i].channel.topic.isEmpty || lanes[i].channel.topic==topic) { guard !lanes[i].trigger.stopped else{continue}; let config=lanes[i].channel; let values=lanes[i].decoder.decode(data,config:config,messageBoundary:messageBoundary); for v in values where v.isFinite && abs(v)<=1e100 {if lanes[i].trigger.accept(v){lanes[i].ring.append(v)}else{break}} } }
    mutating func invalidate(_ ready:[String:UUID]) { if active && lanes.contains(where:{ready[$0.channel.device] != $0.channel.generation}) {stop()} }
    func snapshot()->CaptureSnapshot {CaptureSnapshot(captureID:run,automationTask:task,series:lanes.map{CaptureSeries(channel:$0.channel,first:$0.ring.total-UInt64($0.ring.count),samples:$0.ring.values(),stopped:$0.trigger.stopped || $0.decoder.error != nil,error:$0.decoder.error)})}
}
// Bounded snapshot archive, not uninterrupted full-rate acquisition.
struct CaptureArchive {
    let folder:URL; static let maxFile=12*1024*1024; static let total=24*1024*1024
    func save(_ capture:CaptureSnapshot) throws {guard capture.valid else{throw AnalysisError.invalid("invalid capture")};let data=try JSONEncoder().encode(capture);guard data.count<=Self.maxFile else{throw AnalysisError.invalid("capture too large")};let fm=FileManager.default;try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]);let url=folder.appendingPathComponent(capture.id.uuidString+".json");try data.write(to:url,options:.atomic);try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path);var bytes=0;for (i,f) in files().enumerated(){let size=(try? f.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? Self.total;if i>=12 || size>Self.total-bytes{try fm.removeItem(at:f)}else{bytes+=size}} }
    func files()->[URL]{((try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey,.isRegularFileKey],options:[.skipsHiddenFiles])) ?? []).filter{$0.pathExtension=="json" && UUID(uuidString:$0.deletingPathExtension().lastPathComponent) != nil && (try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true}.sorted{((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)>((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)}}
    static func load(_ url:URL)throws->CaptureSnapshot {guard let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=maxFile else{throw AnalysisError.invalid("file too large")};let d=try Data(contentsOf:url);guard d.count<=maxFile else{throw AnalysisError.invalid("file too large")};let snap=try JSONDecoder().decode(CaptureSnapshot.self,from:d);guard snap.valid else{throw AnalysisError.invalid("invalid capture")};return snap}
}

struct CaptureSegmenter {
    private var next:[UUID:UInt64]=[:]
    private(set) var overwritten:UInt64=0
    mutating func delta(_ snapshot:CaptureSnapshot)->CaptureSnapshot? {
        guard snapshot.valid else{return nil};var result=[CaptureSeries]()
        for s in snapshot.series {
            let start=next[s.id] ?? s.first, end=s.first+UInt64(s.samples.count)
            if start>end{continue}
            if start<s.first {overwritten += s.first-start}
            let first=max(start,s.first);next[s.id]=end
            if first<end {result.append(CaptureSeries(channel:s.channel,first:first,samples:Array(s.samples.dropFirst(Int(first-s.first))),stopped:s.stopped,error:s.error))}
        }
        guard !result.isEmpty else{return nil};return CaptureSnapshot(captureID:snapshot.captureID,automationTask:snapshot.automationTask,series:result)
    }
}
