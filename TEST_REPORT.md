# 蓝牙调试器 v2.0.0-RC1 Build 11 — Embedded Studio 发布候选版逐项验收报告

> [!WARNING]
> **发布判定：发布候选版（Release Candidate 1，`2.0.0-rc.1` Build 11），严禁标记为 v2.0.0 正式版（GA）。**
> 本轮在真实 Apple Silicon macOS 环境完成了全量 macOS SDK 类型检查、13 套可移植测试、8 套 macOS 原生集成测试及 ARM64 Release `.app` 构建与本地临时签名验证；但真实物理硬件、外部真实网络/TLS Broker、真实 Renode 仿真运行、第三方私有项目规范（STM32F407 Studio / STM32F401-UI）、人工图形界面/VoiceOver 目视检查及 Apple Developer ID 公证尚未完成，构成 v2.0.0 正式版明确阻塞项。

## 1. 基线与真实执行环境证据

- **基线**：`BluetoothDebugger-1.9.0-Source.zip`（v1.9.0 Build 10）；完整保留原应用 Bundle ID (`com.blueglass.btdebugger.mac`)、`store.json`、`UARTProfiles.v1`、`workspace.v1`、`universal.profiles.v1`、既有发送/自动化/GATT 互锁与 Apple Liquid Glass 原生设计。
- **执行环境**：Apple Silicon `arm64` macOS `27.3 (26C62)`，Xcode `27.3 (27C47)`，Apple Swift `6.4.4 (clang-2100.5.3.3)`，`codesign` 可用；**本机未安装 `renode`**，无真实物理蓝牙/USB 串口/STM32 开发板及外部 MQTT Broker 接入。
- **实测通过清单**（原始输出保存于 `TestResults/v200rc1-*.txt`）：
  - **macOS SDK 全量类型检查**：`./test-mac-typecheck.sh`（0 错误，0 警告）。
  - **13 套可移植测试全量通过**：`multi`、`reliability` (52/52)、`gatt` (51/51)、`workspace`、`stability`、`persistence`、`stabilization152`、`portable-protocol`、`automation` (42/42)、`universal` (60/60)、`analysis` (79/79)、`embedded` (52/52 + F401RE/F407VG C99 主机测试)、**新增 `rc1-portable` (59/59 + F401RE/F407VG SPL USART / SPL DMA / FreeRTOS C99 Stub 严格编译运行测试)**。
  - **8 套 macOS 原生集成测试全量通过**：`test.sh`、`test-mac-session.sh`、`test-mac-gatt.sh`、`test-mac-workspace.sh`、`test-mac-automation.sh`、`test-mac-universal.sh`、`test-mac-analysis.sh`（修复原 v1.8 遗留的 `NWListener.newConnectionHandler` 缺失缺陷后实测通过）、**新增 `test-mac-rc1.sh` (35/35：BLE/SPP Adapter、真实 POSIX PTY 串口 Modbus RTU、真实 127.0.0.1 UDP 回环、真实本机 MQTT 3.1.1 Mock Broker 动态订阅/QoS 1/Retain 清除/高危互锁/波形关联、Renode 拒绝连接即时诊断)**。
  - **ARM64 原生应用构建与签名**：`./build_mac_arm64.sh --release` 编译生成 `arm64` 架构 `蓝牙调试器.app`，嵌入 `Resources/BlueGlassDebugger.entitlements`，完成本地 ad-hoc 签名并通过 `codesign --verify --deep --strict`（详见 `TestResults/v200rc1-arm64-build.txt`）。
- **明确未执行（禁止虚构）**：真实物理 BLE/SPP 设备联调、物理 USB 串口芯片（CH340/CP2102/FTDI）热插拔实测、真实 STM32F401RE/F407VG 开发板 SPL/DMA/FreeRTOS 烧录与运行、真实外部 TLS MQTT Broker/局域网穿透验收、真实 `renode` 仿真进程运行、第三方私有项目 `STM32F407 Studio` / `STM32F401-UI` 接口联调、真人图形界面渲染与 VoiceOver 朗读验收、Apple Developer ID 签名与公证。

