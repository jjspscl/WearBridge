import Combine
import Foundation
import UIKit

/// Selected contact, held in memory only.
struct ToolSelectedContact: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let number: String
}

/// Companion tools controller (B7). Main queue only; intentionally not actor-isolated.
/// The BLE layer sets `send`, forwards inbound frames to `receive`, and calls `disconnect()`.
final class CompanionTools: ObservableObject {
    static let maxSelectedContacts = 5
    static let findDuration: TimeInterval = 30

    /// Outbound frame sink supplied by the BLE layer. Called on the main queue.
    var send: ((ToolFrame) -> Void)?
    var discardContact: ((UInt32) -> Void)?
    // Bind each presented picker to the exact grant and HELLO that opened it.
    @Published private(set) var contactSession = UUID()

    @Published private(set) var trustedPeer: UUID?
    @Published private(set) var pendingPeer: UUID?
    @Published private(set) var pendingCode: String?
    @Published private(set) var pendingReplacesTrust = false
    @Published private(set) var connectedPeer: UUID?
    @Published private(set) var sessionTrusted = false
    @Published private(set) var grants = ToolGrants.none
    @Published private(set) var selectedContacts: [ToolSelectedContact] = []
    @Published private(set) var contactStatus: String?
    private var contactTransfer: (id: UInt32, contact: ToolSelectedContact)?
    private var contactTimer: Timer?
    @Published private(set) var cameraReady = false
    @Published private(set) var captureActive = false
    @Published private(set) var ringing = false
    @Published private(set) var findingWatch = false

    let camera = ToolCameraController()
    let ring = ToolRingController()

