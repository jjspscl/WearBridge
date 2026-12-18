import AudioToolbox
import Combine
import UIKit
import UserNotifications

/// Local ring for watch-initiated find. Foreground plays a repeated system alert;
/// background posts a local notification fallback. Maximum 30 seconds. Main queue only.
final class ToolRingController: ObservableObject {
    static let maxDuration: TimeInterval = 30
    private static let soundID: SystemSoundID = 1005
    private static let notificationID = "com.wearbridge.tools.ring"

    @Published private(set) var isRinging = false

    private var pulse: Timer?
    private var limit: Timer?
    private var fallbackPosted = false

    private var generation = 0

    func start(completion: @escaping (ToolResultCode) -> Void) {
        guard !isRinging else { completion(.unavailable); return }
        isRinging = true
        if UIApplication.shared.applicationState == .active {
            startPulse()
            completion(.completed)
        } else {
            postFallback(completion: completion)
        }
        limit = Timer.scheduledTimer(withTimeInterval: Self.maxDuration, repeats: false) { [weak self] _ in
            self?.stop()
        }
    }

    func stop() {
        generation += 1
        pulse?.invalidate()
        pulse = nil
        limit?.invalidate()
        limit = nil
        isRinging = false
        if fallbackPosted {
            fallbackPosted = false
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
            center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
        }
    }

    /// Switch from in-app pulse to the notification fallback while still ringing.
    func appDidEnterBackground() {
        guard isRinging else { return }
        pulse?.invalidate()
        pulse = nil
        postFallback()
    }

    private func startPulse() {
        AudioServicesPlaySystemSound(Self.soundID)
        pulse = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            AudioServicesPlaySystemSound(ToolRingController.soundID)
        }
    }

    private func postFallback(completion: @escaping (ToolResultCode) -> Void = { _ in }) {
        let token = generation
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                guard let self, self.generation == token, self.isRinging else { return }
                guard settings.authorizationStatus == .authorized, settings.soundSetting == .enabled else {
                    self.stop()
                    completion(.unavailable)
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "Find request"
                content.body = "Ringing for up to 30 seconds."
                content.sound = .default
                let request = UNNotificationRequest(identifier: Self.notificationID,
                                                    content: content,
                                                    trigger: nil)
                UNUserNotificationCenter.current().add(request) { [weak self] error in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        if error != nil { self.stop() }
                        completion(error == nil ? .completed : .unavailable)
                    }
                }
                self.fallbackPosted = true
            }
        }
    }
}
