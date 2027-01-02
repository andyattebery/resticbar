import ResticBarCore
import SwiftUI

/// The icon in the menu bar. It is the one view that is always there, so it also opens whatever was clicked, in the menu or on a
/// notification: a window can only be opened from inside a view.
struct MenuBarIcon: View {
    @ObservedObject var model: StatusModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // The menu bar takes the picture alone: a label on the view doesn't reach VoiceOver, and the picture's own
        // description does.
        Image(nsImage: Surroundings.marked(MenuBarPicture.image(for: model.menu.icon, label: model.menu.iconLabel)))
            .onChange(of: model.wants, initial: true) { _, click in
                guard let click else { return }
                model.wants = nil
                // Not while the question before a quit waits for its answer.
                if !ProblemAlert.isBlocked { ProblemAlert.inItsPlace { open(click) } }
            }
    }

    private func open(_ click: MenuState.Click) {
        switch click {
        case .alert(let alert): ProblemAlert.show(alert, take: take)
        case .files(let set):
            model.files.show(set)
            AppWindow.files.open(with: openWindow)
        case .settings(let place): AppWindow.openSettings(with: openSettings, model: model.settings, at: place)
        case .systemSettings(let page): page.open()
        case .backups: AppWindow.backups.open(with: openWindow)
        }
    }

    /// An alert's first button.
    private func take(_ step: MenuState.Step) {
        switch step {
        case .backUpNow: model.backUpNow()
        case .settings(let place): open(.settings(place))
        case .systemSettings(let page): open(.systemSettings(page))
        }
    }
}
