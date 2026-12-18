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
}

private struct BridgeDashboard: View {
    @ObservedObject var manager: PeripheralManager
    @ObservedObject var health: HealthSyncManager
    @Binding var showRepair: Bool
    @State private var phoneBattery = "Unavailable"
    @State private var enabledMonitoring = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            let state = BridgeState.current(bluetooth: manager.bluetoothState, subscribed: manager.isWatchSubscribed,
                                            signal: manager.lastBridgeSignal, now: clock.date)
            VStack(alignment: .leading, spacing: 14) {
                NavigationLink { WatchManagementView(manager: manager) } label: {
                    Label(manager.directory.selected?.title ?? "Manage watches", systemImage: "applewatch")
                }
                if let notice = manager.watchNotice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                Label(state.rawValue, systemImage: state == .connected ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                    .font(.headline).foregroundStyle(state == .connected ? Color.green : Color.primary)
                if let signal = manager.lastBridgeSignal {
                    Text("Last signal \(signal, style: .relative) ago").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                LabeledContent("iPhone", value: phoneBattery)
                LabeledContent(state == .connected ? "Watch" : "Last watch reading") {
                    if let level = health.lastBatteryPercent, let date = health.lastBatteryDate {
                        VStack(alignment: .trailing) {
                            Text("\(level)%")
                            Text("\(date, style: .relative) ago").font(.caption)
                            if clock.date.timeIntervalSince(date) > 1800 { Text("Stale").font(.caption).foregroundStyle(.orange) }
                        }
                    } else { Text("Waiting for reading") }
                }
                if let saved = health.lastSync {
                    LabeledContent("Last Health save") { Text("\(saved, style: .relative) ago") }
                }
                if state == .denied {
                    Link("Open app settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                } else if state == .off {
                    Text("Turn on Bluetooth in iPhone Settings.").font(.subheadline)
                } else if state != .connected {
                    Text("Keep the devices nearby. On your watch, open WearBridge and tap Reconnect.").font(.subheadline)
                    Button("Repair connection") {
                        manager.history.record(.repair)
                        manager.refreshConnectedWatches()
                        showRepair = true
                    }.buttonStyle(.borderedProminent).disabled(manager.bluetoothState != .poweredOn)
                }
                NavigationLink { ConnectionHistoryView(history: manager.history) } label: {
                    Label("Connection history", systemImage: "clock.arrow.circlepath")
                }
            }.padding().background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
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
    }

    private func readBattery() {
        let phone = UIDevice.current
        guard phone.batteryLevel >= 0 else { phoneBattery = "Unavailable"; return }
        let suffix = phone.batteryState == .charging ? " · Charging" : phone.batteryState == .full ? " · Full" : ""
        phoneBattery = "\(Int((phone.batteryLevel * 100).rounded()))%\(suffix)"
    }
}

struct StatusView: View {
    @EnvironmentObject var viewModel: BLEViewModel
    @Environment(\.scenePhase) private var scene
    let selected: Bool
    @State private var showFeatureSheet = false
    @State private var showAddWatch = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {

                    BridgeDashboard(manager: viewModel.peripheralManager,
                                    health: viewModel.peripheralManager.healthSyncManager, showRepair: $showAddWatch)
                        .padding(.horizontal)
                        .padding(.top, 8)

                    Button(viewModel.showingStatus ? "End Live Activity" : "Start Live Activity") {
                        Task { await viewModel.toggleLiveStatus() }
                    }.buttonStyle(.bordered)
                    if let error = viewModel.liveStatusError {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }

                    DisclosureGroup("About WearBridge") {
                    VStack(alignment: .leading, spacing: 0) {
                        // Illustration
                        ZStack {
                            // Gradient background
                            LinearGradient(
                                colors: [
                                    Color(red: 0.93, green: 0.96, blue: 0.98),
                                    Color(red: 0.85, green: 0.92, blue: 0.97)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )

                            // Watch + phone illustration
                            HStack(spacing: -10) {
                                // Phone
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color.white)
                                        .frame(width: 60, height: 100)
                                        .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                                    VStack(spacing: 4) {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color(red: 0.85, green: 0.88, blue: 0.92))
                                            .frame(width: 36, height: 6)
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color(red: 0.85, green: 0.88, blue: 0.92))
                                            .frame(width: 36, height: 6)
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color.blue.opacity(0.3))
                                            .frame(width: 36, height: 6)
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color(red: 0.85, green: 0.88, blue: 0.92))
                                            .frame(width: 36, height: 6)
                                    }
                                }
                                .rotationEffect(.degrees(-8))

                                // Arrow
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.blue.opacity(0.5))
                                    .padding(.horizontal, 14)

                                // Watch
                                ZStack {
                                    Circle()
                                        .fill(Color.black)
                                        .frame(width: 80, height: 80)
                                        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                                    Circle()
                                        .fill(
                                            LinearGradient(
                                                colors: [Color(red: 0.15, green: 0.15, blue: 0.2), Color(red: 0.08, green: 0.08, blue: 0.12)],
                                                startPoint: .top, endPoint: .bottom
                                            )
                                        )
                                        .frame(width: 72, height: 72)
                                    // Watch face content
                                    VStack(spacing: 3) {
                                        Image(systemName: "bell.badge.fill")
                                            .font(.system(size: 16))
                                            .foregroundColor(.green)
                                        Text("WearBridge")
                                            .font(.system(size: 6, weight: .medium))
                                            .foregroundColor(.white.opacity(0.7))
                                    }
                                    // Watch band hints
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color(red: 0.25, green: 0.25, blue: 0.3))
                                        .frame(width: 24, height: 14)
                                        .offset(y: -44)
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color(red: 0.25, green: 0.25, blue: 0.3))
                                        .frame(width: 24, height: 14)
                                        .offset(y: 44)
                                }
                                .rotationEffect(.degrees(8))
                            }
                        }
                        .frame(height: 180)
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 14, bottomLeadingRadius: 0,
                                bottomTrailingRadius: 0, topTrailingRadius: 14
                            )
                        )

                        // Title + subtitle + trust points + button
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Your iPhone, on your wrist")
                                .font(.title3)
                                .fontWeight(.bold)
                                .foregroundColor(.primary)

                            Text("Never miss a call, message, or alert while your phone is across the room. WearBridge mirrors your iPhone notifications to your Wear OS watch in real time — directly over Bluetooth, with nothing leaving your devices.")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .lineSpacing(3)

                            // Trust points
                            VStack(alignment: .leading, spacing: 6) {
                                trustPoint(icon: "lock.shield", text: "End-to-end local — no servers, no cloud")
                                trustPoint(icon: "bolt", text: "Direct Bluetooth connection")
                                trustPoint(icon: "apps.iphone", text: "75+ apps with native icons")
                            }
                            .padding(.top, 2)

                            Button { showFeatureSheet = true } label: {
                                HStack {
                                    Text("See what's supported")
                                        .font(.subheadline)
                                        .fontWeight(.semibold)
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                }
                                .foregroundColor(.blue)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.blue.opacity(0.1))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(16)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(
                            UnevenRoundedRectangle(
                                topLeadingRadius: 0, bottomLeadingRadius: 14,
                                bottomTrailingRadius: 14, topTrailingRadius: 0
                            )
                        )
                    }
                    .padding(.horizontal)

                    }.padding(.horizontal)

                    // Your Watches
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Bluetooth devices")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)
                            .padding(.horizontal)

                        VStack(spacing: 10) {
                            if viewModel.peripheralManager.discoveredWatches.isEmpty {
                                HStack(spacing: 12) {
                                    if viewModel.peripheralManager.bluetoothState == .poweredOn {
                                        ProgressView()
                                            .frame(width: 40, height: 40)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Scanning for watches")
                                                .font(.body)
                                            Text("Bonded watches will appear here automatically")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    } else {
                                        Image(systemName: "applewatch.slash")
                                            .font(.title3)
                                            .foregroundColor(.secondary)
                                            .frame(width: 40)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("No watches detected")
                                                .font(.body)
                                            Text("Turn on Bluetooth to connect")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(16)
                                .background(Color(.secondarySystemGroupedBackground))
                                .cornerRadius(12)
                            } else {
                                ForEach(Array(viewModel.peripheralManager.discoveredWatches.enumerated()), id: \.element.id) { index, watch in
                                    let isActive = watch.isConnected
                                    Button {
                                        showBluetoothSettings()
                                    } label: {
                                        HStack(spacing: 14) {
                                            // Watch thumbnail
                                            watchThumbnail(name: watch.name, isActive: isActive)

                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(watch.name)
                                                    .font(.body)
                                                    .fontWeight(.medium)
                                                    .foregroundColor(.primary)
                                                Text(isActive ? "Connected to iOS" : "Previously seen · offline")
                                                    .font(.caption)
                                                    .foregroundColor(isActive ? .green : .secondary)
                                            }

                                            Spacer()

                                            if isActive {
                                                Circle()
                                                    .fill(Color.green)
                                                    .frame(width: 8, height: 8)
                                            }

                                            Image(systemName: "chevron.right")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        .padding(14)
                                        .background(isActive ? Color.green.opacity(0.06) : Color(.secondarySystemGroupedBackground))
                                        .cornerRadius(12)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12)
                                                .stroke(isActive ? Color.green.opacity(0.2) : Color.clear, lineWidth: 1)
                                        )
                                    }
                                }
                            }
                        }
                        .padding(.horizontal)

                        // Add New Watch button
                        Button { showAddWatch = true } label: {
                            HStack {
                                Spacer()
                                Label("Add New Watch", systemImage: "plus")
                                    .font(.body)
                                    .fontWeight(.medium)
                                Spacer()
                            }
                            .padding(.vertical, 14)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                        }
                        .padding(.horizontal)
                    }

                    Spacer(minLength: 20)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("WearBridge")
            .task(id: discoveryEnabled) {
                // Only this visible list needs CoreBluetooth's connected-device
                // lookup. SwiftUI cancels the task on navigation or scene loss.
                guard discoveryEnabled else { return }
                while !Task.isCancelled {
                    viewModel.peripheralManager.refreshConnectedWatches()
                    do { try await Task.sleep(for: .seconds(10), tolerance: .seconds(1)) }
                    catch { return }
                }
            }
            .sheet(isPresented: $showFeatureSheet) {
                FeatureDetailSheet()
            }
            .fullScreenCover(isPresented: $showAddWatch) {
                AddWatchView(viewModel: viewModel)
            }
        }
    }

    private var discoveryEnabled: Bool {
        selected && scene == .active && !showAddWatch && !showFeatureSheet && viewModel.peripheralManager.discoveryReady
    }

    // MARK: - Watch Thumbnail

    private func watchThumbnail(name: String, isActive: Bool) -> some View {
        let isPixel = name.localizedCaseInsensitiveContains("pixel")
        let isSamsung = name.localizedCaseInsensitiveContains("galaxy") || name.localizedCaseInsensitiveContains("samsung")
        let brandColor: Color = isPixel ? .blue : isSamsung ? .purple : .gray
        let brandLetter = isPixel ? "G" : isSamsung ? "S" : "W"

        return ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(isActive ? brandColor.opacity(0.15) : Color(.tertiarySystemGroupedBackground))
                .frame(width: 48, height: 48)

            Image(systemName: "applewatch")
                .font(.system(size: 22))
                .foregroundColor(isActive ? brandColor : .secondary)

            // Brand badge
            Text(brandLetter)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)
                .background(brandColor)
                .clipShape(Circle())
                .offset(x: 14, y: -14)
        }
        .frame(width: 48, height: 48)
    }

    // MARK: - Trust Point

    private func trustPoint(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(.green)
                .frame(width: 16)
            Text(text)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Feature Chip

    private func featureChip(icon: String, color: Color, label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.body)
                .foregroundColor(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.12))
                .cornerRadius(10)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Helpers

    private func showBluetoothSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Feature Detail Sheet

