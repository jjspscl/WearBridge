import AVFoundation
import Combine
import Photos
import UIKit

/// Foreground-only camera for watch capture. Preview, permissions and session lifecycle live here.
/// Public methods and published state are main-queue only. Session work runs on a private queue.
/// Ready requires an open, visible, running preview plus camera and Photos add permissions.
/// Success is reported only after the Photos save completes.
final class ToolCameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    @Published private(set) var isReady = false
    @Published private(set) var isBusy = false
    @Published private(set) var isPreviewOpen = false
    @Published private(set) var isPreviewRunning = false
    @Published private(set) var isPreviewVisible = false
    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published private(set) var statusMessage: String?

    /// Shown by the live preview layer. Configured and started only on sessionQueue.
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.wearbridge.tools.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private var observers: [NSObjectProtocol] = []

    private var openToken = 0          // invalidates late permission and start callbacks
    private var captureToken = 0       // invalidates cancelled burst and stale completions
    private var switching = false
    private var countdown: Timer?
    private var remaining = 0
    private var completion: ((ToolResultCode) -> Void)?
    private var shotInFlight = false
    private var saving = false
    private var pendingShotID: Int64?
    private var cancelCode: ToolResultCode?

    override init() {
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isReady = false
            if self.isBusy { self.finish(.unavailable) }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.close()
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.refreshReady()
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: session, queue: .main) { [weak self] _ in
            self?.handleSessionFault("Camera stopped. Reopen to try again.")
        })
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                            object: session, queue: .main) { [weak self] _ in
            self?.handleSessionFault("Camera interrupted. Reopen to try again.")
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        let session = self.session
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    // MARK: - Readiness

    private var isAppActive: Bool {
        UIApplication.shared.applicationState == .active
    }

    private var cameraAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    private var photosAuthorized: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Recomputes readiness from open, visible, running and permission state.
    func refreshReady() {
        let ready = isPreviewOpen && isPreviewVisible && isPreviewRunning && !switching && isAppActive
            && cameraAuthorized && photosAuthorized
        if ready != isReady { isReady = ready }
    }

    /// Called by the preview view when it attaches to or leaves a window.
    func setPreviewVisible(_ visible: Bool) {
        guard isPreviewVisible != visible else { return }
        isPreviewVisible = visible
        if !visible, isBusy { finish(.unavailable) }
        refreshReady()
    }

    // MARK: - Preview lifecycle

    /// Explicit open. Requests camera and Photos add-only access, then starts the preview.
    func open() {
        guard !isPreviewOpen else { return }
        guard isAppActive else {
            statusMessage = "Open the app to use the camera."
            return
        }
        openToken += 1
        let token = openToken
        isPreviewOpen = true
        statusMessage = "Checking permissions…"
        refreshReady()

        requestCameraAccess { [weak self] granted in
            guard let self = self, token == self.openToken, self.isPreviewOpen else { return }
            guard granted else {
                self.statusMessage = "Camera permission is off. Enable it in Settings."
                self.refreshReady()
                return
            }
            self.requestPhotosAccess { allowed in
                guard token == self.openToken, self.isPreviewOpen else { return }
                guard allowed else {
                    self.statusMessage = "Photos add permission is off. Enable it in Settings."
                    self.refreshReady()
                    return
                }
                self.startSession(token: token)
            }
        }
    }

    /// Stops the preview and session, cancels any capture and invalidates pending callbacks.
    /// Safe to call repeatedly. Used on close, disconnect, revoke and background.
    func close() {
        openToken += 1
        if isBusy { finish(.unavailable) }
        guard isPreviewOpen || isPreviewRunning else {
            refreshReady()
            return
        }
        isPreviewOpen = false
        isPreviewRunning = false
        isPreviewVisible = false
        statusMessage = nil
        let session = self.session
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
        refreshReady()
    }

    /// Switches front and back camera while the preview is running. Returns false if refused.
    @discardableResult
    func flip() -> Bool {
        guard isReady, isAppActive, !isBusy, !switching else { return false }
        let next: AVCaptureDevice.Position = position == .back ? .front : .back
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: next) != nil else {
            statusMessage = "Other camera unavailable."
            return false
        }
        switching = true
        position = next
        refreshReady()
        let token = openToken
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let error = self.configureSession(position: next)
            if error == nil, !self.session.isRunning { self.session.startRunning() }
            let running = error == nil && self.session.isRunning
            DispatchQueue.main.async {
                self.switching = false
                guard token == self.openToken, self.isPreviewOpen else {
                    self.refreshReady()
                    return
                }
                if let error = error {
                    self.statusMessage = error
                    self.isPreviewRunning = false
                } else {
                    self.isPreviewRunning = running
                }
                self.refreshReady()
            }
        }
        return true
    }

    // MARK: - Capture

    /// Starts a capture request. Refused unless the preview is open, visible and ready.
    /// `completion` is called once on the main queue.
    func capture(delay: Int, count: Int, completion: @escaping (ToolResultCode) -> Void) {
        guard !isBusy, !switching, isReady, isAppActive, count >= 1 else {
            completion(.unavailable)
            return
        }
        captureToken += 1
        let token = captureToken
        isBusy = true
        self.completion = completion
        remaining = count
        cancelCode = nil
        shotInFlight = false
        saving = false
        pendingShotID = nil

        if delay > 0 {
            countdown = Timer.scheduledTimer(withTimeInterval: TimeInterval(delay), repeats: false) { [weak self] _ in
                self?.countdown = nil
                self?.shoot(token: token)
            }
        } else {
            shoot(token: token)
        }
    }

    /// Cancels a pending countdown or burst. An in-flight shot finishes with `code` after its save.
    func cancel(code: ToolResultCode = .cancelled) {
        guard isBusy else { return }
        if shotInFlight {
            cancelCode = code
            return
        }
        finish(code)
    }

    // MARK: - Permissions

    private func requestCameraAccess(_ done: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            done(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { done(granted) }
            }
        default:
            done(false)
        }
    }

    private func requestPhotosAccess(_ done: @escaping (Bool) -> Void) {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            done(true)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                DispatchQueue.main.async { done(status == .authorized || status == .limited) }
            }
        default:
            done(false)
        }
    }

    // MARK: - Session

    private func startSession(token: Int) {
        let pos = position
        statusMessage = "Starting camera…"
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let error = self.configureSession(position: pos)
            if error == nil { self.session.startRunning() }
            let running = error == nil && self.session.isRunning
            DispatchQueue.main.async {
                // A stale start is undone by the stop that close() queued after it.
                guard token == self.openToken, self.isPreviewOpen else { return }
                if let error = error {
                    self.statusMessage = error
                    self.isPreviewRunning = false
                } else {
                    self.isPreviewRunning = running
                    self.statusMessage = running ? nil : "Camera failed to start."
                }
                self.refreshReady()
            }
        }
    }

    /// sessionQueue only. Returns an error message, or nil when configured.
    private func configureSession(position: AVCaptureDevice.Position) -> String? {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        session.inputs.forEach { session.removeInput($0) }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            return "No camera available."
        }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            return "Camera input unavailable."
        }
        session.addInput(input)
        if !session.outputs.contains(photoOutput) {
            guard session.canAddOutput(photoOutput) else { return "Photo output unavailable." }
            session.addOutput(photoOutput)
        }
        return nil
    }

    private func handleSessionFault(_ message: String) {
        guard isPreviewOpen else { return }
        close()
        statusMessage = message
    }

    // MARK: - Shots

    private func shoot(token: Int) {
        guard token == captureToken, isBusy else { return }
        if let code = cancelCode {
            finish(code)
            return
        }
        guard isReady, isAppActive else {
            finish(.unavailable)
            return
        }
        let settings = AVCapturePhotoSettings()
        pendingShotID = settings.uniqueID
        shotInFlight = true
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    // AVCapturePhotoCaptureDelegate (delegate queue)
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let shotID = photo.resolvedSettings.uniqueID
        let data: Data? = error == nil ? photo.fileDataRepresentation() : nil
        DispatchQueue.main.async { [weak self] in
            guard let self = self, shotID == self.pendingShotID, self.shotInFlight else { return }
            guard let data = data else {
                self.shotFailed()
                return
            }
            self.save(data)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        guard error != nil else { return }
        let shotID = resolvedSettings.uniqueID
        DispatchQueue.main.async { [weak self] in
            guard let self = self, shotID == self.pendingShotID, self.shotInFlight, !self.saving else { return }
            self.shotFailed()
        }
    }

    private func save(_ data: Data) {
        let token = captureToken
        saving = true
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }) { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self = self, token == self.captureToken, self.isBusy else { return }
                self.shotInFlight = false
                self.saving = false
                guard success else {
                    self.finish(self.cancelCode ?? .failed)
                    return
                }
                self.remaining -= 1
                if let code = self.cancelCode {
                    self.finish(code)
                } else if self.remaining <= 0 {
                    self.finish(.completed)
                } else {
                    self.shoot(token: token)
                }
            }
        }
    }

    private func shotFailed() {
        shotInFlight = false
        saving = false
        finish(cancelCode ?? .failed)
    }

    /// Ends the current request exactly once and invalidates its pending callbacks.
    private func finish(_ code: ToolResultCode) {
        countdown?.invalidate()
        countdown = nil
        shotInFlight = false
        saving = false
        pendingShotID = nil
        cancelCode = nil
        remaining = 0
        captureToken += 1
        isBusy = false
        let done = completion
        completion = nil
        done?(code)
    }
}
