import CoreFoundation
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

enum DataTextEncoding: String, CaseIterable, Identifiable, Codable {
  case utf8 = "UTF-8"
  case gbk = "GBK"
  case ascii = "ASCII"
  case hex = "HEX"
  var id: Self { self }
  var encoding: String.Encoding {
    if self == .gbk {
      return String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
          CFStringEncoding(CFStringEncodings.GBK_95.rawValue)))
    }
    return self == .ascii ? .ascii : .utf8
  }
  func encode(_ s: String, appendCRLF: Bool = false) -> Data? {
    var d = Data()
    if self == .hex {
      let chars = Array(
        s.replacingOccurrences(of: "0x", with: "", options: .caseInsensitive).filter {
          !$0.isWhitespace
        })
      guard chars.count % 2 == 0, chars.allSatisfy({ $0.isHexDigit }) else { return nil }
      for i in stride(from: 0, to: chars.count, by: 2) {
        guard let b = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
        d.append(b)
      }
    } else {
      guard let bytes = s.data(using: encoding) else { return nil }
      d = bytes
    }
    if appendCRLF { d.append(contentsOf: [13, 10]) }
    return d
  }
  func decode(_ d: Data) -> String {
    if self != .hex, let s = String(data: d, encoding: encoding) { return s }
    return d.map { String(format: "%02X", $0) }.joined(separator: " ")
  }
}
enum PacketVariableType: String, CaseIterable, Identifiable, Codable {
  case bool, byte, short, int, float
  var id: Self { self }
  var index: Int { Self.allCases.firstIndex(of: self)! }
  var shortTag: String { rawValue.capitalized }
  var displayName: String { shortTag }
  var cTypeName: String { ["uint8_t", "int8_t", "int16_t", "int32_t", "float"][index] }
  #if canImport(SwiftUI)
  var accentColor: Color { [Color.mint, .blue, .orange, .purple, .cyan][index] }
  #endif
}
struct PacketVariable: Identifiable, Codable {
  var id = UUID()
  var name: String
  var type: PacketVariableType
  var value = 0.0
}
struct PacketDefinition: Codable {
  var booleans = [PacketVariable]()
  var bytes = [PacketVariable]()
  var shorts = [PacketVariable]()
  var ints = [PacketVariable]()
  var floats = [PacketVariable]()
  var allVariables: [PacketVariable] { booleans + bytes + shorts + ints + floats }
  var boolByteCount: Int { (booleans.count + 7) / 8 }
  var payloadByteLength: Int {
    boolByteCount + bytes.count + 2 * shorts.count + 4 * (ints.count + floats.count)
  }
  var totalPacketLength: Int { payloadByteLength + 3 }
  func variables(for t: PacketVariableType) -> [PacketVariable] {
    [booleans, bytes, shorts, ints, floats][t.index]
  }
  mutating func addVariable(name: String, type: PacketVariableType) {
    let v = PacketVariable(name: name, type: type)
    switch type {
    case .bool: booleans.append(v)
    case .byte: bytes.append(v)
    case .short: shorts.append(v)
    case .int: ints.append(v)
    case .float: floats.append(v)
    }
  }
  static let groups: [WritableKeyPath<Self, [PacketVariable]>] = [
    \.booleans, \.bytes, \.shorts, \.ints, \.floats,
  ]
  mutating func removeVariable(id: UUID) {
    for k in Self.groups { self[keyPath: k].removeAll { $0.id == id } }
  }
  func value(for id: UUID) -> Double? { allVariables.first { $0.id == id }?.value }
  mutating func setValue(_ v: Double, for id: UUID) {
    guard v.isFinite else { return }
    for k in Self.groups {
      if let i = self[keyPath: k].firstIndex(where: { $0.id == id }) {
        self[keyPath: k][i].value = v
        return
      }
    }
  }
}
enum PacketCodec {
  static let headByte: UInt8 = 0xA5
  static func encode(_ p: PacketDefinition) -> Data {
    var a = [UInt8](repeating: 0, count: p.boolByteCount)
    for (i, v) in p.booleans.enumerated() where v.value != 0 { a[i / 8] |= 1 << (i % 8) }
    func put<T: FixedWidthInteger>(_ x: T) {
      withUnsafeBytes(of: x.littleEndian) { a.append(contentsOf: $0) }
    }
    func clipped(_ v: Double, _ n: Double) -> Double { v.isFinite ? max(-n, min(n - 1, v)) : 0 }
    for v in p.bytes { put(Int8(clipped(v.value, 128))) }
    for v in p.shorts { put(Int16(clipped(v.value, 32768))) }
    for v in p.ints { put(Int32(clipped(v.value, 2_147_483_648))) }
    for v in p.floats {
      let f = Float(v.value)
      put(f.isFinite ? f.bitPattern : UInt32(0))
    }
    return Data([headByte] + a + [a.reduce(0, &+), 0x5A])
  }
  struct StreamDecoder {
    private var buffer = [UInt8]()
    mutating func reset() { buffer.removeAll() }
    mutating func feed(_ data: Data, definition p: inout PacketDefinition, onFrame: (PacketDefinition) -> Void = { _ in }) -> (
      validFrames: Int, errorFrames: Int
    ) {
      buffer.append(contentsOf: data)
      let n = p.totalPacketLength
      var start = 0
      var ok = 0
      var bad = 0
      while start < buffer.count {
        if buffer[start] != headByte {
          start += 1
          continue
        }
        if buffer.count - start < n { break }
        let end = start + n
        guard buffer[end - 1] == 0x5A,
          buffer[start + 1..<end - 2].reduce(UInt8(0), &+) == buffer[end - 2]
        else {
          bad += 1
          start += 1
          continue
        }
        let a = Array(buffer[start + 1..<end - 2])
        var pos = p.boolByteCount
        func read<T: FixedWidthInteger>(_ t: T.Type) -> T {
          defer { pos += MemoryLayout<T>.size }
          return T(
            littleEndian: a.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos, as: T.self) })
        }
        var q = p
        for i in q.booleans.indices { q.booleans[i].value = Double((a[i / 8] >> (i % 8)) & 1) }
        for i in q.bytes.indices { q.bytes[i].value = Double(read(Int8.self)) }
        for i in q.shorts.indices { q.shorts[i].value = Double(read(Int16.self)) }
        for i in q.ints.indices { q.ints[i].value = Double(read(Int32.self)) }
        for i in q.floats.indices {
          q.floats[i].value = Double(Float(bitPattern: read(UInt32.self)))
        }
        if q.floats.allSatisfy({ $0.value.isFinite }) {
          p = q
          onFrame(q)
          ok += 1
        } else {
          bad += 1
        }
        start = end
      }
      buffer.removeFirst(start)
      return (ok, bad)
    }
  }
}
