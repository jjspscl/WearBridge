import SwiftUI

struct AddWatchView: View {
    @ObservedObject var viewModel: BLEViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var startedAdvertising = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {

                    // Watch illustration
                    Image(systemName: "applewatch.and.arrow.forward")
                        .font(.system(size: 64))
                        .foregroundColor(.blue)
                        .padding(.top, 20)

                    // Header
                    VStack(spacing: 8) {
                        Text("Connect Your Watch")
                            .font(.title)
                            .fontWeight(.bold)

                        Text("Follow these steps to pair your Wear OS watch with this iPhone.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }

                    // Discoverability status
                    HStack(spacing: 10) {
                        Circle()
                            .fill(viewModel.peripheralManager.isAdvertising ? Color.green : Color.gray)
                            .frame(width: 10, height: 10)
                        Text(viewModel.peripheralManager.isAdvertising ? "iPhone is discoverable" : "Making iPhone discoverable…")
                            .font(.subheadline)
                            .foregroundColor(viewModel.peripheralManager.isAdvertising ? .green : .secondary)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 20)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(20)

                    // Steps
                    VStack(spacing: 0) {
                        stepCard(
                            number: 1,
                            icon: "antenna.radiowaves.left.and.right",
                            title: "Check Bluetooth on both devices",
                            description: "Open WearBridge on the watch and grant Nearby Devices access. If already paired, tap Reconnect and keep this screen open."
                        )

                        Divider().padding(.leading, 56)

                        stepCard(
                            number: 2,
                            icon: "magnifyingglass",
                            title: "Pair a new watch",
                            description: "For a new connection, choose Pair New Device on your watch, scan and select this iPhone."
                        )

                        Divider().padding(.leading, 56)

                        stepCard(
                            number: 3,
                            icon: "checkmark.shield",
                            title: "Accept the pairing dialog",
                            description: "Confirm the pairing request. In Settings → Bluetooth, open the watch details and enable Share System Notifications."
                        )
                        Divider().padding(.leading, 56)
                        stepCard(
                            number: 4, icon: "checkmark.circle", title: "Check your connection",
                            description: "Check Home for a bridge handshake. For optional tools, compare the codes on both devices before granting access."
                        )
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(14)
                    .padding(.horizontal)

                    // Bluetooth Settings button
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Label("Open WearBridge Settings", systemImage: "gear")
                                .font(.body)
                                .fontWeight(.medium)
                            Spacer()
                        }
                        .padding(.vertical, 14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .foregroundColor(.blue)
                        .cornerRadius(12)
                    }
                    .padding(.horizontal)

                    Spacer(minLength: 20)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Text("Back")
                        }
                    }
                }
            }
            .onAppear {
                if !viewModel.peripheralManager.isAdvertising {
                    startedAdvertising = true
                    viewModel.peripheralManager.startAdvertising()
                }
            }
            .onDisappear {
                if startedAdvertising {
                    viewModel.peripheralManager.stopAdvertising()
                    startedAdvertising = false
                }
            }
        }
    }

    private func stepCard(number: Int, icon: String, title: String, description: String, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.body)
                    .foregroundColor(.blue)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                    .fontWeight(.medium)
                    .foregroundColor(.primary)
                Text(description)
                    .font(.caption)
                    .foregroundColor(.secondary)

                if let action = action {
                    Button {
                        action()
                    } label: {
                        Text("Download from GitHub")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.blue)
                    }
                    .padding(.top, 2)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}
