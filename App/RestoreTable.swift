import AppKit
import ResticBarCore
import SwiftUI

/// An outline view with what the Edit menu and the keyboard ask of a list: Copy for its selected rows, Esc, and for a list whose
/// files can be looked at the space bar.
final class CopyingOutlineView: NSOutlineView {
    var copyText: () -> String = { "" }
    var onCancel: () -> Void = {}
    /// nil: the space bar is as in any list.
    var onSpace: (() -> Void)?
    /// Command-Down, which opens the selected row as in Finder. nil: nothing in the list opens.
    var onOpen: (() -> Void)?
    /// A firm press on a row, or a tap with three fingers. It says whether there is anything to look at in that row.
    var onLook: ((Int) -> Bool)?
    /// It had the keyboard and is taken out of the window: the list that takes its place gets it.
    var onLeavingWithTheKeyboard: () -> Void = {}

    @objc func copy(_ sender: Any?) {
        let text = copyText()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? selectedRowIndexes.count > 0 : super.validateUserInterfaceItem(item)
    }

    /// Esc and Command-Period.
    override func cancelOperation(_ sender: Any?) { onCancel() }

    override func quickLook(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row < 0 || onLook?(row) != true { super.quickLook(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if let onOpen, event.specialKey == .downArrow, event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command { return onOpen() }
        guard let onSpace, event.charactersIgnoringModifiers == " ", event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return super.keyDown(with: event) }
        if !event.isARepeat { onSpace() }
    }

    private var call: BackupsModel.KeyboardCall?

    /// Not in the middle of a drawing, and for a list that is just coming once it is in the window.
    func takeTheKeyboard(_ call: BackupsModel.KeyboardCall) {
        self.call = .firmer(self.call, call)
        DispatchQueue.main.async { [weak self] in self?.answerTheCall() }
    }

    private func answerTheCall() {
        guard let call, let window else { return }
        self.call = nil
        if call == .fromTheField || window.firstResponder === window { window.makeFirstResponder(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if call != nil { DispatchQueue.main.async { [weak self] in self?.answerTheCall() } }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let window, window.isVisible, window.firstResponder === self { onLeavingWithTheKeyboard() }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// The table on a restore's page: what happened to each file, or what was selected. The same kind of table as the folders
/// have, with headings that sort by a click, and the same four columns whatever it lists. How a file ended is its status,
/// so the rows have no headings. In which order they stand is the core's `RestoreReport.sorted`.
struct RestoreTable: NSViewRepresentable {
    /// One name for the columns' widths in the app's preferences: it is one table.
    static let autosaveName = "backups-restore-report"

    let rows: [RestoreReport.Row]
    /// `and 213,000 more`, when there are more files than rows.
    let more: String?
    /// What VoiceOver calls the table.
    let label: String
    /// The name under which the columns' widths are kept. nil: they aren't kept.
    var autosaveName: String?
    var onCancel: () -> Void = {}

    /// The report of a restore. Copy takes the restored files' whole paths.
    init(report: RestoreReport, autosaveName: String? = RestoreTable.autosaveName, onCancel: @escaping () -> Void = {}) {
        rows = report.rows
        more = report.moreText
        label = "Restore Report"
        self.autosaveName = autosaveName
        self.onCancel = onCancel
    }

    /// Of a restore from before this start of the app, until its folder was looked at, what was selected: nothing stands
    /// under Size and Status. Copy takes each one's path in the backup.
    init(selected: [RestoreNotice.Selected], autosaveName: String? = RestoreTable.autosaveName, onCancel: @escaping () -> Void = {}) {
        rows = RestoreNotice.rows(selected)
        more = nil
        label = "Selected Items"
        self.autosaveName = autosaveName
        self.onCancel = onCancel
    }

    func makeCoordinator() -> Coordinator { Coordinator(label: label, autosaveName: autosaveName) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.onCancel = onCancel
        context.coordinator.show(rows, more: more)
    }

    /// A row of the table: a file, or the last line that says how many more there are.
    final class Node: NSObject {
        let row: RestoreReport.Row?
        let more: String?
        init(row: RestoreReport.Row) { self.row = row; more = nil }
        init(more: String) { row = nil; self.more = more }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let scroll = NSScrollView()
        private let outline = CopyingOutlineView()
        private var rows: [RestoreReport.Row]?
        private var more: String?
        private var nodes: [Node] = []
        private var sort = RestoreReport.Sort()
        private var isFilling = false
        private var hasSizedColumns: Bool
        private var observers: [NSObjectProtocol] = []
        var onCancel: () -> Void = {}

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        init(label: String, autosaveName: String?) {
            hasSizedColumns = autosaveName.map { UserDefaults.standard.object(forKey: "NSTableView Columns v3 " + $0) != nil } ?? false
            super.init()
            for column in RestoreReport.Column.allCases {
                let made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
                if column == .name { made.headerCell = FinderList.NameHeading(column.title, inset: 0) } else { made.title = column.title }
                // In the smallest window a name keeps this much, and the table scrolls sideways for the rest.
                made.minWidth = column == .name ? 160 : 60
                made.width = column == .name ? 280 : column == .size ? 90 : column == .folder ? 190 : 244
                made.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column.startsAscending)
                if column == .size { made.headerCell.alignment = .right }
                made.resizingMask = column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
                outline.addTableColumn(made)
            }
            outline.outlineTableColumn = outline.tableColumns[0]
            outline.allowsMultipleSelection = true
            outline.usesAlternatingRowBackgroundColors = true
            // The same rows as the folders' table has.
            outline.rowSizeStyle = .custom
            outline.rowHeight = 18
            outline.intercellSpacing = NSSize(width: outline.intercellSpacing.width, height: 2)
            // A list: nothing in it opens.
            outline.indentationPerLevel = 0
            outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            outline.dataSource = self
            outline.delegate = self
            outline.setAccessibilityLabel(label)
            let menu = NSMenu()
            menu.delegate = self
            outline.menu = menu
            outline.copyText = { [weak self] in self?.copyText ?? "" }
            outline.onCancel = { [weak self] in self?.onCancel() }
            if let autosaveName {
                outline.autosaveName = autosaveName
                outline.autosaveTableColumns = true
            }
            isFilling = true
            outline.sortDescriptors = [NSSortDescriptor(key: sort.column.rawValue, ascending: sort.ascending)]
            isFilling = false
            FinderList.colourHeadings(of: outline)
            scroll.documentView = outline
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            observers.append(FinderList.fitsBesideTheScrollBar(scroll, outline))
        }

        /// Other rows: the table is filled anew, with the selected rows still selected.
        func show(_ next: [RestoreReport.Row], more: String?) {
            guard next != rows || more != self.more else { return }
            rows = next
            self.more = more
            fill()
            if !hasSizedColumns, !next.isEmpty {
                hasSizedColumns = true
                sizeColumns()
            }
        }

        private func fill() {
            let selected = selectedIDs
            isFilling = true
            defer { isFilling = false }
            nodes = RestoreReport.sorted(rows ?? [], by: sort).map { Node(row: $0) }
            if let more { nodes.append(Node(more: more)) }
            outline.reloadData()
            let indexes = IndexSet(nodes.indices.filter { index in nodes[index].row.map { selected.contains($0.id) } ?? false })
            outline.selectRowIndexes(indexes, byExtendingSelection: false)
        }

        /// The first time: Size as wide as a size can be, Status as wide as its longest usual words, and Name takes what the others leave.
        private func sizeColumns() {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 28 }
            if let size = outline.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(RestoreReport.Column.size.rawValue)) {
                size.width = ([size.title] + [888_880_000_000, 888_800_000, 888, 0].map(TimeText.fileSize)).map(width).max() ?? size.width
            }
            if let status = outline.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(RestoreReport.Column.status.rawValue)) {
                let words = ["written", "unchecked", "notWritten", "notReached"].map { RestoreReport.status(.unfinished, why: $0) }
                status.width = ([status.title] + words).map(width).max() ?? status.width
            }
            outline.sizeToFit()
        }

        private var selectedRows: [RestoreReport.Row] { outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.row } }
        private var selectedIDs: Set<Int> { Set(selectedRows.map { $0.id }) }

        /// What Copy takes: the selected rows' whole paths, in the table's order.
        private var copyText: String { selectedRows.map { $0.path }.joined(separator: "\n") }

        private static func text(_ row: RestoreReport.Row, _ column: RestoreReport.Column) -> String {
            switch column {
            case .name: return row.name
            case .folder: return row.folder
            case .size: return row.sizeText
            case .status: return row.reason
            }
        }

        // MARK: - the rows

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? nodes.count : 0 }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { nodes[index] }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Node)?.row != nil }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let tableColumn, let column = RestoreReport.Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            guard let row = node.row else {
                guard column == .name else { return nil }
                let cell = Coordinator.cell(outlineView, "more", truncates: .byTruncatingTail)
                cell.textField?.textColor = FinderList.beside
                cell.textField?.stringValue = node.more ?? ""
                return cell
            }
            // A name and a path are cut in their middle, where the least is lost. The tooltip has all of it.
            let cell = Coordinator.cell(outlineView, column.rawValue, truncates: column == .status ? .byTruncatingTail : .byTruncatingMiddle)
            let text = Coordinator.text(row, column)
            cell.textField?.stringValue = text
            if column != .name { cell.textField?.textColor = FinderList.beside }
            if column == .size {
                cell.textField?.alignment = .right
                cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                cell.toolTip = nil
            } else {
                cell.toolTip = text.isEmpty ? nil : text
            }
            return cell
        }

        private static func cell(_ outline: NSOutlineView, _ name: String, truncates: NSLineBreakMode) -> NSTableCellView {
            let identifier = NSUserInterfaceItemIdentifier("restore-" + name)
            if let made = outline.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView { return made }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = truncates
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                                         text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                                         text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }

        // MARK: - what the owner does in it

        /// What typing goes by: the names alone. By itself AppKit takes the words of every column.
        func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
            tableColumn?.identifier.rawValue == RestoreReport.Column.name.rawValue ? (item as? Node)?.row?.name : nil
        }

        /// A double-click on the line between two headings.
        func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn index: Int) -> CGFloat {
            let made = outline.tableColumns[index]
            guard let column = RestoreReport.Column(rawValue: made.identifier.rawValue) else { return made.width }
            return FinderList.width(for: nodes.compactMap { $0.row }.map { (Coordinator.text($0, column), 0) }, beside: 4, heading: made.title)
        }

        /// As in the folders' table, "Name" stays the first.
        func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn column: Int, toColumn target: Int) -> Bool { column != 0 && target != 0 }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isFilling, let first = outlineView.sortDescriptors.first, let column = first.key.flatMap(RestoreReport.Column.init) else { return }
            sort = RestoreReport.Sort(column: column, ascending: first.ascending)
            FinderList.colourHeadings(of: outline)
            fill()
            outline.scrollRowToVisible(outline.selectedRowIndexes.first ?? 0)
        }

        /// A right-click: Copy, for the row under the pointer or the selection it is part of.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard outline.clickedRow >= 0, (outline.item(atRow: outline.clickedRow) as? Node)?.row != nil else { return }
            let item = NSMenuItem(title: "Copy", action: #selector(copyClicked(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        @objc private func copyClicked(_ sender: Any?) {
            let row = outline.clickedRow
            if row >= 0, !outline.selectedRowIndexes.contains(row) {
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            outline.copy(nil)
        }
    }
}
