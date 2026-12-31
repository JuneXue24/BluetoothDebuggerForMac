import Foundation
@main struct MacWorkspaceIntegration {
    @MainActor static func main() {
        let app = AppState()
        func wait() { RunLoop.main.run(until:Date().addingTimeInterval(0.2)) }
        wait(); let sims = app.devices.filter { $0.transport == .virtualSim }; precondition(sims.count == 2)
        let a = sims[0], b = sims[1]; app.connect(device:a); app.connect(device:b); wait()
        let first = UUID(), second = UUID(), overlap = UUID()
        precondition(app.beginWorkspaceBatch(first,devices:[a.id]))
        precondition(!app.beginWorkspaceBatch(overlap,devices:[a.id,b.id]))
        precondition(app.beginWorkspaceBatch(second,devices:[b.id]))
        app.sendRaw(Data("test".utf8),recordInChat:true,targets:[a.id],task:first)
        app.finishWorkspaceBatch(first,cancelled:false)
        app.finishWorkspaceBatch(second,cancelled:true)
        precondition(!app.workspaceCanSubmit(second,device:b.id))
        precondition(app.workspaceBatches.first(where:{$0.id == first})?.receipts.first?.status == "模拟器已接收")
        precondition(app.workspaceBatches.first(where:{$0.id == second})?.receipts.first?.retryable == true)
        precondition(app.beginWorkspaceBatch(overlap,devices:[a.id,b.id])); app.finishWorkspaceBatch(overlap,cancelled:true)
        let epoch = app.engine.explorer[a.id]!.epoch
        app.engine.explorerWriteDescriptor(a.id,epoch:epoch,key:"s0/c0/d0",data:Data("test description".utf8)); wait()
        precondition(app.engine.explorer[a.id]?.nodes.first(where:{$0.id == "s0/c0/d0"})?.value == Data("test description".utf8))
        precondition(app.engine.explorer[b.id]?.nodes.first(where:{$0.id == "s0/c0/d0"})?.value == nil)
        app.disconnect(); wait(); print("PASS: Mac simulated workspace integration (not physical BLE)")
    }
}
