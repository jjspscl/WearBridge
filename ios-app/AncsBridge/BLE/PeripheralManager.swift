import CoreBluetooth
import Combine
import UIKit
import os.log

/// A bounded local history. Only allowlisted event kinds can reach the export.
final class ConnectionHistory: ObservableObject {
    enum Event: String, Codable, CaseIterable {
        case subscribed = "Watch subscribed"
        case disconnected = "Watch disconnected"
        case ready = "Bridge handshake received"
        case repair = "Repair requested"
        case bluetoothOff = "Bluetooth off"
        case bluetoothOn = "Bluetooth on"
        case denied = "Bluetooth access denied"
    }

    struct Entry: Codable {
        let event: Event
        let date: Date
    }

    @Published private(set) var entries: [Entry]
    private let defaults: UserDefaults
    private let key = "connectionHistory.v1"
    private static let limit = 30

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) }
        entries = Array((saved ?? []).prefix(Self.limit))
    }

    func record(_ event: Event, at date: Date = Date()) {
        entries = [Entry(event: event, date: date)] + entries.prefix(Self.limit - 1)
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }

    func clear() {
        entries = []
        defaults.removeObject(forKey: key)
    }

    var report: String {
        let counts = Event.allCases.map { event in
            "\(event.rawValue): \(entries.filter { $0.event == event }.count)"
        }
        return (["WearBridge connection diagnostics", "Most recent events: \(entries.count)"] + counts).joined(separator: "\n")
    }
}

/// Manages BLE for the WearBridge companion app.
///
/// Acts as both:
/// - CBPeripheralManager: advertises for initial watch pairing
/// - CBCentralManager: detects connected watches via system BLE connections
///
/// ANCS itself is system-managed — this class provides discoverability and
/// connection status tracking.
class PeripheralManager: NSObject, ObservableObject {

    private let logger = Logger(subsystem: "com.wearos.ancsbridge", category: "PeripheralManager")

    private var peripheralManager: CBPeripheralManager!
    private var centralManager: CBCentralManager!

    @Published var isAdvertising = false
    @Published var bluetoothState: CBManagerState = .unknown
    @Published var discoveredWatches: [DiscoveredWatch] = []
    /// True while a watch holds a subscription to the health-control
    /// characteristic — the practical "bridge connected" signal for UI.
    let history = ConnectionHistory()
    @Published private(set) var isWatchSubscribed = false {
        didSet {
            guard oldValue != isWatchSubscribed else { return }
            history.record(isWatchSubscribed ? .subscribed : .disconnected)
            if !isWatchSubscribed { lastBridgeSignal = nil }
        }
    }
    @Published private(set) var lastBridgeSignal: Date?
    let watchHeartbeat = PassthroughSubject<Void, Never>()

    let settingsStore = SettingsStore()
    let directory = WatchDirectory()
    @Published private(set) var subscribers: Set<UUID> = []
    @Published private(set) var matchCodes: [UUID: String] = [:]
    @Published private(set) var watchNotice: String?
    // Retain each actual subscription independently. Discovery CBPeripheral IDs
    // and display names are not evidence of an incoming CBCentral's identity.
    private var healthSubscriptions: [UUID: CBCentral] = [:]
    private var pendingPongs: Set<UUID> = []
    private var toolSubscriptions: [UUID: CBCentral] = [:]
    private var selectionGeneration = UUID()
    let selectionChanged = PassthroughSubject<Void, Never>()

    private var companionService: CBMutableService?
    private var statusCharacteristic: CBMutableCharacteristic?
    private var callStateCharacteristic: CBMutableCharacteristic?
    private var healthControlCharacteristic: CBMutableCharacteristic?
    private var healthDataCharacteristic: CBMutableCharacteristic?
    private var serviceAdded = false
    @Published private(set) var discoveryReady = false
    private lazy var watchList = WatchDiscovery(saved: loadPersistedWatches())
    // CoreBluetooth delegates and the control channel run on the main queue.
    private var healthPeer: CBCentral?
    private var receivedHello = false
    private var pendingHealthControl: [Data] = []
    let tools = CompanionTools()
    private var toolsCharacteristic: CBMutableCharacteristic?
    private var toolsPeer: CBCentral?
    private var restoredLegacyService: CBMutableService?
    private var resyncRequested = false
    private var pendingTools: [ToolFrame] = []