struct FeatureDetailSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {

                    // Features
                    VStack(alignment: .leading, spacing: 16) {
                        featureDetail(icon: "phone.arrow.down.left", color: .green, title: "Phone Calls",
                                      description: "Full-screen incoming call overlay with answer, decline, and quick reply. Works with regular calls, WhatsApp, and FaceTime.")
                        featureDetail(icon: "bell.badge", color: .blue, title: "Notifications",
                                      description: "Real-time notification mirroring with 75+ app icon mappings. Messages, emails, calendar alerts, and more.")
                        featureDetail(icon: "text.bubble", color: .purple, title: "Quick Reply",
                                      description: "Edit decline messages in Call replies on your watch. Set up the reply Shortcut in iPhone Settings → Quick Reply Messages.")
                        featureDetail(icon: "arrow.triangle.2.circlepath", color: .orange, title: "Auto Reconnect",
                                      description: "Stays connected with exponential backoff. Auto-starts on watch reboot.")
                        featureDetail(icon: "lock.shield", color: .mint, title: "Fully Local",
                                      description: "No cloud, no server, no account. Direct Bluetooth Low Energy only. Your data never leaves your devices.")
                        featureDetail(icon: "waveform", color: .pink, title: "Haptic Feedback",
                                      description: "Category-aware vibration patterns. Gentle tap for messages, double-tap for calls.")
                    }
                    .padding(.horizontal)

