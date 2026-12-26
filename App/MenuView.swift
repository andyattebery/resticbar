import ResticBarCore
import SwiftUI

/// The menu: a small window under the icon, so that the percentage can change while it is open.
struct MenuView: View {
    @ObservedObject var model: StatusModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let menu = model.menu
        VStack(alignment: .leading, spacing: 0) {
            if let headline = menu.headline {
                Text(headline).fontWeight(.semibold).modifier(Line())
            }
            ForEach(menu.setLines) { line in
                Text(line.text).modifier(Line())
            }
            if !menu.problems.isEmpty || !menu.notes.isEmpty {
                Divider().padding(.vertical, 4)
            }
            ForEach(menu.problems) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: Symbols.warning).foregroundStyle(.orange)
                    Text(problem.text)
                    Spacer(minLength: 8)
                    if problem.kind == .switchedOff {
                        Button("Open…") { model.openBackgroundActivitySettings() }.buttonStyle(.link)
                    }
                    Button("Show…") {
                        model.detail = problem.detail
                        open("details")
                    }
                    .buttonStyle(.link)
                }
                .modifier(Line())
            }
            ForEach(menu.notes, id: \.self) { note in
                Text(note).foregroundStyle(.secondary).modifier(Line())
            }
            Divider().padding(.vertical, 4)
            switch menu.action {
            case .cancel:
                MenuRow(title: "Cancel Backup") { model.cancelBackup() }
            case .backUpNow(let enabled):
                MenuRow(title: "Back Up Now", enabled: enabled) { model.backUpNow() }
            }
            MenuRow(title: "Backups…") { open("backups") }
            Divider().padding(.vertical, 4)
            MenuRow(title: "Quit ResticBar") { model.quit() }
        }
        .padding(.vertical, 6)
        .frame(width: 360)
        .onAppear { model.refreshAll() }
    }

    /// Opens one of the app's windows in front of other apps' windows: the app has no Dock icon to click.
    private func open(_ window: String) {
        openWindow(id: window)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// A line of the menu that only says something.
private struct Line: ViewModifier {
    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
    }
}

/// A line of the menu that can be clicked, lit while the pointer is over it, as a menu's item is.
private struct MenuRow: View {
    let title: String
    var enabled = true
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .foregroundStyle(hovered && enabled ? Color.white : Color.primary)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovered && enabled ? Color.accentColor : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .padding(.horizontal, 5)
        .onHover { hovered = $0 }
    }
}
