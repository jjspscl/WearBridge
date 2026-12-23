import SwiftUI
import AVFoundation
import Photos
import CoreBluetooth
import UserNotifications

struct SettingsView: View {
    @EnvironmentObject var viewModel: BLEViewModel

    var body: some View {
        NavigationStack {
            List {
                Section("Watch alerts") {
                    Toggle("Disconnected for a minute", isOn: Binding(get: { viewModel.disconnectAlerts }, set: viewModel.setDisconnectAlerts))
                    Toggle("Watch battery at 20% or less", isOn: Binding(get: { viewModel.lowBatteryAlerts }, set: viewModel.setLowBatteryAlerts))
                    if let message = viewModel.alertMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                        Link("Open app settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                }
                Section("Connection") {
                    NavigationLink {
                        PermissionOverview(manager: viewModel.peripheralManager,
                                           health: viewModel.peripheralManager.healthSyncManager)
                    } label: { Label("Permissions", systemImage: "hand.raised") }
                    NavigationLink {
                        WatchManagementView(manager: viewModel.peripheralManager)
                    } label: { Label("Manage watches", systemImage: "applewatch") }
                    NavigationLink {
                        ConnectionHistoryView(history: viewModel.peripheralManager.history)
                    } label: { Label("History and diagnostics", systemImage: "clock.arrow.circlepath") }
                }
                // Features
                Section {
                    NavigationLink {
                        QuickReplySettingsView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Quick Reply Messages")
                                Text("Set up the Shortcut. Edit call replies on your watch.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "text.bubble")
                                .foregroundColor(.blue)
                        }
                    }

                    NavigationLink {
                        TriggersView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Remote Triggers")
                                Text("Launch watch apps or open links from this phone")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "appclip")
                                .foregroundColor(.orange)
                        }
                    }

                    Toggle(isOn: Binding(get: { viewModel.peripheralManager.directory.selected?.liveCalls == true }, set: { enabled in
                        viewModel.peripheralManager.directory.setLiveCalls(enabled)
                        viewModel.peripheralManager.updateCallStateObserving()
                    })) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Live Call Status")
                                Text("Share call state with the selected watch while WearBridge is running.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        } icon: {
                            Image(systemName: "phone.connection")
                                .foregroundColor(.green)
                        }
                    }
                    .disabled(viewModel.peripheralManager.directory.selected == nil)
                }

                // About
                Section {
                    NavigationLink {
                        AboutWearBridgeView()
                    } label: {
                        Label("About WearBridge", systemImage: "info.circle")
                    }
                    NavigationLink {
                        HowItWorksView()
                    } label: {
                        Label("How it Works", systemImage: "questionmark.circle")
                    }

                    HStack {
                        Text("Version")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                            .foregroundColor(.secondary)
                    }
                } header: {
                    Text("About")
                } footer: {
                    Text("WearBridge uses Apple's ANCS to forward notifications over Bluetooth. All data stays local.")
                }
            }
            .navigationTitle("Settings")
        }
    }
}

private struct PermissionOverview: View {
    @ObservedObject var manager: PeripheralManager
    @ObservedObject var health: HealthSyncManager
    @Environment(\.scenePhase) private var phase
    @State private var notifications = "Checking…"

    var body: some View {
        List {
            Section("iPhone") {
                LabeledContent("Bluetooth", value: manager.bluetoothState == .unauthorized ? "Denied" :
                    manager.bluetoothState == .poweredOn ? "On" : "Unavailable")
                LabeledContent("Notifications", value: notifications)
                LabeledContent("Camera", value: camera)
                LabeledContent("Add to Photos", value: photos)
                Link("Open app settings", destination: URL(string: UIApplication.openSettingsURLString)!)
            }
            Section("Apple Health") {
                Text(!health.isHealthKitAuthorized ? "No write access" :
                    health.deniedMetrics.isEmpty ? "All writes allowed" : "Partial write access")
                Text("Review individual permissions in Health → profile → Apps and Services → WearBridge.")
            }
            Section("Watch permissions") {
                Text("Manage camera, ringing and contact sharing in Tools. Only contacts you choose are shared for this session.")
            }
        }
        .navigationTitle("Permissions")
        .task(id: phase) {
            guard phase == .active else { return }
            health.refreshAuthorization()
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized: notifications = "Allowed"
            case .provisional, .ephemeral: notifications = "Limited"
            case .notDetermined: notifications = "Not requested"
            default: notifications = "Unavailable"
            }
        }
    }

    private var camera: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: "Allowed"
        case .notDetermined: "Not requested"
        default: "Unavailable"
        }
    }

    private var photos: String {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited: "Allowed"
        case .notDetermined: "Not requested"
        default: "Unavailable"
        }
    }
}

