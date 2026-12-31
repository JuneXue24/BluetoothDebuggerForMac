# 蓝牙调试器 v2.0.0-RC1 开发者文档

## 1. 源码架构总览
```text
Sources/BlueGlassDebugger/
├── BlueGlassDebuggerApp.swift          # App 入口、4 个 Window 场景、快捷键与未捕获异常记录
├── Design/
│   └── LiquidGlassStyle.swift          # Apple Liquid Glass + macOS 14/高对比/降透回退 + 统一检查器组件
├── Models/
│   ├── AppModels.swift                 # MainTab（含侧边栏分组与穷尽 switch）、设置与基础模型
│   ├── ProtocolModels.swift            # 0xA5..0x5A 历史协议与编解码器
│   ├── MultiDeviceModels.swift         # UARTProfile、DeviceDetails、SendTargets
│   ├── Reliability.swift               # DeviceSession、MessageQueue、DeliveryEvent、DeviceDecoder
│   ├── CommunicationLog.swift          # 2×8MiB 轮转日志与有界异步写入队列
│   ├── GATTExplorerModels.swift        # GATT 属性树、SIG 离线子集、2901 策略与发现门限
│   ├── WorkspaceModels.swift           # 多设备工作台、任务租约、CSV 防注入与批量回执
│   ├── AutomationModels.swift          # AutomationEngine、AutoReport（内嵌离线 SVG 波形/FFT）
│   ├── TransportModels.swift           # UniversalConfig、MQTT 3.1.1 编解码与动态订阅状态机
│   ├── AnalysisModels.swift            # SampleRing、WaveMeasurements、FFTAnalysis、CaptureBank
│   ├── AnalysisProtocol.swift          # BinaryFrameParser、ModbusAnalysis（功能码/异常码）、LiveProtocolAnalysis
│   ├── EmbeddedModels.swift            # STM32Target、只读工程扫描（XXE/Symlink 防护）、ELF/HEX/BIN 解析
│   ├── EmbeddedAnalysis.swift          # EmbeddedJSONPath、StreamingJSONParser、NDJSONBuffer、ModbusRTUTiming/Stream、ADCReferenceDecoder
│   ├── EmbeddedCode.swift              # C99 bg_embedded.h 生成器（CRC8/16/32、A55A 帧、ADC、NDJSON）
│   ├── StreamingPlayback.swift         # WaveformDecimator (O(N)) 与 StreamingCaptureReader（跨文件 LRU 流式回放）
│   ├── EmbeddedHardwareDB.swift        # RM0368/RM0090 F401RE/F407VG 外设/引脚/DMA 冲突库 + SPL USART/DMA/FreeRTOS 生成
│   ├── EmbeddedStudioWorkspace.swift   # SmartLockProfile、W25Q64ResourcePackage、ExternalInterfaceAudit、RenodeConfig、EmbeddedProjectStore
│   └── SafetyAndMigration.swift        # CommandSafetyGuard、ConfigMigration、ResourceBudgetController、AppDiagnostics
├── Services/
│   ├── UniversalAdapters.swift         # TransportAdapter 协议、NetworkTransport、SerialTransport、BroadcastTransport、MultiTCPListener
│   ├── BluetoothTransportAdapters.swift# BLEUARTTransportAdapter、SPPRFCOMMTransportAdapter、SerialPortMonitor
│   ├── BluetoothManager.swift          # BluetoothEngine 统一会话注册表、BLE/SPP/Universal 调度与 GATT 操作门控
│   ├── CaptureRecorder.swift           # 单在途/单合并快照后台磁盘分段写入器
│   └── AppState.swift                  # @MainActor 全局状态、自动化协调、30Hz 波形节流、资源预算与诊断接入
└── Views/
    ├── MainViews.swift                 # MainShellView、设备/对话/按钮/工程/画布/设置页
    ├── MultiDeviceViews.swift          # 设备详情弹窗与多设备发送目标栏
    ├── GATTExplorerView.swift          # 三栏 GATT 浏览器与检查器
    ├── WorkspaceView.swift             # 多设备分屏工作台与历史回放终端
    ├── AutomationView.swift            # 自动化序列编辑器、安全互锁二次确认与检查器
    ├── UniversalTransportView.swift    # 通用通信配置、热插拔提示、MQTT 动态订阅与检查器
    ├── AnalysisView.swift              # Instruments 风格波形/FFT、流式回放、Modbus RTU 静默解析与检查器
    └── EmbeddedView.swift              # Xcode 风格 STM32 Embedded Studio、DMA 冲突检测与代码生成
```

## 2. 关键架构不变式
1. **严格型号隔离**：`STM32Target.f401re` 与 `.f407vg` 的时钟上限、封装引脚（LQFP64 vs LQFP100）、外设列表、DMA Stream/Channel 及 CCM 内存范围均由 `STM32HardwareDB` 严格区分，禁止交叉复用。
2. **统一 TransportAdapter 契约**：所有真实传输通道（BLE UART、Classic SPP RFCOMM、USB Serial、TCP Client/Server、UDP 单播/广播、MQTT 3.1.1）均实现 `TransportAdapter`，共享 `DeviceSession` 代次校验、`MessageQueue` 64 KiB 背压、5 秒写超时与显式断开清理，无隐式重连或重发。
3. **跨层互锁**：`automationOwners` 与 `WorkspaceLeases` 防止自动化任务、批量群发、手动发送与 GATT 写操作并发污染同一设备会话；`CommandSafetyGuard` 对非虚拟设备的高危指令要求显式二次确认。
4. **有界资源**：全部队列、缓存、日志文件、采集归档、报告与嵌入式工程均施加确定上限，且在 `SettingsView` 中可视化并支持安全清理。

## 3. 测试与构建门禁
- **13 套可移植测试**（macOS / Linux）：`test-multi.sh`、`test-reliability.sh`、`test-gatt.sh`、`test-workspace.sh`、`test-stability.sh`、`test-persistence.sh`、`test-stabilization152.sh`、`test-portable-protocol.sh`、`test-automation.sh`、`test-universal.sh`、`test-analysis.sh`、`test-embedded.sh`、`test-rc1-portable.sh`（含 C99 主机测试与 SPL/FreeRTOS Stub 编译测试）。
- **macOS SDK 全量类型检查**：`./test-mac-typecheck.sh`。
- **8 套 macOS 原生集成测试**：`test.sh`、`test-mac-session.sh`、`test-mac-gatt.sh`、`test-mac-workspace.sh`、`test-mac-automation.sh`、`test-mac-universal.sh`、`test-mac-analysis.sh`、`test-mac-rc1.sh`（覆盖 BLE/SPP Adapter、POSIX PTY 串口 Modbus RTU、UDP/TCP 多会话及本机 MQTT 3.1.1 Mock Broker）。
- **ARM64 构建与签名**：`./build_mac_arm64.sh [--release] [--sign <identity>] [--open] [--dmg]`。
