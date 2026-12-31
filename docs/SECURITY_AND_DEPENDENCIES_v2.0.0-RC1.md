# 依赖与安全配置审计报告 — v2.0.0-RC1

## 1. 第三方依赖清单（Zero External Dependencies）
- 检查 `Package.swift` 及全部 `Sources/BlueGlassDebugger/**/*.swift`：
  - **外部 SwiftPM / CocoaPods / Carthage 依赖数：`0`**。
  - 仅使用 Apple 系统内置框架：`Foundation`、`CoreFoundation`、`Combine`、`SwiftUI`、`AppKit`、`Charts`、`UniformTypeIdentifiers`、`CoreBluetooth`、`IOBluetooth`、`Network`、`Security`、`CryptoKit`、`Darwin`。
  - 离线 HTML 自动化报告内嵌纯 SVG 矢量图，**零外部 CDN / JS / CSS 请求**。

## 2. 权限与 Entitlements 审计
- `Resources/BlueGlassDebugger.entitlements`：
  - `com.apple.security.app-sandbox = false`：因应用需直接打开 `/dev/cu.*` USB 串口设备、绑定用户显式指定的本地 TCP/UDP 端口及只读扫描用户工程目录，当前保持非沙盒开发工具配置，并通过 `build_mac_arm64.sh` 显式嵌入签名。
  - `com.apple.security.device.bluetooth = true`：声明蓝牙硬件访问能力。
- `Resources/Info.plist`：
  - 保留历史 Bundle ID：`com.blueglass.btdebugger.mac`（保证既有 `store.json`、UserDefaults 及 Keychain 项无缝兼容）。
  - 最低系统要求：`LSMinimumSystemVersion = 14.0`，架构优先 `arm64`。
  - 包含完整隐私用途说明：`NSBluetoothAlwaysUsageDescription`、`NSBluetoothPeripheralUsageDescription`、`NSLocalNetworkUsageDescription`。
  - 版本标识：`CFBundleShortVersionString = 2.0.0-rc.1`，`CFBundleVersion = 11`（明确为 RC1，不冒充正式版）。

## 3. 安全控制与边界核查
1. **凭据保护**：MQTT 密码不进入 `universal.profiles.v1` JSON，仅通过用户显式点击 Keychain 按钮保存/读取/删除（`SecItemAdd/Update/CopyMatching/Delete`），连接发起后内存中立即清零。
2. **TLS 与证书校验**：MQTT 默认开启 TLS（端口 8883），使用 `Network.framework` 系统信任链；代码中**无任何跳过证书校验或信任自签证书的后门**。关闭 TLS 需显式确认弹窗警示明文传输风险。
3. **只读工程与 XML 防护**：`EmbeddedProjectScan` 限制文件数（12,000）与配置字节（4 MiB），跳过符号链接防止目录逃逸，解析 `.uvprojx`/`.cproject` 时关闭 `shouldResolveExternalEntities` 并显式拒绝 `<!DOCTYPE` / `<!ENTITY`（防御 XXE）。不执行任何外部脚本、Makefile、编译器或烧录器。
4. **指令安全与互锁**：
   - 所有连接、串口打开、高危写入、MQTT Retain 清除与自动化启动均需人工确认；断线绝不自动重连或重发在途指令。
   - 新增 `CommandSafetyGuard`：针对非虚拟设备检测高危关键词（`UNLOCK`/`ERASE`/`FLASH_WRITE`/`FORMAT`/`FACTORY_RESET` 等），要求二次确认后方可启动。
   - 广播 UDP、开启 Retain 或多 Filter/通配符 MQTT 连接禁止运行自动化断言。
   - 第三方私有协议（SmartLock、STM32F407 Studio、STM32F401-UI）严禁虚构指令或 API。
5. **输出安全**：HTML 报告执行完整 HTML 转义（防 XSS）；CSV 导出对 `=+-@` 开头字段加单引号前缀（防 CSV 公式注入）；日志/报告/嵌入式工程目录采用 `0700` 权限，文件采用 `0600` 原子写入。
6. **发布签名说明**：本机 RC1 构建使用本地 ad-hoc 签名（`codesign --sign -`），**未经 Apple Developer ID 签名及 Apple 公证（Notarization）**；正式分发前需替换有效 Developer ID 证书并完成公证。
