import AppKit
import SwiftUI

/// The app's windows, by the identifiers of their scenes.
enum AppWindow: String {
    case backups
    case details
    case pause

    /// Opens the window in front of other apps' windows, with the app in the Dock.
    func open(with openWindow: OpenWindowAction) {
        DockPresence.shared.show()
        openWindow(id: rawValue)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The About window is AppKit's own.
    static func openAbout() {
        DockPresence.shared.show()
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }
}
