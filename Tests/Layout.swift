import SwiftUI
import AppKit

@main
struct OfflineLayout {
    @MainActor static func main() {
        _ = NSApplication.shared
        let state = AppState()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        state.bluetoothStatusText = "蓝牙已就绪"
        state.isBluetoothReady = true
        state.quickButtons = [QuickControlButton(title:"前进",pressPayload:"F",releasePayload:"S")]
        let devices = (1...93).map { n in
            DiscoveredBluetoothDevice(id: UUID().uuidString, name: n == 1 ? "STM32F401 · 智能门锁串口调试模块 · " + String(repeating: "LONG-BLE-NAME-", count: 9) : "STM32 蓝牙模块 \(n)", address: "00:11:22:33:44:55", rssi: -40 - n % 55, transport: n % 2 == 1 ? .ble : .classicSPP, isPaired: n % 2 == 0)
        }
        state.devices += devices
        for tab in MainTab.allCases {
            state.selectedTab = tab
            for dark in [false,true] {
                state.settings.appearanceMode = dark ? .dark : .light
                let size = NSSize(width:dark ? 1040 : 1280,height:dark ? 640 : 800)
                let host = NSHostingView(rootView:MainShellView().environmentObject(state)
                    .frame(width:size.width,height:size.height))
                let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.resizable],backing:.buffered,defer:false)
                window.contentView = host
                window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until:Date().addingTimeInterval(0.18))
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) else {fatalError()}
                host.cacheDisplay(in: host.bounds,to:bitmap)
                try! bitmap.representation(using:.png,properties:[:])!.write(to: URL(fileURLWithPath:"\(tab)-\(dark).png"))
                print(tab,dark,host.bounds)
                window.contentView = nil
            }
        }
    }
}
