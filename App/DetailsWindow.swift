import ResticBarCore
import SwiftUI

/// The whole of one line of the menu, as things are now: it is found again by its identifier at every change. The window
/// is as big as what it shows, and only what would be too high for that scrolls.
struct DetailsWindow: View {
    @ObservedObject var model: StatusModel

    var body: some View {
        let details = model.menu.details(for: model.detailID, read: model.hasRead)
        Group {
            switch details {
            case .reading:
                Message(symbol: Symbols.information, title: "Reading…")
            case .detail(let detail):
                // By the minute, or "today" would still stand there tomorrow.
                TimelineView(.everyMinute) { DetailView(detail: detail, now: $0.date) }
            case .gone(let text, let set):
                Message(symbol: details.isOver ? Symbols.good : Symbols.information, color: details.isOver ? .green : .secondary, title: text,
                        facts: set.map { [("Last backup of \($0.title)", $0.lastBackup)] } ?? [])
            }
        }
        .textSelection(.enabled)
        .navigationTitle(model.menu.windowTitle(for: model.detailID, read: model.hasRead))
    }
}

/// Between the title, the facts, the explanation and what follows. Without a number the lines of all of them stand
/// as close as those of one paragraph.
private let gap: CGFloat = 12

private struct DetailView: View {
    let detail: MenuState.Detail
    let now: Date

    private var symbol: String { detail.isProblem ? Symbols.warning : Symbols.information }
    private var color: Color { detail.isProblem ? .orange : .secondary }
    private var facts: [(label: String, value: String)] {
        [("Failing since", detail.since), ("Last tried", detail.lastTried), ("Last checked", detail.checked)].compactMap { label, time in
            time.map { (label, TimeText.time($0, now: now, calendar: .current, locale: .autoupdatingCurrent)) }
        } + (detail.more > 0 ? [("Listed", "the first \(detail.unreadable.count) of \(detail.unreadable.count + detail.more)")] : [])
    }

    var body: some View {
        if detail.hasRows {
            rows
        } else {
            Message(symbol: symbol, color: color, title: detail.title, facts: facts, text: detail.text, page: detail.button)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: gap) {
            Title(symbol: symbol, color: color, text: detail.title)
            LabeledRows(rows: facts)
            if !detail.text.isEmpty { Text(detail.text).fixedSize(horizontal: false, vertical: true) }
            RowList(groups: groups)
        }
        .padding()
        .frame(minWidth: 620, idealWidth: 620, maxWidth: .infinity, alignment: .topLeading)
    }

    private var groups: [RowGroup] {
        let files = UnreadableFiles.groups(detail.unreadable, home: Surroundings.locations.home.path).map { group in
            RowGroup(label: group.reason, rows: group.files.map { Row(id: $0.id, title: $0.name, below: $0.folder, copied: $0.path) })
        }
        if !files.isEmpty { return files }
        let checks = detail.checks.enumerated().map { index, check in
            let below = check.state + (check.lastReport.isEmpty ? "" : ", last report \(check.lastReport)")
            return Row(id: index, title: check.name, below: below, copied: "\(check.name): \(below)")
        }
        let list = detail.list.enumerated().map { Row(id: $0.offset, title: $0.element, below: "", copied: $0.element) }
        return [RowGroup(label: nil, rows: checks + list)]
    }
}

/// One row of the list: a line, and a second one in grey. Nothing is cut: a long one goes on in the next line.
private struct Row: Identifiable {
    let id: Int
    let title: String
    let below: String
    /// What "Copy" takes: a file's whole path.
    let copied: String
}

private struct RowGroup: Identifiable {
    let label: String?
    let rows: [Row]
    var id: String { label ?? "" }
}

/// A list of the Mac's own: rows can be selected, with the arrow keys too, and copied. It is as high as its rows, and
/// from `tallest` on it scrolls, and the window can be made higher.
private struct RowList: View {
    let groups: [RowGroup]
    private static let tallest: CGFloat = 420
    @State private var selection: Set<Int> = []
    @State private var measured: CGFloat = 0

    /// With a little room below the last row, which would touch the frame.
    private var height: CGFloat { max(measured, 24) + 6 }

    var body: some View {
        List(selection: $selection) {
            ForEach(groups) { group in
                if let label = group.label {
                    Section { rows(group) } header: {
                        Text(label).font(.headline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    rows(group)
                }
            }
        }
        .listStyle(.bordered)
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom },
                                action: { measured = $1 })
        .frame(minHeight: min(height, RowList.tallest), idealHeight: min(height, RowList.tallest), maxHeight: height > RowList.tallest ? .infinity : height)
        .contextMenu(forSelectionType: Int.self) { ids in
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text(of: ids), forType: .string)
            }
            .disabled(ids.isEmpty)
        }
        .onCopyCommand { selection.isEmpty ? [] : [NSItemProvider(object: text(of: selection) as NSString)] }
    }

    private func rows(_ group: RowGroup) -> some View {
        ForEach(group.rows) { row in
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                if !row.below.isEmpty { Text(row.below).font(.callout).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A click selects the row, not a word of it.
            .textSelection(.disabled)
        }
    }

    private func text(of ids: Set<Int>) -> String {
        groups.flatMap { $0.rows }.filter { ids.contains($0.id) }.map { $0.copied }.joined(separator: "\n")
    }
}

/// A text, as high as it is. From `tallest` on it scrolls, and the window can be made higher.
private struct Fitting<Content: View>: View {
    let tallest: CGFloat
    @ViewBuilder let content: Content
    @State private var measured: CGFloat = 0

    /// Before the first measure one line is as good as any height.
    private var height: CGFloat { max(measured, 16) }

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { measured = $0 })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: min(height, tallest), idealHeight: min(height, tallest), maxHeight: height > tallest ? .infinity : height)
    }
}

/// The first line of the window, whatever stands below it: the sign and the title, both as big as text.
private struct Title: View {
    let symbol: String
    let color: Color
    let text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .font(.headline)
    }
}

/// A window that only says something: a title, what there is to say, and a button. It is as big as that.
private struct Message: View {
    let symbol: String
    var color: Color = .secondary
    let title: String
    var facts: [(label: String, value: String)] = []
    var text = ""
    var page: MenuState.Detail.Page?

    var body: some View {
        VStack(alignment: .leading, spacing: gap) {
            Title(symbol: symbol, color: color, text: title)
            LabeledRows(rows: facts)
            if !text.isEmpty {
                // restic's own words can be a screen long.
                Fitting(tallest: 320) { Text(text).fixedSize(horizontal: false, vertical: true) }
            }
            if let page {
                Button("Open System Settings…") { page.open() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Short facts, each with its label in front.
private struct LabeledRows: View {
    let rows: [(label: String, value: String)]

    var body: some View {
        if !rows.isEmpty {
            Form {
                ForEach(rows, id: \.label) { LabeledContent($0.label + ":", value: $0.value) }
            }
            .formStyle(.columns)
        }
    }
}
