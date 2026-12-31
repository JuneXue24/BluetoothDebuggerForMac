import Foundation
@main struct AutomationChecks {
    static func main() throws {
        var n = 0
        func check(_ condition: @autoclosure () -> Bool,_ name:String) { precondition(condition(),name); n += 1; print("PASS: \(name)") }
        let a = UUID(), b = UUID(), ready = ["a":a,"b":b]
        let echo = AutoProject.templates[0]
        func make(_ steps:[AutoStep], targets:[String:UUID] = ["a":a]) throws -> AutomationEngine { try AutomationEngine(project:AutoProject(name:"test",steps:steps),targets:targets,now:0) }
        func status(_ e:AutomationEngine,_ id:String = "a") -> AutoStatus? { e.results.first(where:{$0.device==id})?.status }
        var run = try AutomationEngine(project:echo,targets:ready,now:0)
        let tx = run.tick(now:0,ready:ready)
        check(tx.count == 2,"parallel targets")
        check(tx[0].message != tx[1].message,"unique message IDs")
        check(tx.allSatisfy{run.accepts($0)},"pending effects accepted")
        run.receive(device:"a",generation:a,data:Data("[MCU ".utf8),now:0.1)
        run.receive(device:"a",generation:a,data:Data("Echo] PING".utf8),now:0.2)
        run.receive(device:"b",generation:a,data:Data("[MCU Echo] PING".utf8),now:0.2)
        run.delivery(device:"a",message:tx[1].message,success:true,reason:"wrong",now:0.2)
        check(run.tick(now:0.3,ready:ready).isEmpty,"wrong receipt cannot advance")
        run.delivery(device:"a",message:tx[0].message,success:true,reason:"submit",now:0.3)
        run.delivery(device:"b",message:tx[1].message,success:true,reason:"submit",now:0.3)
        _ = run.tick(now:0.4,ready:ready)
        check(status(run) == .passed,"fragmented synchronous echo")
        check(status(run,"b") == .running,"cross-generation data ignored")
        _ = run.tick(now:2.5,ready:ready)
        check(status(run,"b") == .failed,"missing data timeout")
        check(run.finished,"independent final results")
        var q = try make([AutoProject.step(.send,"hi"),AutoProject.step(.send,"next")]); let m = q.tick(now:0,ready:ready)[0]
        q.cancel(now:0.1); q.delivery(device:"a",message:m.message,success:true,reason:"late",now:0.2)
        check(q.tick(now:0.3,ready:ready).isEmpty && status(q) == .cancelled,"cancel blocks stale write and callback")
        q = try make([AutoProject.step(.send,"hi"),AutoProject.step(.send,"next")]); let old = q.tick(now:0,ready:ready)[0]
        q.invalidateSessions(now:0.1,ready:["a":UUID()]); q.delivery(device:"a",message:old.message,success:true,reason:"late",now:0.2)
        check(q.tick(now:0.3,ready:ready).isEmpty && status(q) == .failed,"reconnect never resumes old sequence")
        q = try make([AutoProject.step(.send,"hi")]); _ = q.tick(now:0,ready:ready); _ = q.tick(now:2.1,ready:ready)
        check(status(q) == .failed,"delivery timeout")
        q = try make([AutoProject.step(.send,"hi")]); let late = q.tick(now:0,ready:ready)[0]; q.delivery(device:"a",message:late.message,success:true,reason:"late",now:2)
        check(status(q) == .failed,"late callback rejected at deadline")
        q = try make([AutoProject.step(.delay,ms:100),AutoProject.step(.send,"hi")]); _ = q.tick(now:0,ready:ready); q.pause(now:0.05)
        check(q.tick(now:1,ready:ready).isEmpty && status(q) == .running,"pause blocks steps")
        q.resume(now:1.05); _ = q.tick(now:1.10,ready:ready)
        check(q.tick(now:1.11,ready:ready).count == 1,"resume preserves delay")
        q = try make([AutoProject.step(.delay,ms:100)]); _ = q.tick(now:0,ready:ready); q.pause(now:0.05); _ = q.tick(now:300,ready:ready)
        check(status(q) == .failed,"hard deadline even while paused")
        q = try make([AutoProject.step(.expect,"AA BB",encoding:.hex),AutoProject.step(.expect,"CC",encoding:.hex,exact:true)])
        _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data([0,0xAA,0xBB,0xCC]),now:0.1); _ = q.tick(now:0.2,ready:ready); _ = q.tick(now:0.3,ready:ready)
        check(status(q) == .passed,"HEX consumes matched prefix and keeps remainder")
        q = try make([AutoProject.step(.expect,"ok",exact:true)]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data("wrong".utf8),now:0.1); _ = q.tick(now:0.2,ready:ready)
        check(status(q) == .failed,"exact mismatch fails")
        q = try make([AutoProject.step(.expect,"{\"a\":1,\"b\":2}",encoding:.json)]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data("{\"b\":2,".utf8),now:0.1); _ = q.tick(now:0.2,ready:ready); q.receive(device:"a",generation:a,data:Data("\"a\":1}".utf8),now:0.3); _ = q.tick(now:0.4,ready:ready)
        check(status(q) == .passed,"JSON structural equality across chunks")
        var checksum = AutoProject.step(.checksum); checksum.count = 4
        q = try make([checksum]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data([1,2,3,6]),now:0.1); _ = q.tick(now:0.2,ready:ready)
        check(status(q) == .passed,"SUM8 pass")
        q = try make([checksum]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data([1,2,3,7]),now:0.1); _ = q.tick(now:0.2,ready:ready)
        check(status(q) == .failed,"SUM8 corrupt packet")
        q = try make([AutoProject.step(.expect,"ok")]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data(repeating:0,count:16385),now:0.1)
        check(status(q) == .failed,"receive buffer bounded")
        var variable = AutoProject.step(.variable,"PING"); variable.name = "cmd"
        var branch = AutoProject.step(.branch,"PING"); branch.name = "cmd"; branch.target = 4
        var loop = AutoProject.step(.repeatSteps); loop.target = 4; loop.count = 3
        q = try make([variable,branch,AutoProject.step(.send,"bad"),AutoProject.step(.send,"${cmd}"),loop]); var sends = [AutoSend]()
        for i in 0..<30 { let t = Double(i)/20; for e in q.tick(now:t,ready:ready) { sends.append(e); q.delivery(device:e.device,message:e.message,success:true,reason:"test",now:t+0.001) } }
        check(sends.count == 3 && sends.allSatisfy{$0.data == Data("PING".utf8)},"variable expansion, forward branch, bounded repeat")
        check(status(q) == .passed,"loop completes")
        var capture = AutoProject.step(.expect,"AB",encoding:.hex); capture.name = "packet"; capture.exact = true
        q = try make([capture,AutoProject.step(.send,"${packet}",encoding:.hex)]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data([0xAB]),now:0.1); _ = q.tick(now:0.2,ready:ready)
        check(q.tick(now:0.3,ready:ready).first?.data == Data([0xAB]),"capture feeds later send")
        capture.exact = false; q = try make([capture,AutoProject.step(.send,"${packet}",encoding:.hex)]); _ = q.tick(now:0,ready:ready); q.receive(device:"a",generation:a,data:Data([0x00,0xAB]),now:0.1); _ = q.tick(now:0.2,ready:ready)
        check(q.tick(now:0.3,ready:ready).first?.data == Data([0xAB]),"contains captures only matched bytes")
        q = try make([AutoProject.step(.send,"${unknown}")]); check(q.tick(now:0,ready:ready).isEmpty && status(q) == .failed,"unresolved variable never sends")
        q = try make([AutoProject.step(.sessionEnd)]); _ = q.tick(now:0,ready:ready); q.invalidateSessions(now:0.1,ready:[:]); check(status(q) == .passed,"explicit expected session end")
        q = try make([AutoProject.step(.sessionEnd)]); _ = q.tick(now:0,ready:ready); q.invalidateSessions(now:3,ready:[:]); check(status(q) == .failed,"late disconnect fails")
        q = try make([AutoProject.step(.delay,ms:100),AutoProject.step(.sessionEnd)]); _ = q.tick(now:0,ready:ready); q.invalidateSessions(now:0.01,ready:[:]); check(status(q) == .failed,"unexpected disconnect fails")
        let invalid = AutoProject(name:"bad",steps:[AutoProject.step(.send,"Z1",encoding:.hex)])
        check(invalid.validation() != nil,"bad HEX preflight")
        check(AutoProject(name:"bad",steps:[AutoProject.step(.send,"{",encoding:.json)]).validation() != nil,"bad JSON preflight")
        check(AutoProject(name:"bad",steps:[loop]).validation() != nil,"invalid backward target")
        check(AutoProject(name:"bad",steps:[AutoProject.step(.sessionEnd),AutoProject.step(.send,"x")]).validation() != nil,"disconnect only last")
        let encoded = try JSONEncoder().encode(echo); let decoded = try AutoProject.decode(encoded); check(decoded == echo,"project round trip")
        check((try? AutoProject.decode(Data(repeating:0,count:1024*1024+1))) == nil,"import size limit")
        check((try? AutomationEngine(project:echo,targets:[:],now:0)) == nil,"empty targets rejected")
        check((try? AutomationEngine(project:echo,targets:Dictionary(uniqueKeysWithValues:(1...17).map{(String($0),UUID())}),now:0)) == nil,"target limit")
        let report = AutoReport(task:run.task,project:"<script>",results:run.results); check(report.html().contains("&lt;script&gt;") && !report.html().contains("<script>"),"HTML escaping")
        check(AutoReport.cell("=1+1").hasPrefix("\"'"),"CSV injection guard")
        check(report.passed == 1 && report.csv().contains("failed"),"summary and CSV")
        check(AutoProject.templates.allSatisfy{$0.validation() == nil},"all templates validate")
        // 16 independent runners, >500 visits with nested loops, no hardware traffic.
        var inner = AutoProject.step(.repeatSteps); inner.target = 1; inner.count = 20
        var outer = AutoProject.step(.repeatSteps); outer.target = 1; outer.count = 20
        let targets = Dictionary(uniqueKeysWithValues:(1...16).map{(String($0),UUID())})
        q = try make([AutoProject.step(.variable,"PING"),inner,outer].enumerated().map { i,s in var v = s; if i == 0 { v.name = "v" }; return v },targets:targets)
        for i in 0..<520 { _ = q.tick(now:Double(i)/20,ready:targets) }
        check(q.finished && q.results.allSatisfy{$0.status == .failed && $0.reason.contains("500")},"16-device execution budget stress")
        print("PASS: \(n) automation checks")
    }
}
