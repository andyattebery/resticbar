import Foundation
import ResticBarCore
import UserNotifications

/// Shows the helper's messages for the owner as macOS notifications.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let notAllowedNote = "Notifications are switched off for ResticBar"

    private let center = UNUserNotificationCenter.current()
    /// Whether macOS lets the app notify. nil until macOS has answered. Read and written on the main thread.
    private(set) var allowed: Bool?

    /// Asks the owner for the permission, once: macOS remembers the answer.
    func start(onAnswer: @escaping () -> Void) {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            AppLog.note("notifications: \(granted ? "allowed" : "not allowed")" + (error.map { ", \($0.localizedDescription)" } ?? ""))
            DispatchQueue.main.async {
                self.allowed = granted
                onAnswer()
            }
        }
    }

    /// Reads the permission again: the owner can change it in System Settings at any time.
    func readPermission(onChange: @escaping () -> Void) {
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus != .notDetermined else { return }
            let granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
                // While the owner's question is still open, macOS already says "not allowed". Before `start`
                // has its answer, only a yes is taken from here.
                guard self.allowed != granted, self.allowed != nil || granted else { return }
                self.allowed = granted
                AppLog.note("notifications: now \(granted ? "allowed" : "not allowed")")
                onChange()
            }
        }
    }

    /// Shows the messages that haven't been shown, the newest of each set. Without the permission
    /// it shows nothing and leaves the record of what was shown alone. Main thread only.
    func showNew(store: StateStore) {
        guard allowed == true else { return }
        let messages = OwnerMessages(store: store)
        let new = messages.toShow()
        guard let last = new.last else { return }
        for message in new {
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.text
            content.sound = .default
            let number = message.number
            center.add(UNNotificationRequest(identifier: "resticbar-\(number)", content: content, trigger: nil)) { error in
                AppLog.note(error.map { "message \(number) not shown: \($0.localizedDescription)" } ?? "message \(number) shown: \(content.title)")
            }
        }
        messages.markShown(last.number)
    }

    /// A notification also shows while a window of the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
