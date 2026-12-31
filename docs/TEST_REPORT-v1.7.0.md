# v1.7.0 Build 8 — 验收报告（开发预览）

## 基线、环境及证据

- 基线：实际解压 BluetoothDebugger-1.6.0-Source.zip；保留旧模型、视图、BLE/SPP/GATT、自动化和旧测试；旧报告另存 docs/TEST_REPORT-v1.6.0.md。
- 运行环境：Linux x86_64，Swift 6.2.1；没有 macOS SDK、Apple Silicon、物理 BLE/SPP/USB 串口设备或图形会话。
- 实际运行 10 套可移植脚本，均退出 0：multi、reliability（52）、gatt（51）、workspace、stability、persistence、stabilization152、portable-protocol、automation（42）、universal（37）。完整输出 TestResults/v170-*.txt；全体 Swift 文件语法解析、Bash 语法检查通过。不能将语法解析称为 Mac 类型检查或原生构建。
- 新 Mac 测试 test-mac-universal.sh：使用本机 TCP echo listener 验证连接、消息回调、自动化断言、独占及断开后新代次；仅编写，未运行。历史 Mac 集成、布局、Keychain、真实 USB/蓝牙、TCP/UDP、MQTT broker/TLS 互操作、签名均未执行。构建脚本包含 Mac 类型检查及上述自动化门禁，不能保证未验证源码直接构建成功。

## 40 项逐项状态

“源码”指实际加入工程的实现，尚需 macOS 验证。“部分”指明确有功能缺口；不将模型测试当作实际网络或硬件测试。

