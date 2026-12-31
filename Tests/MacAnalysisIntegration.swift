import Foundation
import Network

// Real local TCP test; no external network, broker or physical device. Requires Apple SDK.
@main struct MacAnalysisIntegration {
    @MainActor static func main() throws {
        let app=AppState()
        func until(_ reason:String,_ predicate:()->Bool){let end=Date().addingTimeInterval(8);while !predicate() && Date()<end{RunLoop.main.run(until:Date().addingTimeInterval(0.025))};precondition(predicate(),reason)}
        let params=NWParameters.tcp;params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let reserve=try NWListener(using:params);var port:UInt16?;var released=false
        reserve.newConnectionHandler={ $0.cancel() }
        reserve.stateUpdateHandler={s in MainActor.assumeIsolated { switch s{case .ready:port=reserve.port?.rawValue;case .cancelled:released=true;default:break} }}
        reserve.start(queue:.main);until("ephemeral port") {port != nil};reserve.cancel();until("port release"){released}
        var config=UniversalConfig();config.name="Multi TCP fixture";config.kind = .tcpServer;config.port=Int(port!);config.tcpMultiClient=true;config.tcpMaxClients=2
        let parent=app.engine.universalID(config);precondition(app.engine.openUniversal(config,password:"")==nil)
        until("listener ready"){app.deviceDetails[parent]?.phase == .awaitingProfile};precondition(app.engine.readyGenerations()[parent]==nil,"listener is control-only")
        let clients=(0..<2).map{_ in NWConnection(host:"127.0.0.1",port:NWEndpoint.Port(rawValue:port!)!,using:.tcp)}
        defer{clients.forEach{$0.cancel()};app.disconnect()}
        clients.forEach{$0.start(queue:.main)}
        until("two independent ready child sessions"){let ids=app.engine.universalChildIDs(parent);return ids.count==2 && ids.allSatisfy{app.engine.readyGenerations()[$0] != nil} && ids.allSatisfy{id in app.devices.contains{$0.id==id}}}
        let ids=app.engine.universalChildIDs(parent);let gens=ids.compactMap{app.engine.readyGenerations()[$0]};precondition(Set(gens).count==2)
        var channels=[AnalysisChannel]();for id in ids{var c=AnalysisChannel();c.device=id;c.encoding = .int16LE;channels.append(c)};try app.startCapture(channels)
        clients[0].send(content:Data([1,0,2,0]),completion:.contentProcessed{_ in});clients[1].send(content:Data([3,0,4,0]),completion:.contentProcessed{_ in})
        until("two RX series"){app.captureSnapshot().series.allSatisfy{$0.samples.count==2}}
        let rows=app.captureSnapshot().series.map(\.samples);precondition(rows.contains([1,2]) && rows.contains([3,4]),"no mixing of accepted peers")
        clients[0].cancel();until("one child removed"){app.engine.universalChildIDs(parent).count==1};precondition(!app.captureActive,"capture session stops after target disconnect")
        precondition(app.engine.universalChildIDs(parent).allSatisfy{app.engine.readyGenerations()[$0] != nil},"other peer remains ready")
        app.disconnect(deviceID:parent);until("closing parent removes children"){app.engine.universalChildIDs(parent).isEmpty}
        print("PASS: Mac local multi-TCP, independent child generations, RX capture, disconnect isolation and parent cleanup")
    }
}
