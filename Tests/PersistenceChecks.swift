import Foundation
@main struct PersistenceChecks {
 static func main() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let journal = CommunicationJournal(folder: folder, limit: 4096)
  for i in 0..<10 { journal.append(CommunicationRecord(timestamp: Date(), deviceID: i % 2 == 0 ? "A" : "B", direction: "RX", messageID: UUID(), data: Data([UInt8(i)]), status: "")) }
  let done = DispatchSemaphore(value: 0)
  journal.readHistory(deviceID: "A") { rows in precondition(rows.count == 5 && rows.allSatisfy { $0.deviceID == "A" }); done.signal() }
  precondition(done.wait(timeout: .now() + 5) == .success)
  let overflow = DispatchSemaphore(value: 0)
  let bounded = CommunicationJournal(folder: folder.appendingPathComponent("bounded")) { _ in overflow.signal() }
  bounded.append(CommunicationRecord(timestamp:Date(),deviceID:"A",direction:"RX",messageID:UUID(),data:Data(repeating:0,count:4*1024*1024),status:""))
  precondition(overflow.wait(timeout:.now()+2) == .success)
  var batch = WorkspaceBatch(id: UUID(), date: Date(), receipts: [WorkspaceReceipt(device: "A", messageID: UUID(), status: "queued"), WorkspaceReceipt(device: "B", messageID: UUID(), status: "done", terminal: true)])
  batch.interruptAfterRestart(); precondition(batch.receipts[0].terminal && batch.receipts[1].status == "done")
  print("PASS: disk history device isolation, restart interruption and terminal preservation, oversized backlog rejection")
 }
}
