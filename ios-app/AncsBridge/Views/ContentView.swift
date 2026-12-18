import SwiftUI

enum BridgeDestination: String {
    case home, tools, camera, find

    init?(url: URL) {
        guard let host = url.host, url.absoluteString == "wearbridge://\(host)" else { return nil }
        self.init(rawValue: host)
    }
}

struct ContentView: View {
    @EnvironmentObject var viewModel: BLEViewModel
    @State private var tab = 0
    @State private var toolsFocus: BridgeDestination = .tools
    @State private var navigationRequest = UUID()

    var body: some View {
        TabView(selection: $tab) {
            StatusView(selected: tab == 0)
                .tabItem {
                    Label("Home", systemImage: "house")
                }.tag(0)

            HealthDashboard(directory: viewModel.peripheralManager.directory,
                            health: viewModel.peripheralManager.healthSyncManager, selected: tab == 3)
                .tabItem { Label("Health", systemImage: "heart") }.tag(3)

            ToolsView(tools: viewModel.peripheralManager.tools, focus: toolsFocus, navigationRequest: navigationRequest)
                .tabItem { Label("Tools", systemImage: "camera") }.tag(1)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }.tag(2)
        }.onOpenURL { url in
            // Deep links only navigate. Ringing and photography require user intent.
            guard let destination = BridgeDestination(url: url) else { return }
            if destination == .home { tab = 0 }
            else {
                toolsFocus = destination
                navigationRequest = UUID()
                tab = 1
            }
        }
    }
}