| # | 任务 | 状态 / 缺口 |
|---:|---|---|
| 1 | Mac 编译及 SDK 类型问题 | 环境受限；修复可从源码确认的 MainTab.subtitle 越界，未执行 SDK 检查 |
| 2 | 自动化异常与取消 | 部分增强：新传输适用代次、队列清理、超时、独占；原生集成未测 |
| 3 | GATT 历史遗留 | 部分：复用递归发现及 2901 安全限制，增强错误提示及群发互锁；全量 SIG、任意 descriptor 权限仍未完成 |
| 4 | 自动化报告持久化 | 源码及模型通过：本机历史 JSON，最多 20 份、单份 4 MiB、总 12 MiB，不恢复任务；可从自动化页导出 |
| 5 | 历史回归 | 9 套可移植通过，Mac 回归未运行 |
| 6 | TransportAdapter | 源码：新协议统一生命周期/收发回调 |
| 7 | SessionManager | 部分：复用/扩展 BluetoothEngine 内统一会话注册表，未独立拆类或将 BLE/SPP 完整适配化 |
| 8 | 统一消息及接收事件 | 源码：沿用 DeliveryEvent、onDataReceived、消息 UUID，MQTT Topic 元数据未入统一事件 |
| 9 | 跨协议会话与队列 | 源码+模型：16 个新活动会话、各 64 KiB / 256 条、单条 16 KiB；不自动重连 |
| 10 | AutomationEngine 接入 | 源码：通过 readyGenerations/send/receive/leases，禁止广播和 MQTT retained/未订阅状态；Mac 测试待运行 |
| 11 | 串口枚举 | 源码：/dev/cu.*，非 IOKit VID/PID 识别 |
| 12 | CH340/CP210x/FT232/CDC | 部分：依赖已安装驱动及 cu 设备，未测试型号兼容 |
| 13 | 波特率/数据位/停止位/校验 | 源码：9600～230400 中六个常见速率、7/8 位、1/2 停止位、N/E/O；驱动支持待测 |
| 14 | RTS/DTR 与流控 | 源码：termios / ioctl，依赖驱动；硬件流控接管 RTS |
| 15 | 热插拔 | 源码：2s 枚举刷新、已打开端口周期检查及错误断开，非 IOKit 热插拔通知 |
| 16 | 串口收发及日志 | 源码：非阻塞、限量轮询/部分写入、原日志 |
| 17 | TCP Client | 源码：Network.framework，真实 loopback 未执行 |
| 18 | TCP Server | 部分：单监听、一个 peer、60s 等待、默认回环；未实现多客户端 |
| 19 | UDP 单播/广播 | 源码：连接式 UDP、显式 IPv4 SO_BROADCAST 与本地端口；广播来源不验证 |
| 20 | IPv4/IPv6 | 源码：NWEndpoint host/port，广播仅 IPv4；实际地址族与 DNS 未验证 |
| 21 | 超时/断线 | 源码：15s 连接、Server 60s、5s 写入、MQTT 心跳，取消旧回调及禁止自动重连 |
| 22 | 独立网络日志 | 源码：同一日志系统按设备过滤、消息状态；无网络抓包 |
| 23 | MQTT 连接 | 部分：自实现有界 MQTT 3.1.1 client，非完整 MQTT5/持久会话/兼容性认证 |
| 24 | Client ID/用户名/密码 | 源码：明确输入；密码不进入普通配置；重复同 broker/ID 防护（按配置主机字符串） |
| 25 | TLS | 源码：Network.framework 默认系统验证，不覆盖信任回调，默认 8883；未验证证书链/主机名实测；用户可确认使用明文 |
| 26 | 订阅/取消 | 部分：单 Filter、SUBACK/UNSUBACK 检查；不支持同时多个 Filter 管理 |
| 27 | 发布/QoS | 部分：QoS 0/1，1 等待 PUBACK；无 QoS2、离线重发，UI 不发送空 payload |
| 28 | Retain/遗嘱 | 部分：Retain 发布、QoS0 非 retained Will、尽力发送 DISCONNECT；清空 retained 空 payload UI 未完成 |
| 29 | 心跳/状态 | 源码：30s keepalive，空闲 15s ping，10s ping 超时，连接状态 |
| 30 | JSON/HEX/UTF-8 | 源码：复用 AutoEncoding，显式发送及会话快照；接收视图用原终端 |
| 31 | Keychain | 源码：显式保存、读取、删除密码；非秘密配置 UserDefaults；Keychain 未实测 |
| 32 | MQTT 自动化模板 | 源码及校验通过：JSON echo，需自有 broker 与回显 Topic，不依赖特定固件 |
| 33 | 统一多协议工作台 | 源码：注册到 app.devices，原工作台选标签、分组、日志 |
| 34 | 跨协议分屏 | 源码：复用原横/纵分屏，Mac 视觉未测 |
| 35 | 跨协议群发及互锁 | 源码：群发租约扩展至引擎，拒绝并行 GATT/手动写，消息及会话快照；真实并发未测 |
| 36 | Inspector | 源码：配置页状态、TX/RX/队列、错误，原工作台可转入通用通信；无完整实时 Topic/网络统计 |
| 37 | Liquid Glass | 源码：保留原 panel/actionStyle/glassGroup、原生 HSplitView；Mac 渲染未验证 |
| 38 | 多协议自动化测试 | 37 项新增模型断言通过；Mac TCP loopback 编写未执行；未运行 broker/TLS、串口或广播实测 |
| 39 | 文档 | 完成：README、CHANGELOG、TEST_REPORT、历史报告 |
| 40 | 打包/构建脚本 | 源码包、脚本门禁及完整性检查；无签名 app/dmg |

## 实机验收建议

1. 在 Apple Silicon Mac 使用 Xcode 26+ 先运行 `./test-mac-typecheck.sh`，再 `./Build.command`；如报错停止、保留现有 app。运行 `./test-layout.sh` 检查浅色/深色及无障碍。
2. 在本机 TCP/UDP echo 服务、授权 IPv4 广播网段验证收发、单 peer server、超时、取消及重连代次。先测试纯数据，不执行物理设备控制。
3. 对自有 MQTT 测试 broker 验证 QoS 0/1、合法/非法证书、错误凭据、连接中断、订阅/取消、Retain、Will、Keychain、明文确认及禁止危险自动化。不将生产密码写入测试文件。
4. 逐个测试 CH340/CP210x/FT232/CDC 的驱动、DTR/RTS、拔出、部分写入、流控和波特率；使用不驱动门锁或电机的安全测试固件。
5. 验证 BLE/SPP 旧功能及跨协议多设备工作台、自动化取消、队列积压、日志和报告容量。写入成功/系统接受/Broker PUBACK 都不能证明 STM32 已执行业务命令；需要固件应用层响应。
