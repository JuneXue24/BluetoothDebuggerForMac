import Foundation
import Network
import Darwin
import IOBluetooth

// MARK: - Mock Links for BLE / SPP TransportAdapter Regression (Tasks 18, 19)

private final class MockBLELink: BLEWriteLink {
    var canSendWithoutResponse = true
    var mtu = 20
    var written: [(Data, Bool)] = []
    func maxWriteLength(withResponse: Bool) -> Int { mtu }
    func writeBytes(_ data: Data, withResponse: Bool) { written.append((data, withResponse)) }
}

private final class MockRFCOMMLink: RFCOMMChannelLink {
    var isChannelOpen = true
    var channelMTU = 64
    var nextStatus: IOReturn = kIOReturnSuccess
    var lastRefcon: UnsafeMutableRawPointer?
    var lastBytes: Data?
    var closedCalled = false
    func writeAsyncBytes(_ pointer: UnsafeMutableRawPointer, length: UInt16, refcon: UnsafeMutableRawPointer) -> IOReturn {
        lastRefcon = refcon
        lastBytes = Data(bytes: pointer, count: Int(length))
        return nextStatus
    }
    func closeChannel() { isChannelOpen = false; closedCalled = true }
}

// MARK: - Minimal Local Loopback MQTT 3.1.1 Mock Broker (Task 22, 127.0.0.1 only)

private final class LoopbackMQTTBroker {
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var streams: [ObjectIdentifier: MQTTStream] = [:]
    private(set) var port: UInt16?
    private(set) var receivedPublishes: [(topic: String, payload: Data, qos: Int, retain: Bool)] = []
    private(set) var subscribedFilters: Set<String> = []
    private(set) var receivedDisconnect = false

    func start() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        listener = l
        l.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .ready = state { self?.port = l.port?.rawValue }
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            MainActor.assumeIsolated { self?.accept(conn) }
        }
        l.start(queue: .main)
    }

    func stop() {
        listener?.cancel(); listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        streams.removeAll()
    }

    private func accept(_ c: NWConnection) {
        connections.append(c)
        let key = ObjectIdentifier(c)
        streams[key] = MQTTStream()
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, case .ready = state else { return }
            self.readLoop(c)
        }
        c.start(queue: .main)
    }

    private func readLoop(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self, weak c] data, _, complete, error in
            guard let self, let c else { return }
            if let data, !data.isEmpty {
                let key = ObjectIdentifier(c)
                if var stream = self.streams[key], let frames = try? stream.feed(data) {
                    self.streams[key] = stream
                    for f in frames { self.handleFrame(f, on: c) }
                }
            }
            if !complete && error == nil { self.readLoop(c) }
        }
    }

    private func handleFrame(_ f: MQTTFrame, on c: NWConnection) {
        switch f.type {
        case 1: // CONNECT -> CONNACK 0x20 0x02 0x00 0x00
            c.send(content: Data([0x20, 0x02, 0x00, 0x00]), completion: .contentProcessed { _ in })
        case 8: // SUBSCRIBE -> SUBACK
            guard let pid = MQTT311.word(f.body, 0) else { return }
            var idx = 2
            var returnCodes: [UInt8] = []
            while idx + 2 <= f.body.count {
                guard let len = MQTT311.word(f.body, idx), idx + 2 + Int(len) + 1 <= f.body.count else { break }
                let topicData = f.body.dropFirst(idx + 2).prefix(Int(len))
                let qos = f.body[f.body.startIndex + idx + 2 + Int(len)]
                if let filter = String(data: topicData, encoding: .utf8) {
                    subscribedFilters.insert(filter)
                }
                returnCodes.append(min(qos, 1))
                idx += 2 + Int(len) + 1
            }
            if let pkt = try? MQTT311.packet(0x90, MQTT311.word(pid) + Data(returnCodes)) {
                c.send(content: pkt, completion: .contentProcessed { _ in })
            }
        case 10: // UNSUBSCRIBE -> UNSUBACK
            guard let pid = MQTT311.word(f.body, 0) else { return }
            var idx = 2
            while idx + 2 <= f.body.count {
                guard let len = MQTT311.word(f.body, idx), idx + 2 + Int(len) <= f.body.count else { break }
                let topicData = f.body.dropFirst(idx + 2).prefix(Int(len))
                if let filter = String(data: topicData, encoding: .utf8) {
                    subscribedFilters.remove(filter)
                }
                idx += 2 + Int(len)
            }
            if let pkt = try? MQTT311.packet(0xB0, MQTT311.word(pid)) {
                c.send(content: pkt, completion: .contentProcessed { _ in })
            }
        case 3: // PUBLISH
            if let pub = try? MQTT311.publication(f) {
                let qos = Int((f.header >> 1) & 3)
                let retain = (f.header & 1) != 0
                receivedPublishes.append((pub.topic, pub.payload, qos, retain))
                if qos == 1, let pid = pub.id, let ack = try? MQTT311.packet(0x40, MQTT311.word(pid)) {
                    c.send(content: ack, completion: .contentProcessed { _ in })
                }
                // Echo non-empty payload back on debug/rx if subscribed
                if !pub.payload.isEmpty, subscribedFilters.contains("debug/rx"),
                   let echo = try? MQTT311.publish("debug/rx", payload: pub.payload, qos: 0, retain: false, id: 0) {
                    c.send(content: echo, completion: .contentProcessed { _ in })
                }
            }
        case 12: // PINGREQ -> PINGRESP
            c.send(content: Data([0xD0, 0x00]), completion: .contentProcessed { _ in })
        case 14: // DISCONNECT
            receivedDisconnect = true
        default:
            break
        }
    }
}

