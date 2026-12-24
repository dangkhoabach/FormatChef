import AppKit
import UserNotifications

/// One notification: everything asked for is done. A click brings the window forward.
@MainActor
final class NotificationManager: NSObject {
    static let shared = NotificationManager()

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asked for when the switch in Settings is turned on, never at launch. macOS asks once; later calls return the stored answer.
    @discardableResult
    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func notifyFinished(done: Int, failed: Int) async {
        let bundle = AppLocale.bundle
        let content = UNMutableNotificationContent()
        content.title = String(localized: "All files are done", bundle: bundle)
        content.body = failed == 0
            ? String(localized: "Converted: \(done)", bundle: bundle)
            : String(localized: "Converted: \(done). Failed: \(failed)", bundle: bundle)
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "finished", content: content, trigger: nil))
    }
}

extension NotificationManager: UNUserNotificationCenterDelegate {
    /// With the window in front the list says it already.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in WindowPresenter.show(.all) }
        }
        completionHandler()
    }
}
