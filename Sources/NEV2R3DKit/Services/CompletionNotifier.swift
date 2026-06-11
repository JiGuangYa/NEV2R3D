import AppKit
@preconcurrency import UserNotifications

package enum CompletionNotifier {
    package static func requestAuthorization() {
        guard canUseUserNotifications else { return }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    @MainActor
    package static func notifyIfInactive(convertedCount: Int) {
        guard canUseUserNotifications, convertedCount > 0, !NSApp.isActive else { return }

        let content = UNMutableNotificationContent()
        content.title = L10n.string(.notificationTitle)
        content.body = L10n.string(.notificationBody, convertedCount)
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "NEV2R3D.conversion.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private static var canUseUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }
}
