import Foundation
import ResticBarCore

/// In the place of the app's file of this name: macOS isn't asked for a permission, and nothing is shown.
final class Notifier {
    struct Click {
        var identifier: String
        var set: String?
        var overdue: Bool
        var detail: String?
    }

    var onClick: ((Click) -> Void)?
    var allowed: Bool? { MadeUpMac.shared.notificationsAreOn }

    func start(onAnswer: @escaping () -> Void) { DispatchQueue.main.async(execute: onAnswer) }
    func readPermission(onChange: @escaping () -> Void) {}
    func showNew(store: StateStore) {}
    func showOverdue(set: String, title: String, text: String) { Run.note("notification: \(title): \(text)") }
    func showPauseScriptFailed(text: String) { Run.note("notification: \(MenuState.pauseScriptText): \(text)") }
    func showNothingDone(title: String, text: String) { Run.note("notification: \(title): \(text)") }
}
