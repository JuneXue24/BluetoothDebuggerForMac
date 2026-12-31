import Foundation

enum AnalysisCRC: String, Codable, CaseIterable, Identifiable { case none, crc8, modbus16, ieee32; var id:Self{self}
    var width:Int { switch self {case .none:return 0;case .crc8:return 1;case .modbus16:return 2;case .ieee32:return 4} }
    func checksum(_ bytes:[UInt8])->UInt32 { switch self {
    case .none:return 0
    case .crc8: var r:UInt8=0;for b in bytes {r ^= b;for _ in 0..<8 {r = (r & 0x80 != 0) ? (r<<1)^0x07 : r<<1}};return UInt32(r)
    case .modbus16: var r:UInt16=0xffff;for b in bytes{r ^= UInt16(b);for _ in 0..<8{r = (r & 1 != 0) ? (r>>1)^0xa001 : r>>1}};return UInt32(r)
    case .ieee32:var r:UInt32=0xffffffff;for b in bytes{r ^= UInt32(b);for _ in 0..<8{r = (r & 1 != 0) ? (r>>1)^0xedb88320 : r>>1}};return r^0xffffffff
    }}
}
enum AnalysisByteOrder: String,Codable,CaseIterable,Identifiable {case little,big;var id:Self{self}}
enum ProtocolNumber {static func unsigned(_ b:[UInt8],offset:Int,width:Int,order:AnalysisByteOrder)->UInt64?{guard offset>=0,(1...8).contains(width),offset<=b.count,width<=b.count-offset else{return nil};let part=Array(b[offset..<offset+width]);return (order == .big ? part : Array(part.reversed())).reduce(UInt64(0)){($0<<8)|UInt64($1)}}
    static func signed(_ b:[UInt8],offset:Int,width:Int,order:AnalysisByteOrder)->Int64?{guard let v=unsigned(b,offset:offset,width:width,order:order)else{return nil};let shift=64-width*8;return Int64(bitPattern:v<<shift)>>shift}
}
struct BinaryFrameConfig: Codable, Equatable {
    var header:[UInt8]=[0xa5,0x5a];var footer:[UInt8]=[];var fixedLength=6;var dynamic=false;var lengthOffset=2;var lengthWidth=1;var lengthAdjustment=0;var order=AnalysisByteOrder.little;var crc=AnalysisCRC.none;var crcOrder=AnalysisByteOrder.little
    // Dynamic length is the total frame length plus user-configured adjustment; checksum covers header+payload, excludes checksum and footer.
    var valid:Bool{ (1...16).contains(header.count) && footer.count<=16 && (dynamic || (header.count+footer.count+crc.width...4096).contains(fixedLength)) && (1...2).contains(lengthWidth) && (0...4094).contains(lengthOffset) && (-4096...4096).contains(lengthAdjustment) }
}
struct AnalyzedFrame: Identifiable, Equatable {let id=UUID();let bytes:[UInt8];let valid:Bool;let reason:String}
struct BinaryFrameParser {
    var config:BinaryFrameConfig;private var buffer:[UInt8]=[];private(set)var validCount=0;private(set)var errors=0;private(set)var discarded=0
    init(config:BinaryFrameConfig){self.config=config}
    mutating func endMessage(){if !buffer.isEmpty{discarded+=buffer.count;errors+=1;buffer=[]}}
    mutating func feed(_ data:Data)->[AnalyzedFrame]{guard config.valid else{return []};guard data.count<=131072 else{buffer=[];errors+=1;return []};buffer.append(contentsOf:data);var cursor=0;var out=[AnalyzedFrame]();let minLen=config.header.count+config.footer.count+config.crc.width
        while buffer.count-cursor>=config.header.count {
            if !buffer[cursor..<cursor+config.header.count].elementsEqual(config.header){cursor+=1;discarded+=1;continue}
            var n=config.fixedLength
            if config.dynamic {let o=config.lengthOffset;guard buffer.count-cursor>=o+config.lengthWidth else{break};guard let raw=ProtocolNumber.unsigned(buffer,offset:cursor+o,width:config.lengthWidth,order:config.order)else{break};n=Int(raw)+config.lengthAdjustment}
            if n<minLen || n>4096 || (config.dynamic && n<config.lengthOffset+config.lengthWidth){errors+=1;cursor+=1;continue}
            guard buffer.count-cursor>=n else{break};let frame=Array(buffer[cursor..<cursor+n]);let end=n-config.footer.count;var reason="OK"
            if !frame.suffix(config.footer.count).elementsEqual(config.footer){reason="footer mismatch"}
            else if config.crc != .none {let start=end-config.crc.width;let expected=ProtocolNumber.unsigned(frame,offset:start,width:config.crc.width,order:config.crcOrder);if expected != UInt64(config.crc.checksum(Array(frame.prefix(start)))) {reason="CRC mismatch"}}
            if reason=="OK"{validCount+=1;cursor+=n}else{errors+=1;cursor+=1}
            if out.count<256{out.append(AnalyzedFrame(bytes:frame,valid:reason=="OK",reason:reason))}
        }
        if cursor>0{buffer.removeFirst(cursor)};if buffer.count>4096{discarded+=buffer.count;buffer=[];errors+=1};return out
    }
}
struct ModbusInspection: Equatable {
    let unit:UInt8;let function:UInt8;let transaction:UInt16?;let exception:Bool;let payload:[UInt8]
    var baseFunction: UInt8 { function & 0x7F }
    var functionName: String {
        switch baseFunction {
        case 0x01: return "Read Coils"
        case 0x02: return "Read Discrete Inputs"
        case 0x03: return "Read Holding Registers"
        case 0x04: return "Read Input Registers"
        case 0x05: return "Write Single Coil"
        case 0x06: return "Write Single Register"
        case 0x0F: return "Write Multiple Coils"
        case 0x10: return "Write Multiple Registers"
        case 0x17: return "Read/Write Multiple Registers"
        default: return "FC 0x\(String(format: "%02X", baseFunction))"
        }
    }
    var exceptionDescription: String? {
        guard exception, let code = payload.first else { return nil }
        switch code {
        case 0x01: return "Illegal Function"
        case 0x02: return "Illegal Data Address"
        case 0x03: return "Illegal Data Value"
        case 0x04: return "Server Device Failure"
        case 0x05: return "Acknowledge"
        case 0x06: return "Server Device Busy"
        case 0x0A: return "Gateway Path Unavailable"
        case 0x0B: return "Gateway Target Failed"
        default: return "Code 0x\(String(format: "%02X", code))"
        }
    }
}
enum ModbusAnalysis {
    // Complete RTU frame inspection (CRC16/MODBUS LE).
    static func rtu(_ data:Data)->ModbusInspection?{let b=Array(data);guard (4...256).contains(b.count),let crc=ProtocolNumber.unsigned(b,offset:b.count-2,width:2,order:.little),crc==UInt64(AnalysisCRC.modbus16.checksum(Array(b.dropLast(2)))) else{return nil};return ModbusInspection(unit:b[0],function:b[1],transaction:nil,exception:b[1]&0x80 != 0,payload:Array(b.dropFirst(2).dropLast(2)))}
    static func tcp(_ data:Data)->ModbusInspection?{let b=Array(data);guard (8...260).contains(b.count),let t=ProtocolNumber.unsigned(b,offset:0,width:2,order:.big),b[2]==0,b[3]==0,let n=ProtocolNumber.unsigned(b,offset:4,width:2,order:.big),n==UInt64(b.count-6) else{return nil};return ModbusInspection(unit:b[6],function:b[7],transaction:UInt16(t),exception:b[7]&0x80 != 0,payload:Array(b.dropFirst(8)))}
}
struct DeviceMQTTEvent: Identifiable {let id=UUID();let device:String;let generation:UUID;let event:MQTTAnalysisEvent}
struct MQTTAnalysisEvent: Identifiable, Equatable {let id=UUID();let topic:String;let qos:Int;let retain:Bool;let duplicate:Bool;let payloadBytes:Int;let timestamp=Date()}

