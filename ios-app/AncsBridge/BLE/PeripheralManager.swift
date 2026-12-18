import CoreBluetooth
import Combine
import UIKit
import os.log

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
    @Published private(set) var isWatchSubscribed = false
    let watchHeartbeat = PassthroughSubject<Void, Never>()

    let settingsStore = SettingsStore()

    private var companionService: CBMutableService?
    private var statusCharacteristic: CBMutableCharacteristic?
    private var callStateCharacteristic: CBMutableCharacteristic?
    private var healthControlCharacteristic: CBMutableCharacteristic?
    private var healthDataCharacteristic: CBMutableCharacteristic?
    private var serviceAdded = false
    private var scanTimer: Timer?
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

    /// Known Wear OS watch name patterns
    private static let watchNamePatterns = [
        "pixel watch", "galaxy watch", "ticwatch", "fossil",
        "oppo watch", "oneplus watch", "mobvoi", "wear os",
        "ancs"  // Our own app's advertised name during pairing
    ]

    override init() {
        super.init()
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
        // Remote triggers live in SettingsStore; pushed after HELLO and on edits
        healthSyncManager.triggersProvider = { [weak self] in
            self?.settingsStore.remoteTriggers ?? []
        }
        // Fetched watch-app lists persist via SettingsStore (picker cache)
        healthSyncManager.appListPersister = { [weak self] apps in
            self?.settingsStore.watchApps = apps
            self?.settingsStore.watchAppsFetchedAt = Date()
        }
        // Start/stop based on setting
        updateCallStateObserving()
    }

    /// Start or stop call state observing based on the current setting.
    func updateCallStateObserving() {
        if settingsStore.liveCallStatus {
            callStateObserver.startObserving()
        } else {
            callStateObserver.stopObserving()
        }
    }

    /// Push call state to all subscribed watches via BLE notification.
    private func notifyCallState(_ state: UInt8) {
        guard let char = callStateCharacteristic else { return }
        let data = Data([state])
        let sent = peripheralManager.updateValue(data, for: char, onSubscribedCentrals: nil)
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

        var found: [UUID: CBPeripheral] = [:]

        // Retrieve peripherals connected to the system with known services
        for serviceUUID in Self.probeServiceUUIDs {
            let peripherals = centralManager.retrieveConnectedPeripherals(withServices: [serviceUUID])
            for peripheral in peripherals {
                found[peripheral.identifier] = peripheral
            }
        }

        // Filter to likely watches by name
        var connectedWatchIds = Set<String>()
        var result: [DiscoveredWatch] = []

        for peripheral in found.values {
            guard let name = peripheral.name, !name.isEmpty else { continue }
            let lower = name.lowercased()
            let isWatch = Self.watchNamePatterns.contains { lower.contains($0) }
            let savedWatches = loadPersistedWatches()
            let wasPreviouslySeen = savedWatches.contains { $0.id == peripheral.identifier.uuidString }

            guard isWatch || wasPreviouslySeen else { continue }

            // Persist this watch
            savePersistedWatch(PersistedWatch(id: peripheral.identifier.uuidString, name: name))
            connectedWatchIds.insert(peripheral.identifier.uuidString)

            result.append(DiscoveredWatch(
                id: peripheral.identifier,
                name: name,
                isConnected: true,
                peripheral: peripheral
            ))
        }

        // Add offline (persisted but not currently connected) watches
        for saved in loadPersistedWatches() {
            if !connectedWatchIds.contains(saved.id), let uuid = UUID(uuidString: saved.id) {
                result.append(DiscoveredWatch(
                    id: uuid,
                    name: saved.name,
                    isConnected: false,
                    peripheral: nil
                ))
            }
        }

        DispatchQueue.main.async {
            // Connected watches first, then offline
            self.discoveredWatches = result.sorted { $0.isConnected && !$1.isConnected }
            let connected = result.filter { $0.isConnected }.count
            self.logger.info("Watches: \(connected) connected, \(result.count - connected) offline")
        }
    }

    // MARK: - Watch Persistence

    private static let persistedWatchesKey = "persistedWatches"

    private func loadPersistedWatches() -> [PersistedWatch] {
        guard let data = UserDefaults.standard.data(forKey: Self.persistedWatchesKey),
              let watches = try? JSONDecoder().decode([PersistedWatch].self, from: data) else {
            return []
        }
        return watches
    }

    private func savePersistedWatch(_ watch: PersistedWatch) {
        var watches = loadPersistedWatches()
        if let index = watches.firstIndex(where: { $0.id == watch.id }) {
            watches[index] = watch
        } else {
            watches.append(watch)
        }
        if let data = try? JSONEncoder().encode(watches) {
            UserDefaults.standard.set(data, forKey: Self.persistedWatchesKey)
        }
    }

    /// Start periodic scanning for connected watches
    func startWatchRefresh() {
        refreshConnectedWatches()
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.refreshConnectedWatches()
        }
    }

    func stopWatchRefresh() {
        scanTimer?.invalidate()
        scanTimer = nil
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
        bluetoothState = peripheral.state
        if peripheral.state != .poweredOn { clearHealthPeer(); clearTools() }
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
        if characteristic.uuid == BLEConstants.toolsUUID, toolsPeer == nil {
            toolsPeer = central
        }
        if characteristic.uuid == BLEConstants.healthControlCharacteristicUUID, healthPeer == nil {
            healthPeer = central
            isWatchSubscribed = true
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        if characteristic.uuid == BLEConstants.toolsUUID, central.identifier == toolsPeer?.identifier {
            clearTools()
        }
        if characteristic.uuid == BLEConstants.healthControlCharacteristicUUID,
           central.identifier == healthPeer?.identifier {
            clearHealthPeer()
        }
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
            pendingTools.removeAll { $0.op == 2 || ($0.op == 9 && mask & 16 == 0) || ($0.op == 7 && mask & 8 == 0) }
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
                if case .hello? = try? HealthControlCodec.decode(data) {
                    pendingHealthControl.removeAll()
                    receivedHello = true
                }
                healthSyncManager.handleControlWrite(data)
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
        drainHealthControl()
        drainTools()
    }

    private func drainHealthControl() {
        guard let peer = healthPeer, let char = healthControlCharacteristic else { return }
        while let data = pendingHealthControl.first {
            guard peripheralManager.updateValue(data, for: char, onSubscribedCentrals: [peer]) else { return }
            pendingHealthControl.removeFirst()
        }
    }

    private func handleQuickReply(_ payload: String) {
        DispatchQueue.main.async {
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
                    toolsPeer = char.subscribedCentrals?.first
                case BLEConstants.healthDataCharacteristicUUID: healthDataCharacteristic = char
                case BLEConstants.healthControlCharacteristicUUID:
                    healthControlCharacteristic = char
                    healthPeer = char.subscribedCentrals?.first
                    isWatchSubscribed = healthPeer != nil
                default: break
                }
            }
        }
        if peripheral.isAdvertising {
            isAdvertising = true
        }
    }
}

// MARK: - CBCentralManagerDelegate
extension PeripheralManager: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        logger.info("Central Bluetooth state: \(central.state.rawValue)")

        if central.state == .poweredOn {
            startWatchRefresh()
        } else {
            stopWatchRefresh()
            DispatchQueue.main.async {
                self.discoveredWatches = []
            }
        }
    }
}

extension PeripheralManager: HealthControlChannel {}

// MARK: - DiscoveredWatch Model
struct DiscoveredWatch: Identifiable {
    let id: UUID
    let name: String
    let isConnected: Bool
    let peripheral: CBPeripheral?
}

// MARK: - Persisted Watch (for offline display)
struct PersistedWatch: Codable {
    let id: String // UUID string
    let name: String
}
