import SwiftUI

struct ContentView: View {
    @EnvironmentObject var viewModel: BLEViewModel
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            StatusView()
                .tabItem {
                    Label("System", systemImage: "antenna.radiowaves.left.and.right")
                }.tag(0)

            ToolsView(tools: viewModel.peripheralManager.tools)
                .tabItem { Label("Tools", systemImage: "camera") }.tag(1)

            SettingsView()
                .tabItem {
                    Label("Settings", systemImage: "gearshape")
                }.tag(2)
        }.onOpenURL { url in
            // Deep links only navigate. Ringing and photography require user intent.
            if url.scheme == "wearbridge", url.host == "tools" { tab = 1 }
        }
    }
}
