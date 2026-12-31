# 蓝牙调试器 · BlueGlassDebugger v2.0.0-RC1 (Build 11)

> **版本状态**：**Embedded Studio 发布候选版（`2.0.0-rc.1` Build 11）** — **非 v2.0.0 正式版（GA）**。
> 已在 Apple Silicon macOS 原生工具链完成全量 macOS SDK 类型检查（0 错误 0 警告）、13 套可移植测试、8 套 macOS 原生集成测试（含真实本机回环 Socket 与 POSIX PTY）及 ARM64 Release 构建与本地临时签名验证。真实物理硬件、外部真实网络/TLS Broker、本机 Renode 仿真进程、第三方私有项目规范（`STM32F407 Studio` / `STM32F401-UI`）、人工 GUI/VoiceOver 目视检查及 Apple Developer ID 公证尚未完成，构成正式版阻塞项。逐项验收明细请见 [TEST_REPORT.md](TEST_REPORT.md)。

---

## 快速开始

### 系统要求
- Apple Silicon (`arm64`) Mac，macOS 14.0 或更高版本（推荐 Xcode 26 / 27 工具链）。
- macOS 26+ 自动启用 Apple Liquid Glass 原生外观；macOS 14/15 或开启系统「降低透明度 / 高对比度」时自动切换为高可读性标准实体控件。
- 零第三方外部依赖，全部基于 Apple 系统框架构建。

### 一键门禁测试、构建与运行
```bash
cd BlueGlassDebugger

# 方式一：执行全量 22 套门禁（类型检查 + 13 套可移植 + 8 套 Mac 集成）后编译、签名并打开应用
./Build.command

# 方式二：仅执行 ARM64 Release 编译与本地签名校验
./build_mac_arm64.sh --release --open

# 可选：生成 DMG 镜像或指定 Developer ID 证书签名
./build_mac_arm64.sh --release --sign "Developer ID Application: Your Name (TEAMID)" --dmg
```

> **数据兼容与安全提示**：应用沿用原 Bundle ID (`com.blueglass.btdebugger.mac`) 与配置路径 `~/Library/Application Support/BlueGlassDebugger/store.json`。升级前请先退出旧版并备份数据目录。首次调试请使用内置两台 **Virtual-STM32 模拟调试器** 验证流程，严禁在生产门锁或未验证硬件上直接试错。

---

## 核心功能矩阵

### 1. 统一传输层架构（BLE / Classic SPP / USB 串口 / TCP / UDP / MQTT 3.1.1）
- **BLE 多设备与 GATT 浏览器 (`⌘1` / `⌘6`)**：支持安信可 Combo、Nordic UART、HM-10 (`FFE0/FFE1`) 及自定义 UUID，独立会话与 64 KiB / 256 条有界队列；GATT 浏览器支持递归 Included Services 去重、属性读写/订阅、2901 用户描述符受控写入、广播与 RSSI 历史诊断。
- **统一 `TransportAdapter`**：BLE 透传与 Classic SPP RFCOMM 已统一封装为 `BLEUARTTransportAdapter` / `SPPRFCOMMTransportAdapter`，与 `SerialTransport`、`NetworkTransport`、`BroadcastTransport`、`MultiTCPListener` 共享有界队列、MTU 限制、5 秒写回调超时与断连隔离契约；断线绝不自动重连或重发在途指令。
- **通用通信工作区 (`⌘9`)**：
  - **USB 串口**：枚举 `/dev/cu.*`，实时热插拔检测与提示，支持 9600–230400 波特率、数据位/停止位/校验/流控与 DTR/RTS。
  - **TCP / UDP**：单/多客户端 TCP Server（1–8 独立子会话）、TCP Client、连接式 UDP 单播与显式 IPv4 广播。
  - **MQTT 3.1.1**：默认 TLS 8883（系统信任链，无绕过开关），密码仅由用户显式存取 Keychain；支持会话内最多 16 个 Filter 动态订阅/取消（严格匹配 SUBACK/UNSUBACK 提交）、QoS 0/1 与经确认的零长度 QoS 1 Retain 清除。

### 2. 专业数据分析、实时协议解析与跨文件流式回放 (`⌘0`)
- **多通道实时波形与 FFT**：最多 8 通道软件接收分析，支持 `uint8`、`int16LE`、`int16BE`、`jsonField`、`ndjson`、新增 **`jsonStream`**（支持拼接/多行 JSON 对象流、字符串转义括号处理、噪声跳过与错误恢复）及 `adcReference`；提供双光标 Δt / 1/|Δt| / ΔY、4 种窗函数 FFT/PSD 及 `WaveformDecimator` O(N) 像素桶峰谷降采样。
- **实时协议解析**：支持自定义二进制帧（帧头/帧尾/动态长度/CRC8/CRC16-MODBUS/CRC32）、Modbus TCP MBAP 流式分帧，以及新增的**真实串口 Modbus RTU 静默间隔分帧**（按波特率计算 T1.5/T3.5 并叠加可调主机 USB 抖动余量 2–500 ms，解码标准功能码与异常码）。
- **跨文件磁盘流式回放**：`StreamingCaptureReader` 对同一采集任务的多个连续分段建立索引，以 3 段 LRU 缓存按需读取，突破单文件 32,768 样本合并上限，严格拒绝存在缺口或重叠的分段。

