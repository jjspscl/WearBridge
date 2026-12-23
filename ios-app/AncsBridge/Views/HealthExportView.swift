import SwiftUI

struct HealthExportView: View {
    let nonce: UInt32
    @State private var days = 7
    @State private var includeCheckIns = false
    @State private var payload: HealthExport.Payload?
    @State private var failed = false
    @State private var request: UUID?
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Form {
            Section {
                Picker("Days including today", selection: $days) {
                    ForEach([7, 14, 30], id: \.self) { Text("\($0) days").tag($0) }
                }
                Toggle("Include coach scores and check-ins", isOn: $includeCheckIns)
                Button("Preview JSON") {
                    payload = nil
                    failed = false
                    request = UUID()
                }
                .disabled(request != nil)
            } footer: {
                Text("Only WearBridge records for this watch. Includes dates, sleep times, activity, heart rate summaries and workout totals. No names, device IDs, routes or locations. Missing measurements are omitted.")
            }
            if request != nil { ProgressView("Preparing preview") }
            if failed {
                Text("Couldn’t read the full range. Unlock your iPhone and try again.")
            }
            if let payload {
                Section {
                    Text("This file contains sensitive health information. Anyone you share it with can read it. If you use the optional Codex connector, the information it returns is sent to OpenAI.")
                    ShareLink(item: payload, preview: SharePreview("wearbridge-health.json")) {
                        Label("Share this JSON", systemImage: "square.and.arrow.up")
                    }
                }
                Section("Exact file contents") {
                    Text(verbatim: payload.preview)
                        .font(.system(.footnote, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("Export for analysis")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onChange(of: days) { invalidate() }
        .onChange(of: includeCheckIns) { invalidate() }
        .onChange(of: scene) { _, next in if next == .background { invalidate() } }
        .task(id: request) {
            guard let current = request else { return }
            do {
                let prepared = try await HealthExport.load(nonce: nonce, days: days, includeCheckIns: includeCheckIns)
                guard !Task.isCancelled, current == request else { return }
                payload = prepared
            } catch {
                guard !Task.isCancelled, current == request else { return }
                failed = true
            }
            request = nil
        }
    }

    private func invalidate() {
        request = nil
        payload = nil
        failed = false
    }
}
