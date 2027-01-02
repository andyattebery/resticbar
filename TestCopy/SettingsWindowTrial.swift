import AppKit
import SwiftUI
@testable import ResticBarCore

/// The real Settings window, opened and closed in the ways a person does, and looked at each time: its top can be empty although
/// each of its panes is right. That is how it once was after a settings error that came and went while the window was closed.
extension Trial {
    /// An opening is heard in two ways: the icon's menu says so, or the window gets the keyboard, as from the app's own menu.
    private enum Way: String, CaseIterable { case iconMenu = "from the icon's menu", appMenu = "from the app's menu" }

    var settingsScene: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.contains("Settings") == true && $0.isVisible } }

    func settingsWindow() async {
        for way in Way.allCases {
            await open(way)
            await look("opened \(way.rawValue)")
            await close()

            // An error that came and went while it was closed.
            await lastingly(state("Settings Error"))
            await lastingly(.normal)
            await open(way)
            await look("after an error that it never showed, \(way.rawValue)")
            await close()

            // One that it showed.
            await lastingly(state("Settings Error"))
            await open(way)
            await look("with an error, \(way.rawValue)", hasPanes: false)
            await close()
            await lastingly(.normal)
            await open(way)
            await look("after an error that it showed, \(way.rawValue)")
            await close()

            // Closed again in the moment it opens.
            click(way)
            settingsScene?.performClose(nil)
            await pause(0.8)
            await open(way)
            await look("after one that was closed at once, \(way.rawValue)")
            await close()
        }

        for pane in [SettingsPane.general, .backups, .services] {
            UserDefaults.standard.set(pane.rawValue, forKey: SettingsPane.key)
            await open(.iconMenu)
            await look("the pane \(pane.rawValue)")
            await picture("settings-" + pane.rawValue)
            await close()
        }
    }

    /// The window reads the settings on a queue of its own, after the menu shows the state, and is drawn after that. Without this
    /// second the closed window never hears of an error, and nothing can go wrong.
    private func lastingly(_ state: MadeUpState) async {
        await begin(state)
        await pause(1)
    }

    private func click(_ way: Way) {
        switch way {
        case .iconMenu: choose("Settings…", in: iconMenu)
        case .appMenu:
            guard let menu = NSApp.mainMenu?.items.first?.submenu else { return check(false, "the app has no menu") }
            choose("Settings…", in: menu)
            guard let window = settingsScene else { return }
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        }
    }

    var iconMenu: NSMenu? { NSMenu.ofTheIcon }

    /// Clicks the item of that title, which has to be there.
    func choose(_ title: String, in menu: NSMenu?) {
        if menu?.click(title) != true { check(false, "no “\(title)” to click in \(menu?.allLines ?? ["no menu"])") }
    }

    private func open(_ way: Way) async {
        click(way)
        await until(10, "the window Settings") { self.settingsScene != nil }
        OffScreen.front = settingsScene
        await pause(0.9)
    }

    private func close() async {
        settingsScene?.performClose(nil)
        await until(10, "the end of the window Settings") { self.settingsScene == nil }
        await pause(0.2)
    }

    /// Whether it shows what is saved, and whether each pane has its name and its picture in the toolbar. Where they are missing the
    /// toolbar still has its items, and the box around the picked one.
    private func look(_ when: String, hasPanes: Bool = true) async {
        guard let window = settingsScene else { return check(false, "no window Settings, \(when)") }
        var shows = false
        if case .right = status.settings.state { shows = true }
        check(shows == hasPanes, "Settings shows \(shows ? "its panes" : "what is wrong"), \(when)")
        let items = window.toolbar?.items ?? []
        let isWhole = items.count == 3 && items.allSatisfy { !$0.label.isEmpty && $0.image != nil }
        check(hasPanes ? isWhole : items.isEmpty, "its toolbar has \(items.map { $0.label.isEmpty ? "a pane without a name" : $0.label + ($0.image == nil ? " without a picture" : "") }), \(when)")
    }
}
