# AGENTS.md — BlueGlassDebugger (蓝牙调试器) 工程协作与约束规范

本文件面向参与 `BlueGlassDebugger` 仓库维护的 AI Coding Agents 与人类开发者，定义架构边界、安全互锁、硬件隔离及验证门禁。

## 1. 项目概况与版本状态
- **应用名称 / Bundle ID**：`蓝牙调试器` / `com.blueglass.btdebugger.mac`（**严禁更改 Bundle ID**，否则将破坏用户 `store.json`、`UserDefaults` 与 Keychain 兼容）。
- **当前版本**：`2.0.0-rc.1` (`CFBundleVersion = 11`，Embedded Studio RC1)。
- **目标平台**：Apple Silicon (`arm64`) macOS 14.0+；在 macOS 26+ 使用 Apple Liquid Glass 原生控件，在 macOS 14/15 以及开启「降低透明度 / 高对比度」时自动回退标准清晰实体控件。
- **外部依赖策略**：**零第三方依赖**（仅使用 Apple 系统框架）。不得擅自引入外部 SwiftPM 包或在 HTML 报告中引入外部 CDN / JS / CSS。

## 2. 目录结构与关键模块
```text
BlueGlassDebugger/
├── Package.swift                               # SwiftPM 声明（仅作源码索引，构建以 scripts 为准）
├── Build.command                               # Apple Silicon 一键全量门禁 + Release 构建与签名脚本
├── build_mac_arm64.sh                          # ARM64 构建/签名/校验脚本 (--release/--sign/--open/--dmg)
├── Resources/
│   ├── Info.plist                              # 版本、隐私权限说明、最低系统要求
│   ├── BlueGlassDebugger.entitlements          # 非沙盒蓝牙/本地串口工具权限声明
│   └── AppIcon.icns                            # 应用图标
├── Sources/BlueGlassDebugger/
│   ├── BlueGlassDebuggerApp.swift              # 4 个 Window 场景、菜单快捷键与异常崩溃记录钩子
│   ├── Design/LiquidGlassStyle.swift           # Liquid Glass + 高对比/降透回退 + 统一检查器组件
│   ├── Models/                                 # 纯逻辑与数据模型（多数保持 Foundation 可移植性）
│   ├── Services/                               # BluetoothEngine、TransportAdapter、AppState、CaptureRecorder
│   └── Views/                                  # SwiftUI 原生界面（统一 Inspector 与 @SceneStorage）
├── Tests/                                      # 可移植模型测试、C99 跨语言测试与 macOS 原生集成测试
├── TestResults/                                # 各版本实测原始日志（v200rc1-*.txt 为当前基线）
└── docs/                                       # 用户手册、开发文档、硬件验收清单、安全审计与历史验收报告
```

## 3. 强制工程不变式（修改代码前必读）

### 3.1 配置兼容与安全互锁（绝不破坏）
1. **向后兼容**：新增 `Codable` 字段必须为可选类型（`Optional`）或带默认值，保证历史 `store.json`、`UARTProfiles.v1`、`workspace.v1`、`workspace.batches.v1`、`universal.profiles.v1`、`AutoProject`、`AutoReport`、`CaptureSnapshot` 均可无损解码。
2. **绝不隐式重连或自动重发**：断线、写超时、设备拔出或应用重启后，绝不自动恢复连接或重发在途指令；所有写入/连接/清除 Retain/自动化启动均须人工显式确认。
3. **高危指令互锁**：对非虚拟设备执行自动化序列时，必须经 `CommandSafetyGuard` 检查，命中高危关键词（`UNLOCK`/`ERASE`/`FLASH_WRITE`/`FORMAT`/`FACTORY_RESET` 等）时强制二次确认。广播 UDP、开启 Retain 或多 Filter/通配符 MQTT 会话禁止运行自动化断言。
4. **凭据与 TLS 安全**：MQTT 密码仅允许经用户显式操作读写 macOS Keychain（`TransportSecrets`），严禁序列化到 JSON 或 `UserDefaults`；严禁编写任何跳过系统 TLS 证书链校验的代码。
5. **只读工程扫描与防注入**：`EmbeddedProjectScan` 必须保持只读、有界（文件数与字节上限）、跳过符号链接并拒绝 XML `<!DOCTYPE` / `<!ENTITY`（防 XXE）；绝不执行工程内脚本、Makefile、编译器或烧录工具。HTML 报告必须严格转义防 XSS，CSV 导出必须防 `=+-@` 公式注入。

