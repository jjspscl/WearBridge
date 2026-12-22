import SwiftUI
import CoreBluetooth

enum BridgeState: String {
    case offline = "Watch offline"
    case waiting = "Waiting for watch handshake"
    case connected = "Bridge connected"
    case stale = "Watch signal overdue"
    case off = "Bluetooth off"
    case denied = "Allow Bluetooth in Settings"
    case unavailable = "Bluetooth unavailable"

    static func current(bluetooth: CBManagerState, subscribed: Bool, signal: Date?, now: Date) -> Self {
        switch bluetooth {
        case .poweredOff: return .off
        case .unauthorized: return .denied
        case .poweredOn:
            guard subscribed else { return .offline }
            guard let signal else { return .waiting }
            return now.timeIntervalSince(signal) > 360 ? .stale : .connected
        default: return .unavailable
        }
    }

    var symbol: String {
        switch self {
        case .connected: return "checkmark.circle.fill"
        case .stale, .waiting: return "exclamationmark.circle"
        case .off, .denied, .unavailable: return "bolt.slash"
        case .offline: return "applewatch.slash"
        }
    }
}

/// Home: selected watch, connection freshness, both batteries and quick actions.
/// Camera and Find only navigate (wearbridge:// links); they never start capture or ringing here.
struct StatusView: View {
    @EnvironmentObject var viewModel: BLEViewModel
    @Environment(\.openURL) private var openURL
    let selected: Bool
    @State private var showAddWatch = false
    @State private var phoneBattery = "Unavailable"
    @State private var enabledMonitoring = false

    var body: some View {
        NavigationStack {
            let manager = viewModel.peripheralManager
            ScrollView {
                TimelineView(.periodic(from: .now, by: 60)) { clock in
                    let state = BridgeState.current(bluetooth: manager.bluetoothState, subscribed: manager.isWatchSubscribed,
                                                    signal: manager.lastBridgeSignal, now: clock.date)
                    VStack(spacing: 16) {
                        watchCard(manager: manager, state: state, now: clock.date)
                        batteryCard(health: manager.healthSyncManager, now: clock.date)
                        actionCard(manager: manager, state: state)
                        NavigationLink { ConnectionHistoryView(history: manager.history) } label: {
                            Label("Connection history", systemImage: "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding()
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("WearBridge")
            .refreshable { readBattery() }
            .onReceive(manager.healthSyncManager.$lastBatteryDate) { _ in readBattery() }
            .onAppear {
                if !UIDevice.current.isBatteryMonitoringEnabled {
                    UIDevice.current.isBatteryMonitoringEnabled = true
                    enabledMonitoring = true
                }
                readBattery()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in readBattery() }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in readBattery() }
            .onDisappear {
                if enabledMonitoring { UIDevice.current.isBatteryMonitoringEnabled = false; enabledMonitoring = false }
            }
            .fullScreenCover(isPresented: $showAddWatch) {
                AddWatchView(viewModel: viewModel)
            }
        }
    }

    // MARK: - Cards

    private func watchCard(manager: PeripheralManager, state: BridgeState, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(manager.directory.selected?.title ?? "No watch selected", systemImage: "applewatch")
                .font(.title3.bold())
            Label(state.rawValue, systemImage: state.symbol)
                .font(.headline)
                .foregroundStyle(state == .connected ? Color.green : Color.primary)
            if let signal = manager.lastBridgeSignal {
                Text("Last signal \(signal, style: .relative) ago")
                    .font(.caption).foregroundStyle(.secondary)
                if state == .stale {
                    Text("Signal is overdue. Values below may be out of date.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if state == .denied {
                Link("Open app settings", destination: URL(string: UIApplication.openSettingsURLString)!)
            } else if state == .off {
                Text("Turn on Bluetooth in iPhone Settings.").font(.subheadline)
            } else if state != .connected && manager.directory.selected != nil {
                Text("Keep the devices nearby. On your watch, open WearBridge and tap Reconnect.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .sensoryFeedback(.selection, trigger: state == .connected)
    }

    private func batteryCard(health: HealthSyncManager, now: Date) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("iPhone", systemImage: "iphone").font(.subheadline)
                Text(phoneBattery).font(.title3.bold())
                if UIDevice.current.batteryLevel >= 0 {
                    ProgressView(value: UIDevice.current.batteryLevel).accessibilityHidden(true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Label("Watch", systemImage: "applewatch").font(.subheadline)
                if let level = health.lastBatteryPercent, let date = health.lastBatteryDate {
                    Text("\(level)%").font(.title3.bold())
                        .contentTransition(.numericText())
                    ProgressView(value: Double(level), total: 100).tint(.teal).accessibilityHidden(true)
                    Text("\(date, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                    if now.timeIntervalSince(date) > 1800 {
                        Label("Stale reading", systemImage: "clock.badge.exclamationmark")
                            .font(.caption).foregroundStyle(.orange)
                    }
                } else {
                    Text("Waiting for reading").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private func actionCard(manager: PeripheralManager, state: BridgeState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { openURL(URL(string: "wearbridge://camera")!) } label: {
                    Label("Camera", systemImage: "camera").frame(maxWidth: .infinity)
                }
                Button { openURL(URL(string: "wearbridge://find")!) } label: {
                    Label("Find watch", systemImage: "applewatch.radiowaves.left.and.right").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            if state != .connected {
                Text("Camera and Find need a connected watch. Tools will show what is missing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                NavigationLink { WatchManagementView(manager: manager) } label: {
                    Label("Manage watches", systemImage: "list.bullet").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                if state != .connected && manager.directory.selected != nil {
                    Button {
                        manager.history.record(.repair)
                        showAddWatch = true
                    } label: {
                        Label("Repair", systemImage: "wrench.and.screwdriver").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(manager.bluetoothState != .poweredOn)
                }
            }
            if manager.directory.selected == nil || state != .connected {
                Button("Pair a new watch") { showAddWatch = true }
                    .frame(maxWidth: .infinity)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func readBattery() {
        let phone = UIDevice.current
        guard phone.batteryLevel >= 0 else { phoneBattery = "Unavailable"; return }
        let suffix = phone.batteryState == .charging ? " · Charging" : phone.batteryState == .full ? " · Full" : ""
        phoneBattery = "\(Int((phone.batteryLevel * 100).rounded()))%\(suffix)"
    }
}
