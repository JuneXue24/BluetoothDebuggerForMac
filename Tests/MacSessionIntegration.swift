import Foundation
@main struct MacSessionIntegration {
    @MainActor static func main() {
        let app = AppState()
        func wait(_ seconds: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        wait()
        let sims = app.devices.filter { $0.transport == .virtualSim }
        precondition(sims.count == 2)
        let a = sims[0], b = sims[1]
        app.connect(device: a); app.connect(device: b); wait()
        precondition(app.readyDevices.count == 2)
        let original = app.engine.readyGenerations()[a.id]
        app.settings.appendCRLF = false; app.chatTxEncoding = .utf8; app.groupMode = true; app.groupTargets = Set([a.id,b.id]); app.chatInput = "test-A"
        app.sendChatMessage(); wait()
        precondition(app.chatLogs.filter { $0.isOutgoing }.count == 2)
        precondition(Set(app.chatLogs.filter { !$0.isOutgoing }.map(\.deviceID)) == Set([a.id,b.id]))
        app.chatTimedPeriodMs = 40; app.toggleChatTimedSend(true); app.chatInput = "changed"; wait(0.13)
        precondition(app.chatLogs.filter { $0.isOutgoing }.allSatisfy { $0.rawData == Data("test-A".utf8) })
        app.disconnect(deviceID: a.id); wait()
        precondition(!app.chatTimedSendEnabled && app.readyDevices.count == 1)
        app.connect(device: a); wait()
        precondition(app.engine.readyGenerations()[a.id] != original && !app.chatTimedSendEnabled)
        app.setSimFault(.drop, deviceID: a.id); app.clearChatLogs(); app.chatInput = "fault"
        app.sendChatMessage(); wait()
        precondition(app.chatLogs.filter { !$0.isOutgoing }.map(\.deviceID) == [b.id])
        app.setSimFault(.disconnect, deviceID: a.id); app.sendChatMessage(); wait()
        precondition(app.readyDevices.count == 1 && app.readyDevices[0].id == b.id)
        app.disconnect(); wait(); precondition(app.readyDevices.isEmpty)
        print("Mac simulated session integration checks passed (no physical Bluetooth)")
    }
}
