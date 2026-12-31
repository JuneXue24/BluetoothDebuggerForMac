import Foundation

var p = PacketDefinition()
for i in 0..<9 {
  p.booleans.append(PacketVariable(name: "b", type: .bool, value: [0, 7, 8].contains(i) ? 1 : 0))
}
p.bytes = [PacketVariable(name: "x", type: .byte, value: -1)]
p.shorts = [PacketVariable(name: "s", type: .short, value: -2)]
p.ints = [PacketVariable(name: "i", type: .int, value: 0x1234_5678)]
p.floats = [PacketVariable(name: "f", type: .float, value: 1.5)]
let frame = PacketCodec.encode(p)
let bytes: [UInt8] = [129, 1, 255, 254, 255, 120, 86, 52, 18, 0, 0, 192, 63]
precondition(frame == Data([165] + bytes + [UInt8(bytes.map { Int($0) }.reduce(0, +) % 256), 90]))
var d = PacketCodec.StreamDecoder()
var q = p
q.floats[0].value = 0
precondition(d.feed(frame.prefix(3), definition: &q).validFrames == 0)
precondition(d.feed(frame.dropFirst(3) + frame, definition: &q).validFrames == 2)
precondition(q.allVariables.map { $0.value } == p.allVariables.map { $0.value })
var bad = frame
bad[1] ^= 1
let result = d.feed(bad + frame, definition: &q)
precondition(result.errorFrames == 1 && result.validFrames == 1)
precondition(DataTextEncoding.gbk.encode("中文") == Data([214, 208, 206, 196]))
precondition(DataTextEncoding.hex.encode("A5 5A") == Data([165, 90]))
print("Protocol checks passed")
MainActor.assumeIsolated {
    let sample = AppState.makeSampleProject()
    let data = try! JSONEncoder().encode(sample)
    let copy = try! JSONDecoder().decode(DebugProject.self, from:data)
    precondition(copy.widgets.count == 6)
    precondition(PacketCodec.encode(copy.txPacket).count == 12)
    precondition(PacketCodec.encode(copy.rxPacket).count == 12)
    for widget in copy.widgets {
        for link in [widget.primaryLink,widget.secondaryLink].compactMap({$0}) {
            let def = link.direction == .tx ? copy.txPacket : copy.rxPacket
            precondition(def.value(for:link.variableId) != nil)
        }
    }
    print("Sample project checks passed")
}
let oldSettings = try! JSONEncoder().encode(AppSettings())
let restored = try! JSONDecoder().decode(AppSettings.self, from:oldSettings)
precondition(restored.autoScrollMessages == nil)
var saved = restored
saved.autoScrollMessages = false
let savedData = try! JSONEncoder().encode(saved)
let loaded = try! JSONDecoder().decode(AppSettings.self, from:savedData)
precondition(loaded.autoScrollMessages == false)
print("Preference compatibility checks passed")
