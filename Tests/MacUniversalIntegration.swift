import Foundation
import Network

// Real loopback socket integration (no external service or hardware).
@main struct MacUniversalIntegration {
    @MainActor static func main() throws {
        let app = AppState()
        func until(_ reason:String,_ timeout:Double = 5,_ ready:()->Bool) { let end = Date().addingTimeInterval(timeout); while !ready() && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.025)) }; precondition(ready(),reason) }
        let params = NWParameters.tcp; params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let listener = try NWListener(using:params)
        var port:UInt16?; var peers:[NWConnection] = []
        @Sendable func echo(_ c:NWConnection) { c.receive(minimumIncompleteLength:1,maximumLength:16384) { data,_,complete,error in if let data,!data.isEmpty { c.send(content:data,completion:.contentProcessed{_ in}) }; if !complete && error == nil { echo(c) } } }
        listener.stateUpdateHandler = { state in MainActor.assumeIsolated { if case .ready = state { port = listener.port?.rawValue } } }
        listener.newConnectionHandler = { c in MainActor.assumeIsolated { peers.append(c); c.stateUpdateHandler = { state in if case .ready = state { echo(c) } }; c.start(queue:.main) } }
        listener.start(queue:.main); defer { listener.cancel(); peers.forEach{$0.cancel()}; app.disconnect() }
        until("local listener not ready") { port != nil }
        var config = UniversalConfig(); config.name = "Loopback fixture"; config.kind = .tcpClient; config.host = "127.0.0.1"; config.port = Int(port!)
        let id = app.engine.universalID(config); precondition(app.engine.openUniversal(config,password:"") == nil)
        until("TCP session not ready") { app.engine.readyGenerations()[id] != nil && app.devices.contains{$0.id == id && $0.isConnected} }
        let gen = app.engine.readyGenerations()[id]!
        let project = AutoProject(name:"Loopback",virtualOnly:false,steps:[AutoProject.step(.send,"local-ping"),AutoProject.step(.expect,"local-ping",exact:true)])
        precondition(app.startAutomation(project,devices:[id])); precondition(app.engine.send(Data("blocked".utf8),to:[id])[id]?.contains("独占") == true)
        until("TCP automation did not finish") { !app.automationRunning }; precondition(app.automationResults.first?.status == .passed)
        app.disconnect(deviceID:id); until("disconnect not observed") { app.engine.readyGenerations()[id] == nil }
        precondition(app.engine.openUniversal(config,password:"") == nil); until("new generation not ready") { app.engine.readyGenerations()[id] != nil }; precondition(app.engine.readyGenerations()[id] != gen)
        print("PASS: macOS TCP loopback automation, ownership and session generations (no external network)")
    }
}
