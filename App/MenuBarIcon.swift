import ResticBarCore
import SwiftUI

/// The icon in the menu bar. It is the one view that is always there, so it also opens the window "Details" when a
/// notification is clicked, and "Backups" when the app is opened again: a window can only be opened from inside a view.
struct MenuBarIcon: View {
    @ObservedObject var model: StatusModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // The menu bar takes the picture alone: a label on the view doesn't reach VoiceOver, and the picture's own
        // description does.
        Image(nsImage: Surroundings.marked(MenuBarPicture.image(for: model.menu.icon, label: model.menu.iconLabel)))
            .onChange(of: model.wantsDetails, initial: true) { _, wants in
                guard wants else { return }
                model.wantsDetails = false
                AppWindow.details.open(with: openWindow)
            }
            .onChange(of: model.wantsBackups, initial: true) { _, wants in
                guard wants else { return }
                model.wantsBackups = false
                AppWindow.backups.open(with: openWindow)
            }
    }
}
