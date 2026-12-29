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

    /// The icon's menu asked for the settings window, and it is there now.
    static let settingsAsked = Notification.Name("settingsWindowAsked")

    /// The settings window is a scene of its own kind. With a set it opens at that set.
    static func openSettings(with openSettings: OpenSettingsAction, model: SettingsModel, set: String? = nil) {
        if let set {
            model.selected = set
            UserDefaults.standard.set(SettingsPane.backups.rawValue, forKey: SettingsPane.key)
        }
        DockPresence.shared.show()
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
        // It doesn't become the key window where macOS keeps another app in front.
        DispatchQueue.main.async { NotificationCenter.default.post(name: settingsAsked, object: nil) }
    }

    /// The About window is AppKit's own.
    static func openAbout() {
        DockPresence.shared.show()
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }
}