## 2. 40 项任务逐项发布验收表

| # | 任务 | 状态 | 实现证据与边界披露 |
|---:|---|---|---|
| 1 | macOS SDK 全量类型检查及编译修复 | **已完成并验证** | 修复 `AnalysisView.swift`(4处) / `EmbeddedView.swift`(3处) `==.OK` 编译错误；移除 `BluetoothManager.swift` 废弃 `peripheral.rssi` 警告；修复 `MainTab.subtitle` 越界崩溃与 `EmbeddedProjectScan.scan` macOS 符号链接路径缺陷；修复 `MacUniversalIntegration` / `MacAnalysisIntegration` Swift 6 并发及 `newConnectionHandler` 缺陷。macOS SDK 全量类型检查 0 错误 0 警告。 |
| 2 | 完善 BLE/SPP TransportAdapter 统一架构 | **已完成（实机待验）** | 新增 `BluetoothTransportAdapters.swift`，实现 `BLEUARTTransportAdapter` 与 `SPPRFCOMMTransportAdapter` 遵循 `TransportAdapter`，接入 `BluetoothEngine` 统一队列/MTU/超时/断连契约；`test-mac-rc1.sh` 验证 Mock BLE/SPP 契约，物理蓝牙实机待验。 |
| 3 | 完善真实串口 Modbus RTU 静默间隔解析 | **已完成（物理芯片待验）** | 新增 `ModbusRTUTiming`（按波特率计算 T1.5/T3.5 + 主机 USB 抖动余量 2–500 ms）与 `ModbusStream(.rtuSilenceInterval)`、标准功能码/异常码解析；`SerialTransport` 轮询缩短至 5 ms 并接入 `LiveProtocolAnalysis` 定时刷新。通过可移植测试与真实 POSIX PTY 串口分片测试；物理 USB-RS485/TTL 芯片待验。 |
| 4 | 完善 JSON 流式解析及异常恢复 | **已完成并验证** | 新增有界 `StreamingJSONParser`（16 KiB/32 层上限，支持拼接对象、多行分包、字符串转义括号、噪声跳过与错误/超长对象恢复），扩展 `EmbeddedJSONPath` 支持 `$['key']` 引号键，新增 `SampleEncoding.jsonStream` 并接入 `SampleDecoder` / `AnalysisView`。`test-rc1-portable.sh` 覆盖全部异常恢复用例。 |
| 5 | 完善跨文件磁盘流式回放 | **已完成并验证** | 新增 `StreamingPlayback.swift` 中的 `StreamingCaptureReader`，对多达 64 个连续分段建索引、以 3 段 LRU 缓存按需切片读取，突破单文件 32,768 样本上限，严格拒绝缺口或重叠分段；接入 `AnalysisView`。`test-rc1-portable.sh` 验证 5 文件 50,000 样本跨边界读取与 LRU 界限。 |
| 6 | 完善自动化报告波形及频谱关联 | **已完成并验证** | 扩展 `AutoReport`（可选 `captureID`/`waveforms` 保持向后兼容）与 `EmbeddedWaveEvidence`（降采样预览与频谱点），`AutoReport.html()` 嵌入零外部依赖的离线 SVG 时域波形与 FFT 幅度谱并做 XSS 转义；`AppState` 自动关联匹配任务 ID 采集结果。通过可移植及 Mac MQTT 集成验证。 |
| 7 | 完善独立嵌入式工程管理 | **已完成并验证** | 新增 `EmbeddedStudioProject` 与 `EmbeddedProjectStore`（支持 64 工程 / 8 MiB 上限、0700/0600 原子落盘、`.bgemb.json` 导入导出），集成至 `AppState` 与 `EmbeddedView` 侧边导航切换器；不修改既有 `store.json`。 |
| 8 | 清理历史技术债务及重复代码 | **已完成并验证** | `MainTab.icon`/`subtitle` 与 `ControlWidgetType.icon` 改为编译器穷尽 `switch`（根治越界崩溃）；清理 `MainViews.swift` 遗留 `LocalState` 别名与 `AnyView` 包装；更新默认版本号回退为 `2.0.0-rc.1`；清理全部 Swift 6 并发与弃用告警。 |
| 9 | 完善 F401/F407 外设资源及 DMA 映射数据库 | **已完成并验证** | 新增 `EmbeddedHardwareDB.swift`，严格依据 ST RM0368/DS10086 (`STM32F401RET6` LQFP64) 与 RM0090/DS8626 (`STM32F407VGT6` LQFP100) 建立时钟上限、引脚复用选项、DMA Stream/Channel 映射、DMA Stream 冲突检测器及 F407 CCM (`0x10000000–0x1000FFFF`) 非 DMA 地址守卫。 |
| 10 | 完善 USART SPL 参考驱动生成 | **已完成（实板待验）** | `EmbeddedCode.usartSPLDriver` 按型号/USART/引脚复用/波特率生成 SPL 参考驱动（含 RCC/GPIO AF/USART 初始化、ORE/FE/NE/PE 清错、有界超时 `bg_usart_spl_submit`）。F401RE 与 F407VG 均通过 C99 Stub `-Wall -Wextra -Werror` 编译运行检查；真实开发板烧录待验。 |
| 11 | 完善 DMA 收发参考驱动生成 | **已完成（实板待验）** | `EmbeddedCode.dmaSPLDriver` 按精确 Stream/Channel 生成 SPL DMA TX/RX 循环缓冲参考驱动，含禁用等待 EN 清零、错误标志清理、F407 运行时 CCM 地址拦截与环形缓冲读取。双型号通过 C99 Stub 严格编译运行检查；真实开发板烧录待验。 |
| 12 | 完善 FreeRTOS 通信任务模板 | **已完成（实板待验）** | `EmbeddedCode.freeRTOSCommTemplate` 生成单一通信所有权任务、有界复制 TX 队列、`xTaskNotifyFromISR` / `portYIELD_FROM_ISR` 通知与 `bg_rtos_submit` 桥接模板。双型号通过 C99 Stub 严格编译运行检查；真实 FreeRTOS 工程编译烧录待验。 |
| 13 | 完善 SmartLock 专用协议配置 | **部分完成（缺实机协议）** | 新增结构化 `SmartLockProfile`（只读遥测开关、安信可 Combo 预设、留空 MQTT Topic、参考 NDJSON 路径与高危关键词互锁），严禁虚构开锁/录入/擦写固件指令；待实机固件协议核验。 |
| 14 | 完善 W25Q64 资源接口 | **已完成（实板固件待验）** | 新增 Winbond W25Q64FV/JV 标准 JEDEC 几何参数（8 MiB / 256 B Page / 4 KiB Sector / JEDEC ID `EF 40 17`）与 `W25Q64ResourcePackage`（偏移越界与 4 KiB 扇区对齐检查、`W25R` + IEEE CRC32 分片封装与重组验证，不假定分区表或发裸擦写命令）。 |
| 15 | 核验 STM32F407 Studio 实际外部接口 | **未完成 / 外部阻塞** | 当前仓库与本机未提供 STM32F407 Studio 源码或公开 API 规范，严禁虚构私有接口；代码实现诚实标为「未核验」的 `ExternalInterfaceAudit` 只读本地目录/文件核验器。须由用户提供外部项目规范后完成联调。 |
| 16 | 核验 STM32F401-UI 实际资源格式 | **未完成 / 外部阻塞** | 当前仓库与本机未提供 STM32F401-UI 资源规范或真实资源样本，严禁虚构二进制格式；代码实现诚实标为「未核验」的 `ExternalInterfaceAudit` 只读魔数/结构检查器。须由用户提供规范/样本后完成验证。 |
| 17 | 完善 Renode 仿真接入及异常处理 | **部分完成（缺 Renode 进程）** | 新增 `RenodeConfig`（回环地址限制、`.resc` 命令生成、本机 `renode` 可执行文件只读探测与异常分类诊断）并修复 `NetworkTransport` 在 `.waiting` 下对 Renode 连接拒绝的即时报错；通过本机拒绝连接测试，但**本机未安装 `renode`，未执行真实 Renode 仿真联调**。 |
| 18 | BLE 多设备及 GATT 回归 | **部分完成（实机待验）** | `test-gatt.sh` (51/51)、`test-mac-session.sh`、`test-mac-gatt.sh` 与 `test-mac-rc1.sh` BLE Adapter 回归全部通过；真实物理 BLE 多设备待实机验收。 |
| 19 | SPP 异常断开与发送队列回归 | **部分完成（实机待验）** | `test-reliability.sh` (52/52) 与 `test-mac-rc1.sh` `SPPRFCOMMTransportAdapter` 回归（refcon 错配忽略、短写识别、在途突发断开释放缓冲、断开后拒写）全部通过；真实 HC-05/HC-06 物理模块待验。 |
| 20 | USB 串口热插拔测试 | **部分完成（物理芯片待验）** | 新增 `SerialPortMonitor` 增量热插拔提示；`test-mac-rc1.sh` 通过热插拔差分逻辑与真实 macOS POSIX PTY (`openpty`) 双向收发、Modbus RTU 分帧及对端突发挂断断开测试；真实物理 USB 串口插拔待验。 |
| 21 | TCP/UDP 多会话回环测试 | **已完成（本机回环通过）** | `test-mac-universal.sh`、`test-mac-analysis.sh`（多客户端 TCP Server 独立子会话/父关子断）与 `test-mac-rc1.sh`（真实 `127.0.0.1` UDP 单播回环回显）均实测通过；外部真实跨机网络待验。 |
| 22 | MQTT 动态订阅与 QoS 验收 | **部分完成（外部 TLS Broker 待验）** | `test-universal.sh` (60/60) 与 `test-mac-rc1.sh` 内置真实 `127.0.0.1` MQTT 3.1.1 Mock Broker 实测通过（CONNECT/CONNACK、动态 SUBSCRIBE/SUBACK、UNSUBSCRIBE/UNSUBACK、QoS 1 PUBLISH/PUBACK、Retain 清除、优雅 DISCONNECT）；真实外部 TLS 8883 Broker 待验。 |
| 23 | 自动化任务取消及危险指令互锁 | **已完成并验证** | 新增 `CommandSafetyGuard`（高危关键词检测与非虚拟目标二次确认弹窗/API 强制拦截），保留单任务独占租约、停止清理队列与不可撤回警示。`test-automation.sh` (42/42)、`test-mac-automation.sh`、`test-rc1-portable.sh` 及 `test-mac-rc1.sh` 全量通过。 |
| 24 | 配置兼容性及数据迁移验证 | **已完成并验证** | 新增 `ConfigMigration`（有界 JSON 解码、旧版 schema 识别与原子时间戳备份）；保留 `store.json`、`UARTProfiles.v1`、`workspace.v1`、`universal.profiles.v1` 及无可选字段的旧版 `AutoReport` 解码。`test.sh`、`test-persistence.sh` 与 `test-rc1-portable.sh` 通过。 |
| 25 | 日志、缓存、磁盘及内存资源控制 | **已完成并验证** | 新增 `ResourceBudgetController` 汇总 6 类磁盘目录与 4 MiB 内存日志预算并在 `SettingsView` 可视化，支持一键安全清理瞬态缓存（严格保留 `store.json` 与 `EmbeddedProjects`）。`test-rc1-portable.sh` 验证用量统计与安全清理。 |
| 26 | 全面统一应用导航与工具栏 | **源码完成（目视待验）** | `MainShellView` 重构为 4 组 Xcode 风格侧边栏（通信与设备、调试与分析、嵌入式开发、系统），统一顶部状态栏、多窗口启动菜单与上下文主操作按钮。需人工实机界面验收。 |
| 27 | 优化多窗口及分屏交互 | **源码完成（目视待验）** | `BlueGlassDebuggerApp` 新增独立 `embedded` 窗口（共 4 个 `Window` 场景），统一同步主题外观并在各工作区以 `@SceneStorage` 持久化分栏尺寸与检查器显隐。需人工界面验收。 |
| 28 | 统一 Inspector 检查器设计 | **源码完成（目视待验）** | 新增 `StudioInspectorContainer` / `InspectorSectionHeader` / `InspectorMetricRow`，统一接入 `AnalysisView`、`EmbeddedView`、`AutomationView`、`UniversalTransportView`（与既有 `WorkspaceView` / `GATTExplorerView` 均支持 `⌘⌥I` 切换）。需人工界面验收。 |
| 29 | 参考 Xcode 和 Instruments 优化信息布局 | **源码完成（目视待验）** | `EmbeddedView` 采用 Xcode 三栏工程导航/编辑器/芯片检查器；`AnalysisView` 采用 Instruments 风格轨道卡片、双光标 Δt/1/Δt/ΔY 与频谱联动；所有数值使用 `monospacedDigit()`。需人工界面验收。 |
| 30 | 完善深浅色、高对比与降低透明度 | **源码完成（目视待验）** | `LiquidGlassStyle.swift` 对 `Panel`、`ActionAppearance` 及 `GlassBadge` 全面响应 `accessibilityReduceTransparency` 与 `colorSchemeContrast`，高对比下强化边框并回退实体背景；设置页实时展示当前无障碍状态。需人工实机目视验收。 |
| 31 | 完善键盘操作及 VoiceOver | **源码完成（人工 VoiceOver 待验）** | 完整配置 `⌘1–0`、`⌘,`、`⌘R`、`⌘⌥I`、`⌘K/J/U` 快捷键及关键控件 `.accessibilityLabel` / `.accessibilityAddTraits(.isHeader)` / `.accessibilityElement(children: .combine)`。需真人开启 VoiceOver 走查验收。 |
| 32 | 优化高频波形刷新与界面性能 | **已实现并基准验证（长稳待验）** | 新增 `WaveformDecimator` O(N) 像素桶峰谷降采样接入 `PlotCanvas` 与 `ControlCanvasView`，并在 `AppState` 对画布波形发布做 30 Hz 节流；实测 100,000 样本降采样耗时 **16.59 ms** 且精准保留极值尖峰。长时间真机图形帧率待验。 |
| 33 | 执行全部历史可移植测试 | **已完成并验证** | 全部 12 套历史可移植测试 + 新增 `test-rc1-portable.sh` 共 13 套全部在当前 macOS 实测通过，日志归档于 `TestResults/v200rc1-*.txt`。 |
| 34 | 完善 macOS 集成测试及原生构建门禁 | **已完成并验证** | 新增 `test-mac-rc1.sh` (35/35) 并接入 `Build.command`（串联类型检查 + 13 套可移植 + 8 套 Mac 集成 + ARM64 Release 构建签名）；全部 8 套 macOS 集成测试实测通过。 |
| 35 | 完善真实硬件验收清单 | **已完成** | 输出结构化可签字验收清单 [docs/HARDWARE_ACCEPTANCE_CHECKLIST_v2.0.0-RC1.md](docs/HARDWARE_ACCEPTANCE_CHECKLIST_v2.0.0-RC1.md)，覆盖 BLE/SPP/USB 串口/F401/F407/W25Q64/MQTT TLS/Renode/UI/VoiceOver。 |
| 36 | 完善应用崩溃诊断及错误提示 | **已完成并验证** | 新增 `AppDiagnostics`（200 条诊断环缓、未捕获异常 `last-crash.txt` 落盘、启动检测不自动恢复发送、JSON 诊断包导出）并接入 `BlueGlassDebuggerApp`、`AppState`、`MainShellView` 与 `SettingsView`。`test-rc1-portable.sh` 通过。 |
| 37 | 检查依赖与安全配置 | **已完成** | 审计确认 0 第三方外部依赖、零 TLS 绕过、XML XXE/符号链接防护、Keychain 密码隔离与 Entitlements 嵌入，输出 [docs/SECURITY_AND_DEPENDENCIES_v2.0.0-RC1.md](docs/SECURITY_AND_DEPENDENCIES_v2.0.0-RC1.md)。 |
| 38 | 优化 ARM64 应用构建与签名脚本 | **已完成并验证** | 升级 `build_mac_arm64.sh` 支持 `--release` / `--sign` / `--open` / `--dmg`、`lipo -archs` 校验、Entitlements 嵌入、`codesign --verify --deep --strict` 与原子备份替换；实机执行 `--release` 构建并验证通过（本地 ad-hoc 签名，未公证）。 |
| 39 | 完善用户手册及开发文档 | **已完成** | 更新 `README.md`、`CHANGELOG.md`，归档 `docs/TEST_REPORT-v1.9.0.md`，新增 [docs/USER_MANUAL_v2.0.0-RC1.md](docs/USER_MANUAL_v2.0.0-RC1.md) 与 [docs/DEVELOPER_GUIDE_v2.0.0-RC1.md](docs/DEVELOPER_GUIDE_v2.0.0-RC1.md)。 |
| 40 | 生成 RC1 源码包与逐项发布验收报告 | **已完成** | 生成本 40 项逐项报告并打包纯净源码压缩包 `BluetoothDebugger-2.0.0-RC1-Source.zip`（已做解压与校验和验证）。 |