    /// Health bridge: decodes B6 batches, writes to HealthKit, acks via B5.
    let healthSyncManager = HealthSyncManager()

    /// Monitors phone call state via CallKit for live call status sync
    let callStateObserver = CallStateObserver()

    /// Standard BLE service UUIDs to probe for connected devices.
    /// Wear OS watches expose these standard GATT services.
    private static let probeServiceUUIDs: [CBUUID] = [
        CBUUID(string: "180A"),  // Device Information
        CBUUID(string: "180F"),  // Battery Service
        CBUUID(string: "1800"),  // Generic Access
        CBUUID(string: "1805"),  // Current Time Service
    ]

    override init() {
        super.init()
        if let trusted = tools.trustedPeer { directory.observe(trusted) }
        settingsStore.quarantineUnownedCaches(directory: directory)
        restoreSelection()
        peripheralManager = CBPeripheralManager(
            delegate: self,
            queue: nil,
            options: [
                CBPeripheralManagerOptionRestoreIdentifierKey: BLEConstants.restoreIdentifier
            ]
        )
        centralManager = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [
                CBCentralManagerOptionShowPowerAlertKey: false
            ]
        )

        // Wire up call state observer to push BLE notifications
        callStateObserver.onCallStateChanged = { [weak self] state in
            self?.notifyCallState(state)
        }
        // Wire up health bridge acks/time-sync through this manager's B5 characteristic
        healthSyncManager.channel = self
        tools.send = { [weak self] frame in self?.enqueueTool(frame) }
        tools.discardContact = { [weak self] id in
            self?.pendingTools.removeAll { $0.op == 9 && $0.id == id }
        }
        // Remote triggers live in SettingsStore, keyed by install nonce; pushed only for the bound HELLO
        healthSyncManager.triggersProvider = { [weak self] nonce in
            self?.settingsStore.triggers(for: nonce) ?? []
        }
        healthSyncManager.installSelector = { [weak self] nonce in
            self?.settingsStore.selectInstall(nonce)
        }
        // Fetched watch-app lists persist per install nonce (picker cache)
        healthSyncManager.appListPersister = { [weak self] nonce, date, apps in
            self?.settingsStore.setWatchApps(apps, fetchedAt: date, for: nonce)
        }
        // Start/stop based on setting
        updateCallStateObserving()
    }

    private func restoreSelection() {
        tools.selectWatch(directory.active)
        if let nonce = directory.selected?.nonce { settingsStore.selectInstall(nonce) }
        else { settingsStore.deselectInstall() }
    }

    private func updateSubscribers() {
        subscribers = Set(healthSubscriptions.keys).union(toolSubscriptions.keys)
        matchCodes = matchCodes.filter { toolSubscriptions[$0.key] != nil }
    }

    private func attachSelectedWatch() {
        guard let active = directory.active else { return }
        if healthPeer == nil, let peer = healthSubscriptions[active] {
            healthPeer = peer
            isWatchSubscribed = true
        }
        if toolsPeer == nil { toolsPeer = toolSubscriptions[active] }
    }

    private func endSelection() {
        selectionGeneration = UUID()
        // Ask a still-connected watch to discard its transient tools session.
        // Its new HELLO can only advertise a match code while on standby.
        if let peer = toolsPeer, let channel = toolsCharacteristic {
            let reset = ToolFrame(op: 126, id: 1, payload: []).data
            _ = peripheralManager.updateValue(reset, for: channel, onSubscribedCentrals: [peer])
        }
        clearHealthPeer()
        clearTools()
        healthSyncManager.clearWatchDisplay()
        settingsStore.deselectInstall()
        watchNotice = nil
        selectionChanged.send(())
    }

    func selectWatch(_ id: UUID) {
        guard !directory.allows(id), subscribers.contains(id) || directory.watches.contains(where: { $0.id == id }) else { return }
        endSelection()
        directory.select(id)
        restoreSelection()
        updateCallStateObserving()
        attachSelectedWatch()
        if toolsPeer != nil { requestToolsHello() }
        watchNotice = "On the selected watch, disconnect and reconnect WearBridge to start a fresh session."
    }

    func removeWatch(_ id: UUID) {
        guard directory.watches.contains(where: { $0.id == id }) else { return }
        let installs = directory.installs(for: id)
        let current = directory.allows(id)
        // Best effort only: an offline watch cannot receive a remote clear.
        if current, receivedHello {
            pendingHealthControl.removeAll()
            sendHealthControl(HealthControlCodec.encode(.triggerList(triggers: [])))
        }
        if current { pendingTools.removeAll() }
        tools.forgetWatch(id)
        if current { endSelection() }
        settingsStore.forgetInstalls(installs)
        Task { @MainActor in
            for nonce in installs {
                if !(await CoachReminders.deleteAll(nonce: nonce)) {
                    watchNotice = "Watch removed. Some protected coach data could not be deleted."
                }
            }
        }
        directory.remove(id)
        if current {
            restoreSelection()
            updateCallStateObserving()
        }
        matchCodes[id] = nil
    }

    /// Forgets offline system-discovery entries. Compared only with the discovery cache, never with directory identities.
    func forgetDiscovered(_ ids: Set<UUID>) {
        refreshConnectedWatches()
        if watchList.forgetOffline(ids) { persistWatchList() }
        discoveredWatches = watchList.rows
    }

    /// Discovery entries not seen for 30 days. Offered for cleanup only, never removed automatically.
    func unusedDiscoveryIDs(now: Date = Date()) -> Set<UUID> {
        watchList.unusedIDs(now: now)
    }

    /// Saved watches not connected for 30 days and not currently subscribed.
    func unusedWatchIDs(now: Date = Date()) -> Set<UUID> {
        directory.unusedIDs(now: now, online: subscribers)
    }

    /// Last system-discovery sighting of a discovery entry, if recorded.
    func discoveryLastSeen(_ id: UUID) -> Date? {
        watchList.saved.first { $0.id == id.uuidString }?.lastSeen
    }

    /// Start or stop call state observing based on the current setting.
    func updateCallStateObserving() {
        if directory.selected?.liveCalls == true {
            callStateObserver.startObserving()
        } else {
            callStateObserver.stopObserving()
        }
    }

    /// Push call state to all subscribed watches via BLE notification.
    private func notifyCallState(_ state: UInt8) {
        guard directory.selected?.liveCalls == true, let char = callStateCharacteristic else { return }
        let data = Data([state])
        guard let peer = char.subscribedCentrals?.first(where: { directory.allows($0.identifier) }) else { return }
        let sent = peripheralManager.updateValue(data, for: char, onSubscribedCentrals: [peer])
        let stateStr: String
        switch state {
        case BLEConstants.callStateRinging: stateStr = "ringing"
        case BLEConstants.callStateActive: stateStr = "active"
        case BLEConstants.callStateEnded: stateStr = "ended"
        default: stateStr = "idle"
        }
        logger.info("Call state BLE notify: \(stateStr), sent=\(sent)")
    }

    // MARK: - Connected Watch Discovery

    /// Query the system for BLE peripherals currently connected that look like watches.
    /// Merges with persisted watches so offline ones still appear in the list.
    func refreshConnectedWatches() {
        guard centralManager.state == .poweredOn else { return }

        // CoreBluetooth returns peripherals matching ANY listed service. This
        // display-only lookup is independent of GATT subscriptions and pairing.
        let devices = centralManager.retrieveConnectedPeripherals(withServices: Self.probeServiceUUIDs)
        var connected: [UUID: String] = [:]
        for device in devices {
            // Previously discovered devices can temporarily lose their name.
            connected[device.identifier] = device.name ?? ""
        }
        if watchList.merge(connected, now: Date()) { persistWatchList() }
        if discoveredWatches != watchList.rows { discoveredWatches = watchList.rows }
    }

    // MARK: - Watch Persistence

    private static let persistedWatchesKey = "persistedWatches"

    private func persistWatchList() {
        guard let data = try? JSONEncoder().encode(watchList.saved) else { return }
        UserDefaults.standard.set(data, forKey: Self.persistedWatchesKey)
    }

    private func loadPersistedWatches() -> [PersistedWatch] {
        guard let data = UserDefaults.standard.data(forKey: Self.persistedWatchesKey),
              let watches = try? JSONDecoder().decode([PersistedWatch].self, from: data) else {
            return []
        }
        return watches
    }

    // MARK: - Advertising

    func startAdvertising() {
        guard peripheralManager.state == .poweredOn else {
            logger.warning("Cannot advertise: Bluetooth not powered on")
            return
        }

        if peripheralManager.isAdvertising {
            isAdvertising = true
            return
        }

        peripheralManager.startAdvertising([
            CBAdvertisementDataLocalNameKey: BLEConstants.advertisingLocalName,
            CBAdvertisementDataServiceUUIDsKey: [BLEConstants.companionServiceUUID]
        ])

        logger.info("Started advertising as '\(BLEConstants.advertisingLocalName)'")
    }

    func stopAdvertising() {
        peripheralManager.stopAdvertising()
        isAdvertising = false
        logger.info("Stopped advertising")
    }

    private func setupServices() {
        guard !serviceAdded else { return }

        statusCharacteristic = CBMutableCharacteristic(
            type: BLEConstants.connectionStatusUUID,
            properties: [.read, .notify],
            value: nil,
            permissions: [.readable]
        )

        let quickReplyCharacteristic = CBMutableCharacteristic(
            type: BLEConstants.quickReplyCharacteristicUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )

        callStateCharacteristic = CBMutableCharacteristic(
            type: BLEConstants.callStateCharacteristicUUID,
            properties: [.read, .notify],
            value: nil,
            permissions: [.readable]
        )

        healthControlCharacteristic = CBMutableCharacteristic(
            type: BLEConstants.healthControlCharacteristicUUID,
            // B5: watch writes HELLO/PING; iOS notifies ACK/TIME_SYNC/PONG; readable as time-sync snapshot
            properties: [.read, .notify, .notifyEncryptionRequired, .write, .writeWithoutResponse],
            value: nil,
            permissions: [.readable, .writeable, .readEncryptionRequired, .writeEncryptionRequired]
        )

        healthDataCharacteristic = CBMutableCharacteristic(
            type: BLEConstants.healthDataCharacteristicUUID,
            // B6: watch writes TLV record batches (one complete batch per write)
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable, .writeEncryptionRequired]
        )

        toolsCharacteristic = CBMutableCharacteristic(
            type: BLEConstants.toolsUUID, properties: [.notify, .notifyEncryptionRequired, .write],
            value: nil, permissions: [.writeable, .writeEncryptionRequired]
        )
        companionService = CBMutableService(
            type: BLEConstants.companionServiceUUID,
            primary: true
        )
        companionService?.characteristics = [
            statusCharacteristic!,
            quickReplyCharacteristic,
            callStateCharacteristic!,
            healthControlCharacteristic!,
            healthDataCharacteristic!,
            toolsCharacteristic!
        ]

        peripheralManager.add(companionService!)
        serviceAdded = true
        logger.info("Companion service added")
    }
}