@main struct MacRC1Integration {
    @MainActor static func main() throws {
        var passed = 0
        func check(_ ok: Bool, _ name: String) {
            precondition(ok, "FAIL: \(name)")
            passed += 1
            print("PASS: \(name)")
            fflush(stdout)
        }
        func until(_ reason: String, _ timeout: Double = 6, _ predicate: () -> Bool) {
            let end = Date().addingTimeInterval(timeout)
            while !predicate() && Date() < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            precondition(predicate(), reason)
        }

        // --- Task 18: BLEUARTTransportAdapter regression ---
        do {
            let link = MockBLELink()
            let adapter = BLEUARTTransportAdapter(link: link, usesAck: true)
            var ready = false, received = Data(), closedReason = ""
            adapter.onReady = { ready = true }
            adapter.onData = { received.append($0) }
            adapter.onClosed = { closedReason = $0 }
            adapter.start()
            check(ready && adapter.canSendNow, "BLE adapter starts ready")
            var ackResult: (Bool, String)?
            adapter.send(Data("hello".utf8)) { ok, msg in ackResult = (ok, msg) }
            check(adapter.hasInFlightWrite && !adapter.canSendNow, "BLE ack write blocks concurrent write")
            adapter.handleWriteComplete(error: nil)
            check(ackResult?.0 == true && !adapter.hasInFlightWrite, "BLE ack write completes cleanly")
            // Oversize rejected
            var oversizeOK = true
            adapter.send(Data(repeating: 0x55, count: 25)) { ok, _ in oversizeOK = ok }
            check(!oversizeOK, "BLE adapter enforces MTU limit")
            // Mid-flight abrupt terminate fails pending callback cleanly
            var midFlightOK: Bool?
            adapter.send(Data("inflight".utf8)) { ok, _ in midFlightOK = ok }
            adapter.handleNotification(Data("rx!".utf8))
            adapter.terminate("BLE 异常断开")
            check(midFlightOK == false && received == Data("rx!".utf8) && closedReason == "BLE 异常断开", "BLE adapter mid-flight terminate & RX forwarding")
        }

        // --- Task 19: SPPRFCOMMTransportAdapter abrupt disconnect & short-write regression ---
        do {
            let link = MockRFCOMMLink()
            let adapter = SPPRFCOMMTransportAdapter(link: link)
            var closed = ""
            adapter.onClosed = { closed = $0 }
            adapter.start()
            check(adapter.canSendNow, "SPP adapter starts ready")
            var shortRes: (Bool, String)?
            adapter.send(Data([1, 2, 3, 4])) { ok, msg in shortRes = (ok, msg) }
            check(adapter.hasInFlightBuffer && link.lastBytes == Data([1, 2, 3, 4]), "SPP adapter retains owned write buffer")
            // Wrong refcon ignored
            adapter.handleWriteComplete(refcon: UnsafeMutableRawPointer(bitPattern: 0xDEAD), status: kIOReturnSuccess, bytesWritten: 4)
            check(adapter.hasInFlightBuffer && shortRes == nil, "SPP ignores stale/mismatched refcon")
            // Short write fails cleanly
            adapter.handleWriteComplete(refcon: link.lastRefcon, status: kIOReturnSuccess, bytesWritten: 2)
            check(shortRes?.0 == false && !adapter.hasInFlightBuffer, "SPP detects short write as failure")
            // Abrupt disconnect mid-flight releases buffer and fails pending callback
            var abruptOK: Bool?
            adapter.send(Data([9, 8, 7])) { ok, _ in abruptOK = ok }
            adapter.handleChannelClosed(reason: "SPP 链路异常断开")
            check(abruptOK == false && !adapter.hasInFlightBuffer && closed == "SPP 链路异常断开", "SPP abrupt disconnect drains inflight buffer")
            var postCloseOK = true
            adapter.send(Data([1])) { ok, _ in postCloseOK = ok }
            check(!postCloseOK, "SPP rejects writes after disconnect")
        }

        // --- Task 20 + Task 3: Serial hotplug diff + Real POSIX PTY loopback & Modbus RTU silence framing ---
        do {
            var mon = SerialPortMonitor()
            let d1 = mon.update(ports: ["/dev/cu.usbserial-10"])
            let d2 = mon.update(ports: ["/dev/cu.usbserial-10", "/dev/cu.usbmodem-20"])
            let d3 = mon.update(ports: ["/dev/cu.usbmodem-20"])
            check(d1.added == ["/dev/cu.usbserial-10"] && d2.added == ["/dev/cu.usbmodem-20"] && d3.removed == ["/dev/cu.usbserial-10"], "SerialPortMonitor hotplug add/remove diff")

            var masterFD: Int32 = -1
            var slaveFD: Int32 = -1
            var nameBuf = [CChar](repeating: 0, count: 256)
            check(openpty(&masterFD, &slaveFD, &nameBuf, nil, nil) == 0 && masterFD >= 0 && slaveFD >= 0, "POSIX openpty created")
            let slavePath = String(cString: nameBuf)
            defer { if masterFD >= 0 { Darwin.close(masterFD) }; if slaveFD >= 0 { Darwin.close(slaveFD) } }

            var cfg = UniversalConfig()
            cfg.kind = .serial; cfg.path = slavePath; cfg.baud = 115200
            let serial = SerialTransport(cfg, allowDirectPath: true)
            var serialReady = false, serialClosed = ""
            var modbus = ModbusStream(rtuSilenceInterval: 0.03)
            var decodedFrames: [AnalyzedFrame] = []
            serial.onReady = { serialReady = true }
            serial.onClosed = { serialClosed = $0 }
            serial.onData = { chunk in
                decodedFrames.append(contentsOf: modbus.feed(chunk, now: ProcessInfo.processInfo.systemUptime))
            }
            serial.start()
            check(serialReady, "SerialTransport opened real POSIX PTY")

            // Send fragmented Modbus RTU frame over real PTY master -> slave
            let rtuPacket = Data([0x01, 0x03, 0x00, 0x00, 0x00, 0x01, 0x84, 0x0A])
            _ = rtuPacket.prefix(4).withUnsafeBytes { Darwin.write(masterFD, $0.baseAddress, $0.count) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            _ = rtuPacket.dropFirst(4).withUnsafeBytes { Darwin.write(masterFD, $0.baseAddress, $0.count) }
            until("PTY Modbus RTU silence flush") {
                decodedFrames.append(contentsOf: modbus.flushIfSilent(now: ProcessInfo.processInfo.systemUptime))
                return decodedFrames.count >= 1
            }
            check(decodedFrames[0].valid && decodedFrames[0].reason.contains("Read Holding Registers"), "Real POSIX PTY fragmented Modbus RTU silence framing")

            // Verify SerialTransport TX writes through PTY to master
            var txDone = false
            serial.send(Data("AT\r\n".utf8)) { ok, _ in txDone = ok }
            until("PTY serial write") { txDone }
            var rxBuf = [UInt8](repeating: 0, count: 16)
            let got = rxBuf.withUnsafeMutableBytes { Darwin.read(masterFD, $0.baseAddress, $0.count) }
            check(got == 4 && Data(rxBuf.prefix(4)) == Data("AT\r\n".utf8), "Real POSIX PTY bidirectional TX")

            // Abrupt hangup (hotplug/disconnect simulation)
            Darwin.close(masterFD); masterFD = -1
            until("PTY hangup closes SerialTransport") { !serialClosed.isEmpty }
            check(!serialClosed.isEmpty, "Real POSIX PTY abrupt disconnect detected")
        }

        // --- Task 21: Real UDP loopback datagram echo ---
        do {
            let udpParams = NWParameters.udp
            udpParams.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let udpServer = try NWListener(using: udpParams)
            var udpPort: UInt16?
            var udpConns: [NWConnection] = []
            udpServer.stateUpdateHandler = { state in
                MainActor.assumeIsolated { if case .ready = state { udpPort = udpServer.port?.rawValue } }
            }
            udpServer.newConnectionHandler = { conn in
                MainActor.assumeIsolated {
                    udpConns.append(conn)
                    conn.stateUpdateHandler = { s in
                        if case .ready = s {
                            conn.receiveMessage { data, _, _, _ in
                                if let data { conn.send(content: data, completion: .contentProcessed { _ in }) }
                            }
                        }
                    }
                    conn.start(queue: .main)
                }
            }
            udpServer.start(queue: .main)
            defer { udpServer.cancel(); udpConns.forEach { $0.cancel() } }
            until("UDP loopback listener ready") { udpPort != nil }

            let app = AppState()
            defer { app.disconnect() }
            var ucfg = UniversalConfig()
            ucfg.name = "UDP Loopback"; ucfg.kind = .udp; ucfg.host = "127.0.0.1"; ucfg.port = Int(udpPort!)
            let uid = app.engine.universalID(ucfg)
            check(app.engine.openUniversal(ucfg, password: "") == nil, "UDP loopback session opened")
            until("UDP ready") { app.engine.readyGenerations()[uid] != nil }
            app.sendRaw(Data("UDP-ECHO".utf8), recordInChat: true, targets: [uid])
            until("UDP echo received") { app.chatLogs.contains { $0.deviceID == uid && !$0.isOutgoing && $0.rawData == Data("UDP-ECHO".utf8) } }
            check(true, "Real 127.0.0.1 UDP loopback echo")
        }

        // --- Task 22 + Task 23: Real Local Loopback MQTT 3.1.1 Broker (Dynamic Sub/Unsub, QoS 1, Retained Clear, Dangerous Interlock) ---
        do {
            let broker = LoopbackMQTTBroker()
            try broker.start()
            defer { broker.stop() }
            until("MQTT loopback broker ready") { broker.port != nil }

            let app = AppState()
            defer { app.disconnect() }
            var mcfg = UniversalConfig()
            mcfg.name = "Local MQTT Fixture"; mcfg.kind = .mqtt; mcfg.host = "127.0.0.1"; mcfg.port = Int(broker.port!)
            mcfg.tls = false; mcfg.qos = 1; mcfg.publishTopic = "debug/tx"; mcfg.subscribeTopic = "debug/rx"
            let mid = app.engine.universalID(mcfg)
            check(app.engine.openUniversal(mcfg, password: "") == nil, "MQTT loopback session opened")
            until("MQTT initial SUBACK ready") { app.engine.readyGenerations()[mid] != nil && app.engine.universalConfirmedFilters(mid) == ["debug/rx"] }
            check(app.engine.universalAllowsAutomation(mid), "Single confirmed MQTT filter allows automation")

            // Dynamic subscribe 2nd filter
            check(app.engine.universalSubscription(mid, enabled: true, filter: "sensors/+/temp"), "MQTT dynamic SUBSCRIBE submitted")
            until("MQTT dynamic SUBACK committed") { app.engine.universalConfirmedFilters(mid).contains("sensors/+/temp") }
            check(!app.engine.universalAllowsAutomation(mid), "Multi-filter MQTT blocks automation")

            // Dynamic unsubscribe 2nd filter
            check(app.engine.universalSubscription(mid, enabled: false, filter: "sensors/+/temp"), "MQTT dynamic UNSUBSCRIBE submitted")
            until("MQTT dynamic UNSUBACK committed") { app.engine.universalConfirmedFilters(mid) == ["debug/rx"] }
            check(app.engine.universalAllowsAutomation(mid), "Single filter restored allows automation")

            // Dangerous command interlock on non-virtual MQTT session
            let riskyProj = AutoProject(name: "RiskyMQTT", virtualOnly: false, steps: [AutoProject.step(.send, "UNLOCK_NOW")])
            check(!app.startAutomation(riskyProj, devices: [mid], confirmedDangerous: false), "Dangerous automation blocked without explicit secondary confirmation")

            // QoS 1 automation echo + capture waveform correlation
            let echoProj = AutoProject(name: "MQTTQoS1Echo", virtualOnly: false, steps: [
                AutoProject.step(.send, "{\"v\":12}", encoding: .json),
                AutoProject.step(.expect, "{\"v\":12}", encoding: .json, ms: 4000, exact: true)
            ])
            check(app.startAutomation(echoProj, devices: [mid]), "MQTT QoS 1 echo automation started")
            var capCh = AnalysisChannel(); capCh.device = mid; capCh.encoding = .jsonStream; capCh.field = "$.v"; capCh.topic = "debug/rx"; capCh.rate = 100
            try app.startCapture([capCh])
            until("MQTT QoS 1 automation finished") { !app.automationRunning }
            check(app.automationResults.first?.status == .passed, "MQTT QoS 1 loopback automation passed")
            check(broker.receivedPublishes.contains { $0.topic == "debug/tx" && $0.qos == 1 }, "Broker received real QoS 1 PUBLISH")
            let rep = app.automationReport
            check(rep?.captureID != nil && (rep?.waveforms?.count ?? 0) == 1, "Automation report correlated matching MQTT capture waveform")
            app.stopCapture()

            // Retained clear QoS 1 zero-length publish
            let gen = app.engine.readyGenerations()[mid]!
            check(app.engine.clearUniversalRetained(mid, generation: gen), "MQTT retained clear submitted")
            until("Broker received retained clear") { broker.receivedPublishes.contains { $0.topic == "debug/tx" && $0.retain && $0.payload.isEmpty && $0.qos == 1 } }
            check(true, "MQTT retained clear QoS 1 verified against loopback broker")

            app.disconnect(deviceID: mid)
            until("Broker received DISCONNECT") { broker.receivedDisconnect }
            check(true, "MQTT graceful DISCONNECT verified")
        }

        // --- Task 17: Renode loopback refused-port diagnostics ---
        do {
            let app = AppState()
            defer { app.disconnect() }
            var rcfg = UniversalConfig()
            rcfg.name = "Renode Refused Test"; rcfg.kind = .tcpClient; rcfg.host = "127.0.0.1"; rcfg.port = 59997; rcfg.simulationSource = "renode"
            let rid = app.engine.universalID(rcfg)
            check(app.engine.openUniversal(rcfg, password: "") == nil, "Renode loopback TCP config accepted")
            until("Renode refused port closed with error", 5) { app.deviceDetails[rid]?.phase == .closed && app.deviceDetails[rid]?.error != nil }
            let diag = RenodeConfig.diagnoseError(app.deviceDetails[rid]?.error ?? "", endpoint: RenodeConfig(port: 59997))
            check(!diag.isEmpty, "Renode error diagnostic produced: \(diag)")
        }

        print("Mac RC1 integration checks: \(passed)/\(passed) passed (real loopback sockets & POSIX PTY; no external network/hardware/Renode binary)")
    }
}