struct LiveProtocolAnalysis {
    let device:String;let generation:UUID;let topic:String
    private var parser:BinaryFrameParser
    private var modbus:ModbusStream?
    private(set) var frames:[AnalyzedFrame]=[]
    private(set) var active=true
    var summary:String {
        if let m=modbus {
            if m.mode == .rtuSilenceInterval {
                return "Modbus RTU (静默 \(Int((m.silenceInterval * 1000).rounded())) ms) · 有效 \(m.valid) · 异常 \(m.failed)"
            }
            return "Modbus 有效 \(m.valid) · 异常 \(m.failed)"
        }
        return "有效 \(parser.validCount) · 异常 \(parser.errors) · 跳过字节 \(parser.discarded)"
    }
    init(device:String,generation:UUID,topic:String="",config:BinaryFrameConfig,mode:String="custom",rtuSilenceInterval:TimeInterval?=nil){
        self.device=device;self.generation=generation;self.topic=topic;self.parser=BinaryFrameParser(config:config)
        if mode=="tcp" { modbus=ModbusStream(tcp:true) }
        else if mode=="rtu" {
            if let silence = rtuSilenceInterval { modbus=ModbusStream(rtuSilenceInterval:silence) }
            else { modbus=ModbusStream(tcp:false) }
        }
    }
    mutating func receive(device:String,generation:UUID,data:Data,topic:String?=nil,messageBoundary:Bool=false,now:TimeInterval?=nil){
        guard active,self.device==device,self.generation==generation,self.topic.isEmpty || self.topic==topic else{return}
        if modbus != nil { frames.append(contentsOf:modbus!.feed(data,now:now,boundary:messageBoundary)) }
        else { frames.append(contentsOf:parser.feed(data)); if messageBoundary{parser.endMessage()} }
        if frames.count>100{frames.removeFirst(frames.count-100)}
    }
    mutating func flushSilent(now:TimeInterval){
        guard active, modbus != nil else { return }
        let flushed = modbus!.flushIfSilent(now:now)
        if !flushed.isEmpty {
            frames.append(contentsOf:flushed)
            if frames.count>100{frames.removeFirst(frames.count-100)}
        }
    }
    mutating func invalidate(_ ready:[String:UUID]){if ready[device] != generation{stop()}}
    mutating func stop(){active=false;parser.endMessage()}
}
