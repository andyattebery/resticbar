import ResticBarCore
import SwiftUI

/// The menu: a small window under the icon, so that the percentage can change while it is open.
struct MenuView: View {
    @ObservedObject var model: StatusModel
    @Environment(\.openWindow) private var openWindow
    /// Whether "Pause for…" shows its lengths.
    @State private var choosingPause = false
    @State private var otherDays = ""

    var body: some View {
        let menu = model.menu
        VStack(alignment: .leading, spacing: 0) {
            if let headline = menu.headline {
                Text(headline).fontWeight(.semibold).modifier(Line())
            }
            ForEach(menu.setLines) { line in
                Text(line.text).modifier(Line())
            }
            if !menu.problems.isEmpty || menu.serverLine != nil || !menu.applesOwnLines.isEmpty || !menu.notes.isEmpty {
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
                    Button("Show…") { show(problem.detail) }.buttonStyle(.link)
                }
                .modifier(Line())
            }
            if let server = menu.serverLine {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(server.text)
                    Spacer(minLength: 8)
                    Button("Show…") { show(server.detail) }.buttonStyle(.link)
                }
                .modifier(Line())
            }
            ForEach(menu.applesOwnLines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(line.text).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("Show…") { show(line.detail) }.buttonStyle(.link)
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
            case nil:
                EmptyView()
            }
            switch menu.pauseRow {
            case .offer(let lengths):
                MenuRow(title: "Pause for…") { choosingPause.toggle() }
                if choosingPause {
                    ForEach(lengths, id: \.self) { days in
                        MenuRow(title: MenuState.daysText(days), indent: true) { pause(days) }
                    }
                    HStack(spacing: 6) {
                        Text("Other:")
                        TextField("days", text: $otherDays)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 56)
                            .onSubmit { if let days = Pause.days(from: otherDays) { pause(days) } }
                        Text("days")
                        Button("Pause") { if let days = Pause.days(from: otherDays) { pause(days) } }
                            .disabled(Pause.days(from: otherDays) == nil)
                    }
                    .padding(.leading, 28)
                    .padding(.vertical, 3)
                }
            case .end:
                MenuRow(title: "End Pause") { model.endPause() }
            case .none:
                EmptyView()
            }
            MenuRow(title: "Backups…") { open("backups") }
            Divider().padding(.vertical, 4)
            MenuRow(title: "Quit ResticBar") { model.quit() }
        }
        .padding(.vertical, 6)
        .frame(width: 360)
        .onAppear { model.opened() }
    }

    private func pause(_ days: Int) {
        choosingPause = false
        otherDays = ""
        model.startPause(days: days)
    }

    private func show(_ detail: MenuState.Detail) {
        model.detail = detail
        open("details")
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
    /// One of the lengths under "Pause for…".
    var indent = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, indent ? 23 : 9)
                .padding(.trailing, 9)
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
