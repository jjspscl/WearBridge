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

    init(tools: CompanionTools) {
        _tools = ObservedObject(wrappedValue: tools)
        _camera = ObservedObject(wrappedValue: tools.camera)
    }

    var body: some View {
        Form {
            Section("Status") {
                Text(tools.statusText)
            }

            trustSection

            Section {
                Toggle("Camera capture", isOn: binding(for: .camera, value: tools.grants.camera))
                Toggle("Find ring", isOn: binding(for: .ring, value: tools.grants.ring))
                Toggle("Share selected contact", isOn: binding(for: .contacts, value: tools.grants.contacts))
            } header: {
                Text("Permissions")
            } footer: {
                Text("Camera works only while the camera screen is open and visible.")
            }
            .disabled(tools.trustedPeer == nil)

            Section {
                Text(camera.isPreviewOpen ? "Camera open" : "Camera closed")
                if camera.isPreviewOpen {
                    Button("Close camera", role: .destructive) { camera.close() }
                } else {
                    Button("Open camera") { camera.open() }
                        .disabled(!(tools.sessionTrusted && tools.grants.camera))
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
                    Button("Stop", role: .destructive) { tools.stopRinging() }
                } else {
                    Button("Find watch") { tools.findWatch() }
                        .disabled(!tools.canFindWatch)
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
                    Text("This replaces the current trusted watch.")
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
                HStack(spacing: 16) {
                    Button("Flip") { camera.flip() }
                        .disabled(!camera.isPreviewRunning || camera.isBusy)
                    if camera.isBusy {
                        Button("Cancel capture") { camera.cancel() }
                    }
                    Spacer()
                    Button("Close") { camera.close() }
                }
                .buttonStyle(.borderedProminent)
                .padding()
            }
        }
    }

    private var statusText: String {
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
