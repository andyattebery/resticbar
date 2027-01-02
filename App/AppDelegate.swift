import AppKit
import ResticBarCore

/// Asks before the app quits during a restore: the restore stops with the app, and a file that is being written may be
/// left incomplete.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The model with the restore. `StatusModel` sets it. Main thread only.
    static weak var backups: BackupsModel?

    /// Opens the window "Backups". `StatusModel` sets it. Main thread only.
    static var openBackups: () -> Void = {}

    /// The app was opened again while it runs, from Spotlight or Finder. macOS hides menu bar icons when it runs out of room, so this is
    /// the other way in. With a window in the Dock macOS brings that back itself.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if hasVisibleWindows || sender.windows.contains(where: { $0.isMiniaturized }) { return true }
        AppDelegate.openBackups()
        return false
    }

    /// How long the app waits for the helper to end before it quits all the same.
    private static let patience: TimeInterval = 10

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = AppDelegate.backups, model.isRestoring, let question = model.activity?.quitQuestion else { return .terminateNow }
        // At a logout, a restart or a shutdown there is no question: a dialog would hold it up.
        if !AppDelegate.isLeavingTheSession {
            let alert = NSAlert()
            alert.messageText = question.title
            alert.informativeText = question.text
            // Neither answers Return, so it can't be confirmed without reading. Esc cancels.
            alert.addButton(withTitle: question.stop).keyEquivalent = ""
            alert.addButton(withTitle: question.keep).keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            // The restore can have ended while the question stood: nothing is left to wait for.
            guard model.isRestoring else { return .terminateNow }
        }
        AppLog.note("quit during a restore: the restore is stopped")
        var answered = false
        let answer = {
            guard !answered else { return }
            answered = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        model.stopForQuit(answer)
        // Not through the main dispatch queue, which can stand still while the app waits to quit: a timer of the run loop.
        let timer = Timer(timeInterval: AppDelegate.patience, repeats: false) { _ in answer() }
        RunLoop.main.add(timer, forMode: .common)
        return .terminateLater
    }

    /// However the app ends, also where SwiftUI ends it without the question above, as after another window's own question
    /// about unsaved changes: the restore's helper is told to stop. It would stop by itself once nobody reads its lines.
    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.backups?.stopAtTheAppsEnd()
    }

    /// Whether the quit comes from a logout, a restart or a shutdown, by the reason that macOS gives with the quit event.
    private static var isLeavingTheSession: Bool {
        guard let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason)?.enumCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAERestart, kAEShowRestartDialog, kAEShutDown, kAEShowShutdownDialog].contains(reason)
    }
}