### 3. 自动化测试引擎、安全互锁与波形报告关联 (`⌘8`)
- 支持发送（UTF-8/HEX/JSON）、延时、接收断言（精确/包含/结构化 JSON）、变量捕获与替换、向前条件分支、有界循环、SUM8 校验与末步等待会话失效。
- **危险指令互锁 (`CommandSafetyGuard`)**：对非虚拟设备检测高危关键词（`UNLOCK`/`ERASE`/`FLASH_WRITE`/`FORMAT`/`FACTORY_RESET` 等），必须通过二次确认方可启动；广播 UDP、Retain 或多 Filter MQTT 自动禁止自动化断言。
- **报告波形与频谱关联**：导出 HTML/CSV/JSON 测试报告；当存在匹配任务 ID 的采集记录时，`AutoReport.html()` 自动内嵌零外部依赖的离线 SVG 时域波形与 FFT 幅度谱。

### 4. STM32 Embedded Studio (`⌘5`)
- **独立工程管理**：支持创建、切换、保存与导入导出 `.bgemb.json` 嵌入式工程，只读扫描 Keil `.uvprojx` / CubeIDE `.cproject` / `.ioc` / CMSIS / SPL（跳过符号链接、拒绝 DTD/ENTITY、不执行外部脚本），支持 ARM ELF32 LE / Intel HEX / BIN 只读检查与 SHA-256 计算。
- **F401RE / F407VG 硬件与 DMA 数据库**：严格依据 ST RM0368/DS10086 (`STM32F401RET6` LQFP64, 84 MHz, 96 KiB SRAM, 无 CCM) 与 RM0090/DS8626 (`STM32F407VGT6` LQFP100, 168 MHz, 128 KiB DMA SRAM + 64 KiB CCM 不可 DMA) 建立引脚复用、DMA Stream/Channel 映射与冲突检测器。
- **参考驱动与协议代码生成**：可生成 `bg_embedded.h`（C99 CRC8/16/32、A55A 帧、多通道 ADC、NDJSON）、USART SPL 参考驱动、DMA SPL 收发参考驱动（含 F407 CCM 运行时地址拦截）与 FreeRTOS 通信任务模板，全部经主机 C99 / Stub `-Wall -Wextra -Werror` 编译核验。
- **SmartLock / W25Q64 / Renode / 第三方核验**：
  - `SmartLockProfile`：默认只读遥测与高危互锁，严禁虚构开锁/录入/擦写固件指令。
  - `W25Q64ResourcePackage`：标准 JEDEC 8 MiB / 4 KiB 扇区对齐检查与 `W25R` CRC32 分片传输容器。
  - `RenodeConfig`：本机回环 `.resc` 命令生成、本机 `renode` 只读探测与 `ECONNREFUSED` 即时诊断。
  - `STM32F407 Studio` / `STM32F401-UI`：在缺少官方协议规范前诚实标为「未核验」，提供只读本地目录/样本核验器。

### 5. 原生工作台、资源控制与崩溃诊断 (`⌘2` / `⌘3` / `⌘4` / `⌘7` / `⌘,`)
- 保留完整对话终端、按钮控制板、专业调试自由画布（10 类控件 + 0xA5..0x5A 协议 + 30 Hz 节流波形）与多设备分屏工作台（群发回执、磁盘历史回放）。
- 统一 4 组侧边栏导航、全工作区统一 `.inspector(isPresented:)` (`⌘⌥I`)、4 个独立多窗口（主窗口 / 工作台 / 数据分析 / STM32 工程）、`@SceneStorage` 布局记忆与 VoiceOver 标签。
- 设置页集成 **6 类目录磁盘/内存资源预算监控与安全缓存清理**（保护 `store.json` 与嵌入式工程）及 **异常退出诊断记录与 JSON 诊断包导出**。

---

## 文档导航
- [AGENTS.md](AGENTS.md) — 工程架构不变式、安全/硬件约束与 Agent 协作指南
- [TEST_REPORT.md](TEST_REPORT.md) — v2.0.0-RC1 40 项逐项发布验收报告与 GA 阻塞项清单
- [CHANGELOG.md](CHANGELOG.md) — 完整版本变更记录（v1.1.0 – v2.0.0-RC1）
- [docs/USER_MANUAL_v2.0.0-RC1.md](docs/USER_MANUAL_v2.0.0-RC1.md) — 用户使用手册
- [docs/DEVELOPER_GUIDE_v2.0.0-RC1.md](docs/DEVELOPER_GUIDE_v2.0.0-RC1.md) — 开发者架构文档
- [docs/HARDWARE_ACCEPTANCE_CHECKLIST_v2.0.0-RC1.md](docs/HARDWARE_ACCEPTANCE_CHECKLIST_v2.0.0-RC1.md) — 真实硬件与现场验收清单
- [docs/SECURITY_AND_DEPENDENCIES_v2.0.0-RC1.md](docs/SECURITY_AND_DEPENDENCIES_v2.0.0-RC1.md) — 依赖与安全配置审计报告
- `docs/TEST_REPORT-v1.3.0.md` ~ `docs/TEST_REPORT-v1.9.0.md` — 历史版本验收报告归档
