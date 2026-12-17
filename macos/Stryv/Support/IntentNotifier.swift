import Combine
import os
import StryvCore
import UserNotifications

/// Shows a silent banner when an intent session runs out. Ending one by hand shows nothing.
@MainActor
final class IntentNotifier: NSObject, UNUserNotificationCenterDelegate {
    /// Called when the user clicks the banner.
    var onOpen: (() -> Void)?

    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(subsystem: "com.stryv.mac", category: "notifications")
    private var intentObserver: AnyCancellable?

    init(tracking: TrackingModel) {
        super.init()
        center.delegate = self
        tracking.onIntentExpired = { [weak self] intent in self?.notify(intent) }
        // Ask while a session is running, when the reason is clear. macOS only prompts once.
        intentObserver = tracking.$activeIntent
            .compactMap { $0?.id }
            .removeDuplicates()
            .sink { [weak self] _ in self?.requestPermission() }
    }

    private func requestPermission() {
        Task {
            do {
                let granted = try await center.requestAuthorization(options: [.alert])
                logger.info("Notifications allowed: \(granted)")
            } catch {
                logger.error("Couldn’t request notification permission: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func notify(_ intent: ActivityIntent) {
        let content = UNMutableNotificationContent()
        content.title = "“\(Format.truncated(intent.name, to: 40))” session ended"
        let minutes = Int((intent.endsAt.timeIntervalSince(intent.startedAt) / 60).rounded())
        content.body = "\(Format.duration(minutes: minutes)), until \(Format.endTime(intent.endsAt)). Activity counts toward its usual categories again."
        content.sound = nil
        let request = UNNotificationRequest(identifier: "intent-ended", content: content, trigger: nil)
        Task {
            do {
                try await center.add(request)
                logger.info("Posted the end of an intent session")
            } catch {
                logger.error("Couldn’t post a notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// macOS hides banners for the active app unless it asks for them, such as while the
    /// dashboard is open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        await MainActor.run { onOpen?() }
    }
}
