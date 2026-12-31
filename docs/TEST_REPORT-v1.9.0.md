# v1.9.0 Build 10 — STM32 Embedded Integration 验收报告（源码预览）

基线：BluetoothDebugger-1.8.0-Source.zip / Build 9。保留历史工程、应用标识、配置兼容性及现有发送互锁。新参考协议独立于既有帧协议。新增字段以可选字段或独立配置实现。所有“源码实现”均不等同于 Mac 原生编译和实机验收。

## 执行证据

Linux x86_64，Swift 6.2.1；本轮运行12套可移植脚本（multi、reliability、gatt、workspace、stability、persistence、stabilization152、portable-protocol、automation、universal、analysis、embedded）。新增 embedded 52/52，universal 60/60（原50项加10项），analysis 79/79，历史可靠性52/52、GATT51/51、自动化42/42。C99 参考头文件对两种芯片分别在主机编译并执行字节一致性/CRC/ADC/NDJSON/边界测试；clang 分别编译 Cortex-M4 freestanding 目标文件，未进行目标固件链接。详见 TestResults/v190-*.txt。Swift frontend parse 为语法检查而非 Apple SDK 类型检查。未执行 Mac SDK、ARM64 应用构建签名、图形/VoiceOver、Renode 运行、真实网络、真实硬件、Keil/SPL/FreeRTOS 目标编译或烧录。未写入用户第三方项目或 GitHub 仓库。

## 45 项逐项验收

