import SwiftUI
import AppIntents

struct WearBridgeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenBridgeTool(.find), phrases: ["Find my watch with \(.applicationName)"],
                    shortTitle: "Open Find Watch", systemImageName: "bell")
        AppShortcut(intent: OpenBridgeTool(.camera), phrases: ["Open \(.applicationName) camera"],
                    shortTitle: "Open Camera Controls", systemImageName: "camera")
    }
}

@main
struct AncsBridgeApp: App {
    @StateObject private var bleViewModel = BLEViewModel()

    init() {
        // Before any scene: a tap on a quick reply notification may be what launches the app.
        QuickReplyLauncher.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(bleViewModel)
                .task { QuickReplyLauncher.shared.requestAuthorization() }
        }
    }
}
