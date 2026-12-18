import AVFoundation
import Combine
import Photos
import UIKit

/// Cancellation can arrive on main before a capture reaches the session queue.
/// Invalidate only that request; a later preview cannot reactivate it.
final class CameraCapturePermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    func invalidate() { lock.withLock { valid = false } }
    var isValid: Bool { lock.withLock { valid } }
}

/// Foreground-only camera for watch capture. Preview, permissions and session lifecycle live here.
/// Public methods and published state are main-queue only. Session work runs on a private queue.
/// Ready requires an open, visible, running preview plus camera and Photos add permissions.
/// Success is reported only after the Photos save completes.
///
/// Video is silent (no audio input, no microphone permission), capped at 60 seconds, and only
/// recorded while the preview is open, visible and active. Any loss of that state discards
/// unsubmitted footage. Footage is written to a protected temporary file that is removed after
/// the Photos save or discard.
final class ToolCameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate,
                                  AVCaptureFileOutputRecordingDelegate {
    @Published private(set) var isReady = false
    @Published private(set) var isBusy = false
    @Published private(set) var isPreviewOpen = false
    @Published private(set) var isPreviewRunning = false
    @Published private(set) var isPreviewVisible = false
    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published private(set) var statusMessage: String?
    @Published private(set) var videoSupported = false
    @Published private(set) var videoArmed = false
    @Published private(set) var isRecording = false
    @Published private(set) var maxZoom = 1
    @Published private(set) var zoom = 1
    @Published private(set) var flashSupported = false
    @Published private(set) var flashOn = false
    @Published private(set) var countdownSeconds = 0

    static let maxVideoSeconds = 60
    static let maxZoomLimit = 5

    /// Shown by the live preview layer. Configured and started only on sessionQueue.
    let session = AVCaptureSession()

    private enum RequestKind { case none, photo, video }
    private enum VideoPhase { case idle, starting, recording, finalizing, saving }

    private struct Config {
        var error: String?
        var video = false
        var maxZoom = 1
        var flash = false
    }

    private let sessionQueue = DispatchQueue(label: "com.wearbridge.tools.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private var observers: [NSObjectProtocol] = []

    private var openToken = 0          // invalidates late permission and start callbacks
    private var requestToken = 0       // invalidates stale photo and video completions
    private var switching = false      // session reconfigure in flight (flip, preset, start)
    private var zooming = false
    private var activeKind: RequestKind = .none
    private var completion: ((ToolResultCode) -> Void)?
    private var stopWaiters: [(ToolResultCode) -> Void] = []
    private var countdown: Timer?
    private var phaseWatchdog: Timer?
    private var remaining = 0
    private var shotInFlight = false
    private var saving = false
    private var pendingShotID: Int64?
    private var cancelCode: ToolResultCode?
    private var videoPhase: VideoPhase = .idle
    private var activeMovieURL: URL?
    // AVFoundation may still be writing after stopRecording returns. Never reuse
    // the output or delete its file before the matching delegate completion.
    private var drainingMovieURL: URL?
    private var capturePermit = CameraCapturePermit()
    private var stopRequested = false
    var canCancelPhoto: Bool { activeKind == .photo }
    var isSavingVideo: Bool { videoPhase == .saving || videoPhase == .finalizing }

    override init() {
        super.init()
        movieOutput.maxRecordedDuration = CMTime(seconds: Double(Self.maxVideoSeconds), preferredTimescale: 600)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isReady = false
            self.interrupt(.unavailable)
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
        if videoPhase != .saving, let url = activeMovieURL { Self.removeFile(url) }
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
    /// Loss of readiness while a video is active discards it.
    func refreshReady() {
        let ready = isPreviewOpen && isPreviewVisible && isPreviewRunning && !switching && isAppActive && drainingMovieURL == nil
            && cameraAuthorized && photosAuthorized
        if ready != isReady { isReady = ready }
        if !ready, activeKind == .video { interrupt(.unavailable) }
    }

    /// Called by the preview view when it attaches to or leaves a window.
    func setPreviewVisible(_ visible: Bool) {
        guard isPreviewVisible != visible else { return }
        isPreviewVisible = visible
        if !visible { interrupt(.unavailable) }
        refreshReady()
    }

    // MARK: - Preview lifecycle

    /// Explicit open. Requests camera and Photos add-only access, then starts the preview.
    func open() {
        guard !isPreviewOpen, !isBusy, drainingMovieURL == nil else { return }
        guard isAppActive else {
            statusMessage = "Open the app to use the camera."
            return
        }
        if activeMovieURL == nil {
            sessionQueue.async { Self.purgeRecordings() }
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

    /// Stops the preview and session, discards any video, cancels any capture and invalidates
    /// pending callbacks. Clears the per-preview video opt-in. Safe to call repeatedly.
    /// Used on close, disconnect, revoke and background.
    func close() {
        openToken += 1
        switching = false
        zooming = false
        interrupt(.unavailable)
        videoArmed = false
        videoSupported = false
        maxZoom = 1
        zoom = 1
        flashSupported = false
        flashOn = false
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
        guard isReady, isAppActive, !isBusy, !switching, !zooming else { return false }
        let next: AVCaptureDevice.Position = position == .back ? .front : .back
        guard AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: next) != nil else {
            statusMessage = "Other camera unavailable."
            return false
        }
        position = next
        reconfigure(position: next, armed: videoArmed, token: openToken) { _ in }
        return true
    }

    /// Opt-in for video on this preview. Ignored unless the preview is open. Applied to the
    /// running session immediately when possible. The published `videoArmed` reflects the result.
    func setVideoArmed(_ enabled: Bool) {
        guard isPreviewOpen, isReady, isPreviewRunning else {
            videoArmed = false
            return
        }
        guard enabled != videoArmed else { return }
        guard !isBusy, !switching, !zooming, isAppActive else { return }
        reconfigure(position: position, armed: enabled, token: openToken) { [weak self] running in
            guard let self, running, enabled, !self.videoArmed else { return }
            self.statusMessage = "Video unavailable on this camera."
        }
    }

    // MARK: - Zoom and flash

    /// Sets an integer zoom in 1...maxZoom. Refused during capture, video, flip or another zoom.
    func setZoom(_ factor: Int, completion: @escaping (ToolResultCode) -> Void) {
        guard isReady, isAppActive, !isBusy, !switching, !zooming, maxZoom >= 1,
              (1...maxZoom).contains(factor) else {
            completion(.unavailable)
            return
        }
        if factor == zoom {
            completion(.completed)
            return
        }
        zooming = true
        let token = openToken
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let ok = self.applyZoom(CGFloat(factor))
            DispatchQueue.main.async {
                guard token == self.openToken, self.isPreviewOpen else {
                    completion(.unavailable)
                    return
                }
                self.zooming = false
                if ok {
                    self.zoom = factor
                    completion(.completed)
                } else {
                    completion(.failed)
                }
                self.refreshReady()
            }
        }
    }

    /// Photo flash stays selected for still shots on this preview. Video never uses it.
    func setFlash(_ enabled: Bool) -> ToolResultCode {
        guard flashSupported, isReady, !isBusy, !switching, !zooming else { return .unavailable }
        flashOn = enabled
        return .completed
    }

    // MARK: - Photo capture

    /// Starts a photo request. Refused unless the preview is open, visible and ready.
    /// `completion` is called once on the main queue. Countdown updates once per second.
    func capture(delay: Int, count: Int, completion: @escaping (ToolResultCode) -> Void) {
        guard !isBusy, !switching, !zooming, isReady, isAppActive, count >= 1, delay >= 0 else {
            completion(.unavailable)
            return
        }
        begin(.photo, completion)
        remaining = count

        if delay > 0 {
            countdownSeconds = delay
            let token = requestToken
            countdown = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                guard let self, token == self.requestToken else {
                    timer.invalidate()
                    return
                }
                self.countdownSeconds -= 1
                if self.countdownSeconds <= 0 {
                    timer.invalidate()
                    self.countdown = nil
                    self.countdownSeconds = 0
                    self.shoot(token: token)
                }
            }
        } else {
            shoot(token: requestToken)
        }
    }

    /// Cancels a pending countdown or photo burst. An in-flight shot finishes with `code` after its save.
    /// Photo requests only.
    func cancel(code: ToolResultCode = .cancelled) {
        guard activeKind == .photo else { return }
        if shotInFlight {
            cancelCode = code
            return
        }
        finish(code)
    }

    // MARK: - Video capture

    /// Starts a silent video request. Refused unless video is armed, supported and ready.
    /// `completion` is called exactly once, on the main queue, after the final Photos save or discard.
    func startVideo(completion: @escaping (ToolResultCode) -> Void) {
        guard videoArmed, videoSupported, isReady, isAppActive, isPreviewRunning,
              activeKind == .none, !switching, !zooming, !isRecording else {
            completion(.unavailable)
            return
        }
        let url: URL
        do {
            url = try Self.makeRecordingURL()
        } catch {
            completion(.failed)
            return
        }
        begin(.video, completion)
        videoPhase = .starting
        activeMovieURL = url
        stopRequested = false
        armPhaseWatchdog(seconds: 5)

        let permit = capturePermit
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let ready = self.session.isRunning && !self.movieOutput.isRecording && self.movieOutput.connection(with: .video)?.isActive == true
            guard ready, permit.isValid else {
                DispatchQueue.main.async { self.recordingFailedToStart(url) }
                return
            }
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    /// Stops the active recording. Auto-stop at 60 seconds saves normally. `completion` fires once,
    /// with the same final result as the start request.
    func stopVideo(completion: @escaping (ToolResultCode) -> Void) {
        guard activeKind == .video else {
            completion(.unavailable)
            return
        }
        switch videoPhase {
        case .starting:
            stopRequested = true
            stopWaiters.append(completion)
        case .recording:
            stopWaiters.append(completion)
            beginFinalizing()
        case .finalizing, .saving:
            stopWaiters.append(completion)
        case .idle:
            completion(.unavailable)
        }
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
        statusMessage = "Starting camera…"
        reconfigure(position: position, armed: videoArmed, token: token) { _ in }
    }

    /// Reconfigures (and starts if needed) the session on sessionQueue. Applies capabilities on main.
    private func reconfigure(position: AVCaptureDevice.Position, armed: Bool, token: Int,
                             done: @escaping (Bool) -> Void) {
        switching = true
        refreshReady()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            var config = self.configureSession(position: position, armed: armed)
            if config.error == nil, !self.session.isRunning { self.session.startRunning() }
            if config.error == nil, armed, self.movieOutput.connection(with: .video)?.isActive != true {
                // Some devices can set .high but cannot run both outputs. Return
                // to a working still-photo session without advertising video.
                config = self.configureSession(position: position, armed: false)
                config.video = false
            }
            if let device = (self.session.inputs.first as? AVCaptureDeviceInput)?.device {
                config.maxZoom = min(Self.maxZoomLimit, Int(floor(device.maxAvailableVideoZoomFactor)))
                config.flash = self.photoOutput.supportedFlashModes.contains(.on)
            }
            let resolved = config
            let running = config.error == nil && self.session.isRunning
            DispatchQueue.main.async {
                guard token == self.openToken, self.isPreviewOpen else {
                    return
                }
                self.switching = false
                self.apply(resolved, armed: armed)
                if let error = resolved.error {
                    self.statusMessage = error
                    self.isPreviewRunning = false
                } else {
                    self.isPreviewRunning = running
                    self.statusMessage = running ? nil : "Camera failed to start."
                }
                self.refreshReady()
                done(running)
            }
        }
    }

    /// Main only. Publishes capabilities. Zoom returns to 1 on every configure.
    private func apply(_ config: Config, armed: Bool) {
        videoSupported = config.error == nil && config.video
        videoArmed = armed && videoSupported
        maxZoom = max(1, config.maxZoom)
        zoom = 1
        flashSupported = config.error == nil && config.flash
        if !flashSupported { flashOn = false }
    }

    /// sessionQueue only. Video output is optional: when unavailable, photo capture still works.
    private func configureSession(position: AVCaptureDevice.Position, armed: Bool) -> Config {
        var config = Config()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.outputs.contains(movieOutput) { session.removeOutput(movieOutput) }
        session.inputs.forEach { session.removeInput($0) }

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
            config.error = "No camera available."
            return config
        }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            config.error = "Camera input unavailable."
            return config
        }
        session.addInput(input)

        config.video = session.canSetSessionPreset(.high)
        let wantsVideo = armed && config.video
        guard session.canSetSessionPreset(wantsVideo ? .high : .photo) else {
            config.error = "Camera mode unavailable."
            return config
        }
        session.sessionPreset = wantsVideo ? .high : .photo

        if !session.outputs.contains(photoOutput) {
            guard session.canAddOutput(photoOutput) else {
                config.error = "Photo output unavailable."
                return config
            }
            session.addOutput(photoOutput)
        }
        if wantsVideo, session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = 1
            device.unlockForConfiguration()
        } catch {}

        return config
    }

    /// sessionQueue only.
    private func applyZoom(_ factor: CGFloat) -> Bool {
        guard let device = session.inputs.compactMap({ ($0 as? AVCaptureDeviceInput)?.device }).first,
              factor >= device.minAvailableVideoZoomFactor, factor <= device.maxAvailableVideoZoomFactor else { return false }
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = factor
            device.unlockForConfiguration()
            return true
        } catch {
            return false
        }
    }

    private func handleSessionFault(_ message: String) {
        guard isPreviewOpen else { return }
        close()
        statusMessage = message
    }

    // MARK: - Photo shots

    private func shoot(token: Int) {
        guard token == requestToken, activeKind == .photo else { return }
        if let code = cancelCode {
            finish(code)
            return
        }
        guard isReady, isAppActive else {
            finish(.unavailable)
            return
        }
        let settings = AVCapturePhotoSettings()
        settings.flashMode = (flashSupported && flashOn) ? .on : .off
        pendingShotID = settings.uniqueID
        shotInFlight = true
        let permit = capturePermit
        sessionQueue.async { [weak self] in
            guard let self, permit.isValid else { return }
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
        let token = requestToken
        saving = true
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }) { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self = self, token == self.requestToken, self.activeKind == .photo else { return }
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

    // MARK: - Video recording

    // AVCaptureFileOutputRecordingDelegate (delegate queue). Hop to main and match by unique URL.
    func fileOutput(_ output: AVCaptureFileOutput,
                    didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { [weak self] in self?.movieStarted(fileURL) }
    }

    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                Self.removeFile(outputFileURL)
                return
            }
            self.movieFinished(outputFileURL, error: error)
        }
    }

    private func recordingFailedToStart(_ url: URL) {
        if finishDraining(url) { return }
        guard activeKind == .video, videoPhase == .starting, isActiveMovie(url) else { return }
        videoPhase = .idle
        finish(.failed)
    }

    private func movieStarted(_ url: URL) {
        if let drainingMovieURL, sameFile(drainingMovieURL, url) {
            sessionQueue.async { [weak self] in self?.movieOutput.stopRecording() }
            return
        }
        guard activeKind == .video, videoPhase == .starting, isActiveMovie(url) else { return }
        let path = url.path
        sessionQueue.async {
            // Protected at rest. Ignored if the file cannot be updated.
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path)
        }
        if stopRequested {
            beginFinalizing()
            return
        }
        phaseWatchdog?.invalidate()
        phaseWatchdog = nil
        videoPhase = .recording
        isRecording = true
    }

    private func beginFinalizing() {
        videoPhase = .finalizing
        isRecording = false
        armPhaseWatchdog(seconds: 10)
        sessionQueue.async { [weak self] in
            self?.movieOutput.stopRecording()
        }
    }

    private func movieFinished(_ url: URL, error: Error?) {
        if finishDraining(url) { return }
        guard activeKind == .video, let active = activeMovieURL, sameFile(url, active) else {
            Self.removeFile(url)
            return
        }
        guard videoPhase != .saving else { return }

        // Auto-stop at the duration cap reports an error flagged as successfully finished.
        var recordedOK = true
        if let error {
            recordedOK = ((error as NSError).userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) == true
        }
        guard recordedOK, videoPhase != .starting, isReady, isAppActive, isPreviewVisible,
              photosAuthorized, cameraAuthorized, FileManager.default.fileExists(atPath: url.path) else {
            videoPhase = .idle
            finish(.failed)
            return
        }
        submitVideo(url)
    }

    /// Photos save of a finished, unsubmitted recording. Success is reported only after Photos confirms.
    private func submitVideo(_ url: URL) {
        videoPhase = .saving
        isRecording = false
        phaseWatchdog?.invalidate()
        phaseWatchdog = nil
        let token = requestToken
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
        }) { success, _ in
            DispatchQueue.main.async { [weak self] in
                Self.removeFile(url)
                guard let self, token == self.requestToken, self.activeKind == .video else { return }
                self.finish(success ? .completed : .failed)
            }
        }
    }

    private func finishDraining(_ url: URL) -> Bool {
        guard let drainingMovieURL, sameFile(drainingMovieURL, url) else { return false }
        Self.removeFile(url)
        self.drainingMovieURL = nil
        isBusy = false
        refreshReady()
        return true
    }

    private func discardVideo() {
        let wasRecording = videoPhase == .starting || videoPhase == .recording || videoPhase == .finalizing
        let url = activeMovieURL
        activeMovieURL = nil
        videoPhase = .idle
        isRecording = false
        stopRequested = false
        if wasRecording {
            drainingMovieURL = url
            sessionQueue.async { [weak self] in
                self?.movieOutput.stopRecording()
            }
        } else if let url {
            Self.removeFile(url)
        }
    }

    private func armPhaseWatchdog(seconds: TimeInterval) {
        phaseWatchdog?.invalidate()
        let token = requestToken
        phaseWatchdog = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, token == self.requestToken, self.activeKind == .video,
                  self.videoPhase == .starting || self.videoPhase == .finalizing else { return }
            self.finish(.failed)
        }
    }

    private func isActiveMovie(_ url: URL) -> Bool {
        guard let active = activeMovieURL else { return false }
        return sameFile(url, active)
    }

    private func sameFile(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    // MARK: - Temporary files

    private static var recordingDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("WearBridgeCamera", isDirectory: true)
    }

    /// Creates the protected, backup-excluded folder and returns a unique file URL inside it.
    private static func makeRecordingURL() throws -> URL {
        let dir = recordingDirectory
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var dirURL = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dirURL.setResourceValues(values)
        return dir.appendingPathComponent(UUID().uuidString, isDirectory: false).appendingPathExtension("mov")
    }

    /// Removes leftovers from earlier sessions. Called only when no recording is active.
    private static func purgeRecordings() {
        let items = (try? FileManager.default.contentsOfDirectory(at: recordingDirectory,
                                                                  includingPropertiesForKeys: nil)) ?? []
        items.forEach { removeFile($0) }
    }

    private static func removeFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Request state

    /// Starts a request. Only one photo or video request is active at a time.
    private func begin(_ kind: RequestKind, _ done: @escaping (ToolResultCode) -> Void) {
        capturePermit = CameraCapturePermit()
        statusMessage = nil
        requestToken += 1
        activeKind = kind
        isBusy = true
        completion = done
        cancelCode = nil
        shotInFlight = false
        saving = false
        pendingShotID = nil
        remaining = 0
    }

    /// Interrupts the active request for a loss of state. A video whose Photos save has already
    /// started cannot be discarded and completes from that save.
    private func interrupt(_ code: ToolResultCode) {
        guard activeKind != .none else { return }
        if activeKind == .video, videoPhase == .saving { return }
        finish(code)
    }

    /// Ends the current request exactly once and invalidates its pending callbacks.
    private func finish(_ code: ToolResultCode) {
        capturePermit.invalidate()
        if activeKind == .video && isPreviewOpen {
            statusMessage = code == .completed ? "Video saved to Photos." : "Video was not saved."
        }
        countdown?.invalidate()
        countdown = nil
        countdownSeconds = 0
        phaseWatchdog?.invalidate()
        phaseWatchdog = nil
        if activeKind == .video { discardVideo() }
        requestToken += 1
        activeKind = .none
        shotInFlight = false
        saving = false
        pendingShotID = nil
        cancelCode = nil
        remaining = 0
        isBusy = drainingMovieURL != nil
        let done = completion
        let waiters = stopWaiters
        completion = nil
        stopWaiters = []
        done?(code)
        waiters.forEach { $0(code) }
    }
}