    private let store: ToolTrustStore
    private var session = ToolSession()
    private var helloID: UInt32?
    private var phoneID: UInt32
    private var findID: UInt32?
    private var findTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    init(store: ToolTrustStore = ToolTrustStore()) {
        self.store = store
        phoneID = UInt32.random(in: 1...0x7FFF_FFFF)
        trustedPeer = store.trustedPeer
        grants = trustedPeer == nil ? .none : store.grants

        camera.$isReady
            .sink { [weak self] ready in
                self?.cameraReady = ready
                self?.sendState()
            }
            .store(in: &cancellables)
        camera.$isBusy
            .sink { [weak self] busy in self?.captureActive = busy }
            .store(in: &cancellables)
        ring.$isRinging
            .sink { [weak self] active in self?.ringing = active }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.appDidEnterBackground()
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - Status

    var statusText: String {
        if pendingPeer != nil { return "Confirm the code on both devices" }
        guard connectedPeer != nil else {
            return trustedPeer == nil ? "No trusted watch" : "Watch not connected"
        }
        guard sessionTrusted else { return "Watch not trusted" }
        if captureActive { return "Capture in progress" }
        if ringing || findingWatch { return "Alert active" }
        return "Tools ready"
    }

    var canShareContacts: Bool {
        sessionTrusted && grants.contacts && connectedPeer != nil && contactTransfer == nil
    }

    var canFindWatch: Bool {
        sessionTrusted && grants.ring && connectedPeer != nil && findID == nil
    }

    // MARK: - Inbound

    /// Handles HELLO, watch commands and watch RESULT frames from `peer`.
    func receive(_ frame: ToolFrame, peer: UUID) {
        guard connectedPeer == nil || connectedPeer == peer,
              let op = ToolOp(rawValue: frame.op), session.accept(frame) else { return }
        switch op {
        case .hello:
            handleHello(id: frame.id, peer: peer)
        case .capture, .flip, .cancel, .ring, .stop:
            guard connectedPeer == peer, helloID != nil else { return }
            handleCommand(frame, op: op)
        case .result:
            handleWatchResult(frame, peer: peer)
        case .state, .contact, .clear:
            return // phone-to-watch only
        }
    }

    /// Clears transfers, alerts, capture and session state. Pending trust is dropped.
    func disconnect() {
        resetSession()
        connectedPeer = nil
        helloID = nil
        session = ToolSession()
        pendingPeer = nil
        pendingCode = nil
        pendingReplacesTrust = false
    }

    private func handleHello(id: UInt32, peer: UUID) {
        if let current = connectedPeer, current != peer { return } // one watch at a time
        resetSession()
        connectedPeer = peer
        helloID = id

        if peer == trustedPeer {
            sessionTrusted = true
        } else {
            sessionTrusted = false
            pendingPeer = peer
            pendingCode = ToolConfirmationCode.make(id)
            pendingReplacesTrust = trustedPeer != nil
        }
        sendState()
    }

    private func handleCommand(_ frame: ToolFrame, op: ToolOp) {
        guard sessionTrusted else {
            reply(frame.id, .denied)
            return
        }

        switch op {
        case .capture:
            guard let request = ToolCaptureRequest.parse(frame.payload) else {
                reply(frame.id, .failed)
                return
            }
            guard grants.camera else {
                reply(frame.id, .denied)
                return
            }
            guard !camera.isBusy else {
                reply(frame.id, .unavailable)
                return
            }
            let session = helloID
            let peerForCapture = connectedPeer
            camera.capture(delay: request.delay, count: request.count) { [weak self] code in
                guard let self, self.helloID == session, self.connectedPeer == peerForCapture else { return }
                self.reply(frame.id, code)
            }

        case .flip:
            guard grants.camera else {
                reply(frame.id, .denied)
                return
            }
            let switched = !camera.isBusy && camera.flip()
            reply(frame.id, switched ? .completed : .unavailable)

        case .cancel:
            if camera.isBusy {
                camera.cancel()
                reply(frame.id, .completed)
            } else {
                reply(frame.id, .unavailable)
            }

        case .ring:
            guard grants.ring else {
                reply(frame.id, .denied)
                return
            }
            let session = helloID
            ring.start { [weak self] result in
                guard let self, self.helloID == session, self.sessionTrusted else { return }
                self.reply(frame.id, result)
            }

        case .stop:
            ring.stop()
            stopFindWatch(sendStop: false)
            reply(frame.id, .completed)

        default:
            break
        }
    }

    private func handleWatchResult(_ frame: ToolFrame, peer: UUID) {
        guard connectedPeer == peer, sessionTrusted else { return }
        if let transfer = contactTransfer, transfer.id == frame.id {
            clearTransfer()
            if frame.payload.first == ToolResultCode.completed.rawValue {
                selectedContacts.append(transfer.contact)
            } else {
                contactStatus = "Watch rejected contact. Choose again to retry."
            }
            return
        }
        guard frame.id == findID else { return }
        if frame.payload.first != ToolResultCode.completed.rawValue {
            stopFindWatch(sendStop: false)
        }
    }

    // MARK: - Trust and consent

    /// Confirms the pending code. Persists the peer only after this call.
    func confirmPendingPeer() {
        guard let peer = pendingPeer else { return }
        if trustedPeer != peer {
            grants = .none
        }
        trustedPeer = peer
        store.trustedPeer = peer
        store.grants = grants
        pendingPeer = nil
        pendingCode = nil
        pendingReplacesTrust = false
        if connectedPeer == peer {
            sessionTrusted = true
            sendState()
        }
    }

    func rejectPendingPeer() {
        pendingPeer = nil
        pendingCode = nil
        pendingReplacesTrust = false
    }

    func setGrant(_ kind: ToolGrantKind, _ enabled: Bool) {
        guard trustedPeer != nil else { return }
        switch kind {
        case .camera:
            grants.camera = enabled
            if !enabled { camera.close() }
        case .ring:
            grants.ring = enabled
            if !enabled { stopRinging() }
        case .contacts:
            grants.contacts = enabled
            if !enabled { clearContacts() }
        }
        store.grants = grants
        sendState()
    }

    /// Removes trust, grants and selected contacts. Sends CLEAR and STATE 0 when connected.
    func revokeTrust() {
        contactSession = UUID()
        if sessionTrusted {
            send?(ToolFrame(op: ToolOp.clear.rawValue, id: nextPhoneID(), payload: []))
        }
        camera.close()
        ring.stop()
        stopFindWatch(sendStop: false)
        clearTransfer()
        selectedContacts = []

        trustedPeer = nil
        grants = .none
        store.clear()

        if connectedPeer != nil {
            sessionTrusted = false
            sendState()
        }
    }

    // MARK: - Camera

    func cancelCapture() {
        camera.cancel()
    }

    // MARK: - Ring and find

    /// Phone-initiated find for the watch. Remote alert stops after 30 seconds.
    func findWatch() {
        guard canFindWatch else { return }
        let id = nextPhoneID()
        findID = id
        findingWatch = true
        send?(ToolFrame(op: ToolOp.ring.rawValue, id: id, payload: []))
        findTimer = Timer.scheduledTimer(withTimeInterval: Self.findDuration, repeats: false) { [weak self] _ in
            self?.stopFindWatch(sendStop: true)
        }
    }

    /// Stops local ring and any phone-initiated find, sending STOP to the watch.
    func stopRinging() {
        let wasActive = ring.isRinging || findID != nil
        ring.stop()
        stopFindWatch(sendStop: false)
        if wasActive, connectedPeer != nil, sessionTrusted {
            send?(ToolFrame(op: ToolOp.stop.rawValue, id: nextPhoneID(), payload: []))
        }
    }

    private func stopFindWatch(sendStop: Bool) {
        findTimer?.invalidate()
        findTimer = nil
        guard findID != nil else { return }
        findID = nil
        findingWatch = false
        if sendStop, connectedPeer != nil, sessionTrusted {
            send?(ToolFrame(op: ToolOp.stop.rawValue, id: nextPhoneID(), payload: []))
        }
    }

    // MARK: - Contacts

    /// Sends one selected contact as a CONTACT transfer with a fresh phone-generated ID.
    @discardableResult
    func addContact(name: String, number: String) -> Bool {
        guard canShareContacts, selectedContacts.count < Self.maxSelectedContacts else { return false }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNumber = number.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = nextPhoneID()
        guard let frames = ToolContactChunker.frames(name: cleanName, number: cleanNumber, id: id) else {
            return false
        }
        contactTransfer = (id, ToolSelectedContact(name: cleanName, number: cleanNumber))
        contactStatus = "Waiting for watch confirmation…"
        contactTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            guard let self, self.contactTransfer?.id == id else { return }
            self.clearTransfer()
            self.contactStatus = "Delivery unconfirmed. Check the watch or choose the contact again."
        }
        frames.forEach { send?($0) }
        return true
    }

