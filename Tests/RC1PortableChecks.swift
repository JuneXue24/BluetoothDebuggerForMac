import Foundation

@main struct RC1PortableChecks {
    static func main() throws {
        var count = 0
        func check(_ ok: Bool, _ name: String) {
            guard ok else { fatalError("FAIL: \(name)") }
            count += 1
            print("PASS: \(name)")
        }
        func fails(_ body: () throws -> Void) -> Bool {
            do { try body(); return false } catch { return true }
        }

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("bg-rc1-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // 1. Task 3: Modbus RTU timing & silence-interval framing
        let t9600 = ModbusRTUTiming(baud: 9600, bits: 8, stops: 1, parity: "even", usbJitterMarginSeconds: 0.002)
        check(abs(t9600.specT35Seconds - (3.5 * 11.0 / 9600.0)) < 1e-6, "Modbus RTU 9600bps T3.5 formula")
        let t115200 = ModbusRTUTiming(baud: 115200, bits: 8, stops: 1, parity: "none", usbJitterMarginSeconds: 0.025)
        check(abs(t115200.specT35Seconds - 0.00175) < 1e-9 && abs(t115200.effectiveSilenceSeconds - 0.025) < 1e-9, "Modbus RTU 115200bps T3.5 + USB margin")

        let rtuFrame = Data([0x01, 0x03, 0x00, 0x00, 0x00, 0x01, 0x84, 0x0A])
        var rtuStream = ModbusStream(rtuSilenceInterval: 0.025)
        check(rtuStream.feed(rtuFrame.prefix(3), now: 1.000).isEmpty, "Modbus RTU silence fragment 1 buffered")
        check(rtuStream.feed(rtuFrame.dropFirst(3), now: 1.005).isEmpty, "Modbus RTU silence fragment 2 buffered")
        check(rtuStream.flushIfSilent(now: 1.015).isEmpty, "Modbus RTU silence not elapsed yet")
        let flushed = rtuStream.flushIfSilent(now: 1.035)
        check(flushed.count == 1 && flushed[0].valid && flushed[0].reason.contains("Read Holding Registers"), "Modbus RTU silence flush valid frame & FC name")
        // Back-to-back frames separated by silence gap
        check(rtuStream.feed(rtuFrame, now: 2.000).isEmpty, "Modbus RTU frame A buffered")
        let frameBTrigger = rtuStream.feed(rtuFrame, now: 2.050)
        check(frameBTrigger.count == 1 && frameBTrigger[0].valid, "Modbus RTU silence gap flushes previous frame")
        check(rtuStream.flushIfSilent(now: 2.100).first?.valid == true && rtuStream.valid == 3, "Modbus RTU second frame flushed")
        // Exception frame decoding
        let excBody: [UInt8] = [0x01, 0x83, 0x02]
        let excCRC = AnalysisCRC.modbus16.checksum(excBody)
        let excFrame = Data(excBody + [UInt8(excCRC & 0xFF), UInt8(excCRC >> 8)])
        let excParsed = ModbusAnalysis.rtu(excFrame)
        check(excParsed?.exception == true && excParsed?.exceptionDescription == "Illegal Data Address", "Modbus RTU exception decoding")
        // Oversized frame reset
        let over = rtuStream.feed(Data(repeating: 0xAA, count: 300), now: 3.000)
        check(over.count == 1 && !over[0].valid && rtuStream.failed == 1, "Modbus RTU >256B reset")

        // 2. Task 4: Streaming JSON parser & error recovery + quoted JSONPath
        var jstream = StreamingJSONParser()
        let concat = Data("garbage!!{\"a\":1}{\"msg\":\"hi \\\"{}\\\"\",\"a\":2}{bad_json}{\"a\":3}".utf8)
        let extracted = jstream.feed(concat)
        check(extracted.count == 3 && jstream.errors == 1 && jstream.discardedBytes > 0, "StreamingJSON concatenated, escaped braces, noise & error recovery")
        check(extracted.compactMap { EmbeddedJSONPath.number($0, path: "$.a") } == [1, 2, 3], "StreamingJSON numeric extraction")
        // Multi-line chunked JSON object
        check(jstream.feed(Data("{\n  \"sensor.1\": [{\"val\": ".utf8)).isEmpty, "StreamingJSON multi-line fragment 1")
        let part2 = jstream.feed(Data("42.5}]\n}".utf8))
        check(part2.count == 1 && EmbeddedJSONPath.number(part2[0], path: "$['sensor.1'][0][\"val\"]") == 42.5, "StreamingJSON multi-line + quoted JSONPath")
        // Oversized JSON object recovery
        _ = jstream.feed(Data(("{" + String(repeating: "a", count: 17000) + "}\n{\"ok\":7}").utf8))
        check(jstream.errors >= 2 && jstream.validObjects >= 5, "StreamingJSON oversized object recovery")
        // SampleDecoder .jsonStream mode
        var streamCh = AnalysisChannel(); streamCh.device = "dev"; streamCh.encoding = .jsonStream; streamCh.field = "$.v"
        var sdec = SampleDecoder()
        check(sdec.decode(Data("noise{\"v\":10}{\"v\":20}".utf8), config: streamCh, messageBoundary: false) == [10, 20], "SampleDecoder .jsonStream")

        // 3. Task 5: Cross-file disk streaming playback (>32768 samples with bounded LRU)
        let segDir = tmp.appendingPathComponent("segs")
        try fm.createDirectory(at: segDir, withIntermediateDirectories: true)
        let runID = UUID(), taskID = UUID()
        var ch = AnalysisChannel(); ch.device = "SIM"; ch.name = "ADC0"; ch.rate = 1000; ch.unit = "V"
        var segURLs: [URL] = []
        for idx in 0..<5 {
            let first = UInt64(idx * 10000)
            let samples = (0..<10000).map { Double(idx * 10000 + $0) }
            let snap = CaptureSnapshot(captureID: runID, automationTask: taskID, series: [CaptureSeries(channel: ch, first: first, samples: samples, stopped: idx == 4)])
            let u = segDir.appendingPathComponent(snap.id.uuidString + ".json")
            try JSONEncoder().encode(snap).write(to: u)
            segURLs.append(u)
        }
        let reader = try StreamingCaptureReader.open(urls: segURLs.reversed())
        check(reader.totalSamplesByChannel[ch.id] == 50000, "StreamingCaptureReader >32768 total samples across 5 files")
        let crossWin = try reader.readWindow(channelID: ch.id, startOffset: 19995, maxCount: 10)
        check(crossWin.first == 19995 && crossWin.samples == (19995..<20005).map(Double.init), "StreamingCaptureReader cross-segment exact boundary slice")
        for off in stride(from: UInt64(0), to: 45000, by: 10000) {
            _ = try reader.readWindow(channelID: ch.id, startOffset: off, maxCount: 100)
            check(reader.cachedSegmentCount <= StreamingCaptureReader.maxCachedSegments, "StreamingCaptureReader LRU cache bounded at offset \(off)")
        }
        // Gap rejection
        let gapSnap = CaptureSnapshot(captureID: runID, automationTask: taskID, series: [CaptureSeries(channel: ch, first: 60000, samples: [1, 2], stopped: true)])
        let gapURL = segDir.appendingPathComponent("gap.json")
        try JSONEncoder().encode(gapSnap).write(to: gapURL)
        check(fails { _ = try StreamingCaptureReader.open(urls: [segURLs[0], gapURL]) }, "StreamingCaptureReader rejects gaps")

        // 4. Task 32: WaveformDecimator performance & spike preservation
        var bigWave = (0..<100_000).map { sin(Double($0) * 0.01) }
        bigWave[54321] = 999.0
        bigWave[77777] = -888.0
        let t0 = ProcessInfo.processInfo.systemUptime
        let dec = WaveformDecimator.decimate(bigWave, maxBuckets: 1000)
        let decMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000.0
        check(dec != nil && dec!.columns.count == 1000 && dec!.max == 999.0 && dec!.min == -888.0, "WaveformDecimator 100k samples spike preservation (\(String(format: "%.2f", decMs)) ms)")

        // 5. Task 6: AutoReport SVG waveform & FFT correlation
        let sineSamples = (0..<1024).map { 2.0 * sin(2.0 * Double.pi * 64.0 * Double($0) / 1024.0) }
        var sineCh = ch; sineCh.rate = 1024
        let sineSnap = CaptureSnapshot(captureID: runID, automationTask: taskID, series: [CaptureSeries(channel: sineCh, first: 0, samples: sineSamples, stopped: true)])
        let evidence = EmbeddedWaveEvidence.summarize(sineSnap, task: taskID)
        check(evidence.count == 1 && (evidence[0].previewSamples?.count ?? 0) >= 64 && abs((evidence[0].peakHz ?? 0) - 64.0) < 1.5, "EmbeddedWaveEvidence preview & FFT peak")
        let attach = AutoWaveAttachment(channel: evidence[0].channel, name: "<script>CH</script>", source: evidence[0].source, rate: evidence[0].rate, unit: evidence[0].unit, sampleCount: evidence[0].sampleCount, min: evidence[0].min, max: evidence[0].max, rms: evidence[0].rms, peakHz: evidence[0].peakHz, fftPoints: evidence[0].fftPoints, error: nil, previewSamples: evidence[0].previewSamples, spectrumHz: evidence[0].spectrumHz, spectrumAmp: evidence[0].spectrumAmp)
        let report = AutoReport(task: taskID, project: "RC1<test>", results: [AutoResult(device: "SIM", generation: UUID(), status: .passed, reason: "ok", trace: [AutoTrace(step: 1, elapsed: 0.1, status: "passed", detail: "ok")], elapsed: 0.1, step: 1)], captureID: runID, waveforms: [attach])
        let html = report.html()
        check(html.contains("<svg") && html.contains("<polyline") && !html.contains("<script>"), "AutoReport HTML embeds SVG charts & escapes XSS")

        // 6. Tasks 9-12: STM32 F401RE / F407VG Hardware DB, DMA conflicts & SPL/DMA/FreeRTOS codegen
        let f401Limits = STM32HardwareDB.clockLimits(for: .f401re)
        let f407Limits = STM32HardwareDB.clockLimits(for: .f407vg)
        check(f401Limits.packageName == "LQFP64" && f401Limits.ccmKiB == 0 && f407Limits.packageName == "LQFP100" && f407Limits.ccmKiB == 64, "F401/F407 package & CCM specs")
        check(!STM32HardwareDB.isDMABufferAddressAllowed(target: .f407vg, address: 0x1000_0000, length: 64), "F407 CCM rejected for DMA buffer")
        check(STM32HardwareDB.isDMABufferAddressAllowed(target: .f407vg, address: 0x2000_0000, length: 1024), "F407 SRAM allowed for DMA buffer")
        check(!STM32HardwareDB.isDMABufferAddressAllowed(target: .f401re, address: 0x2001_8000, length: 16), "F401 96KiB SRAM upper bound enforced")
        check(STM32HardwareDB.usartDescriptor(target: .f401re, name: "USART3") == nil && STM32HardwareDB.usartDescriptor(target: .f407vg, name: "USART3") != nil, "F401/F407 USART3 isolation")
        let u2F401Pins = STM32HardwareDB.usartDescriptor(target: .f401re, name: "USART2")?.pinOptions.map(\.id) ?? []
        let u2F407Pins = STM32HardwareDB.usartDescriptor(target: .f407vg, name: "USART2")?.pinOptions.map(\.id) ?? []
        check(!u2F401Pins.contains("PD5_PD6") && u2F407Pins.contains("PD5_PD6"), "LQFP64 vs LQFP100 pin option isolation")
        let f407DMAs = STM32HardwareDB.allDMAMappings(for: .f407vg).filter { !$0.alternate && ["USART1_RX", "ADC2"].contains($0.request) }
        check(STM32HardwareDB.detectDMAConflicts(f407DMAs).first?.streamKey == "DMA2_Stream2", "DMA2_Stream2 conflict detection")

        let usartCode401 = try EmbeddedCode.usartSPLDriver(target: .f401re, usart: "USART2", baud: 115200)
        let dmaCode407 = try EmbeddedCode.dmaSPLDriver(target: .f407vg, usart: "USART3")
        let rtosCode407 = try EmbeddedCode.freeRTOSCommTemplate(target: .f407vg, usart: "USART3")
        check(usartCode401.contains("RCC_APB1Periph_USART2") && usartCode401.contains("GPIO_AF_USART2"), "USART SPL driver F401RE USART2")
        check(dmaCode407.contains("DMA1_Stream3") && dmaCode407.contains("DMA1_Stream1") && dmaCode407.contains("0x10000000u"), "DMA SPL driver F407VG USART3 + CCM guard")
        check(rtosCode407.contains("xQueueSend") && rtosCode407.contains("xTaskNotifyFromISR"), "FreeRTOS comm task template")
        check(fails { _ = try EmbeddedCode.usartSPLDriver(target: .f401re, usart: "USART3") }, "USART SPL rejects F407-only USART3 on F401RE")

        // Emit generated drivers if output directory argument supplied for C99 stub compilation check
        if CommandLine.arguments.count == 2 {
            let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            for t in STM32Target.allCases {
                let u = t == .f401re ? "USART2" : "USART3"
                try Data(EmbeddedCode.header(target: t, usart: u).utf8).write(to: outDir.appendingPathComponent("\(t.rawValue)_bg_embedded.h"))
                try Data(EmbeddedCode.usartSPLDriver(target: t, usart: u).utf8).write(to: outDir.appendingPathComponent("\(t.rawValue)_usart.h"))
                try Data(EmbeddedCode.dmaSPLDriver(target: t, usart: u).utf8).write(to: outDir.appendingPathComponent("\(t.rawValue)_dma.h"))
                try Data(EmbeddedCode.freeRTOSCommTemplate(target: t, usart: u).utf8).write(to: outDir.appendingPathComponent("\(t.rawValue)_rtos.h"))
            }
        }

        // 7. Tasks 7, 13, 14, 15, 16, 17: SmartLock, W25Q64, ExternalAudit, Renode, EmbeddedProjectStore
        let sl = SmartLockProfile()
        check(sl.valid && sl.receiveOnlyMode && sl.blockDangerousAutomation && !sl.firmwareVerified, "SmartLock default safe read-only profile")
        let resData = Data((0..<2048).map { UInt8($0 & 0xFF) })
        let pkg = try W25Q64ResourcePackage.build(name: "font.bin", data: resData, targetOffset: 0x001000, chunkSize: 512)
        check(pkg.chunks.count == 4 && pkg.sectorAligned, "W25Q64 4-chunk sector-aligned package")
        let reassembled = try W25Q64ResourcePackage.verifyAndReassemble(pkg.chunks.map(\.wireFrame))
        check(reassembled.offset == 0x001000 && reassembled.data == resData && reassembled.crc32 == pkg.crc32, "W25Q64 verify & reassemble round-trip")
        check(fails { _ = try W25Q64ResourcePackage.build(name: "too-far.bin", data: resData, targetOffset: W25Q64Spec.capacityBytes - 100) }, "W25Q64 8MiB boundary rejected")

        check(ExternalInterfaceAudit.stm32f407StudioDefault.status == .unverified && ExternalInterfaceAudit.stm32f401UIDefault.status == .unverified, "Third-party external interfaces default unverified")
        let sampleJSON = tmp.appendingPathComponent("sample-ui.json")
        try Data("{\"version\":1,\"assets\":[]}".utf8).write(to: sampleJSON)
        let audit = try ExternalInterfaceAudit.inspectLocal(sampleJSON, projectLabel: "STM32F401-UI 资源格式")
        check(audit.status == .inspectedReadOnly && audit.findings.contains { $0.contains("assets") }, "ExternalInterfaceAudit read-only local inspection")

        var renode = RenodeConfig(host: "127.0.0.1", port: 12345, terminalName: "bgTerminal", uartSymbol: "sysbus.usart1")
        check(renode.valid && renode.rescSnippet?.contains("CreateServerSocketTerminal 12345") == true, "Renode valid loopback snippet")
        renode.host = "192.168.1.50"
        check(!renode.valid && renode.rescSnippet == nil, "Renode rejects non-loopback host")
        check(RenodeConfig.diagnoseError("Connection refused (61)", endpoint: RenodeConfig()).contains("拒绝连接"), "Renode ECONNREFUSED diagnostic")

        let pStore = EmbeddedProjectStore(folder: tmp.appendingPathComponent("EmbeddedProjects"))
        var embProj = EmbeddedStudioProject(name: "F407 Sensor Node", target: .f407vg, selectedUSART: "USART3", baudRate: 230400)
        embProj.firmwareSHA256 = String(repeating: "a", count: 64)
        try pStore.save(embProj)
        let loadedProjects = pStore.loadAll()
        check(loadedProjects.count == 1 && loadedProjects[0].name == "F407 Sensor Node" && loadedProjects[0].target == .f407vg, "EmbeddedProjectStore save/load round-trip")

        // 8. Tasks 23, 24, 25, 36: SafetyGuard, ConfigMigration, ResourceBudget, AppDiagnostics
        let risky = AutoProject(name: "DangerTest", virtualOnly: false, steps: [AutoProject.step(.send, "CMD_UNLOCK_DOOR")])
        let safe = AutoProject(name: "SafeTest", virtualOnly: false, steps: [AutoProject.step(.send, "PING")])
        check(CommandSafetyGuard.assess(project: risky).isHighRisk && !CommandSafetyGuard.assess(project: safe).isHighRisk, "CommandSafetyGuard high-risk detection")

        // Legacy v1.4/v1.7/v1.8 config compatibility
        let legacyReportJSON = Data("{\"task\":\"\(UUID().uuidString)\",\"project\":\"Legacy\",\"results\":[]}".utf8)
        let decodedLegacyReport = try ConfigMigration.decodeBounded(AutoReport.self, from: legacyReportJSON)
        check(decodedLegacyReport.project == "Legacy" && decodedLegacyReport.waveforms == nil, "Legacy AutoReport backward compatibility")
        let legacyStore = tmp.appendingPathComponent("store.json")
        try Data("{\"settings\":{},\"projects\":[]}".utf8).write(to: legacyStore)
        check(ConfigMigration.inspectSchema(data: try Data(contentsOf: legacyStore)).sourceVersion == "store.legacy-v1", "ConfigMigration legacy store schema detection")
        let backupPath = ConfigMigration.backupFile(legacyStore)
        check(backupPath != nil && fm.fileExists(atPath: backupPath!), "ConfigMigration atomic backup created")

        // Resource budget & safe cache purge (must preserve store.json & EmbeddedProjects)
        let logsDir = tmp.appendingPathComponent("Logs")
        try fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: logsDir.appendingPathComponent("communication.jsonl"))
        let snapBudget = ResourceBudgetController.snapshot(rootDir: tmp, inMemoryLogRows: 10, inMemoryLogBytes: 1024, activeSessions: 1)
        check(snapBudget.totalDiskBytes >= 4096, "ResourceBudgetController measures disk buckets")
        let purged = ResourceBudgetController.purgeCaches(rootDir: tmp, subdirs: ["Logs"])
        check(purged == 1 && fm.fileExists(atPath: legacyStore.path) && pStore.loadAll().count == 1, "ResourceBudgetController purge preserves store.json & EmbeddedProjects")

        let diag = AppDiagnostics(folder: tmp.appendingPathComponent("Diagnostics"))
        for i in 0..<250 { diag.record(.info, subsystem: "Test", message: "Event \(i)") }
        check(diag.snapshot().count == AppDiagnostics.maxEntries, "AppDiagnostics bounded ring (200)")
        diag.writeCrashBreadcrumb("TestCrashStack")
        check(diag.loadPriorCrashBreadcrumb() == "TestCrashStack", "AppDiagnostics crash breadcrumb round-trip")
        let bundle = try diag.exportBundleJSON(appVersion: "2.0.0-rc.1")
        check(bundle.count > 100 && String(decoding: bundle, as: UTF8.self).contains("2.0.0-rc.1"), "AppDiagnostics JSON export bundle")
        diag.clearCrashBreadcrumb()
        check(diag.loadPriorCrashBreadcrumb() == nil, "AppDiagnostics breadcrumb clear")

        print("RC1 portable checks: \(count)/\(count) passed")
    }
}
