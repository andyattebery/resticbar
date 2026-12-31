import ResticBarCore
import SwiftUI

/// The menu commands of the window "Backups", beside the app's own. Each is grey when it can't apply, which is also while
/// another of the app's windows is in front. `can` comes from the app's own model: a menu is drawn anew only when that changes.
struct BackupsCommands: SwiftUI.Commands {
    let model: BackupsModel
    let can: BackupsFlow.Menu

    var body: some SwiftUI.Commands {
        SidebarCommands()
        CommandGroup(before: .saveItem) {
            Button("Find") { model.find() }
                .keyboardShortcut("f")
                .disabled(!can.find)
            Button(can.quickLookTitle) { model.look() }
                .keyboardShortcut("y")
                .disabled(!can.quickLook)
            Button("Show in Enclosing Folder") { model.showEnclosing() }
                .disabled(!can.enclosing)
            Divider()
            Button("Restore…") { model.offerRestore() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!can.restore)
        }
        CommandGroup(after: .sidebar) {
            Button("Reload") { model.readList() }
                .keyboardShortcut("r")
                .disabled(!can.reload)
            // The restore's page, as a click on the sidebar's panel shows it: for the keyboard, and for a hidden sidebar.
            Button(can.restorePage ?? "Show Restore") { model.showReport() }
                .disabled(can.restorePage == nil)
        }
        CommandMenu("Go") {
            Button("Back") { model.goBack() }
                .keyboardShortcut("[")
                .disabled(!can.back)
            Button("Forward") { model.goForward() }
                .keyboardShortcut("]")
                .disabled(!can.forward)
            Button("Enclosing Folder") { model.goUp() }
                .keyboardShortcut(.upArrow)
                .disabled(!can.up)
        }
    }
}