// MARK: - CBPeripheralManagerDelegate
extension PeripheralManager: CBPeripheralManagerDelegate {

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if bluetoothState != .unknown, bluetoothState != peripheral.state {
            switch peripheral.state {
            case .poweredOff: history.record(.bluetoothOff)
            case .poweredOn: history.record(.bluetoothOn)
            case .unauthorized: history.record(.denied)
            default: break
            }
        }
        bluetoothState = peripheral.state
        if peripheral.state != .poweredOn {
            clearHealthPeer()
            clearTools()
            healthSubscriptions.removeAll()
            pendingPongs.removeAll()
            toolSubscriptions.removeAll()
            updateSubscribers()
        }
        logger.info("Peripheral Bluetooth state: \(peripheral.state.rawValue)")

        switch peripheral.state {
        case .poweredOn:
            if let legacy = restoredLegacyService {
                peripheral.remove(legacy)
                restoredLegacyService = nil
            }
            setupServices()
            if toolsPeer != nil, tools.connectedPeer == nil { requestToolsHello() }
            if settingsStore.autoAdvertise {
                startAdvertising()
            }
        case .poweredOff:
            serviceAdded = false
            isAdvertising = false
            discoveredWatches = []
        default:
            break
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            logger.error("Failed to start advertising: \(error.localizedDescription)")
            isAdvertising = false
        } else {
            isAdvertising = true
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        let id = central.identifier
        switch characteristic.uuid {
        case BLEConstants.toolsUUID: toolSubscriptions[id] = central
        case BLEConstants.healthControlCharacteristicUUID: healthSubscriptions[id] = central
        default: return
        }
        updateSubscribers()
        let before = directory.active
        directory.observe(id)
        if before != directory.active { restoreSelection() }
        attachSelectedWatch()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        let id = central.identifier
        if characteristic.uuid == BLEConstants.toolsUUID {
            toolSubscriptions[id] = nil
            if id == toolsPeer?.identifier { clearTools() }
        }
        if characteristic.uuid == BLEConstants.healthControlCharacteristicUUID {
            healthSubscriptions[id] = nil
            pendingPongs.remove(id)
            if id == healthPeer?.identifier { clearHealthPeer() }
        }
        updateSubscribers()
    }

