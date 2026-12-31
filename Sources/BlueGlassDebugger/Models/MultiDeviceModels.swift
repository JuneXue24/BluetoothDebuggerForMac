import Foundation

struct UARTProfile: Codable, Equatable {
    var service: String
    var tx: String // module -> Mac (notify/indicate)
    var rx: String // Mac -> module (write)
    static let combo = Self(service: "55535343-FE7D-4AE5-8FA9-9FAFD205E455", tx: "49535343-8841-43F4-A8D4-ECBE34729BB3", rx: "49535343-1E4D-4BD9-BA61-23C647249616")
    static let nordic = Self(service: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E", tx: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E", rx: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let ffe = Self(service: "FFE0", tx: "FFE1", rx: "FFE1")
    static func normalize(_ text: String) -> String? {
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "").uppercased()
        guard [4, 8, 32].contains(hex.count), hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
        if hex.count == 4 { return "0000" + hex + "-0000-1000-8000-00805F9B34FB" }
        if hex.count == 8 { return hex + "-0000-1000-8000-00805F9B34FB" }
        let a = Array(hex); return [String(a[0..<8]), String(a[8..<12]), String(a[12..<16]), String(a[16..<20]), String(a[20..<32])].joined(separator: "-")
    }
}
struct GATTCharacteristicInfo: Identifiable, Equatable {
    let uuid: String
    let properties: String
    let writable: Bool
    let notifiable: Bool
    let notifying: Bool
    var id: String { uuid }
}
struct GATTServiceInfo: Identifiable, Equatable {
    let uuid: String
    let characteristics: [GATTCharacteristicInfo]
    var id: String { uuid }
}
struct DeviceDetails: Equatable {
    var status = "未连接"
    var phase: SessionPhase = .closed
    var generation: UUID?
    var canCancel: Bool { phase == .connecting || phase == .discovering || phase == .subscribing }
    var ready = false
    var services: [GATTServiceInfo] = []
    var advertisedServices: [String] = []
    var profile: UARTProfile?
    var writeLimit: Int?
    var writeMode: String?
    var txBytes = 0
    var rxBytes = 0
    var pendingBytes = 0
    var error: String?
}
// Explicit target snapshots: never substitute another connected device.
struct SendTargets {
    static func resolve(_ selected: Set<String>, ready: Set<String>) -> [String] {
        selected.intersection(ready).sorted()
    }
}
