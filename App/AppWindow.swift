import AppKit
import ResticBarCore
import SwiftUI

/// The app's windows, by the identifiers of their scenes.
enum AppWindow: String {
    case backups
    /// The files that a backup couldn't read.
    case files
    case pause

    /// Opens the window in front of other apps' windows, with the app in the Dock.
    func open(with openWindow: OpenWindowAction) {
        DockPresence.shared.show()
        openWindow(id: rawValue)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The icon's menu asked for the settings window, and it is there now.
    static let settingsAsked = Notification.Name("settingsWindowAsked")

    /// The settings window is a scene of its own kind.
    static func openSettings(with openSettings: OpenSettingsAction, model: SettingsModel, at place: MenuState.Place = .lastPane) {
        func show(_ pane: SettingsPane) { UserDefaults.standard.set(pane.rawValue, forKey: SettingsPane.key) }
        switch place {
        case .lastPane: break
        case .general: show(.general)
        case .backup(let set):
            model.selected = set
            show(.backups)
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