    private func clearHealthPeer() {
        pendingHealthControl.removeAll()
        healthPeer = nil
        receivedHello = false
        isWatchSubscribed = false
        healthSyncManager.resetLink()
    }

    private func clearTools() {
        toolsPeer = nil
        resyncRequested = false
        pendingTools.removeAll()
        tools.disconnect()
    }

    private func requestToolsHello() {
        guard !resyncRequested, toolsPeer != nil else { return }
        resyncRequested = true
        enqueueTool(ToolFrame(op: 126, id: 1, payload: []))
    }

    private func enqueueTool(_ frame: ToolFrame) {
        guard let peer = toolsPeer, frame.data.count <= peer.maximumUpdateValueLength else { return }
        if frame.op == 2 {
            // Superseded state and unsent private data must not survive revocation.
            let mask = frame.payload.first ?? 0
            pendingTools.removeAll {
                $0.op == 2 || $0.op == 16 || ($0.op == 17 && mask & 7 != 7) ||
                ($0.op == 9 && mask & 16 == 0) || ($0.op == 7 && mask & 8 == 0)
            }
        } else if frame.op == ToolOp.cameraState.rawValue || frame.op == ToolOp.countdown.rawValue {
            // Backpressure must not replay obsolete countdown ticks or recording state.
            pendingTools.removeAll { $0.op == frame.op }
        } else if frame.op == ToolOp.result.rawValue {
            pendingTools.removeAll { $0.op == ToolOp.countdown.rawValue && $0.id == frame.id }
        } else if frame.op == 10 {
            pendingTools.removeAll { $0.op == 9 }
        } else if frame.op == 8 {
            pendingTools.removeAll { $0.op == 7 }
        }
        guard pendingTools.count < 128 || frame.op == 2 || frame.op == 8 || frame.op == 10 else { return }
        pendingTools.append(frame)
        drainTools()
    }

