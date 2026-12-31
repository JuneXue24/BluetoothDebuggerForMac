import Foundation
@main struct Checks {
 static func main() throws {
  var p = TerminalPreferences(); for i in 0..<150 { p.remember("\(i)") }; precondition(p.history.count == 100); p.remember("149"); precondition(p.history.count == 100)
  var w = WorkspacePreferences(); w.terminals["a"] = p; w.groups = [WorkspaceGroup(name:"test",devices:["a","b"])]; w.layout = "横向"; let decoded = try JSONDecoder().decode(WorkspacePreferences.self,from: JSONEncoder().encode(w)); precondition(decoded.groups == w.groups && decoded.terminals == w.terminals && decoded.layout == w.layout)
  let ready = Dictionary(uniqueKeysWithValues:(0..<1000).map { (String($0),UUID()) }); let targets = WorkspaceTarget.snapshot(Array(ready.keys)+["0","missing"],ready:ready); precondition(targets.count == 1000); precondition(targets.allSatisfy{$0.valid(ready)}); precondition(!targets[0].valid([targets[0].device:UUID()])); precondition(WorkspaceExport.csvCell("=1") == "\"'=1\""); precondition(WorkspaceExport.csvCell("a\"b") == "\"a\"\"b\""); precondition(WorkspaceExport.matches("abc123",query:"[0-9]+",regex:true)); precondition(!WorkspaceExport.matches("abc",query:"[",regex:true)); print("Workspace checks passed: history, persistence, 1000 targets, generation isolation, CSV, search")
 }
}
