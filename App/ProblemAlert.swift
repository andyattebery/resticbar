import AppKit
import ResticBarCore

/// A message about a problem, as macOS's own alert. There is one at a time. While it is open macOS lets nothing in the app's menus be
/// chosen, so only a click on a notification can come then, and what that opens takes its place. AppKit's and not SwiftUI's, since such a
/// click comes from outside any view. Main thread only.
enum ProblemAlert {
    /// The alert that is open, or about to be.
    private static var open: NSAlert?
    /// What opens in its place, once it has gone.
    private static var next: (() -> Void)?

    /// Whether something else waits for an answer, as the question before a quit during a restore. Nothing opens over that.
    static var isBlocked: Bool { NSApp.modalWindow.map { $0 !== open?.window } ?? false }

    /// Ends the alert that is open, as if it was cancelled, and then does this.
    static func inItsPlace(_ body: @escaping () -> Void) {
        guard let open else { return body() }
        next = body
        if NSApp.modalWindow === open.window { NSApp.abortModal() }
    }

    /// `take` is called with the alert's step when its first button is clicked.
    static func show(_ message: MenuState.Alert, take: @escaping (MenuState.Step) -> Void) {
        inItsPlace {
            let alert = NSAlert()
            alert.messageText = message.title
            alert.informativeText = message.text
            // The first one answers Return, and "Cancel" Esc.
            (message.step.map { [$0.title, "Cancel"] } ?? ["OK"]).forEach { alert.addButton(withTitle: $0) }
            // Nothing is lost without an answer: it holds up no logout and no restart, as one with two buttons would.
            alert.window.preventsApplicationTerminationWhenModal = false
            open = alert
            // By the run loop, and never from a block of the main dispatch queue, which a click on a notification comes through: that
            // queue stands still until such a block has returned, and a restore's progress and the menu with it.
            RunLoop.main.perform(inModes: [.common]) {
                // Something else was clicked before it came up, or the question before a quit is there.
                var answer: NSApplication.ModalResponse?
                if next == nil, NSApp.modalWindow == nil {
                    AppLog.note("alert: \(message.title)")
                    NSApp.activate(ignoringOtherApps: true)
                    answer = alert.runModal()
                }
                open = nil
                if let body = next {
                    next = nil
                    return body()
                }
                guard let answer else { return }
                if answer == .alertFirstButtonReturn, let step = message.step {
                    take(step)
                    // What it opens is in front then.
                    if step != .backUpNow { return }
                }
                giveTheFrontBack()
            }
        }
    }

    /// macOS leaves a menu bar app in front when its alert has gone, and what is typed then goes nowhere. While the app has no window open,
    /// the menu bar on the screen is that of the app somebody was in.
    private static func giveTheFrontBack() {
        guard let app = NSWorkspace.shared.menuBarOwningApplication, app != .current else { return }
        NSApp.yieldActivation(to: app)
        if !app.activate(from: .current) { AppLog.note("the app before couldn't be brought back to the front") }
    }
}