struct AboutWearBridgeView: View {
    var body: some View {
        List {
            Section {
                Text("Your iPhone, on your wrist").font(.title3.bold())
                Text("WearBridge mirrors your iPhone notifications to your Wear OS watch in real time, directly over Bluetooth. Nothing leaves your devices.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Features") {
                featureRow("Phone Calls", "Full-screen incoming call overlay with answer, decline and quick reply.", "phone.arrow.down.left", .green)
                featureRow("Notifications", "Real-time mirroring with 75+ app icon mappings.", "bell.badge", .blue)
                featureRow("Quick Reply", "Edit decline messages on your watch. Set up the Shortcut in Settings.", "text.bubble", .purple)
                featureRow("Auto Reconnect", "Stays connected with exponential backoff. Starts on watch reboot.", "arrow.triangle.2.circlepath", .orange)
                featureRow("Fully Local", "No cloud, no server, no account. Direct Bluetooth Low Energy only.", "lock.shield", .mint)
                featureRow("Haptic Feedback", "Category-aware vibration patterns.", "waveform", .pink)
            }
            Section {
                Text("iOS 26 or later · Wear OS 4 or later")
            } header: {
                Text("Supported devices")
            } footer: {
                Text("Feature availability depends on the watch, sensors and permissions.")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func featureRow(_ title: String, _ detail: String, _ icon: String, _ color: Color) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
    }

}

/// One list for saved, nearby and system-discovered watches. Discovery entries are never matched to saved identities.
struct WatchManagementView: View {
    @ObservedObject private var manager: PeripheralManager
    @ObservedObject private var directory: WatchDirectory
    @Environment(\.scenePhase) private var scene
    @State private var removing: WatchDirectory.Watch?
    @EnvironmentObject private var viewModel: BLEViewModel
    @State private var adding = false
    @State private var forgettingUnused = false
    @State private var switching: Candidate?
    @State private var renaming: WatchDirectory.Watch?
    @State private var nickname = ""
    @State private var removed = false
    @State private var clearLegacy = false

    private struct Candidate: Identifiable {
        let id: UUID
        let title: String
        let code: String?
    }

    private struct SavedRow: Identifiable {
        let watch: WatchDirectory.Watch
        var id: UUID { watch.id }
        let online: Bool
        let selected: Bool
    }

    init(manager: PeripheralManager) {
        self.manager = manager
        self.directory = manager.directory
    }

    private var savedRows: [SavedRow] {
        directory.watches.map { watch in
            SavedRow(watch: watch, online: manager.subscribers.contains(watch.id), selected: directory.allows(watch.id))
        }.sorted { a, b in
            if a.selected != b.selected { return a.selected }
            if a.online != b.online { return a.online }
            return a.watch.number < b.watch.number
        }
    }

    /// Subscribed centrals that have no saved slot yet. Only central identities are compared with directory identities.
    private var nearbyUnsaved: [UUID] {
        manager.subscribers.filter { id in !directory.watches.contains { $0.id == id } }
            .sorted { $0.uuidString < $1.uuidString }
    }

    private func canUse(_ id: UUID, saved: Bool) -> Bool {
        guard !directory.allows(id) else { return false }
        return saved || (manager.subscribers.contains(id) && (manager.matchCodes[id] != nil || nearbyUnsaved.count == 1))
    }

    private var unusedSaved: Set<UUID> { manager.unusedWatchIDs() }
    private var unusedDiscovered: Set<UUID> { manager.unusedDiscoveryIDs() }
    private var unusedTotal: Int { unusedDiscovered.count }

    var body: some View {
        List {
            Section {
                if savedRows.isEmpty {
                    Text("No saved watches. Pair a new watch to add one.").foregroundStyle(.secondary)
                }
                ForEach(savedRows) { row in
                    DisclosureGroup {
                        Button("Rename") { nickname = row.watch.nickname ?? ""; renaming = row.watch }
                        if canUse(row.id, saved: true) {
                            Button("Use this watch") {
                                switching = Candidate(id: row.id, title: row.watch.title, code: nil)
                            }
                        }
                        Button("Remove from WearBridge", role: .destructive) { removing = row.watch }
                    } label: { savedRowView(row) }
                        .swipeActions(edge: .leading) {
                            if canUse(row.id, saved: true) {
                                Button { switching = Candidate(id: row.id, title: row.watch.title, code: nil) } label: {
                                    Label("Use", systemImage: "checkmark.circle")
                                }.tint(.blue)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { removing = row.watch } label: {
                                Label("Remove", systemImage: "minus.circle")
                            }
                        }
                        .contextMenu {
                            if canUse(row.id, saved: true) {
                                Button { switching = Candidate(id: row.id, title: row.watch.title, code: nil) } label: {
                                    Label("Use this watch", systemImage: "checkmark.circle")
                                }
                            }
                            Button { nickname = row.watch.nickname ?? ""; renaming = row.watch } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            Button(role: .destructive) { removing = row.watch } label: {
                                Label("Remove from WearBridge", systemImage: "minus.circle")
                            }
                        }
                }
                if directory.selected == nil && !savedRows.isEmpty {
                    Text("No watch selected").foregroundStyle(.secondary)
                }
                if let notice = manager.watchNotice { Text(notice).foregroundStyle(.secondary) }
                if removed {
                    Text("Removed locally. Cleanup on the watch is unconfirmed. Forget it in iPhone Bluetooth settings to end the system pairing.")
                        .font(.footnote)
                }
            } header: { Text("Saved watches") } footer: {
                Text("Only the selected watch can use companion features. After switching, disconnect and reconnect from the watch. Swipe or long-press for actions.")
            }

            if !nearbyUnsaved.isEmpty {
                Section {
                    ForEach(nearbyUnsaved, id: \.self) { id in
                        let code = manager.matchCodes[id]
                        Button {
                            switching = Candidate(id: id, title: "new watch", code: code)
                        } label: {
                            Label(code.map { "New watch · compare code \($0)" } ?? "New watch · waiting for code",
                                  systemImage: "applewatch.radiowaves.left.and.right")
                        }
                        .disabled(!canUse(id, saved: false))
                    }
                } header: { Text("Nearby, not saved") } footer: {
                    Text("Open WearBridge on the watch and compare the code shown in Tools before using it.")
                }
            }

            if !manager.discoveredWatches.isEmpty {
                Section {
                    ForEach(manager.discoveredWatches) { found in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(found.name.isEmpty ? "Unnamed device" : found.name)
                                Text(found.isConnected ? "Connected to iPhone · not matched" : "Offline · not matched")
                                    .font(.caption).foregroundStyle(.secondary)
                                if !found.isConnected, let last = manager.discoveryLastSeen(found.id) {
                                    Text("Last seen \(last, style: .date)").font(.caption)
                                }
                            }
                        } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                            .swipeActions(edge: .trailing, allowsFullSwipe: !found.isConnected) {
                                if !found.isConnected {
                                    Button(role: .destructive) { manager.forgetDiscovered([found.id]) } label: {
                                        Label("Forget", systemImage: "trash")
                                    }
                                }
                            }
                            .contextMenu {
                                if !found.isConnected {
                                    Button(role: .destructive) { manager.forgetDiscovered([found.id]) } label: {
                                        Label("Forget offline device", systemImage: "trash")
                                    }
                                }
                            }
                    }
                } header: { Text("System Bluetooth") } footer: {
                    Text("Swipe left to forget an offline sighting. It can return on reconnect. Saved watches and Bluetooth pairing stay unchanged. To unpair, open Settings → Bluetooth → ⓘ → Forget This Device.")
                }
            }

            if unusedTotal > 0 {
                Section {
                    Button("Forget \(unusedTotal) unused watch\(unusedTotal == 1 ? "" : "es")", role: .destructive) {
                        forgettingUnused = true
                    }
                } header: { Text("Clean up") } footer: {
                    Text("Only Bluetooth sightings older than 30 days. Remove saved watches individually above.")
                }
            }

            if manager.settingsStore.hasUnassignedCaches {
                Section {
                    Button("Clear unassigned data", role: .destructive) { clearLegacy = true }
                } header: { Text("Legacy data") } footer: {
                    Text("Earlier versions stored some triggers and app lists without a watch identity. These stay separate until cleared. Recreate triggers after connecting your watch.")
                }
            }
        }
        .navigationTitle("Watches")
        .toolbar { Button("Add watch", systemImage: "plus") { adding = true } }
        .sheet(isPresented: $adding) { AddWatchView(viewModel: viewModel) }
        .task(id: scene == .active && !adding && manager.discoveryReady) {
            // Discovery runs only while this list is visible and the scene is active.
            guard scene == .active && !adding && manager.discoveryReady else { return }
            while !Task.isCancelled {
                manager.refreshConnectedWatches()
                do { try await Task.sleep(for: .seconds(10), tolerance: .seconds(1)) }
                catch { return }
            }
        }
        .alert(item: $switching) { candidate in
            Alert(title: Text("Use \(candidate.title)?"),
                  message: Text(candidate.code.map { "Check that \($0) matches the watch. This switches companion access, including health sync." } ?? "This switches companion access, including health sync. Check that this is the intended watch."),
                  primaryButton: .default(Text("Use watch")) {
                      if !directory.watches.contains(where: { $0.id == candidate.id }) {
                          guard nearbyUnsaved.contains(candidate.id), candidate.code == manager.matchCodes[candidate.id],
                                candidate.code != nil || nearbyUnsaved.count == 1 else { return }
                      }
                      manager.selectWatch(candidate.id)
                  }, secondaryButton: .cancel())
        }
        .alert("Rename watch", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Nickname", text: $nickname)
            Button("Save") { if let id = renaming?.id { directory.rename(id, to: nickname) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Up to 24 characters. The nickname stays on this iPhone.")
        }
        .confirmationDialog("Remove \(removing?.title ?? "watch") from WearBridge?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { watch in
            Button("Remove from WearBridge", role: .destructive) {
                manager.removeWatch(watch.id)
                removed = true
            }
        } message: { _ in
            Text("Removes local trust, permissions, goals, coaching plans and check-ins, triggers and app lists. Apple Health records, duplicate protection and Bluetooth pairing remain. Cleanup on the watch cannot be confirmed.")
        }
        .confirmationDialog("Forget unused watches?", isPresented: $forgettingUnused, titleVisibility: .visible) {
            Button("Forget unused watches", role: .destructive) {
                manager.forgetDiscovered(unusedDiscovered)
            }
        } message: {
            Text("Only offline entries unused for 30 days are forgotten. Health records and the system Bluetooth pairing are kept.")
        }
        .confirmationDialog("Delete old triggers and app lists with no verified watch owner?", isPresented: $clearLegacy, titleVisibility: .visible) {
            Button("Clear unassigned data", role: .destructive) { manager.settingsStore.clearUnassignedCaches() }
        }
    }

    private func savedRowView(_ row: SavedRow) -> some View {
        HStack(spacing: 12) {
            Image(systemName: row.selected ? "checkmark.circle.fill" : row.online ? "applewatch.radiowaves.left.and.right" : "applewatch")
                .font(.title3)
                .foregroundStyle(row.selected ? Color.blue : Color.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.watch.title).font(.headline)
                if row.watch.nickname != nil {
                    Text("Slot \(row.watch.number)").font(.caption2).foregroundStyle(.secondary)
                }
                Text(row.selected ? (row.online ? "Selected · Subscribed" : "Selected · Offline")
                     : row.online ? "Standby · Subscribed" : "Standby · Offline")
                    .font(.caption).foregroundStyle(.secondary)
                if unusedSaved.contains(row.id) { Text("Unused for 30+ days").font(.caption) }
                if let date = row.watch.lastConnected {
                    Text("Last connected \(date, style: .relative) ago").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

struct ConnectionHistoryView: View {
    @ObservedObject var history: ConnectionHistory
    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
                ShareLink(item: history.report) { Label("Share event counts", systemImage: "square.and.arrow.up") }
            } footer: {
                Text("The report includes event counts only. Dates, device names, identifiers, notifications and health data stay out of the report.")
            }
            Section("Last 30 events on this iPhone") {
                if history.entries.isEmpty { Text("No events yet").foregroundStyle(.secondary) }
                ForEach(Array(history.entries.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading) {
                        Text(entry.event.rawValue)
                        Text(entry.date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !history.entries.isEmpty {
                    Button("Clear history", role: .destructive) { confirmClear = true }
                }
            }
        }.navigationTitle("Connection history")
        .confirmationDialog("Clear local connection history?", isPresented: $confirmClear) {
            Button("Clear history", role: .destructive) { history.clear() }
        }
    }
}
