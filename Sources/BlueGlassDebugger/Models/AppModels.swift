import SwiftUI

enum MainTab: String, Codable, Identifiable, CaseIterable {
  var id: Self { self }
  case devices = "设备连接"
  case chat = "对话模式"
  case buttons = "按钮控制"
  case projects = "专业调试"
  case settings = "设置"
  case gatt = "GATT 浏览器"
  case workspace = "多设备工作台"
  case automation = "自动化测试"
  case universal = "通用通信"
  case analysis = "数据分析"
  case embedded = "STM32 工程"
}
enum AppAppearanceMode: String, Codable, Identifiable, CaseIterable {
  var id: Self { self }
  case system = "跟随系统"
  case light = "浅色"
  case dark = "深色"
}
enum CommTransMode: String, Codable, Identifiable, CaseIterable {
  var id: Self { self }
  case sendAlways = "定时发送"
  case sendOnControl = "操作时发送"
  case receiveOnly = "仅接收"
}
enum ControlWidgetType: String, Codable, Identifiable, CaseIterable {
  var id: Self { self }
  case button = "按钮"
  case toggleSwitch = "开关"
  case joystick = "摇杆"
  case slider = "滑动条"
  case stepper = "微调"
  case editableText = "输入框"
  case textDisplay = "文本"
  case energyBar = "能量槽"
  case ytWave = "波形Y-T"
  case yxWave = "轨迹Y-X"
}
enum PacketDirection: String, Codable, Identifiable, CaseIterable {
  var id: Self { self }
  case tx = "发送"
  case rx = "接收"
}
extension PacketDirection { var title: String { rawValue } }
extension MainTab {
  enum SidebarGroup: String, CaseIterable, Identifiable {
    case connect = "通信与设备"
    case debug = "调试与分析"
    case embedded = "嵌入式开发"
    case system = "系统"
    var id: Self { self }
  }
  var sidebarGroup: SidebarGroup {
    switch self {
    case .devices, .chat, .buttons, .workspace, .universal: return .connect
    case .projects, .gatt, .analysis, .automation: return .debug
    case .embedded: return .embedded
    case .settings: return .system
    }
  }
  var icon: String {
    switch self {
    case .devices: return "antenna.radiowaves.left.and.right"
    case .chat: return "bubble.left.and.bubble.right"
    case .buttons: return "gamecontroller"
    case .projects: return "waveform.path.ecg"
    case .settings: return "gearshape"
    case .gatt: return "point.3.connected.trianglepath.dotted"
    case .workspace: return "rectangle.split.2x1"
    case .automation: return "checklist"
    case .universal: return "network"
    case .analysis: return "waveform"
    case .embedded: return "cpu"
    }
  }
}
extension ControlWidgetType {
  var icon: String {
    switch self {
    case .button: return "hand.tap"
    case .toggleSwitch: return "switch.2"
    case .joystick: return "gamecontroller"
    case .slider: return "slider.horizontal.3"
    case .stepper: return "plusminus"
    case .editableText: return "pencil"
    case .textDisplay: return "textformat"
    case .energyBar: return "battery.75"
    case .ytWave: return "waveform.path.ecg"
    case .yxWave: return "chart.xyaxis.line"
    }
  }
  var defaultSize: CGSize {
    switch self {
    case .joystick: return CGSize(width: 230, height: 250)
    case .ytWave, .yxWave: return CGSize(width: 350, height: 220)
    default: return CGSize(width: 240, height: 110)
    }
  }
}
enum Transport: String {
  case virtualSim = "模拟"
  case classicSPP = "SPP"
  case ble = "BLE"
  case serial = "USB Serial"
  case tcp = "TCP"
  case udp = "UDP"
  case mqtt = "MQTT"
  var isUniversal: Bool { self == .serial || self == .tcp || self == .udp || self == .mqtt }
  var badgeColor: Color { self == .ble ? .blue : self == .virtualSim ? .purple : .teal }
}
struct DiscoveredBluetoothDevice: Identifiable, Equatable {
  var id: String
  var name: String
  var address: String
  var rssi: Int
  var transport: Transport
  var isPaired: Bool
  var isConnected = false
}
struct AppSettings: Codable, Equatable {
  var appearanceMode = AppAppearanceMode.system
  var autoScrollMessages: Bool?
  var autoScanOnLaunch = true
  var autoConnectLastDevice = false
  var filterDevicesEnabled = false
  var filterKeywords = ""
  var appendCRLF = false
  var lastConnectedDeviceId: String?
  var defaultRxEncoding = DataTextEncoding.utf8
  var defaultTxEncoding = DataTextEncoding.utf8
  var keywordTokens: [String] {
    filterKeywords.split(whereSeparator: { $0.isWhitespace }).map(String.init)
  }
}
struct ChatLogEntry: Identifiable {
  var id = UUID()
  var timestamp: Date
  var isOutgoing: Bool
  var rawData: Data
  var deviceID: String = ""
  var deviceName: String = ""
  var delivery: String = ""
}
protocol Tinted { var accentHex: String { get } }
extension Tinted {
  var accentColor: Color {
    let c =
      Int(accentHex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x0A84FF
    return Color(
      red: Double(c >> 16 & 255) / 255, green: Double(c >> 8 & 255) / 255,
      blue: Double(c & 255) / 255)
  }
}
struct QuickControlButton: Identifiable, Codable, Tinted, Hashable {
  var id = UUID()
  var title: String
  var pressPayload = ""
  var releasePayload = ""
  var isHex = false
  var accentHex = "#0A84FF"
}
struct VariableLink: Hashable, Codable { var direction: PacketDirection, variableId: UUID }
struct ControlWidgetModel: Identifiable, Codable, Tinted, Hashable {
  var id = UUID()
  var type: ControlWidgetType
  var title: String
  var x: CGFloat
  var y: CGFloat
  var width: CGFloat
  var height: CGFloat
  var primaryLink: VariableLink?
  var secondaryLink: VariableLink?
  var minValue = 0.0
  var maxValue = 100.0
  var stepValue = 1.0
  var onValue = 1.0
  var offValue = 0.0
  var pressValue: Double? = 1
  var releaseValue: Double? = 0
  var autoCenter = true
  var maxPoints = 300
  var accentHex = "#0A84FF"
}
struct DebugProject: Identifiable, Codable {
  var id = UUID()
  var name: String
  var updatedAt = Date()
  var transMode = CommTransMode.receiveOnly
  var transPeriodMs = 100
  var repeatTimes = 0
  var controlPeriodMs = 100
  var txPacket = PacketDefinition()
  var rxPacket = PacketDefinition()
  var widgets = [ControlWidgetModel]()
}
extension MainTab {
  var subtitle: String {
    switch self {
    case .devices: return "蓝牙与模拟器"
    case .chat: return "串口收发"
    case .buttons: return "自定义指令"
    case .projects: return "数据包与波形"
    case .settings: return "外观、资源与诊断"
    case .gatt: return "GATT 与广播诊断"
    case .workspace: return "多设备终端"
    case .automation: return "自动化测试"
    case .universal: return "串口与网络"
    case .analysis: return "波形、FFT 与协议分析"
    case .embedded: return "STM32F401/F407 工程与仿真"
    }
  }
}
