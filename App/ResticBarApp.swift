import ResticBarCore
import SwiftUI

/// The menu bar item. It shows what resticbar-helper, inside this app's bundle, writes about the backups,
/// and asks launchd to start or stop them. It starts no restic itself.
@main
struct ResticBarApp: App {
    @StateObject private var model = StatusModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        DockPresence.shared.start()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            MenuBarIcon(model: model)
        }
        .menuBarExtraStyle(.menu)

        // No window opens at the app's start or comes back by itself. This one keeps its size and place through a quit
        // by a name that `BackupsWindow` gives it.
        Window(BackupsWindow.title, id: AppWindow.backups.rawValue) {
            BackupsWindow(model: model.backups)
        }
        .defaultSize(width: 1040, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            AppCommands()
            BackupsCommands(model: model.backups, can: model.backupsMenu)
        }

        // These two are about something that was clicked. The Window menu would open them empty.
        Window("Details", id: AppWindow.details.rawValue) {
            DetailsWindow(model: model)
        }
        // As big as what it shows: see `DetailsWindow`. Without the width a new window with a list would be 900 points wide.
        .defaultSize(width: 620, height: 100)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Window("Pause Backups", id: AppWindow.pause.rawValue) {
            PauseWindow(model: model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // SwiftUI's own: it adds "Settings…" with Command-comma to the app's menu.
        SwiftUI.Settings {
            SettingsWindow(status: model, model: model.settings)
        }
    }
}
