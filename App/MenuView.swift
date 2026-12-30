import ResticBarCore
import SwiftUI

/// The menu under the icon. A line with more behind it is an item that ends in "…" and opens the window "Details".
/// The others are text, which a menu shows grey.
struct MenuView: View {
    @ObservedObject var model: StatusModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let menu = model.menu
        // Every item stands beside what it acts on. Only a problem comes before all of it.
        ForEach(menu.problems) { problem in
            Button {
                if let set = problem.setToSchedule { openTheSettings(at: set) } else { show(problem.id) }
            } label: {
                Label(problem.text + "…", systemImage: Symbols.warning).labelStyle(.titleAndIcon)
            }
        }
        if !menu.problems.isEmpty {
            Divider()
        }

        // What goes on now, and what stops or starts it.
        if let headline = menu.headline {
            Text(headline)
        }
        switch menu.action {
        case .cancel:
            Button("Cancel Backup") { model.cancelBackup() }
        case .backUpNow(let enabled):
            Button("Back Up Now") { model.backUpNow() }.disabled(!enabled)
        case nil:
            EmptyView()
        }
        switch menu.pauseRow {
        case .offer(let lengths):
            Menu("Pause For") {
                ForEach(lengths, id: \.self) { days in
                    Button(MenuState.daysTitle(days)) { model.startPause(days: days) }
                }
                Divider()
                Button("Other…") { AppWindow.pause.open(with: openWindow) }
            }
        case .end:
            Button("End Pause") { model.endPause() }
        case .none:
            EmptyView()
        }
        if let restore = menu.restoreLine {
            Button(restore.title) { AppWindow.backups.open(with: openWindow) }
            if case .running = restore {
                // Once files are being written, the window asks first.
                Button("Cancel Restore") {
                    // By what the restore does now, not by what this menu was drawn with.
                    if model.backups.cancelRestore() { AppWindow.backups.open(with: openWindow) }
                }
            }
        }
        Divider()

        // The backups there are.
        if !menu.setLines.isEmpty {
            // Without the heading "Home: today 3:00 PM" doesn't say what happened then. It is a line of text: a `Section`
            // puts a separator above itself, also where it is the first thing in the menu.
            Text("Last Backup").font(.subheadline.bold())
            ForEach(menu.setLines) { Text($0.text) }
        }
        Button("Backups…") { AppWindow.backups.open(with: openWindow) }
        Divider()

        if let server = menu.serverLine {
            Button(server.text + "…") { show(MenuState.serverID) }
        }
        ForEach(menu.applesOwnLines) { line in
            Button(line.text + "…") { show(line.id) }
        }
        ForEach(menu.notes, id: \.self) { note in
            if note == MenuState.notificationsOffText {
                Button(note + "…") { show(MenuState.notificationsID) }
            } else {
                Text(note)
            }
        }
        if menu.serverLine != nil || !menu.applesOwnLines.isEmpty || !menu.notes.isEmpty {
            Divider()
        }

        Button("About ResticBar") { AppWindow.openAbout() }
        // The app's own menu has the same keys, but that is only there while a window is open.
        Button("Settings…") { openTheSettings() }.keyboardShortcut(",")
        Button("Quit ResticBar") { NSApp.terminate(nil) }
    }

    private func openTheSettings(at set: String? = nil) {
        AppWindow.openSettings(with: openSettings, model: model.settings, set: set)
    }

    private func show(_ id: String) {
        model.detailID = id
        AppWindow.details.open(with: openWindow)
    }
}