    private func clearTransfer() {
        if let transfer = contactTransfer { discardContact?(transfer.id) }
        contactTimer?.invalidate()
        contactTimer = nil
        contactTransfer = nil
        contactStatus = nil
    }

    /// Clears phone and watch contacts.
    func clearContacts() {
        contactSession = UUID()
        clearTransfer()
        selectedContacts.removeAll()
        if sessionTrusted {
            send?(ToolFrame(op: ToolOp.clear.rawValue, id: nextPhoneID(), payload: []))
        }
    }

    // MARK: - Helpers

    private func appDidEnterBackground() {
        ring.appDidEnterBackground()
    }

    private func resetSession() {
        contactSession = UUID()
        clearTransfer()
        camera.close()
        ring.stop()
        stopFindWatch(sendStop: false)
        selectedContacts = []
        sessionTrusted = false
    }

    private func stateMask() -> ToolStateMask {
        guard sessionTrusted else { return [] }
        var mask: ToolStateMask = [.trusted]
        if grants.camera { mask.insert(.cameraAllowed) }
        if grants.camera && cameraReady { mask.insert(.cameraReady) }
        if grants.ring { mask.insert(.ringAllowed) }
        if grants.contacts { mask.insert(.contactsAllowed) }
        return mask
    }

    private func sendState() {
        guard connectedPeer != nil, let id = helloID else { return }
        send?(ToolFrame(op: ToolOp.state.rawValue, id: id, payload: [stateMask().rawValue]))
    }

    private func reply(_ id: UInt32, _ code: ToolResultCode) {
        guard connectedPeer != nil else { return }
        send?(ToolFrame(op: ToolOp.result.rawValue, id: id, payload: [code.rawValue]))
    }

    private func nextPhoneID() -> UInt32 {
        phoneID = phoneID &+ 1
        if phoneID == 0 { phoneID = 1 }
        return phoneID
    }
}
