import Foundation

// Instance keys distinguish repeated service/characteristic UUIDs in one discovery epoch.
struct GATTNode: Identifiable, Equatable {
    enum Kind: String { case service, characteristic, descriptor }
    let id: String
    let parent: String?
    let uuid: String
    let kind: Kind
    var properties: [String] = []
    var notifying = false
    var includedServiceKeys: [String] = []
    var value: Data?
    var valueText: String?
    var updated: Date?
    var name: String { AssignedBluetoothNumbers.name(uuid) ?? uuid }
    var readable: Bool { properties.contains("Read") }
    var writable: Bool { properties.contains("Write") || properties.contains("WriteNoResponse") }
    var notifiable: Bool { properties.contains("Notify") || properties.contains("Indicate") }
    func matches(_ q: String) -> Bool { q.isEmpty || [uuid, name, properties.joined(separator: " ")].contains { $0.localizedCaseInsensitiveContains(q) } }
}
struct SignalSample: Identifiable, Equatable {
    let id = UUID(); let date: Date; let dbm: Int
}
struct GATTValueEvent: Identifiable, Equatable {
    let id = UUID(); let date: Date; let node: String; let detail: String
}
struct AdvertisementSnapshot: Equatable {
    var localName: String?
    var services: [String] = []
    var serviceData: [String: Data] = [:]
    var manufacturer: Data?
    var txPower: Int?
    var connectable: Bool?
    var observed: Date?
    var companyID: UInt16? {
        guard let manufacturer, manufacturer.count >= 2 else { return nil }
        let bytes = Array(manufacturer.prefix(2)); return UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    }
    var manufacturerPayload: Data? { companyID == nil ? nil : manufacturer.map { Data($0.dropFirst(2)) } }
}
struct GATTExplorerState: Equatable {
    static let empty = GATTExplorerState()
    var nodes: [GATTNode] = []
    var epoch = UUID()
    var advertisement = AdvertisementSnapshot()
    var signal: [SignalSample] = []
    var events: [GATTValueEvent] = []
    var status = "尚未连接"
    var busy = false
    var connectionMS: Double?
    var operationMS: Double?
    var writeWithResponseLimit: Int?
    var writeWithoutResponseLimit: Int?
    var benchmark: ThroughputResult?
    func target(epoch expected: UUID, key: String, phase: SessionPhase) -> GATTNode? {
        guard epoch == expected, !busy, phase == .ready || phase == .awaitingProfile else { return nil }; return nodes.first { $0.id == key }
    }
    // CoreBluetooth does not expose remote descriptor permissions. Allow only explicit
    // user-description writes; the peripheral must still authorize the ATT request.
    static func permitsDescriptorWrite(_ node: GATTNode, data: Data) -> Bool {
        node.kind == .descriptor && UARTProfile.normalize(node.uuid) == UARTProfile.normalize("2901") && !data.isEmpty && data.count <= 64 && String(data: data, encoding: .utf8) != nil
    }
    static func permitsWrite(_ node: GATTNode, length: Int, response: Bool, repeatCount: Int, limit: Int?) -> Bool {
        guard let limit, length > 0, length <= limit, length <= 16384, (1...20).contains(repeatCount), repeatCount == 1 || response else { return false }
        return node.kind == .characteristic && node.properties.contains(response ? "Write" : "WriteNoResponse") && length <= 16384 / repeatCount
    }
    mutating func resetTree() { nodes = []; epoch = UUID(); busy = false; operationMS = nil; benchmark = nil }
    mutating func recordSignal(_ dbm: Int, at date: Date = Date()) {
        guard (-126 ... -1).contains(dbm) else { return }
        if let last = signal.last, date.timeIntervalSince(last.date) < 0.8 { return }
        signal.append(SignalSample(date: date, dbm: dbm)); if signal.count > 180 { signal.removeFirst(signal.count - 180) }
    }
    mutating func log(_ node: String, _ detail: String) {
        events.append(GATTValueEvent(date: Date(), node: node, detail: detail)); if events.count > 200 { events.removeFirst(events.count - 200) }
    }
    mutating func value(_ data: Data?, text: String? = nil, for key: String) {
        guard let i = nodes.firstIndex(where: { $0.id == key }) else { return }
        nodes[i].value = data.map { Data($0.prefix(8192)) }; nodes[i].valueText = text.map { String($0.prefix(8192)) }; nodes[i].updated = Date()
        log(key, data.map { "值更新 \($0.count) B" } ?? "描述符更新")
    }
}
struct ThroughputResult: Equatable {
    let bytes: Int; let seconds: Double; let completed: Bool
    var bytesPerSecond: Double { seconds > 0 ? Double(bytes) / seconds : 0 }
}
enum GATTEncoding: String, CaseIterable, Identifiable {
    case utf8 = "UTF-8", hex = "HEX", ascii = "ASCII", json = "JSON"
    var id: Self { self }
    func encode(_ text: String) -> Data? {
        switch self {
        case .utf8: return Data(text.utf8)
        case .ascii: return text.data(using: .ascii, allowLossyConversion: false)
        case .json: let data = Data(text.utf8); return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) == nil ? nil : data
        case .hex:
            let compact = text.filter { !$0.isWhitespace }; let a = Array(compact)
            guard a.count % 2 == 0 else { return nil }; var out = Data()
            for i in stride(from: 0, to: a.count, by: 2) { guard let byte = UInt8(String(a[i...i+1]), radix: 16), a[i...i+1].allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }; out.append(byte) }; return out
        }
    }
    func decode(_ data: Data) -> String {
        switch self {
        case .hex: return data.map { String(format: "%02X", $0) }.joined(separator: " ")
        case .utf8: return String(data: data, encoding: .utf8) ?? "无效 UTF-8"
        case .ascii: return String(data: data, encoding: .ascii) ?? "无效 ASCII"
        case .json:
            guard let obj = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed), let formatted = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]) else { return "无效或不完整 JSON" }; return String(decoding: formatted, as: UTF8.self)
        }
    }
}
struct ProfileFile: Codable, Equatable {
    var version = 1
    let profile: UARTProfile
    func validated() -> UARTProfile? {
        guard version == 1, let s = UARTProfile.normalize(profile.service), let t = UARTProfile.normalize(profile.tx), let r = UARTProfile.normalize(profile.rx) else { return nil }; return UARTProfile(service: s, tx: t, rx: r)
    }
}
// Curated offline subset; no claims of exhaustive SIG coverage. Official source in README.
enum AssignedBluetoothNumbers {
    static let names: [String: String] = [
        "1800":"Generic Access", "1806":"Reference Time Update", "1807":"Next DST Change", "180B":"Network Availability", "180C":"Watchdog", "180E":"Phone Alert Status", "1815":"Automation IO", "1819":"Location and Navigation", "181B":"Body Composition", "181D":"Weight Scale", "181E":"Bond Management", "181F":"Continuous Glucose Monitoring", "1820":"Internet Protocol Support", "1821":"Indoor Positioning", "1822":"Pulse Oximeter", "1823":"HTTP Proxy", "1824":"Transport Discovery", "1825":"Object Transfer", "1801":"Generic Attribute", "1802":"Immediate Alert", "1803":"Link Loss", "1804":"Tx Power", "1805":"Current Time", "1808":"Glucose", "1809":"Health Thermometer", "180A":"Device Information", "180D":"Heart Rate", "180F":"Battery", "1810":"Blood Pressure", "1811":"Alert Notification", "1812":"Human Interface Device", "1813":"Scan Parameters", "1814":"Running Speed and Cadence", "1816":"Cycling Speed and Cadence", "1818":"Cycling Power", "181A":"Environmental Sensing", "181C":"User Data", "1826":"Fitness Machine", "1827":"Mesh Provisioning", "1828":"Mesh Proxy",
        "2A08":"Date Time", "2A09":"Day of Week", "2A0A":"Day Date Time", "2A0C":"Exact Time 256", "2A0D":"DST Offset", "2A0E":"Time Zone", "2A0F":"Local Time Information", "2A11":"Time with DST", "2A12":"Time Accuracy", "2A13":"Time Source", "2A14":"Reference Time Information", "2A16":"Time Update Control Point", "2A17":"Time Update State", "2A18":"Glucose Measurement", "2A1D":"Temperature Type", "2A1E":"Intermediate Temperature", "2A21":"Measurement Interval", "2A22":"Boot Keyboard Input Report", "2A00":"Device Name", "2A01":"Appearance", "2A04":"Peripheral Preferred Connection Parameters", "2A05":"Service Changed", "2A06":"Alert Level", "2A07":"Tx Power Level", "2A19":"Battery Level", "2A1C":"Temperature Measurement", "2A23":"System ID", "2A24":"Model Number String", "2A25":"Serial Number String", "2A26":"Firmware Revision String", "2A27":"Hardware Revision String", "2A28":"Software Revision String", "2A29":"Manufacturer Name String", "2A2A":"IEEE Regulatory Certification Data List", "2A37":"Heart Rate Measurement", "2A38":"Body Sensor Location", "2A39":"Heart Rate Control Point", "2A4A":"HID Information", "2A4B":"Report Map", "2A4C":"HID Control Point", "2A4D":"Report", "2A4E":"Protocol Mode", "2A50":"PnP ID", "2A6D":"Pressure", "2A6E":"Temperature", "2A6F":"Humidity", "2A76":"UV Index", "2A7D":"Descriptor Value Changed",
        "2900":"Characteristic Extended Properties", "2901":"Characteristic User Description", "2902":"Client Characteristic Configuration", "2903":"Server Characteristic Configuration", "2904":"Characteristic Presentation Format", "2905":"Characteristic Aggregate Format", "2906":"Valid Range", "2907":"External Report Reference", "2908":"Report Reference", "2909":"Number of Digitals", "290A":"Value Trigger Setting", "290B":"Environmental Sensing Configuration", "290C":"Environmental Sensing Measurement", "290D":"Environmental Sensing Trigger Setting"]
    static func name(_ uuid: String) -> String? {
        guard let full = UARTProfile.normalize(uuid) else { return nil }
        if full.hasPrefix("0000"), full.hasSuffix("-0000-1000-8000-00805F9B34FB"), let name = names[String(full.dropFirst(4).prefix(4))] { return name }
        for (label, profile) in [("Combo", UARTProfile.combo), ("Nordic UART", .nordic), ("HM-10 / FFE", .ffe)] {
            if full == UARTProfile.normalize(profile.service) { return label + " Service" }
            if full == UARTProfile.normalize(profile.tx) && full == UARTProfile.normalize(profile.rx) { return label + " TX/RX" }
            if full == UARTProfile.normalize(profile.tx) { return label + " TX" }; if full == UARTProfile.normalize(profile.rx) { return label + " RX" }
        }; return nil
    }
    static func company(_ id: UInt16) -> String? { [0x004C:"Apple", 0x0006:"Microsoft", 0x0059:"Nordic Semiconductor", 0x0075:"Samsung Electronics", 0x000F:"Broadcom"][id] }
}

// Identity, not UUID, is the discovery key; repeated UUID instances remain distinct.
struct ServiceDiscoveryGate<Key: Hashable> {
    private(set) var seen = Set<Key>()
    let limit: Int
    init(limit: Int = 128) { self.limit = limit }
    mutating func admit(_ key: Key) -> Bool { seen.count < limit && seen.insert(key).inserted }
}