                    // Supported Devices
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Supported Devices")
                            .font(.headline)
                            .padding(.horizontal)

                        VStack(spacing: 0) {
                            deviceRow("Google Pixel Watch 2", verified: true)
                            Divider().padding(.leading, 16)
                            deviceRow("Google Pixel Watch 3", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("Samsung Galaxy Watch 4 / 4 Classic", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("Samsung Galaxy Watch 5 / 5 Pro", verified: true)
                            Divider().padding(.leading, 16)
                            deviceRow("Samsung Galaxy Watch 6 / 6 Classic", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("Samsung Galaxy Watch 7 / Ultra", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("OnePlus Watch 2", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("TicWatch Pro 3 / 5", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("Fossil Gen 6", verified: false)
                            Divider().padding(.leading, 16)
                            deviceRow("Montblanc Summit 3", verified: false)
                        }
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(12)
                        .padding(.horizontal)

                        Text("Any Wear OS 3+ watch should work. More devices verified based on community testing and feedback.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 20)
                    }

                    Spacer(minLength: 20)
                }
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("WearBridge")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func featureDetail(icon: String, color: Color, title: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body)
                .foregroundColor(color)
                .frame(width: 36, height: 36)
                .background(color.opacity(0.12))
                .cornerRadius(10)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                    .fontWeight(.medium)
                Text(description)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func deviceRow(_ name: String, verified: Bool) -> some View {
        HStack {
            Text(name)
                .font(.body)
            Spacer()
            if verified {
                Text("Verified")
                    .font(.caption)
                    .foregroundColor(.green)
            } else {
                Text("Compatible")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}