    private func drainTools() {
        guard let peer = toolsPeer, let channel = toolsCharacteristic else { return }
        while let frame = pendingTools.first {
            guard peripheralManager.updateValue(frame.data, for: channel, onSubscribedCentrals: [peer]) else { return }
            pendingTools.removeFirst()
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == BLEConstants.connectionStatusUUID {
            request.value = Data([0x01])
            peripheral.respond(to: request, withResult: .success)
        } else if request.characteristic.uuid == BLEConstants.callStateCharacteristicUUID {
            guard directory.allows(request.central.identifier), directory.selected?.liveCalls == true else {
                peripheral.respond(to: request, withResult: .insufficientAuthorization)
                return
            }
            request.value = Data([callStateObserver.currentState])
            peripheral.respond(to: request, withResult: .success)
        } else if request.characteristic.uuid == BLEConstants.healthControlCharacteristicUUID {
            // Time-sync snapshot without subscribing
            let epochMs = Int64(Date().timeIntervalSince1970 * 1000)
            request.value = HealthControlCodec.encode(.timeSync(epochMs: epochMs))
            peripheral.respond(to: request, withResult: .success)
        } else {
            peripheral.respond(to: request, withResult: .attributeNotFound)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        // Respond once for the entire ATT transaction. Validate before applying any writes.
        guard let first = requests.first else { return }
        // Standby and pre-HELLO watches still need watchdog PONGs. Keep these
        // separate from the selected installation's data and ACKs.
        if requests.count == 1, first.offset == 0,
           first.characteristic.uuid == BLEConstants.healthControlCharacteristicUUID,
           first.value == HealthControlCodec.encode(.ping), !receivedHello || !directory.allows(first.central.identifier),
           healthSubscriptions[first.central.identifier] != nil {
            pendingPongs.insert(first.central.identifier)
            drainPongs()
            peripheral.respond(to: first, withResult: .success)
            return
        }
        if requests.count == 1, first.characteristic.uuid == BLEConstants.toolsUUID,
           !directory.allows(first.central.identifier), toolSubscriptions[first.central.identifier] != nil,
           first.offset == 0, let data = first.value, let frame = ToolFrame.decode(data),
           frame.op == ToolOp.hello.rawValue, frame.payload.isEmpty, frame.id > 0 {
            matchCodes[first.central.identifier] = ToolConfirmationCode.make(frame.id)
            peripheral.respond(to: first, withResult: .success)
            return
        }
        guard requests.allSatisfy({ directory.allows($0.central.identifier) }) else {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        if requests.contains(where: { $0.characteristic.uuid == BLEConstants.toolsUUID }) {
            guard requests.count == 1, first.offset == 0, let data = first.value,
                  let frame = ToolFrame.decode(data) else {
                peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
                return
            }
            guard first.central.identifier == toolsPeer?.identifier else {
                peripheral.respond(to: first, withResult: .insufficientAuthorization)
                return
            }
            if tools.connectedPeer == nil && frame.op != 1 {
                peripheral.respond(to: first, withResult: .insufficientAuthorization)
                requestToolsHello()
                return
            }
            if frame.op == 1 {
                matchCodes[first.central.identifier] = nil
                resyncRequested = false
                pendingTools.removeAll { $0.op == 126 }
            }
            peripheral.respond(to: first, withResult: .success)
            tools.receive(frame, peer: first.central.identifier)
            return
        }
        for request in requests {
            let uuid = request.characteristic.uuid
            guard uuid == BLEConstants.healthControlCharacteristicUUID || uuid == BLEConstants.healthDataCharacteristicUUID else { continue }
            guard request.central.identifier == healthPeer?.identifier else {
                peripheral.respond(to: first, withResult: .insufficientAuthorization)
                return
            }
            guard request.offset == 0, let data = request.value, !data.isEmpty else {
                peripheral.respond(to: first, withResult: .invalidAttributeValueLength)
                return
            }
            if uuid == BLEConstants.healthControlCharacteristicUUID,
               case .hello(let nonce, _, _)? = try? HealthControlCodec.decode(data),
               !directory.canBind(nonce, to: request.central.identifier) {
                watchNotice = "This installation is already linked to another watch. Health sync is paused."
                pendingHealthControl.removeAll()
                receivedHello = false
                lastBridgeSignal = nil
                healthSyncManager.resetLink()
                peripheral.respond(to: first, withResult: .insufficientAuthorization)
                return
            }
            if uuid == BLEConstants.healthDataCharacteristicUUID && !receivedHello {
                peripheral.respond(to: first, withResult: .unlikelyError)
                return
            }
        }
        for request in requests {
            if request.characteristic.uuid == BLEConstants.quickReplyCharacteristicUUID,
               let data = request.value,
               let payload = String(data: data, encoding: .utf8) {
                logger.debug("Quick reply received")
                handleQuickReply(payload)
            } else if request.characteristic.uuid == BLEConstants.healthControlCharacteristicUUID,
                      let data = request.value {
                // Transport ignores unknown health-control commands entirely (no heartbeat, no HELLO state).
                guard let command = data.first, HealthControlCommand(rawValue: command) != nil else { continue }
                let decoded = try? HealthControlCodec.decode(data)
                if case .hello(let nonce, _, _)? = decoded {
                    guard directory.bind(nonce, to: request.central.identifier) else { continue }
                    watchNotice = nil
                    pendingHealthControl.removeAll()
                    receivedHello = true
                    directory.markConnected(request.central.identifier, at: Date())
                    history.record(.ready)
                }
                if receivedHello, decoded != nil { lastBridgeSignal = Date() }
                healthSyncManager.handleControlWrite(data, from: request.central.identifier)
                watchHeartbeat.send(())
            } else if request.characteristic.uuid == BLEConstants.healthDataCharacteristicUUID,
                      let data = request.value {
                logger.debug("Health data batch (\(data.count) bytes)")
                healthSyncManager.handleDataWrite(data)
            }
        }
        peripheral.respond(to: first, withResult: .success)
    }

    // MARK: - Health control channel

    /// Sends a control notification (ACK/TIME_SYNC/PONG) to subscribed watches.
    /// If the BLE buffer is full the message is queued and flushed on
    /// peripheralManagerIsReady(toUpdateSubscribers:).
    @discardableResult
    func sendHealthControl(_ data: Data) -> Bool {
        guard let peer = healthPeer, receivedHello, healthControlCharacteristic != nil else { return false }
        let limit = peer.maximumUpdateValueLength
        let wasEmpty = pendingHealthControl.isEmpty
        if data.count <= limit {
            pendingHealthControl.append(data)
        } else if case .ack(let ids)? = try? HealthControlCodec.decode(data), limit >= 10 {
            let capacity = (limit - 2) / 8
            for start in stride(from: 0, to: ids.count, by: capacity) {
                let chunk = Array(ids[start...].prefix(capacity))
                pendingHealthControl.append(HealthControlCodec.encode(.ack(recordIds: chunk)))
            }
        } else {
            logger.warning("Control message exceeds negotiated notification length")
            return false
        }
        if wasEmpty { drainHealthControl() }
        return true
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        drainPongs()
        drainHealthControl()
        drainTools()
    }

    private func drainPongs() {
        guard let char = healthControlCharacteristic else { return }
        for id in pendingPongs {
            if let peer = healthSubscriptions[id],
               !peripheralManager.updateValue(HealthControlCodec.encode(.pong), for: char, onSubscribedCentrals: [peer]) { return }
            pendingPongs.remove(id)
        }
    }

    private func drainHealthControl() {
        guard let peer = healthPeer, let char = healthControlCharacteristic else { return }
        while let data = pendingHealthControl.first {
            guard peripheralManager.updateValue(data, for: char, onSubscribedCentrals: [peer]) else { return }
            pendingHealthControl.removeFirst()
        }
    }

    private func handleQuickReply(_ payload: String) {
        let generation = selectionGeneration
        DispatchQueue.main.async { [weak self] in
            guard self?.selectionGeneration == generation else { return }
            QuickReplyLauncher.shared.deliver(payload)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String: Any]) {
        logger.info("Restoring peripheral manager state")
        if let services = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService],
           let service = services.first(where: { $0.uuid == BLEConstants.companionServiceUUID }) {
            // Removal is legal only after the manager returns to poweredOn.
            guard service.characteristics?.contains(where: { $0.uuid == BLEConstants.toolsUUID }) == true else {
                restoredLegacyService = service
                return
            }
            companionService = service
            serviceAdded = true
            for case let char as CBMutableCharacteristic in service.characteristics ?? [] {
                switch char.uuid {
                case BLEConstants.connectionStatusUUID: statusCharacteristic = char
                case BLEConstants.callStateCharacteristicUUID: callStateCharacteristic = char
                case BLEConstants.toolsUUID:
                    toolsCharacteristic = char
                    for peer in char.subscribedCentrals ?? [] { toolSubscriptions[peer.identifier] = peer }
                case BLEConstants.healthDataCharacteristicUUID: healthDataCharacteristic = char
                case BLEConstants.healthControlCharacteristicUUID:
                    healthControlCharacteristic = char
                    for peer in char.subscribedCentrals ?? [] { healthSubscriptions[peer.identifier] = peer }
                default: break
                }
            }
        }
        updateSubscribers()
        if subscribers.count == 1, let only = subscribers.first { directory.observe(only) }
        restoreSelection()
        attachSelectedWatch()
        if peripheral.isAdvertising {
            isAdvertising = true
        }
    }
}

// MARK: - CBCentralManagerDelegate
extension PeripheralManager: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logger.info("Central Bluetooth state: \(central.state.rawValue)")

        discoveryReady = central.state == .poweredOn
        if !discoveryReady && !discoveredWatches.isEmpty { discoveredWatches = [] }
    }
}

