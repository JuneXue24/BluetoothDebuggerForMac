import Foundation
@main struct MacGATTIntegration {
    @MainActor static func main() {
        let app = AppState()
        func wait(_ seconds: Double = 0.2) { RunLoop.main.run(until:Date().addingTimeInterval(seconds)) }
        wait()
        let sims = app.devices.filter { $0.transport == .virtualSim }
        precondition(sims.count == 2)
        let a = sims[0], b = sims[1]
        app.connect(device:a); app.connect(device:b); wait()
        let e = app.engine; let ae = e.explorer[a.id]!.epoch; let be = e.explorer[b.id]!.epoch
        precondition(e.explorer[a.id]!.nodes.count == 6 && ae != be)
        e.explorerRead(a.id,epoch:ae,key:"s0/c0/d0"); wait()
        precondition(e.explorer[a.id]!.nodes.first { $0.id == "s0/c0/d0" }!.updated != nil)
        precondition(e.explorer[b.id]!.nodes.first { $0.id == "s0/c0/d0" }!.updated == nil)
        e.explorerNotify(a.id,epoch:ae,key:"s1/c0",enabled:true); wait()
        e.explorerWrite(a.id,epoch:ae,key:"s1/c1",data:Data([1,2,3]),response:true); wait()
        precondition(e.explorer[a.id]!.nodes.first { $0.id == "s1/c0" }!.value == Data([1,2,3]))
        precondition(e.explorer[b.id]!.nodes.first { $0.id == "s1/c0" }!.value == nil)
        app.setSimFault(.drop,deviceID:a.id); e.explorerWrite(a.id,epoch:ae,key:"s1/c1",data:Data([4]),response:true); wait()
        precondition(e.explorer[a.id]!.nodes.first { $0.id == "s1/c1" }!.value == Data([1,2,3]))
        e.explorerRediscover(a.id,epoch:ae); wait()
        let fresh = e.explorer[a.id]!.epoch; precondition(fresh != ae)
        e.explorerWrite(a.id,epoch:ae,key:"s1/c1",data:Data([7]),response:true); wait()
        precondition(e.explorer[a.id]!.nodes.first { $0.id == "s1/c1" }!.value == nil)
        app.setSimFault(.disconnect,deviceID:a.id); e.explorerWrite(a.id,epoch:fresh,key:"s1/c1",data:Data([8]),response:true); wait()
        precondition(app.readyDevices.map(\.id) == [b.id]); app.disconnect(); wait()
        print("Mac GATT virtual integration passed (not physical BLE)")
    }
}
