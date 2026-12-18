import SwiftUI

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

struct WatchManagementView: View {
    @ObservedObject private var manager: PeripheralManager
    @ObservedObject private var directory: WatchDirectory
    @State private var removing: WatchDirectory.Watch?
    @State private var switching: Candidate?
    @State private var removed = false
    @State private var clearLegacy = false

    private struct Candidate: Identifiable {
        let id: UUID
        let title: String
        let code: String?
    }

    init(manager: PeripheralManager) {
        self.manager = manager
        self.directory = manager.directory
    }

    private var nearby: [UUID] {
        manager.subscribers.subtracting(directory.watches.map(\.id)).sorted { $0.uuidString < $1.uuidString }
    }

    var body: some View {
        List {
            Section {
                ForEach(directory.watches) { watch in
                    VStack(alignment: .leading, spacing: 8) {
                        Label(watch.title, systemImage: directory.allows(watch.id) ? "checkmark.circle.fill" : "applewatch")
                            .font(.headline)
                        Text(directory.allows(watch.id) ? "Selected" : "Standby")
                            .font(.caption).foregroundStyle(.secondary)
                        if !directory.allows(watch.id) {
                            Button("Use this watch") { switching = Candidate(id: watch.id, title: watch.title, code: nil) }
                        }
                        Button("Remove from WearBridge", role: .destructive) { removing = watch }
                    }.buttonStyle(.borderless)
                }
                if directory.selected == nil { Text("No watch selected") }
                if let notice = manager.watchNotice { Text(notice).foregroundStyle(.secondary) }
                if removed {
                    Text("Removed locally. Cleanup on the watch is unconfirmed. Forget it in iPhone Bluetooth settings to end the system pairing.")
                        .font(.footnote)
                }
            } header: { Text("Saved watches") } footer: {
                Text("Only the selected watch can use companion features. After switching, disconnect and reconnect from the watch. Confirm optional permissions separately in Tools.")
            }
            Section {
                ForEach(nearby, id: \.self) { peer in
                    let code = manager.matchCodes[peer]
                    Button(code.map { "Use watch with code \($0)" } ?? "Use new watch") {
                        switching = Candidate(id: peer, title: "new watch", code: code)
                    }.disabled(code == nil && nearby.count != 1)
                }
                if nearby.isEmpty { Text("No other watches subscribed").foregroundStyle(.secondary) }
            } header: { Text("Other watches") } footer: {
                Text("Open WearBridge on the other watch. Compare the code in Camera & tools. If no code appears, connect only one new watch at a time. Removing a watch here does not unpair it. To stop system notifications, also forget it in iPhone Bluetooth settings.")
            }
            Section {
                Button("Clear unassigned data", role: .destructive) { clearLegacy = true }
                    .confirmationDialog("Delete old triggers and app lists with no verified watch owner?", isPresented: $clearLegacy, titleVisibility: .visible) {
                        Button("Clear unassigned data", role: .destructive) { manager.settingsStore.clearUnassignedCaches() }
                    }
            } footer: {
                Text("Earlier versions stored some triggers and app lists without a watch identity. These stay separate until cleared. Recreate triggers after connecting your watch.")
            }
        }
        .navigationTitle("Manage watches")
        .alert(item: $switching) { candidate in
            Alert(title: Text("Use \(candidate.title)?"),
                  message: Text(candidate.code.map { "Check that \($0) matches the watch. This switches companion access, including health sync." } ?? "This switches companion access, including health sync. Check that this is the intended watch."),
                  primaryButton: .default(Text("Use watch")) {
                      if !directory.watches.contains(where: { $0.id == candidate.id }) {
                          guard nearby.contains(candidate.id), candidate.code == manager.matchCodes[candidate.id],
                                candidate.code != nil || nearby.count == 1 else { return }
                      }
                      manager.selectWatch(candidate.id)
                  }, secondaryButton: .cancel())
        }
        .confirmationDialog("Remove \(removing?.title ?? "watch") from WearBridge?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { watch in
            Button("Remove from WearBridge", role: .destructive) {
                manager.removeWatch(watch.id)
                removed = true
            }
        } message: { _ in
            Text("Removes local trust, tool permissions, triggers and app lists. Health records, duplicate protection and the system Bluetooth pairing remain. Offline watch data cannot be erased here.")
        }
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
