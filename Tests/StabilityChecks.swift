import Foundation
@main struct StabilityChecks {
 static func main() throws {
  let ids = (0..<1000).map { _ in UUID() }
  var batch = WorkspaceBatch(id: UUID(), date: Date(), receipts: ids.map { WorkspaceReceipt(device: $0.uuidString, messageID: $0, status: "pending") })
  for id in ids { batch.update(id, status: "submitted", terminal: true); batch.update(id, status: "queued", terminal: false) }
  precondition(batch.receipts.allSatisfy { $0.terminal && $0.status == "submitted" })
  let restored = try JSONDecoder().decode(WorkspaceBatch.self, from: JSONEncoder().encode(batch)); precondition(restored.receipts == batch.receipts)
  let dates = (0...10).map { Date(timeIntervalSince1970: Double($0)) }
  precondition(WorkspaceReplay.prefix(dates, through: 0.5, date: {$0}).count == 6)
  precondition(WorkspaceReplay.prefix(dates, through: 1, date: {$0}).count == 11)
  precondition(WorkspaceReplay.prefix(dates, through: .nan, date: {$0}).isEmpty)
  print("PASS: 1000 receipt updates, terminal monotonicity, Codable roundtrip, timeline boundaries")
 }
}
