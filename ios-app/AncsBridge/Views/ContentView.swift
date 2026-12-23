import SwiftUI

enum BridgeDestination: String {
    case home, tools, camera, find, watches

    init?(url: URL) {
        guard let host = url.host, url.absoluteString == "wearbridge://\(host)" else { return nil }
        self.init(rawValue: host)
    }
}

struct ContentView: View {
    @EnvironmentObject var viewModel: BLEViewModel
    private enum SectionTab { case home, health, tools, settings }
    @State private var tab = SectionTab.home
    @State private var watches = false
    @ObservedObject private var launch = BridgeLaunch.shared
    @State private var toolsFocus: BridgeDestination = .tools
    @State private var navigationRequest = UUID()

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house", value: SectionTab.home) {
                StatusView(selected: tab == .home)
            }
            Tab("Health", systemImage: "heart", value: SectionTab.health) {
                HealthDashboard(directory: viewModel.peripheralManager.directory,
                                health: viewModel.peripheralManager.healthSyncManager, selected: tab == .health)
            }
            Tab("Tools", systemImage: "wrench.and.screwdriver", value: SectionTab.tools) {
                ToolsView(tools: viewModel.peripheralManager.tools, focus: toolsFocus, navigationRequest: navigationRequest)
            }
            Tab("Settings", systemImage: "gearshape", value: SectionTab.settings) { SettingsView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .background(CoachSelection(directory: viewModel.peripheralManager.directory))
        .tabViewBottomAccessory {
            WatchAccessory(manager: viewModel.peripheralManager, health: viewModel.peripheralManager.healthSyncManager) {
                watches = true
            }
        }
        .sheet(isPresented: $watches) {
            NavigationStack {
                WatchManagementView(manager: viewModel.peripheralManager)
                    .toolbar { Button("Done") { watches = false } }
            }
        }
        .onOpenURL { if let destination = BridgeDestination(url: $0) { navigate(destination) } }
        .onChange(of: launch.pending, initial: true) { _, target in
            guard let target else { return }
            launch.pending = nil
            navigate(target == .camera ? .camera : .find)
        }
    }

    private func navigate(_ destination: BridgeDestination) {
        watches = destination == .watches
        switch destination {
        case .home: tab = .home
        case .watches: break
        default:
            toolsFocus = destination
            navigationRequest = UUID()
            tab = .tools
        }
    }
}

private struct CoachSelection: View {
    @ObservedObject var directory: WatchDirectory
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Color.clear
            .onChange(of: directory.selected?.nonce, initial: true) { _, nonce in
                CoachReminders.refresh(nonce: nonce)
            }
            .onChange(of: phase) { _, next in
                if next == .active { CoachReminders.refresh(nonce: directory.selected?.nonce) }
            }
    }
}

private struct WatchAccessory: View {
    @ObservedObject var manager: PeripheralManager
    @ObservedObject var health: HealthSyncManager
    let open: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { tick in
            Button(action: open) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Label("Watches", systemImage: "clock")
                        if let value = health.lastBatteryPercent, let date = health.lastBatteryDate,
                           (0..<1800).contains(tick.date.timeIntervalSince(date)) {
                            Text("\(value)%").monospacedDigit()
                        }
                        if let saved = health.lastSync {
                            Text("Saved \(saved, style: .relative) ago").foregroundStyle(.secondary)
                        }
                    }.fixedSize()
                    Image(systemName: "clock").accessibilityLabel("Watches")
                }.frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.plain)
        }
    }
}