extension PeripheralManager: HealthControlChannel {}

// MARK: - DiscoveredWatch Model
struct DiscoveredWatch: Identifiable, Equatable {
    let id: UUID
    let name: String
    let isConnected: Bool
}

// MARK: - Persisted Watch (for offline display)
struct PersistedWatch: Codable, Equatable {
    let id: String // UUID string
    let name: String
    /// Last system-discovery sighting. Nil for entries saved by earlier builds.
    var lastSeen: Date? = nil
}

/// Only identity or display name changes need persistence. Link changes are
/// transient and input order must not cause a redraw on every poll.
struct WatchDiscovery {
    private static let patterns = ["pixel watch", "galaxy watch", "ticwatch", "fossil", "oppo watch",
                                   "oneplus watch", "mobvoi", "wear os", "ancs"]
    /// A refreshed last-seen time is persisted at most once per day. Legacy entries without a time get one on first sighting.
    static let lastSeenPersistInterval: TimeInterval = 86_400
    /// Offline watches unused this long are offered for cleanup.
    static let unusedInterval: TimeInterval = 30 * 86_400
    private(set) var saved: [PersistedWatch]
    private(set) var rows: [DiscoveredWatch] = []
    private var online = Set<UUID>()

    init(saved: [PersistedWatch]) { self.saved = saved }

