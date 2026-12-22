import AVFoundation
import SwiftUI

/// Companion tools settings: trust confirmation, consent switches, camera preview, contacts, alerts.
struct ToolsView: View {
    @ObservedObject var tools: CompanionTools
    @ObservedObject private var camera: ToolCameraController
    private struct PickerSession: Identifiable { let id: UUID }
    @State private var picker: PickerSession?
    @State private var confirmRevoke = false
    @State private var message: String?

    let focus: BridgeDestination
    let navigationRequest: UUID

    init(tools: CompanionTools, focus: BridgeDestination, navigationRequest: UUID) {
        self.focus = focus
        self.navigationRequest = navigationRequest
        _tools = ObservedObject(wrappedValue: tools)
        _camera = ObservedObject(wrappedValue: tools.camera)
    }

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            Section("Status") {
                Text(tools.statusText).id(BridgeDestination.tools)
            }

            trustSection

            Section {
                Toggle("Camera capture", isOn: binding(for: .camera, value: tools.grants.camera))
                Toggle("Find ring", isOn: binding(for: .ring, value: tools.grants.ring))
                Toggle("Share selected contact", isOn: binding(for: .contacts, value: tools.grants.contacts))
            } header: {
                Text("Permissions")
            } footer: {
                Text("Keep the camera screen visible. Silent video also requires turning on Allow video each time you open the preview.")
            }
            .disabled(tools.trustedPeer == nil)

            Section {
                Text(camera.isPreviewOpen ? "Camera open" : camera.isBusy ? "Finishing camera request…" : "Camera closed")
                    .id(BridgeDestination.camera)
                if camera.isPreviewOpen {
                    Button("Close camera", role: .destructive) { camera.close() }
                } else {
                    Button("Open camera") { camera.open() }
                        .disabled(cameraBlocker != nil)
                    if let reason = cameraBlocker {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Camera")
            } footer: {
                Text("Foreground only. The camera stops when you leave this screen, disconnect, revoke or background the app.")
            }

            Section {
                Button("Choose contact") { picker = PickerSession(id: tools.contactSession) }
                    .disabled(!tools.canShareContacts)
                if let status = tools.contactStatus { Text(status) }
                ForEach(tools.selectedContacts) { contact in
                    Text(contact.name.isEmpty ? contact.number : contact.name)
                }
                Button("Clear contacts", role: .destructive) { tools.clearContacts() }
                    .disabled(tools.selectedContacts.isEmpty && tools.contactStatus == nil)
            } header: {
                Text("Contacts")
            } footer: {
                Text("Only contacts you pick are sent. They stay in memory and clear on disconnect.")
            }

            Section {
                if tools.ringing || tools.findingWatch {
                    Button("Stop", role: .destructive) { tools.stopRinging() }.id(BridgeDestination.find)
                } else {
                    Button("Find watch") { tools.findWatch() }
                        .disabled(findBlocker != nil)
                        .id(BridgeDestination.find)
                    if let reason = findBlocker {
                        Text(reason).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if tools.captureActive {
                    Button("Cancel capture", role: .destructive) { tools.cancelCapture() }
                }
            } header: {
                Text("Alerts")
            } footer: {
                Text("Alerts stop after 30 seconds.")
            }

            if let message = message {
                Section { Text(message) }
            }
        }
        .task(id: navigationRequest) {
            await Task.yield()
            if !Task.isCancelled { proxy.scrollTo(focus, anchor: .center) }
        }
        }
        .fullScreenCover(isPresented: Binding(
            get: { camera.isPreviewOpen },
            set: { if !$0 { camera.close() } }
        )) {
            ToolCameraScreen(camera: camera)
        }
        .onChange(of: tools.grants.camera) { _, enabled in
            if !enabled { camera.close() }
        }
        .onChange(of: tools.connectedPeer) { _, peer in
            if peer == nil { camera.close() }
        }
        .onChange(of: tools.trustedPeer) { _, peer in
            if peer == nil { camera.close() }
        }
        .onChange(of: tools.contactSession) { _, _ in picker = nil }
        .sheet(item: $picker) { session in
            ToolContactPicker { name, number in
                guard session.id == tools.contactSession, session.id == picker?.id else { return }
                picker = nil
                message = tools.addContact(name: name, number: number)
                    ? nil
                    : "Contact could not be sent. Check trust, permission and the number."
            }
        }
        .confirmationDialog("Revoke trust for this watch?",
                            isPresented: $confirmRevoke,
                            titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { tools.revokeTrust() }
        }
    }

    @ViewBuilder
    private var trustSection: some View {
        Section {
            if let code = tools.pendingCode {
                Text("Confirm this code matches the watch:")
                Text(code)
                    .font(.system(.title2, design: .monospaced))
                if tools.pendingReplacesTrust {
                    Text("Check the code before switching to this watch. Its permissions are separate.")
                        .font(.footnote)
                }
                Button("Confirm") { tools.confirmPendingPeer() }
                Button("Reject", role: .destructive) { tools.rejectPendingPeer() }
            } else if tools.trustedPeer != nil {
                Text("Watch trusted")
                Button("Revoke trust", role: .destructive) { confirmRevoke = true }
            } else {
                Text("No trusted watch. A new watch shows a code to confirm here.")
            }
        } header: {
            Text("Watch trust")
        }
    }

    /// Plain reason the camera cannot open yet. Nil when the request can be sent.
    private var cameraBlocker: String? {
        if tools.trustedPeer == nil { return "Pair and confirm a watch first." }
        if !tools.grants.camera { return "Turn on Camera capture above." }
        if !tools.sessionTrusted { return "The watch session is not active. Reconnect the watch." }
        if camera.isBusy { return "Finishing the previous camera request." }
        return nil
    }

    /// Plain reason Find watch cannot ring yet. Nil when the request can be sent.
    private var findBlocker: String? {
        if tools.trustedPeer == nil { return "Pair and confirm a watch first." }
        if !tools.grants.ring { return "Turn on Find ring above." }
        if !tools.canFindWatch { return "The watch is not connected or a request is pending." }
        return nil
    }

    private func binding(for kind: ToolGrantKind, value: Bool) -> Binding<Bool> {
        Binding(
            get: { value },
            set: { tools.setGrant(kind, $0) }
        )
    }
}

/// Full-screen camera with live preview, flip, cancel and status. Closing stops the session.
struct ToolCameraScreen: View {
    @ObservedObject var camera: ToolCameraController
    @State private var recordingBegan: Date?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ToolCameraPreview(camera: camera)
                .ignoresSafeArea()
            VStack {
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(.black.opacity(0.6))
                Spacer()
                if camera.countdownSeconds > 0 {
                    Text("\(camera.countdownSeconds)")
                        .font(.system(size: 80, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white).shadow(radius: 6)
                        .accessibilityLabel("Photo in \(camera.countdownSeconds) seconds")
                    Spacer()
                }
                VStack(spacing: 12) {
                    if camera.isRecording {
                        HStack {
                            Label("Recording · no audio", systemImage: "record.circle.fill").foregroundStyle(.red)
                            if let began = recordingBegan { Text(began, style: .timer).monospacedDigit() }
                        }
                        Button("Stop and save video") { camera.stopVideo { _ in } }
                            .tint(.red)
                    } else if camera.isReady && !camera.isBusy {
                        if camera.videoSupported {
                            Toggle("Allow video · silent, up to 60s", isOn: Binding(
                                get: { camera.videoArmed }, set: camera.setVideoArmed))
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { lensButtons }
                            VStack { lensButtons }
                        }
                    }
                    HStack {
                        if camera.canCancelPhoto {
                            Button("Cancel capture") { camera.cancel() }
                        }
                        Spacer()
                        Button(camera.isRecording ? "Discard and close" : "Close") { camera.close() }
                            .tint(.gray)
                    }
                }
                .buttonStyle(.glassProminent)
                .foregroundStyle(.white)
                .controlSize(.large)
                .padding().background(.black.opacity(0.65))
            }
        }
        .onChange(of: camera.isRecording) { _, recording in recordingBegan = recording ? Date() : nil }
        .onDisappear { camera.close() }
    }

