import SwiftUI
import Foundation

@main
struct BlueGlassDebuggerApp: App {
    @StateObject private var appState = AppState()

    init() {
        #if !UI_TEST
        Self.installCrashBreadcrumbHandler()
        #endif
    }

    var body: some Scene {
        Window("蓝牙调试器", id: "main") {
            MainShellView()
                .environmentObject(appState)
                .frame(minWidth: 1040, minHeight: 640)
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            CommandMenu("工作台") {
                Button("指令面板") {
                    appState.workspacePalettePending = true
                    NotificationCenter.default.post(name: .workspacePalette, object: nil)
                    if appState.workspacePalettePending { appState.selectedTab = .workspace }
                }
                .keyboardShortcut(KeyEquivalent(Character(WorkspaceShortcut.sanitized(appState.workspace.shortcut))), modifiers: .command)
            }
            CommandMenu("导航") {
                ForEach(MainTab.allCases) { tab in
                    if let key = tab.shortcutKey {
                        Button(tab.rawValue) { appState.selectedTab = tab }
                            .keyboardShortcut(key, modifiers: .command)
                    } else {
                        Button(tab.rawValue) { appState.selectedTab = tab }
                    }
                }
            }
        }

        Window("独立调试工作台", id: "workspace") {
            WorkspaceView()
                .environmentObject(appState)
                .frame(minWidth: 800, minHeight: 500)
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 1120, height: 720)
        .windowToolbarStyle(.unified)

        Window("独立数据分析", id: "analysis") {
            AnalysisView()
                .environmentObject(appState)
                .frame(minWidth: 860, minHeight: 560)
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 1220, height: 760)
        .windowToolbarStyle(.unified)

        Window("独立 STM32 工程", id: "embedded") {
            EmbeddedView()
                .environmentObject(appState)
                .frame(minWidth: 900, minHeight: 580)
                .preferredColorScheme(preferredScheme)
        }
        .defaultSize(width: 1220, height: 760)
        .windowToolbarStyle(.unified)
    }

    private var preferredScheme: ColorScheme? {
        appState.settings.appearanceMode == .system ? nil : (appState.settings.appearanceMode == .dark ? .dark : .light)
    }

    private static func installCrashBreadcrumbHandler() {
        NSSetUncaughtExceptionHandler { exception in
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            if let dir = appSupport?.appendingPathComponent("BlueGlassDebugger/Diagnostics", isDirectory: true) {
                let diag = AppDiagnostics(folder: dir)
                let summary = """
                Timestamp: \(ISO8601DateFormatter().string(from: Date()))
                Exception: \(exception.name.rawValue)
                Reason: \(exception.reason ?? "unknown")
                Stack:
                \(exception.callStackSymbols.prefix(24).joined(separator: "\n"))
                """
                diag.writeCrashBreadcrumb(summary)
            }
        }
    }
}

private extension MainTab {
    var shortcutKey: KeyEquivalent? {
        switch self {
        case .devices: return "1"
        case .chat: return "2"
        case .buttons: return "3"
        case .projects: return "4"
        case .settings: return ","
        case .gatt: return "6"
        case .workspace: return "7"
        case .automation: return "8"
        case .universal: return "9"
        case .analysis: return "0"
        case .embedded: return "5"
        }
    }
}
