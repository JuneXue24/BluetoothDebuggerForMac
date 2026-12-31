# 蓝牙调试器 v2.0.0-RC1 用户手册

> **版本定位**：`2.0.0-rc.1 (Build 11)` 为 Embedded Studio 发布候选版本（Release Candidate 1），尚未完成实机硬件、外部网络/Broker、Renode 实体联调及 Apple 公证，**不得视为正式生产发布版**。

## 1. 系统要求与安装
- **系统要求**：Apple Silicon (`arm64`) Mac，macOS 14.0 或更高版本；macOS 26+ 自动启用 Apple Liquid Glass 导航、按钮与玻璃分组，macOS 14/15 及启用「降低透明度 / 高对比度」时自动切换至标准清晰实体控件。
- **构建与启动**：在源码根目录执行 `./Build.command`（先完整运行全部 22 套类型检查、可移植与 macOS 集成门禁，再编译并本地签名 `蓝牙调试器.app`），或直接运行 `./build_mac_arm64.sh --release --open`。
- **数据兼容**：沿用既有 Bundle ID (`com.blueglass.btdebugger.mac`)、配置路径 `~/Library/Application Support/BlueGlassDebugger/store.json`、`UARTProfiles.v1`、`workspace.v1` 与 `universal.profiles.v1`。首次升级前请先退出旧版并备份该目录。

## 2. 导航结构与全局快捷键
侧边栏按工程工作流分为 4 组：
- **通信与设备**：设备连接 (`⌘1`)、对话模式 (`⌘2`)、按钮控制 (`⌘3`)、多设备工作台 (`⌘7`)、通用通信 (`⌘9`)
- **调试与分析**：专业调试 (`⌘4`)、GATT 浏览器 (`⌘6`)、数据分析 (`⌘0`)、自动化测试 (`⌘8`)
- **嵌入式开发**：STM32 工程 (`⌘5`)
- **系统**：设置 (`⌘,`)

常用操作快捷键：
- `⌘R`：开始 / 停止蓝牙扫描（设备页）
- `⌘⌥I`：显示 / 隐藏右侧检查器（工作台、GATT、数据分析、通用通信、自动化、STM32 工程）
- `⌘K`（可在检查器改为 `⌘J` / `⌘U`）：工作台指令面板
- 工具栏「独立窗口」菜单：可同时打开独立调试工作台、独立数据分析、独立 STM32 工程窗口协同分屏。

## 3. 核心工作区使用指引

### 3.1 设备连接、BLE/SPP 统一传输与 GATT 浏览器
- BLE 透传支持安信可 Combo、Nordic UART、HM-10 (`FFE0/FFE1`) 及自定义 UUID；仅在服务与 TX(Notify)/RX(Write) 属性唯一匹配时自动就绪。
- 底层 BLE 透传与 Classic SPP RFCOMM 现已统一封装为 `BLEUARTTransportAdapter` / `SPPRFCOMMTransportAdapter`，均沿用每设备 64 KiB / 256 条有界队列、`DeliveryEvent` 回执与 5 秒写回调超时隔离；断线不自动重连或重发在途指令。
- GATT 浏览器支持 Included Services 递归去重、属性读写、订阅及经显式确认的 `2901` 用户描述符 UTF-8 写入。

### 3.2 通用通信（USB 串口 / TCP / UDP / MQTT 3.1.1）
- **USB 串口**：枚举 `/dev/cu.*`，实时检测串口热插拔变化并提示；支持常用波特率与流控/DTR/RTS（修改控制线可能复位 MCU）。
- **TCP / UDP**：支持单/多客户端 TCP Server（1–8 独立会话）、连接式 UDP 单播与显式 IPv4 广播（广播禁止自动化断言）。
- **MQTT 3.1.1**：默认 TLS 8883（系统证书链验证）；密码仅由用户显式存入 Keychain，不写入普通配置。支持会话内动态订阅/取消最多 16 个 Filter（严格以匹配 SUBACK/UNSUBACK 提交），以及经确认的零长度 QoS 1 Retain 清除。

### 3.3 数据分析（波形 / FFT / 协议解析 / 跨文件流式回放）
- **采样格式**：支持 `uint8`、`int16LE`、`int16BE`、`jsonField`、`ndjson`、新增 **`jsonStream`**（支持拼接/多行 JSON 对象流与噪声恢复）及 `adcReference`。
- **实时协议解析**：除自定义帧头/长度/CRC 及 Modbus TCP 外，新增**真实串口 Modbus RTU 静默间隔分帧**（按波特率 T3.5 与可调主机 USB 抖动余量 2–500 ms 取大值，解析标准功能码与异常码）。
- **跨文件磁盘流式回放**：点击「跨文件磁盘流式回放」可对同一采集任务的多个连续磁盘分段建立索引，突破单文件 32,768 样本上限，通过最多 3 段 LRU 缓存按需拖动回放（严格拒绝缺口或重叠分段）。

### 3.4 自动化测试与安全互锁
- 启动前显式锁定目标会话代次与测试序列；任何时候取消均停止未发出步骤并清理待发队列（已提交传输层的字节无法撤回）。
- **高危指令互锁**：对非虚拟设备执行包含 `UNLOCK`、`ERASE`、`FLASH_WRITE`、`FORMAT`、`FACTORY_RESET` 等关键词的步骤时，必须通过二次危险确认方可运行。
- **报告波形与频谱关联**：测试期间存在匹配任务 ID 的采集通道时，导出 HTML 报告自动内嵌零外部依赖的离线 SVG 时域波形与 FFT 幅度谱。

### 3.5 STM32 Embedded Studio（F401RE / F407VG）
- **独立工程管理**：可创建、切换、保存与导入导出 `.bgemb.json` 嵌入式工程，只读扫描 Keil `.uvprojx` / CubeIDE `.cproject` / `.ioc` / CMSIS / SPL，拒绝 DTD/ENTITY 并跳过符号链接，不执行外部编译或烧录脚本。
- **硬件数据库与参考代码生成**：严格区分 **STM32F401RET6 (LQFP64, 84 MHz, 96 KiB SRAM, 无 CCM)** 与 **STM32F407VGT6 (LQFP100, 168 MHz, 128 KiB DMA SRAM + 64 KiB CCM 不可 DMA)**，内置引脚复用、DMA Stream 冲突检测，可生成 `bg_embedded.h`、USART SPL、DMA SPL 及 FreeRTOS 通信任务参考模板。
- **SmartLock / W25Q64 / Renode / 第三方核验**：SmartLock 模板保持只读遥测与安全互锁，绝不虚构门锁控制指令；W25Q64 提供标准 8 MiB / 4 KiB 扇区对齐检查与 `W25R` CRC32 参考分片容器；Renode 仅生成本机回环 `.resc` 命令与异常诊断；STM32F407 Studio 与 STM32F401-UI 在缺少官方规范前明确标为「未核验」，仅提供本地只读样本检查。

### 3.6 资源控制与崩溃诊断
- 在「设置」中可实时查看内存日志及磁盘 6 类目录预算，一键安全清理瞬态缓存（绝不删除 `store.json` 或嵌入式工程），以及查看/导出上次异常退出记录与最近运行诊断包（JSON）。
