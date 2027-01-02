import Foundation
import ResticBarCore
import UserNotifications

/// Shows the helper's messages for the owner as macOS notifications, and what the menu bar item itself has to say.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// What a notification was about: a set and whether it was overdue, a problem that is about no set, by its identifier in the
    /// menu, or nothing but the notification's own identifier.
    struct Click {
        var identifier: String
        var set: String?
        var overdue: Bool
        var problem: String?
    }

    private static let setKey = "set"
    private static let overdueKey = "overdue"
    /// What it is called in the notifications that 0.7.0 left behind.
    private static let problemKey = "detail"

    /// Called on the main thread when the owner clicks a notification.
    var onClick: ((Click) -> Void)?

    private let center = UNUserNotificationCenter.current()
    /// Whether macOS lets the app notify. nil until macOS has answered. Read and written on the main thread.
    private(set) var allowed: Bool?

    /// Asks the owner for the permission, once: macOS remembers the answer. This has to come before the app has
    /// finished launching, or a click that starts the app isn't told to it.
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
            show(OwnerMessages.notification(ofMessage: message.number), title: message.title, text: message.text, set: message.set,
                 saying: "message \(message.number)")
        }
        messages.markShown(last.number)
    }

    /// Says that a set is overdue. A later one takes the place of an earlier one of the same set. Main thread only.
    func showOverdue(set: String, title: String, text: String) {
        show("resticbar-overdue-\(set)", title: title, text: text, set: set, overdue: true, saying: "overdue \(set)")
    }

    /// Says that a click did nothing: the click has closed the menu, where the line about it is. It is about no set, so a
    /// click on it opens nothing. Main thread only.
    func showNothingDone(title: String, text: String) {
        show("resticbar-nothing-done", title: title, text: text, saying: "nothing done")
    }

    /// Says that the pause script failed, which the menu bar item had run. Main thread only.
    func showPauseScriptFailed(text: String) {
        show("resticbar-pause-script", title: MenuState.pauseScriptText, text: text, problem: MenuState.pauseScriptID, saying: "pause script")
    }

    private func show(_ identifier: String, title: String, text: String, set: String? = nil, overdue: Bool = false, problem: String? = nil, saying what: String) {
        guard allowed == true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        content.sound = .default
        if let set { content.userInfo = [Notifier.setKey: set, Notifier.overdueKey: overdue] }
        if let problem { content.userInfo[Notifier.problemKey] = problem }
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { error in
            AppLog.note(error.map { "\(what) not shown: \($0.localizedDescription)" } ?? "\(what) shown: \(title)")
        }
    }

    /// The owner clicked a notification. That it was only swept away isn't told here.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request, about = request.content.userInfo
        let click = Click(identifier: request.identifier, set: about[Notifier.setKey] as? String, overdue: about[Notifier.overdueKey] as? Bool ?? false,
                          problem: about[Notifier.problemKey] as? String)
        DispatchQueue.main.async {
            AppLog.note("notification clicked: \(click.identifier)")
            self.onClick?(click)
            completionHandler()
        }
    }

    /// A notification also shows while a window of the app is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
