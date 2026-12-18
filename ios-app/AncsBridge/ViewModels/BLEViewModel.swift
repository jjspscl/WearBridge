import SwiftUI
import CoreBluetooth
import Combine
import ActivityKit

class BLEViewModel: ObservableObject {
    let peripheralManager = PeripheralManager()

    private var cancellables = Set<AnyCancellable>()
    @Published private(set) var liveStatusError: String?
    private typealias Status = Activity<WatchStatusAttributes>
    private var status: Status? { Status.activities.first }
    var showingStatus: Bool { status != nil }

    private var snapshot: ActivityContent<WatchStatusAttributes.ContentState> {
        let health = peripheralManager.healthSyncManager
        let connected = peripheralManager.isWatchSubscribed
        return ActivityContent(state: .init(connected: connected, battery: health.lastBatteryPercent,
                                             lastSync: health.lastSync),
                               staleDate: connected ? Date().addingTimeInterval(300) : nil)
    }

    @MainActor func toggleLiveStatus() async {
        liveStatusError = nil
        if let status {
            await status.end(nil, dismissalPolicy: .immediate)
        } else {
            do {
                _ = try Status.request(attributes: WatchStatusAttributes(), content: snapshot)
            } catch {
                liveStatusError = "Could not start Live Activity. Check WearBridge settings."
            }
        }
        objectWillChange.send()
    }

    init() {
        let health = peripheralManager.healthSyncManager
        Publishers.Merge4(peripheralManager.$isWatchSubscribed.map { _ in () },
                          peripheralManager.watchHeartbeat,
                          health.$lastBatteryPercent.map { _ in () },
                          health.$lastSync.map { _ in () })
            .throttle(for: .seconds(2), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let status = self.status else { return }
                    await status.update(self.snapshot)
                }
            }.store(in: &cancellables)
        // Observe bluetooth state changes to update UI
        peripheralManager.$bluetoothState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        peripheralManager.$discoveredWatches
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        peripheralManager.$isAdvertising
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // Health sync stats drive the Health Sync card
        peripheralManager.healthSyncManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    func toggleAdvertising() {
        if peripheralManager.isAdvertising {
            peripheralManager.stopAdvertising()
        } else {
            peripheralManager.startAdvertising()
        }
    }
}