| # | 任务 | 结果及边界 |
|---:|---|---|
|1|macOS 类型及编译修复|部分：静态检查及可移植类型验证，Apple SDK 缺失，不能认定 Mac 编译通过|
|2|TransportAdapter 底层统一|部分：复用既有适配器、会话/队列互锁；BLE/SPP 尚未统一为 TransportAdapter 实现|
|3|MQTT 动态多 Topic|源码及模型：单条运行时订阅/取消、匹配ACK提交、16条上限、会话隔离；无真实Broker验收|
|4|实时 Modbus RTU/TCP|部分：TCP MBAP流式分帧、UDP/MQTT显式边界RTU；真实串口RTU静默计时、完整寄存器语义未实现|
|5|JSONPath/流式 JSON|部分：支持有界成员和数组索引数值路径、NDJSON；不支持全量JSONPath表达式/任意连续JSON对象流|
|6|独立采集工程|源码及模型：独立版本化通道配置导入导出、显式启动重新绑定；非完整工程目录管理|
|7|跨文件连续回放|部分：同任务同配置连续段合并，缺口/重叠拒绝，单通道32768样本；不支持无界磁盘流式播放|
|8|报告波形与频谱关联|部分：独立证据JSON含匹配任务ID、采集ID、统计及FFT峰值；未嵌入HTML图表|
|9|STM32工程导入识别|源码及模型：只读目录扫描，文件名/配置识别候选，不执行脚本|
|10|F401/F407资源数据库|部分：F401RET6/F407VGT6主频、Flash、SRAM、CCM及外设能力子集，非全封装引脚/AF/DMA数据库|
|11|CMSIS/SPL识别|模型通过：目录/文件模式候选识别，不分析C语义|
|12|Keil MDK配置解析|部分：uvprojx XML指定字段，非完整Keil项目配置求值|
|13|CubeIDE配置解析|部分：.ioc/.cproject基本字段，非完整Eclipse构建图|
|14|工程只读检查|模型通过：有界扫描、跳过符号链接、拒绝DTD/ENTITY，不执行脚本|
|15|ELF/HEX/BIN解析|模型通过：ARM ELF32 LE、Intel HEX校验/重叠/地址、BIN无装载地址；不反汇编|
|16|本地工具链配置|部分：保存路径；不探测安装或执行编译命令|
|17|USART代码生成|部分：可移植发送回调及板级接入指南；不生成板级GPIO/RCC/USART完整驱动|
|18|DMA收发代码生成|部分：DMA缓冲生命周期与配置指南；未生成已验证目标DMA驱动|
|19|二进制协议C代码|主机运行/Swift字节一致性通过，新参考协议独立|
|20|CRC C代码|CRC8/SMBUS、CRC16/MODBUS、CRC32/ISO-HDLC标准向量通过|
|21|JSON通信接口|部分：固定数值NDJSON编码；无任意JSON解析器或完整RPC|
|22|多通道ADC协议|源码及模型：交错原始计数、采样率/包序号、通道选择、错误停止；不保证硬件采样同步|
|23|FreeRTOS通信模板|部分：任务/队列/ISR接入指南与回调契约；未生成实际FreeRTOS任务源码|
|24|生成代码编译与一致性|C99 host运行、Cortex-M4目标文件编译及Swift一致性通过，非BSP链接或目标硬件运行|
|25|SmartLock专用配置|部分：专用只读说明及工作区导航，非真实SmartLock固件配置导入|
|26|Combo BLE/MQTT联合调试|部分：保留已有Combo预设及MQTT入口，需手动配置Topic；未实机联合验证|
|27|W25Q64传输协议模板|部分：参考容器与接入说明，不假定Flash擦写地址/指令或资源格式|
|28|LCD通信及性能分析|部分：已有接收分析入口，未实现特定LCD指令/真实性能测量|
|29|门锁状态/传感器监控|部分：只读NDJSON路径说明；无已确认门锁业务字段|
|30|指纹/RFID通信分析|部分：通用二进制帧解析入口及配置说明；未适配具体模组协议|
|31|危险控制确认及互锁|部分：保持历史显式启动/会话互锁，新增工程页无发送；不具备所有手动命令语义识别/固件安全保证|
|32|STM32F407 Studio外部接口|未实现专用API，只有通用TCP/文件接入说明|
|33|Renode UART/网络|源码及模型：生成官方Socket Terminal命令、准备本机TCP配置；未自动绑定UART、启动Renode或实测PTY/网络|
|34|STM32F401-UI资源接口|未实现专用资源解析/写入，仅公开文件手动选择说明|
|35|虚拟/真实会话区分|部分：内置虚拟、用户标注外部Renode和离线/硬件证据标签；外部来源非认证|
|36|统一嵌入式自动化工程|部分：复用历史AutomationEngine、独立采集配置及证据关联；无完整统一项目格式|
|37|固件版本关联报告|部分：文件SHA-256+手填版本+当前任务manifest；不验证板上运行固件或修改历史报告|
|38|Liquid Glass工作区|源码：复用glassGroup/actionStyle/panel及标准回退，未实测渲染|
|39|Xcode式导航/检查器|源码：三栏HSplitView、工程导航、芯片检查器；未与Xcode实际交互对照|
|40|深浅色/无障碍|部分：沿用原生动态颜色、原控件及新增读取状态标签；无完整UI/VoiceOver验收|
|41|代码生成/协议一致性测试|embedded测试及C99主机跨语言一致性通过|
|42|仿真接口模型测试|Renode端口、命令、回环来源标注模型通过；未真实运行仿真|
|43|历史回归|11套历史可移植测试实际通过；Mac历史测试保留但未运行|
|44|开发及验收文档|已更新README、CHANGELOG及本报告；保留v1.8历史报告|
|45|打包及构建脚本|完整源码及构建脚本；非已编译.app/DMG|

## 核心限制和 Mac 验收建议

- 首次连接应使用测试固件及隔离网络，不在真实门锁上尝试未经验证的指令；已经发送的字节无法撤回。新增代码只读检查外部工程、不会自动构建/烧录或连接。
- F401RE 与 F407VG 型号资源不互换；时钟、引脚、DMA Stream/Channel、外设寄存器及业务协议必须按真实原理图和芯片参考手册复核。新ADC参考格式不是现有SmartLock协议，采样率来自帧内配置，原始计数不等于电压。ADC包序号可以发现缺包或重复，但无法证明真实采样时序和同步。
- Renode的监听地址由仿真端配置控制；仅准备本机TCP客户端，外部仿真来源标注非身份验证。未验证第三方项目的专用API，不能声称已集成。
- Mac 上先备份旧应用及数据，再执行 `./test-mac-typecheck.sh`、`./Build.command`；完整门禁包括历史模拟集成、通用通信、分析和新增嵌入式测试。通过后才构建并本地签名。随后人工验收动态MQTT、真实串口RTU、真实ADC数据、Renode、界面及无障碍。未满足这些条件不得视作v2.0正式发布。
