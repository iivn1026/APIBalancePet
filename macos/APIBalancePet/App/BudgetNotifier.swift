import APIBalancePetCore
import Foundation
import UserNotifications

/// The SwiftPM executable can run without an app bundle during development.
/// In that case macOS cannot register a notification center; keep the in-app message.
final class BudgetNotifier: NSObject, NotificationDelivering, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }

    var authorization: NotificationAuthorization {
        get async {
            guard let center else { return .denied }
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral: return .authorized
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        }
    }

    func requestAuthorization() async -> NotificationAuthorization {
        guard let center else { return .denied }
        if await authorization == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        return await authorization
    }

    func deliver(_ alert: BudgetEvent) async -> Bool {
        guard let center, !Task.isCancelled else { return false }
        let content = UNMutableNotificationContent()
        let message = BudgetMonitor.notificationContent(for: alert, name: alert.accountName)
        content.title = message.title
        content.body = message.body
        content.sound = .default
        let identifier = "\(alert.accountID)-\(alert.currency)-\(alert.periodKey)-\(alert.tier.rawValue)"
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            if Task.isCancelled {
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
                return false
            }
            return true
        } catch { return false }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
