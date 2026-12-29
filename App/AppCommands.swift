import SwiftUI

/// The app's own menu bar, which is there while a window is open. It is SwiftUI's, with two changes.
struct AppCommands: Commands {
    var body: some Commands {
        // Without a scene that makes new windows SwiftUI leaves the File menu out, and Cmd-W with it. This is the
        // group that has Close in other apps.
        CommandGroup(replacing: .saveItem) {
            Button("Close") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w")
        }
        // The app has no help to open.
        CommandGroup(replacing: .help) {}
    }
}