    /// Returns true only when the persisted list changed (new or renamed watch, or a
    /// throttled last-seen refresh). Link state alone never returns true.
    mutating func merge(_ connected: [UUID: String], now: Date = Date()) -> Bool {
        // Do not retain unrelated accessory names or identifiers in the cache.
        var nextOnline = Set<UUID>()
        var changed = false
        for (id, name) in connected {
            if let index = saved.firstIndex(where: { $0.id == id.uuidString }) {
                nextOnline.insert(id)
                if !name.isEmpty, saved[index].name != name {
                    saved[index] = PersistedWatch(id: id.uuidString, name: name, lastSeen: now)
                    changed = true
                } else {
                    changed = touch(index, at: now) || changed
                }
            } else {
                let lower = name.lowercased()
                guard Self.patterns.contains(where: { lower.contains($0) }) else { continue }
                nextOnline.insert(id)
                saved.append(PersistedWatch(id: id.uuidString, name: name, lastSeen: now))
                changed = true
            }
        }
        online = nextOnline
        rows = buildRows()
        return changed
    }

    /// Removes saved entries that are offline. Connected ids are ignored.
    mutating func forgetOffline(_ ids: Set<UUID>) -> Bool {
        let targets = ids.subtracting(online)
        let before = saved.count
        saved.removeAll { watch in
            guard let id = UUID(uuidString: watch.id) else { return false }
            return targets.contains(id)
        }
        guard saved.count != before else { return false }
        rows = buildRows()
        return true
    }

