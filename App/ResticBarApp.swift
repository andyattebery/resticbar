import ResticBarCore
import SwiftUI

/// The menu bar item. It shows what resticbar-helper, inside this app's bundle, writes about the backups,
/// and asks launchd to start or stop them. It starts no restic itself.
@main
struct ResticBarApp: App {
    @StateObject private var model = StatusModel()

    var body: some Scene {
        MenuBarExtra("ResticBar", systemImage: Symbols.name(for: model.menu.icon)) {
            MenuView(model: model)
        }
        .menuBarExtraStyle(.window)

        // Neither window opens at the app's start or comes back by itself.
        Window("Backups", id: "backups") {
            BackupsWindow()
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // No Cmd-Q while one of the windows is in front: it would take the menu bar item away with the window.
        .commands { CommandGroup(replacing: .appTermination) {} }

        Window("Details", id: "details") {
            DetailsWindow(model: model)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}
