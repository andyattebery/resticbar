import ResticBarCore
import SwiftUI

/// The menu commands of the window "Backups", beside the app's own. Each is grey when it can't apply, which is also while
/// another of the app's windows is in front. `can` comes from the app's own model: a menu is drawn anew only when that changes.
struct BackupsCommands: SwiftUI.Commands {
    let model: BackupsModel
    let can: BackupsFlow.Menu

    var body: some SwiftUI.Commands {
        SidebarCommands()
        // In Finder's order: Open and Close, then what looks at the selected item.
        CommandGroup(before: .saveItem) {
            Button("Open") { model.openSelection() }
                .keyboardShortcut("o")
                .disabled(!can.open)
        }
        CommandGroup(after: .saveItem) {
            Divider()
            Button(can.quickLookTitle) { model.look() }
                .keyboardShortcut("y")
                .disabled(!can.quickLook)
            Button("Show in Enclosing Folder") { model.showEnclosing() }
                .disabled(!can.enclosing)
        }
        // Where Finder has its search: in Edit, below Select All.
        CommandGroup(replacing: .textEditing) {
            Button("Find") { model.find() }
                .keyboardShortcut("f")
                .disabled(!can.find)
        }
        CommandGroup(after: .sidebar) {
            Button("Reload") { model.readList() }
                .keyboardShortcut("r")
                .disabled(!can.reload)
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
        // Everything about a restore. What its page has in the toolbar is here too, for whoever has no mouse at hand.
        CommandMenu("Restore") {
            Button("Restore…") { model.offerRestore() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!can.restore)
            Divider()
            // The restore's page, as a click on the sidebar's panel shows it: for the keyboard, and for a hidden sidebar.
            Button(can.restorePage ?? "Show Restore") { model.showReport() }
                .disabled(can.restorePage == nil)
            ForEach(BackupsFlow.PageAction.allCases, id: \.self) { action in
                Button(action.title) { model.act(action) }
                    .disabled(!can.restoreActions.contains(action))
            }
        }
    }
}