### 3.2 STM32 硬件隔离与零虚构原则
1. **严禁混用型号资源**：`STM32F401RET6`（LQFP64，84 MHz，512 KiB Flash，96 KiB SRAM，**0 KiB CCM**，仅有 USART1/2/6）与 `STM32F407VGT6`（LQFP100，168 MHz，1024 KiB Flash，128 KiB DMA SRAM + **64 KiB CCM 不可 DMA**，具 USART1/2/3/6 & UART4/5）的引脚、总线频率、外设与 DMA 映射必须严格依据 ST 官方 RM0368/DS10086 与 RM0090/DS8626 区分。
2. **严禁虚构第三方协议或固件指令**：对于 `SmartLock`、`STM32F407 Studio`、`STM32F401-UI` 等外部项目，在未提供真实源码或协议规范前，**严禁编造任何私有命令、寄存器、API 或资源包格式**，必须保持只读/占位并诚实标为「未核验」。
3. **严禁虚构验证结果**：不得声称已通过未实际运行的 macOS SDK 类型检查、原生编译、签名、Renode 仿真、外部网络、真实硬件或 GUI/VoiceOver 测试；未完成全部发布阻塞项前，不得将版本号标为正式版（GA）。

### 3.3 Swift / SwiftUI 编码约束
- 保持 `Models/*.swift` 中可移植测试引用的文件不依赖 `SwiftUI`/`AppKit`/`CoreBluetooth`/`IOBluetooth`（或用 `#if canImport(...)` 隔离），确保全部 13 套可移植脚本可独立编译运行。
- 所有枚举到属性映射（如 `MainTab.icon`、`MainTab.subtitle`）必须使用编译器穷尽 `switch`，禁止硬编码数组下标查表。
- 二元运算符（尤其是 `== .OK`）两侧必须留空格，防止 Swift 将 `==.OK` 解析为后缀运算符错误。
- 所有右侧检查器统一使用 `StudioInspectorContainer` + `.inspector(isPresented:)`（`⌘⌥I`），并配合 `@SceneStorage` 持久化分栏宽度与显隐；自定义绘图一律通过 `WaveformDecimator` 控制顶点数，避免在高频数据回调中逐包触发 `@Published` 重绘。

## 4. 标准测试与构建命令

在 `BlueGlassDebugger/` 目录下执行：

```bash
# 1. 全量 macOS SDK 类型检查（0 错误 0 警告）
./test-mac-typecheck.sh

# 2. 全部 13 套可移植模型与 C99 驱动 Stub 测试（macOS / Linux 均可运行）
for s in test-multi.sh test-reliability.sh test-gatt.sh test-workspace.sh \
         test-stability.sh test-persistence.sh test-stabilization152.sh \
         test-portable-protocol.sh test-automation.sh test-universal.sh \
         test-analysis.sh test-embedded.sh test-rc1-portable.sh; do
  ./"$s"
done

# 3. 全部 8 套 macOS 原生集成测试（需 Apple Silicon macOS；含回环 Socket 与 POSIX PTY）
for s in test.sh test-mac-session.sh test-mac-gatt.sh test-mac-workspace.sh \
         test-mac-automation.sh test-mac-universal.sh test-mac-analysis.sh test-mac-rc1.sh; do
  ./"$s"
done

# 4. 构建并严格校验签名 ARM64 Release .app
./build_mac_arm64.sh --release
codesign --verify --deep --strict --verbose=2 蓝牙调试器.app

# 5. 一键全门禁 + 构建并打开
./Build.command
```

> **提示**：若在嵌套沙盒（nested `sandbox-exec`）环境中运行 `swiftc` 解析 SwiftUI `@State` 宏失败，可临时传入 `SWIFTC_EXTRA_FLAGS="-Xfrontend -disable-sandbox"` 执行类型检查与编译；普通 macOS 终端直接运行即可。

## 5. 发布前核查清单
每次提交较大变更或准备候选版打包前，务必确认：
1. `test-mac-typecheck.sh` 零错误、零警告。
2. 13 套可移植测试 + 8 套 macOS 集成测试全部通过，原始输出更新至 `TestResults/`。
3. `build_mac_arm64.sh --release` 成功产出 `arm64` 应用并通过 `codesign --verify --deep --strict`。
4. `TEST_REPORT.md`、`CHANGELOG.md`、`README.md` 与 `docs/HARDWARE_ACCEPTANCE_CHECKLIST_*.md` 如实反映实测覆盖范围与未完成阻塞项。