    /// Offline entries with a known last-seen date older than `unusedInterval`.
    func unusedIDs(now: Date) -> Set<UUID> {
        Set(saved.compactMap { watch -> UUID? in
            guard let id = UUID(uuidString: watch.id), !online.contains(id),
                  let last = watch.lastSeen, now.timeIntervalSince(last) > Self.unusedInterval else { return nil }
            return id
        })
    }

    /// Returns true when the persisted value must be written. Legacy entries (nil time) are
    /// persisted once they gain a time, so the first sighting survives restarts.
    private mutating func touch(_ index: Int, at now: Date) -> Bool {
        guard let last = saved[index].lastSeen else {
            saved[index].lastSeen = now
            return true
        }
        guard now.timeIntervalSince(last) >= Self.lastSeenPersistInterval else { return false }
        saved[index].lastSeen = now
        return true
    }

    private func buildRows() -> [DiscoveredWatch] {
        saved.compactMap { watch -> DiscoveredWatch? in
            guard let id = UUID(uuidString: watch.id) else { return nil }
            return DiscoveredWatch(id: id, name: watch.name, isConnected: online.contains(id))
        }.sorted { a, b in
            if a.isConnected != b.isConnected { return a.isConnected }
            return a.name == b.name ? a.id.uuidString < b.id.uuidString : a.name < b.name
        }
    }
}
