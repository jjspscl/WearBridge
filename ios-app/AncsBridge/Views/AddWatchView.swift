import SwiftUI
import CoreBluetooth

struct AddWatchView: View {
    @ObservedObject private var manager: PeripheralManager
    @Environment(\.dismiss) private var dismiss
    @State private var startedAdvertising = false
    @State private var shared = false

    init(viewModel: BLEViewModel) {
        manager = viewModel.peripheralManager
    }

    var body: some View {
        NavigationStack {
            List {
                Section("1 · Make this iPhone discoverable") {
                    if manager.bluetoothState == .unauthorized {
                        Link("Allow Bluetooth in app settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    } else if manager.bluetoothState != .poweredOn {
                        Text("Turn on Bluetooth in iPhone Settings.")
                    } else if manager.isAdvertising {
                        Label("iPhone is discoverable", systemImage: "checkmark.circle.fill")
                    } else {
                        Button("Make discoverable", action: advertise)
                    }
                }
                Section("2 · Connect from your watch") {
                    Text("Open WearBridge on the watch. Tap Pair iPhone → Start scanning, then accept the pairing request. Already paired? Tap Reconnect.")
                    if manager.subscribers.contains(where: { !manager.directory.allows($0) }) {
                        NavigationLink("Choose watch and compare codes") {
                            WatchManagementView(manager: manager)
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { clock in
                        let state = BridgeState.current(bluetooth: manager.bluetoothState,
                            subscribed: manager.isWatchSubscribed, signal: manager.lastBridgeSignal, now: clock.date)
                        Label("\(manager.directory.selected?.title ?? "Watch"): \(state.rawValue)", systemImage: state.symbol)
                    }
                }
                Section("3 · Share notifications") {
                    Text("In iPhone Settings → Bluetooth, tap ⓘ beside the watch and enable Share System Notifications.")
                    Toggle("I enabled notification sharing", isOn: $shared)
                }
                Section("Optional tools") {
                    Text("Open Tools on both devices. Check that the codes match before granting access to camera, ringing or selected contacts.")
                }
            }
            .navigationTitle("Pair a watch")
            .toolbar { Button("Done") { dismiss() } }
            .onAppear(perform: advertise)
            .onChange(of: manager.bluetoothState) { _, _ in advertise() }
            .onDisappear {
                if startedAdvertising { manager.stopAdvertising(); startedAdvertising = false }
            }
        }
    }

    private func advertise() {
        guard manager.bluetoothState == .poweredOn, !manager.isAdvertising else { return }
        startedAdvertising = true
        manager.startAdvertising()
    }
}
