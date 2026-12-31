# Changelog

## 2.0.0-rc.1 (Build 11) — Embedded Studio Release Candidate 1

- **macOS SDK & Tech Debt**: Fixed all macOS SDK SwiftUI/AppKit typecheck errors (`== .OK` spacing), removed deprecated `peripheral.rssi` delegate warning, fixed `MainTab.subtitle` out-of-bounds crash, fixed macOS `/var`→`/private/var` symlink scan bug, replaced `AnyView`/`LocalState` hacks, and cleaned Swift 6 concurrency warnings in Mac integration tests.
- **Unified BLE/SPP TransportAdapter**: Implemented `BLEUARTTransportAdapter` and `SPPRFCOMMTransportAdapter` conforming to `TransportAdapter` and wired them into `BluetoothEngine` alongside Universal transports while preserving GATT direct-operation gates, MTU chunking, flow control, and async RFCOMM buffer safety.
- **Serial Modbus RTU & Streaming JSON**: Added `ModbusRTUTiming` (T1.5/T3.5 + configurable host USB jitter margin) and silence-interval RTU framing with standard function/exception code decoding; added bounded `StreamingJSONParser` (concatenated/multi-line objects, string/escape handling, noise skip, error recovery) and quoted JSONPath (`$['key']`).
- **Disk Streaming Playback & Report SVG Charts**: Added `StreamingCaptureReader` (multi-file contiguous segment indexing beyond 32,768 samples with 3-segment LRU cache, strict gap/overlap rejection) and `WaveformDecimator` (O(N) min-max pixel buckets); upgraded `AutoReport.html()` with offline inline SVG waveform and FFT spectrum charts.
- **STM32F401/F407 Hardware DB & Codegen**: Added RM0368/RM0090 verified `STM32HardwareDB` (LQFP64 vs LQFP100 pin options, APB1/APB2 limits, DMA Stream/Channel mappings, DMA conflict detector, F407 CCM non-DMA address guard); added parameterized USART SPL, DMA SPL, and FreeRTOS communication task reference templates verified with host C99 stub compilation.
- **Embedded Studio, SmartLock, W25Q64, Renode & External Audit**: Added persistent `.bgemb.json` `EmbeddedProjectStore`, read-only/interlocked `SmartLockProfile` (zero fabricated lock commands), `W25Q64ResourcePackage` (8 MiB / 4 KiB sector check + `W25R` CRC32 chunk envelope), `RenodeConfig` (`.resc` snippet + binary detection + `ECONNREFUSED` immediate diagnostics), and honest unverified read-only `ExternalInterfaceAudit` for `STM32F407 Studio` / `STM32F401-UI`.
- **Safety, Migration, Resource Control & Diagnostics**: Added `CommandSafetyGuard` high-risk automation secondary confirmation interlock, `ConfigMigration` compatibility & atomic backup helpers, `ResourceBudgetController` with safe cache purge, and `AppDiagnostics` crash breadcrumb & JSON diagnostic bundle export.
- **Apple Liquid Glass & Xcode/Instruments UX**: Unified 4-group sidebar navigation, unified `.inspector(isPresented:)` (`⌘⌥I`), standalone STM32 Embedded Studio window, `@SceneStorage` split geometry, Increased Contrast & Reduce Transparency adaptation, VoiceOver labels, and 30 Hz throttled waveform updates.
- **Build, Sign & Verification**: Hardened `build_mac_arm64.sh` (`--release`, `--sign`, entitlements embedding, `arm64` arch verification, `--verify --deep --strict`) and `Build.command`. Verified on Apple Silicon macOS (Xcode 27.3 / Swift 6.4.4): full macOS SDK typecheck, all 13 portable suites (including 59/59 RC1 portable + C99 SPL/DMA/FreeRTOS stub checks), all 8 macOS native integration suites (including POSIX PTY serial Modbus RTU, UDP/TCP loopback, and loopback MQTT 3.1.1 broker), and ARM64 release `.app` build/ad-hoc codesign. Physical hardware, external broker/network, live Renode binary, private third-party specs, live GUI/VoiceOver visual check, and Apple notarization remain open RC1 release blockers — NOT tagged as GA 2.0.0. See `TEST_REPORT.md`.

## 1.9.0 (Build 10) — STM32 Embedded Integration preview

- Read-only project scan, F401RE/F407VG reference resource subsets, ELF32/Intel HEX/BIN inspection and firmware evidence hash.
- Portable C99 reference frame/CRC/ADC/NDJSON generation; host C checks and Cortex-M4 object compilation. No board initialization or flashing.
- Runtime MQTT Filter management with ACK state, Modbus TCP stream framing, NDJSON and bounded JSON paths, ADC packet sequence protection, capture project and bounded contiguous segment replay.
- STM32 workspace, Renode local socket setup, manual provenance and task-matched waveform evidence.
- 52 embedded and 60 universal assertions; Mac SDK/build/UI, real network/hardware, full third-party APIs and BSP integration pending. See TEST_REPORT.md.

## 1.8.0 (Build 9) — Professional Data Analysis Studio preview