## 3. v2.0.0 正式版（GA）发布阻塞项清单

在以下阻塞项全部关闭并签署实测证据前，**严禁将版本升级为 `2.0.0` 正式版**：

1. **物理蓝牙与串口硬件验收（阻塞）**：需在实机完成 BLE 多模块（Combo/Nordic/FFE0）、Classic SPP（HC-05/06）断电恢复、CH340/CP2102/FTDI 热插拔与真实串口 Modbus RTU 联调。
2. **STM32F401RET6 与 STM32F407VGT6 实板验证（阻塞）**：需在真实 Keil/CubeIDE 工程中链接生成的 USART SPL / DMA SPL / FreeRTOS 模板并验证时钟树、CCM 隔离、ADC 采样与 W25Q64 固件交互。
3. **外部真实网络与 MQTT TLS 8883 Broker 验收（阻塞）**：本轮仅完成 `127.0.0.1` 明文回环 Mock Broker 测试，需在真实 TLS 8883 Broker 验证系统证书链与高负载动态订阅。
4. **真实 Renode 仿真联调（阻塞）**：本机未安装 `renode`，需安装后执行 `.resc` 脚本完成真实仿真 UART 双向验收。
5. **第三方私有项目规范核验（阻塞 — 任务 15、16）**：需用户提供 `STM32F407 Studio` 实际外部接口文档与 `STM32F401-UI` 资源格式规范/样本后再实现对应解析器并测试。
6. **人工图形界面、Liquid Glass 与 VoiceOver 验收（阻塞）**：需在 macOS 14/15 及 macOS 26+ 图形桌面中实测深浅色、高对比、降低透明度、多窗口分屏及 VoiceOver 朗读。
7. **Apple Developer ID 签名与公证（正式分发阻塞）**：当前为本地临时签名（`-`），对外正式发布须使用有效 Apple Developer ID 证书并完成 `notarytool` 公证。
