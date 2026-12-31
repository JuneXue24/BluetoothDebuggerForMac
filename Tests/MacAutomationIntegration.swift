import Foundation
@main struct MacAutomationIntegration {
    @MainActor static func main() {
        let app = AppState()
        func wait(_ seconds:Double = 0.15) { RunLoop.main.run(until:Date().addingTimeInterval(seconds)) }
        func untilDone() { let until = Date().addingTimeInterval(5); while app.automationRunning && Date() < until { wait(0.05) }; precondition(!app.automationRunning,"automation did not finish") }
        wait(); let sims = app.devices.filter{$0.transport == .virtualSim}; precondition(sims.count == 2)
        let a = sims[0], b = sims[1], targets = Set([a.id,b.id]); app.connect(device:a); app.connect(device:b); wait()
        precondition(app.startAutomation(AutoProject.templates[0],devices:targets)); precondition(!app.beginWorkspaceBatch(UUID(),devices:[a.id]))
        precondition(app.engine.send(Data("manual".utf8),to:[a.id])[a.id]?.contains("独占") == true)
        precondition(!app.startAutomation(AutoProject.templates[0],devices:targets))
        untilDone(); precondition(app.automationResults.count == 2 && app.automationResults.allSatisfy{$0.status == .passed})
        app.setSimFault(.drop,deviceID:b.id); precondition(app.startAutomation(AutoProject.templates[0],devices:targets)); untilDone()
        precondition(app.automationResults.first(where:{$0.device == a.id})?.status == .passed)
        precondition(app.automationResults.first(where:{$0.device == b.id})?.status == .failed)
        app.setSimFault(.none,deviceID:b.id)
        let long = AutoProject(name:"cancel",steps:[AutoProject.step(.delay,ms:500),AutoProject.step(.send,"never")])
        precondition(app.startAutomation(long,devices:targets)); wait(); app.pauseAutomation(); wait(); app.cancelAutomation(); untilDone()
        precondition(app.automationResults.allSatisfy{$0.status == .cancelled})
        precondition(app.startAutomation(long,devices:[a.id])); wait(); app.disconnect(deviceID:a.id); wait(); app.connect(device:a); untilDone(); precondition(app.automationResults.first?.status == .failed)
        let batch = UUID(); precondition(app.beginWorkspaceBatch(batch,devices:[b.id])); app.finishWorkspaceBatch(batch,cancelled:true)
        app.disconnect(); print("PASS: Mac simulated automation integration (not physical BLE)")
    }
}