    @ViewBuilder private var lensButtons: some View {
        Button("Flip") { camera.flip() }
        if camera.maxZoom > 1 {
            Menu("Zoom \(camera.zoom)×") {
                ForEach(1...camera.maxZoom, id: \.self) { factor in
                    Button("\(factor)×") { camera.setZoom(factor) { _ in } }
                }
            }
        }
        if camera.flashSupported {
            Button(camera.flashOn ? "Flash on" : "Flash off") { _ = camera.setFlash(!camera.flashOn) }
        }
    }

    private var statusText: String {
        if camera.isRecording { return "Keep this preview open. Closing discards the recording." }
        if camera.isSavingVideo { return "Finishing video. Keep the camera open until Photos confirms the save." }
        if camera.countdownSeconds > 0 { return "Photo countdown" }
        if let message = camera.statusMessage { return message }
        if camera.isBusy { return "Capturing for watch…" }
        if camera.isReady { return "Ready. The watch can capture while this screen is open." }
        return camera.isPreviewRunning ? "Preview starting…" : "Opening…"
    }
}

/// Live AVCaptureVideoPreviewLayer. Reports window attachment so readiness requires a visible preview.
struct ToolCameraPreview: UIViewRepresentable {
    let camera: ToolCameraController

    func makeUIView(context: Context) -> ToolPreviewView {
        let view = ToolPreviewView()
        view.previewLayer.session = camera.session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onWindowChange = { [weak camera] visible in
            camera?.setPreviewVisible(visible)
        }
        return view
    }

    func updateUIView(_ uiView: ToolPreviewView, context: Context) {}

    static func dismantleUIView(_ uiView: ToolPreviewView, coordinator: Void) {
        uiView.onWindowChange?(false)
    }
}

final class ToolPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    var onWindowChange: ((Bool) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            self?.onWindowChange?(self?.window != nil)
        }
    }
}