- Receive-only per-session acquisition, eight bounded channels, trigger/measurement/FFT/PSD and cached plot rendering; explicit sample clock and source metadata.
- Live/offline custom binary parsing, CRC variants, endian fields, complete-frame Modbus inspection and MQTT metadata.
- Bounded JSON snapshots and asynchronous rotating delta segments, replay and CSV/BGW1 export, optional automation task correlation.
- Opt-in multi-client TCP listener, independent child sessions, MQTT multiple configured filters and explicitly confirmed retained-message removal. No TLS bypass or automatic retry.
- 79 analysis and 50 universal assertions pass; all 11 portable suites pass. Mac analysis integration script added but not run. SDK/build/signing/UI/physical/network acceptance pending. See TEST_REPORT.md for all 45 tasks and limitations.

## 1.4.0 — Professional BLE Explorer (source preview)

- New GATT Explorer workspace and device-details entry, native split content, inspector and toolbar shortcuts.
- Service/characteristic/descriptor instance tree, property-gated reads/writes and independent subscriptions, bounded value history, encoding/JSON inspection.
- Per-device direct operation gate, discovery epoch validation, callback timeouts and conservative disconnect/reconnect recovery; reject concurrent UART writes on an occupied GATT session.
- Advertisement snapshot, manufacturer identifier decoding, RSSI history, connect and callback latency, bounded acknowledged-write throughput test.
- Common Bluetooth Assigned Numbers offline subset, vendor presets, validated versioned profile JSON import/export.
- Two existing virtual devices gain independent GATT simulation; 51 new offline checks and an additional Mac-only integration test.
- Original app ID, user store, UART preset storage, five old workspaces and shortcuts retained. Build stages new app before replacement.
- Limitations: no full SIG database, Included Services traversal or descriptor writes; no macOS SDK/build/signature/UI or physical device verification in this run.

## 1.3.0 — Reliability

Independent sessions and queues, deadlines, message events, task snapshots, safe cancellation, per-device decoding, simulated faults, rotating log and export. See docs/TEST_REPORT-v1.3.0.md.

## 1.2.0 — Multi-device

Concurrent BLE/SPP/simulation, per-device UART profiles and group sends.

## 1.1.0 — Native UI

Liquid Glass, adaptive device list, full device names and search.

## v1.5.0 (partial source preview)
- Added WorkspaceModels, WorkspaceView, portable workspace checks and build integration.
- Retained v1.4 GATT limitations; Mac acceptance pending.

## v1.5.1 (partial stabilization preview)
- Session-scoped batch receipt IDs and callback-driven terminal states, bounded in-memory batch history.
- Paused terminal timeline scrubbing; additional curated service UUID names.
- Portable stability tests. No macOS build or hardware validation performed.

## 1.5.2
Partial stabilization: included service traversal, disk history playback, batch persistence. See TEST_REPORT.md.

- Added 2901 descriptor-write policy and callback path; 18 common SIG characteristic UUIDs; bounded service discovery gate and service cross-links.
- Bounded disk backlog, per-device journal read and replay, persisted task history, workspace lease isolation, message-ID matrix, explicit pre-enqueue retry and cancellation.
- SceneStorage split dimensions, inspector visibility, active-window palette routing, standalone appearance and accessibility labels.
- Eight portable test suites; added Mac SDK typecheck and simulated workspace integration scripts (not executed here). Still a source preview, not a validated Mac binary.

## 1.6.0 (Build 7) — Automation & Test Engine preview
- Added bounded, session-scoped AutomationEngine, explicit start confirmation, per-device buffering, transport receipts, assertion/variable/branch/repeat steps, pause/cancel, and HTML/CSV/JSON reports.
- Added native automation workspace with template picker, step editor, device/group selection, timeline, and project import/export; reused existing Liquid Glass design and fallback.
- Added application-level automation ownership plus transport/GATT interlocks, queue-drain release, stale timer protection, and incremental log byte accounting. Preserved existing configuration keys and APIs except explicit chat log clearing method.
- Added 42 portable automation checks and a Mac-only simulated integration suite. Eight historical portable suites passed; Mac SDK compilation, signing, rendering and hardware remain unverified. SmartLock/LCD are Echo examples, disconnect template observes session invalidation only; no full physical firmware test claims.

## 1.7.0 (Build 8) — Universal Communication Studio preview
- Add TransportAdapter, native serial, TCP client/single-peer listener, connected UDP and explicit IPv4 broadcast, bounded MQTT 3.1.1 codec/client (QoS 0/1, default TLS, system trust).
- Reuse existing DeviceSession, MessageQueue, DeliveryEvent, logs, workspace and automation; preserve BLE/SPP and virtual-device paths. Harden group lease integration and prevent unsafe automation on broadcast/retained MQTT.
- Add explicit connection/command confirmation, saved non-secret profiles and Keychain password actions, serial hotplug polling, bounded report archive, MQTT echo template and transport inspector.
- Add portable model checks and unexecuted Mac loopback integration gate. Native compile/real network/hardware acceptance outstanding.
