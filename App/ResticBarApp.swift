import SwiftUI

/// The menu bar item. It is a placeholder: the backups are run by resticbar-helper, inside this app's bundle.
@main
struct ResticBarApp: App {
    var body: some Scene {
        MenuBarExtra("ResticBar", systemImage: "externaldrive") {
            Text("The menu bar item isn't built yet.")
            Divider()
            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
