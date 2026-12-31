# v1.5.2 — stabilization source preview

Base: BluetoothDebugger-1.5.1-Source.zip. Environment: Linux x86_64, Swift 6.2.1. No Xcode or Apple SDK. No Mac typecheck, application build, signing, UI rendering, or physical BLE/SPP validation performed. The source changes below are not equivalent to Mac acceptance. The supplied macOS scripts are unexecuted here.

| # | Task | Delivery and remaining limitations |
|---|---|---|
| 1 | macOS SDK typecheck/compile | Blocked by environment; new test-mac-typecheck.sh runs first in Build.command. No claim of Mac compile fixes. |
| 2 | Included Services | Recursive CoreBluetooth discovery, instance identity gate (128 services maximum), pending discovery tracking, cross-links in service detail. Portable gate tested; real callback graph unverified. |
| 3 | Descriptor write | Allowlisted 2901 UTF-8 1–64 bytes with confirmation, epoch/queue gating, completion and timeout. CCCD and other descriptors are blocked; remote ATT permissions not exposed by CoreBluetooth. Mac integration unverified. |
| 4 | SIG UUID | 18 additional common characteristic names; curated subset, not full database. Source: https://www.bluetooth.com/specifications/assigned-numbers/ (Characteristic Assigned Numbers). |
| 5 | Multiwindow isolation | Per-device task leases, atomic rejection of overlapping workspace batches, unique task/message IDs, active-window palette dispatch; shared engine, tabs, and global configuration remain. Non-workspace send paths are not exclusive; no multiwindow UI validation. |
| 6 | Log resources | Existing 2,000 entries / 4 MiB chat, two 8 MiB journal files; added pending disk queue limit of 2,048 entries / 4 MiB estimated data, error on overflow. History read capped 2,000 records / 4 MiB payload. No real throughput or UI profiling; batch defaults serialization remains synchronous. |
| 7 | Terminal persistence | Opt-in rotating shared journal with per-device filtered disk reads, persisted enable switch, reconstructed message status. Not separate per-device files; rotated or dropped records cannot be recovered. |
| 8 | Replay | Timeline scrub, play/pause, 0.5/1/2/4x speed, bounded disk/live snapshot; never sends to devices. Timer-based approximate playback; no Mac UI test. |
| 9 | Persistent task history | Last 50 batches, 128 targets per new batch; terminal status preserved, interrupted receipts become unknown after restart. Stored in UserDefaults, payload not persisted to prevent replay. |
| 10 | Final send results | Message UUID final-state matrix, counts, status and history detail; terminal results protected from later queue updates. Transport submission is not firmware acknowledgement. |
| 11 | Safe retry | Explicit confirmation and new generation/message IDs; only exact known pre-enqueue failures of latest in-memory batch. Unknown/partial/previous-session writes not retried. |
| 12 | Cancel | Current and historical pending batch cancellation; app lease and status checked before each submission; queued entries cancelled by task ID, in-flight bytes cannot be withdrawn. |
| 13 | Layout | SceneStorage for sidebar, split dimensions and inspector visibility; native split ideal sizes, not guaranteed exact window restoration. Shared layout mode retained. |
| 14 | Shortcut | Allowlist Cmd+K/J/U avoids known internal conflicts and sanitizes invalid saved values; active-window/pending routing. No arbitrary system-wide collision detection. |
| 15 | Liquid Glass | Existing design modifiers and native toolbar retained; standalone window unified toolbar and appearance. Actual visual review not performed. |
| 16 | Light/dark/accessibility | Standalone appearance follows settings, icon-only control labels, retained reduced transparency and contrast fallback. Full VoiceOver/accessibility audit outstanding. |
| 17 | Workspace integration | Added MacWorkspaceIntegration and build gate; source syntax checked only, not run on Linux. |
| 18 | Concurrency/exception | Portable gate, lease overlap, cancellation with in-flight chunk, unrelated queue preservation, retry policy, journal backlog and restart tests. Not concurrent physical devices. |
| 19 | Historical tests | All six historical portable suites plus two new suites passed. Mac-only test.sh, test-mac-*, test-layout.sh not run. |
| 20 | Docs/package | README, CHANGELOG, version metadata, this report, original and current test outputs, executable scripts included. |

## Test evidence
See TestResults/v152-*.txt. All eight portable suites completed: multi, reliability (52 checks), GATT (51 checks), workspace, stability, portable-protocol (platform-neutral subset), persistence, stabilization152. Swift syntax and Bash syntax passed; these do not typecheck the macOS application. New Mac typecheck, simulator integration and UI tests are explicitly unexecuted. `./Build.command` on an Apple Silicon Mac with Xcode 26+ gates building on these checks; `./test-layout.sh` is a separate optional graphical test.

## Acceptance on Mac
1. Run `./Build.command`; retain the actual error output if any stage fails. 2. Run `./test-layout.sh` in a GUI session; inspect dark/light, resizing, VoiceOver and reduced transparency manually. 3. On authorized test peripherals only, validate cyclic/repeated included services, descriptor read-only rejection, successful 2901 write and timeout, disconnect/reconnect isolation and SPP. 4. Open two workspace windows, verify overlapping tasks rejected and disjoint tasks unaffected by cancellation, restore history after restart, verify replay never transmits. 5. Check memory/CPU and journal loss under high-rate RX; never use production lock-control commands for load tests.
