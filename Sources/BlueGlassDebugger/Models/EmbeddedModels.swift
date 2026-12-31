import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum EmbeddedError: LocalizedError { case invalid(String); var errorDescription:String? { switch self {case .invalid(let message):return message} } }
enum STM32Target:String,CaseIterable,Codable,Identifiable {
    case f401re = "STM32F401RET6", f407vg = "STM32F407VGT6"
    var id:Self{self}
    var mhz:Int{self == .f401re ? 84:168}
    var flashKiB:Int{self == .f401re ? 512:1024}
    var ramKiB:Int{self == .f401re ? 96:192}
    var ccmKiB:Int{self == .f401re ? 0:64}
    var usarts:[String]{self == .f401re ? ["USART1","USART2","USART6"]:["USART1","USART2","USART3","UART4","UART5","USART6"]}
    var resources:[String]{usarts + (self == .f401re ? ["ADC1","SPI1","SPI2","SPI3","I2C1","I2C2","I2C3","TIM1","TIM2","TIM3","TIM4","TIM5","TIM9","TIM10","TIM11","DMA1","DMA2","USB OTG FS","RTC"]:["ADC1","ADC2","ADC3","SPI1","SPI2","SPI3","I2C1","I2C2","I2C3","TIM1","TIM2","TIM3","TIM4","TIM5","TIM6","TIM7","TIM8","TIM9","TIM10","TIM11","TIM12","TIM13","TIM14","DMA1","DMA2","CAN1","CAN2","DAC","ETH","USB OTG FS","USB OTG HS","RTC"])}
    var reference:String{self == .f401re ? "RM0368 / DS10086":"RM0090 / DS8626"}
    static func detect(_ text:String)->[Self]{let t=text.uppercased();return allCases.filter{t.contains($0 == .f401re ? "STM32F401RE":"STM32F407VG")}}
}
struct EmbeddedProjectScan:Equatable {
    var files:[String]=[];var kinds:[String]=[];var targets:[STM32Target]=[];var config:[String]=[];var truncated=false
    static func readBounded(_ url:URL,max:Int)throws->Data{let v=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]);guard v.isRegularFile==true,v.isSymbolicLink != true,let n=v.fileSize,n<=max else{throw EmbeddedError.invalid("文件类型或大小不符合限制")};let h=try FileHandle(forReadingFrom:url);defer{try? h.close()};let data=try h.read(upToCount:max+1) ?? Data();guard data.count<=max else{throw EmbeddedError.invalid("文件超限")};return data}
    static func scan(_ root:URL)throws->Self {
        let base=root.standardizedFileURL.resolvingSymlinksInPath();let fm=FileManager.default
        guard (try base.resourceValues(forKeys:[.isDirectoryKey])).isDirectory==true,let en=fm.enumerator(at:base,includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey],options:[.skipsHiddenFiles,.skipsPackageDescendants]) else{throw EmbeddedError.invalid("需要工程目录")}
        var out=Self();var kinds=Set<String>();var targets=Set<STM32Target>();var visited=0;var bytes=0
        func inspectConfig(_ u:URL,_ rel:String){guard bytes<4*1024*1024,let d=try? readBounded(u,max:512*1024),d.count<=4*1024*1024-bytes else{out.truncated=true;return};bytes+=d.count;let text=String(decoding:d,as:UTF8.self);targets.formUnion(STM32Target.detect(text));if u.pathExtension.lowercased()=="ioc"{out.config += text.split(whereSeparator:{$0.isNewline}).filter{$0.hasPrefix("Mcu.") || $0.hasPrefix("ProjectManager.")}.prefix(80).map{rel+": "+String($0.prefix(300))}}else{guard String(data:d,encoding:.utf8) != nil,!d.contains(0),!text.uppercased().contains("<!DOCTYPE"),!text.uppercased().contains("<!ENTITY") else{out.config.append(rel+": 拒绝 DTD/ENTITY");return};let p=ProjectXML();let parser=XMLParser(data:d);parser.shouldResolveExternalEntities=false;parser.delegate=p;if parser.parse(){out.config += p.rows.prefix(80).map{rel+": "+$0}}else{out.config.append(rel+": XML 解析失败")}};if out.config.count>300{out.config=Array(out.config.prefix(300));out.truncated=true}}
        for case let u as URL in en {
            visited+=1;if visited>12000{out.truncated=true;break}
            let v=try u.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey]);if v.isSymbolicLink==true{en.skipDescendants();continue}
            if v.isDirectory==true{if ["build","Debug","Release","node_modules"].contains(u.lastPathComponent){en.skipDescendants()};continue}
            let resolvedPath = u.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(u.lastPathComponent).path
            guard v.isRegularFile==true, resolvedPath.hasPrefix(base.path+"/") else{continue};let rel=String(resolvedPath.dropFirst(base.path.count+1));let lower=rel.lowercased();let ext=u.pathExtension.lowercased()
            if lower.contains("cmsis") || lower.contains("core_cm4.h"){kinds.insert("CMSIS")};if lower.contains("stdperiph") || lower.hasSuffix("stm32f4xx_usart.c"){kinds.insert("SPL")};if lower.contains("stm32f4xx_hal"){kinds.insert("HAL")};if lower.contains("freertos"){kinds.insert("FreeRTOS")}
            let configFile=["uvprojx","ioc"].contains(ext)
            if ext=="uvprojx"{kinds.insert("Keil MDK")};if ext=="ioc"{kinds.insert("CubeMX 配置候选")}
            if ["c","h","s","ld","uvprojx","ioc","elf","hex","bin","axf"].contains(ext) {if out.files.count<2000{out.files.append(rel)}else{out.truncated=true}}
            targets.formUnion(STM32Target.detect(rel));if configFile{inspectConfig(u,rel)}
        }
        for name in [".project",".cproject"] {let u=base.appendingPathComponent(name);if fm.fileExists(atPath:u.path){out.files.append(name);inspectConfig(u,name);kinds.insert("CubeIDE/Eclipse 配置候选")}}
        out.files.sort();out.kinds=kinds.sorted();out.targets=targets.sorted{$0.rawValue<$1.rawValue};return out
    }
}
private final class ProjectXML:NSObject,XMLParserDelegate {
    var rows:[String]=[];var field="";var value=""
    let fields:Set<String>=["Device","Vendor","Cpu","TargetName","ToolsetName","OutputName","IncludePath","Define","name"]
    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]){field=fields.contains(elementName) ? elementName:"";value="";if elementName=="configuration",let n=attributes["name"],rows.count<100{rows.append("configuration: "+String(n.prefix(300)))}}
    func parser(_ parser:XMLParser,foundCharacters string:String){if !field.isEmpty && value.count<300{value+=string.prefix(300-value.count)}}
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?){if field==elementName,rows.count<100{let t=value.trimmingCharacters(in:.whitespacesAndNewlines);if !t.isEmpty{rows.append(field+": "+t)}};field="";value=""}
}
struct FirmwareInfo:Equatable {let format:String;let size:Int;let dataBytes:Int;let start:UInt64?;let endExclusive:UInt64?;let entry:UInt64?;let notes:String
    static func inspect(_ url:URL)throws->Self {try inspect(data:EmbeddedProjectScan.readBounded(url,max:16*1024*1024),extensionName:url.pathExtension)}
    static func inspect(data d:Data,extensionName:String)throws->Self {guard d.count<=16*1024*1024 else{throw EmbeddedError.invalid("固件过大")};switch extensionName.lowercased(){case "elf","axf":return try elf(d);case "hex":return try hex(d);case "bin":guard !d.isEmpty else{throw EmbeddedError.invalid("空固件")};return Self(format:"BIN",size:d.count,dataBytes:d.count,start:nil,endExclusive:nil,entry:nil,notes:"原始二进制不包含装载地址，需人工确认");default:throw EmbeddedError.invalid("仅支持 ELF/AXF/HEX/BIN")}}
    static func elf(_ d:Data)throws->Self {let b=[UInt8](d);func u(_ i:Int,_ n:Int)->UInt64?{ProtocolNumber.unsigned(b,offset:i,width:n,order:.little)};guard b.count>=52,Array(b.prefix(7))==[127,69,76,70,1,1,1],u(18,2)==40,u(20,4)==1,u(40,2)==52,let ph=u(28,4),let es=u(42,2),let num=u(44,2),es>=32,num<=1024,ph<=UInt64(b.count),es*num<=UInt64(b.count)-ph else{throw EmbeddedError.invalid("仅接受有效 ARM ELF32 little-endian 程序头")};var lo:UInt64?,hi:UInt64?,sum=0
        for k in 0..<Int(num){let i=Int(ph)+k*Int(es);if u(i,4) != 1{continue};guard let off=u(i+4,4),let a=u(i+12,4),let len=u(i+16,4),let mem=u(i+20,4),len<=mem,off<=UInt64(b.count),len<=UInt64(b.count)-off,a+len<=0x100000000 else{throw EmbeddedError.invalid("ELF 装载段越界")};if len>0{lo=min(lo ?? a,a);hi=max(hi ?? a+len,a+len);sum+=Int(len)}}
        return Self(format:"ARM ELF32 LE",size:d.count,dataBytes:sum,start:lo,endExclusive:hi,entry:u(24,4),notes:"PT_LOAD 文件字节与物理地址；不是烧录验证，也不是 RAM 峰值")}
    static func hex(_ d:Data)throws->Self {guard let text=String(data:d,encoding:.ascii)else{throw EmbeddedError.invalid("HEX 不是 ASCII")};var base:UInt64=0,lo:UInt64?,hi:UInt64?,entry:UInt64?,count=0,eof=false;var ranges=[Range<UInt64>]()
        for line in text.split(whereSeparator:{$0.isNewline}){guard !eof,line.first==":",line.count<=521 else{throw EmbeddedError.invalid("HEX 行格式或 EOF 无效")};let h=Array(line.dropFirst());guard h.count%2==0 else{throw EmbeddedError.invalid("HEX 奇数长度")};var b=[UInt8]();for i in stride(from:0,to:h.count,by:2){guard h[i...i+1].allSatisfy({$0.isASCII && $0.isHexDigit}),let x=UInt8(String(h[i...i+1]),radix:16)else{throw EmbeddedError.invalid("HEX 非法字节")};b.append(x)};guard b.count>=5,b.count==Int(b[0])+5,b.reduce(UInt8(0),&+)==0 else{throw EmbeddedError.invalid("HEX 长度/校验失败")};let a=UInt64(b[1])*256+UInt64(b[2]);let payload=Array(b.dropFirst(4).dropLast());switch b[3]{case 0:let start=base+a,end=start+UInt64(payload.count);guard end<=0x100000000,a+UInt64(payload.count)<=65536,ranges.count<100000 else{throw EmbeddedError.invalid("HEX 地址/记录数越界")};if !payload.isEmpty{ranges.append(start..<end);count+=payload.count;lo=min(lo ?? start,start);hi=max(hi ?? end,end)};case 1:guard a==0,payload.isEmpty else{throw EmbeddedError.invalid("EOF 无效")};eof=true;case 2,4:guard a==0,payload.count==2 else{throw EmbeddedError.invalid("扩展地址无效")};base=(UInt64(payload[0])*256+UInt64(payload[1])) << (b[3]==2 ? 4:16);case 3,5:guard a==0,payload.count==4 else{throw EmbeddedError.invalid("入口地址无效")};let x=payload.reduce(UInt64(0)){($0<<8)|UInt64($1)};entry=b[3]==3 ? ((x>>16)<<4)+(x&65535):x;default:throw EmbeddedError.invalid("不支持的 HEX 记录类型")}}
        guard eof,count>0 else{throw EmbeddedError.invalid("缺少 EOF 或数据")};ranges.sort{$0.lowerBound<$1.lowerBound};for i in ranges.indices.dropFirst(){guard ranges[i-1].upperBound<=ranges[i].lowerBound else{throw EmbeddedError.invalid("HEX 地址重叠")}};return Self(format:"Intel HEX",size:d.count,dataBytes:count,start:lo,endExclusive:hi,entry:entry,notes:"记录校验及地址重叠已检查；未烧录")}
}
