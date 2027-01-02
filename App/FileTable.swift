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

/// A row of a table of files. Which columns there are, what stands in them and in which order the rows do is the core's to say.
protocol FileRow: Equatable, Identifiable where ID == Int {
    associatedtype Column: RawRepresentable, CaseIterable, Equatable where Column.RawValue == String
    /// What typing goes by, and the one value that isn't grey.
    var name: String { get }
    /// What Copy takes: the whole path.
    var path: String { get }
    func text(in column: Column) -> String
    static func look(of column: Column) -> FileColumn
    static func sorted(_ rows: [Self], by column: Column, ascending: Bool) -> [Self]
}

/// How a column looks. The first one has the names, and takes the room that the others leave.
struct FileColumn {
    let title: String
    var startsAscending = true
    let width: CGFloat
    /// The longest usual texts: the first time the column is made wide enough for them. Empty: its `width` stands.
    var usual: [String] = []
    /// A size stands at the right, in digits of one width, and is never cut.
    var isSize = false
    /// Where a text that is too long is cut. A name and a path in their middle, where the least is lost: the tooltip has all of it.
    var truncates = NSLineBreakMode.byTruncatingMiddle
}

/// A table of files: what happened to each, what couldn't be read, or what was selected. The same kind of table as the folders have,
/// with headings that sort by a click. It is a plain list: nothing in it opens.
struct FileTable<Row: FileRow>: NSViewRepresentable {
    let rows: [Row]
    /// `and 213,000 more`, when there are more files than rows.
    var more: String?
    /// What VoiceOver calls the table.
    let label: String
    /// The column that it starts sorted by.
    let first: Row.Column
    /// The name under which the columns' widths are kept in the app's preferences. nil: they aren't kept.
    var autosaveName: String?
    /// A line around it, where it stands in a sheet.
    var hasBorder = false
    var onCancel: () -> Void = {}
    /// The selected rows, whenever they are others.
    var onSelect: ([Row]) -> Void = { _ in }
    /// What a right-click on these rows offers above Copy.
    var menu: ([Row]) -> [NSMenuItem] = { _ in [] }

    func makeCoordinator() -> Coordinator { Coordinator(label: label, first: first, autosaveName: autosaveName, hasBorder: hasBorder) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.onCancel = onCancel
        context.coordinator.onSelect = onSelect
        context.coordinator.menu = menu
        context.coordinator.show(rows, more: more)
    }

    /// A row of the table: a file, or the last line that says how many more there are.
    final class Node: NSObject {
        let row: Row?
        let more: String?
        init(row: Row) { self.row = row; more = nil }
        init(more: String) { row = nil; self.more = more }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let scroll = NSScrollView()
        private let outline = CopyingOutlineView()
        private var rows: [Row]?
        private var more: String?
        private var nodes: [Node] = []
        private var sort: (column: Row.Column, ascending: Bool)
        private var isFilling = false
        private var hasSizedColumns: Bool
        private var observers: [NSObjectProtocol] = []
        var onCancel: () -> Void = {}
        var onSelect: ([Row]) -> Void = { _ in }
        var menu: ([Row]) -> [NSMenuItem] = { _ in [] }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        init(label: String, first: Row.Column, autosaveName: String?, hasBorder: Bool) {
            hasSizedColumns = autosaveName.map { UserDefaults.standard.object(forKey: "NSTableView Columns v3 " + $0) != nil } ?? false
            sort = (first, Row.look(of: first).startsAscending)
            super.init()
            for (index, column) in Row.Column.allCases.enumerated() {
                let look = Row.look(of: column), made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
                if index == 0 { made.headerCell = FinderList.NameHeading(look.title, inset: 0) } else { made.title = look.title }
                // In the smallest window a name keeps this much, and the table scrolls sideways for the rest.
                made.minWidth = index == 0 ? 160 : 60
                made.width = look.width
                made.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: look.startsAscending)
                if look.isSize { made.headerCell.alignment = .right }
                made.resizingMask = index == 0 ? [.autoresizingMask, .userResizingMask] : .userResizingMask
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
            if hasBorder { scroll.borderType = .lineBorder }
            observers.append(FinderList.fitsBesideTheScrollBar(scroll, outline))
        }

        /// Other rows: the table is filled anew, with the selected rows still selected.
        func show(_ next: [Row], more: String?) {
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
            // By their paths: with other rows a number is another file's.
            let selected = Set(selectedRows.map { $0.path })
            isFilling = true
            nodes = Row.sorted(rows ?? [], by: sort.column, ascending: sort.ascending).map { Node(row: $0) }
            if let more { nodes.append(Node(more: more)) }
            outline.reloadData()
            let indexes = IndexSet(nodes.indices.filter { index in nodes[index].row.map { selected.contains($0.path) } ?? false })
            outline.selectRowIndexes(indexes, byExtendingSelection: false)
            isFilling = false
            // Not in the middle of a drawing.
            DispatchQueue.main.async { self.tellWhatIsSelected() }
        }

        /// The first time: each column as wide as its longest usual words, and the names take what the others leave.
        private func sizeColumns() {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 28 }
            for (column, made) in zip(Row.Column.allCases, outline.tableColumns) {
                let look = Row.look(of: column)
                if !look.usual.isEmpty { made.width = ([look.title] + look.usual).map(width).max() ?? made.width }
            }
            outline.sizeToFit()
        }

        private func row(at index: Int) -> Row? { index < 0 ? nil : (outline.item(atRow: index) as? Node)?.row }
        private var selectedRows: [Row] { outline.selectedRowIndexes.compactMap(row) }

        /// What Copy takes: the selected rows' whole paths, in the table's order.
        private var copyText: String { selectedRows.map { $0.path }.joined(separator: "\n") }

        /// What was told last. nil at first: whoever listens may still have the selection of a table before this one.
        private var told: [Row]?

        private func tellWhatIsSelected() {
            let now = selectedRows
            guard now != told else { return }
            told = now
            onSelect(now)
        }

        // MARK: - the rows

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { item == nil ? nodes.count : 0 }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { nodes[index] }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? Node)?.row != nil }
        func outlineViewSelectionDidChange(_ notification: Notification) { if !isFilling { tellWhatIsSelected() } }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let tableColumn, let column = Row.Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let isName = tableColumn === outline.tableColumns[0]
            guard let row = node.row else {
                guard isName else { return nil }
                let cell = cell("more", truncates: .byTruncatingTail)
                cell.textField?.textColor = FinderList.beside
                cell.textField?.stringValue = node.more ?? ""
                return cell
            }
            let look = Row.look(of: column), cell = cell(column.rawValue, truncates: look.truncates), text = row.text(in: column)
            cell.textField?.stringValue = text
            if !isName { cell.textField?.textColor = FinderList.beside }
            if look.isSize {
                cell.textField?.alignment = .right
                cell.textField?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                cell.toolTip = nil
            } else {
                cell.toolTip = text.isEmpty ? nil : text
            }
            return cell
        }

        private func cell(_ name: String, truncates: NSLineBreakMode) -> NSTableCellView {
            let identifier = NSUserInterfaceItemIdentifier("file-" + name)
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
            tableColumn === outline.tableColumns[0] ? (item as? Node)?.row?.name : nil
        }

        /// A double-click on the line between two headings.
        func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn index: Int) -> CGFloat {
            let made = outline.tableColumns[index]
            guard let column = Row.Column(rawValue: made.identifier.rawValue) else { return made.width }
            return FinderList.width(for: nodes.compactMap { $0.row }.map { ($0.text(in: column), 0) }, beside: 4, heading: made.title)
        }

        /// As in the folders' table, "Name" stays the first.
        func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn column: Int, toColumn target: Int) -> Bool { column != 0 && target != 0 }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isFilling, let first = outlineView.sortDescriptors.first, let column = first.key.flatMap(Row.Column.init(rawValue:)) else { return }
            sort = (column, first.ascending)
            FinderList.colourHeadings(of: outline)
            fill()
            outline.scrollRowToVisible(outline.selectedRowIndexes.first ?? 0)
        }

        /// A right-click is for the row under the pointer, or for the selection that it is part of.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let clicked = row(at: outline.clickedRow) else { return }
            let items = self.menu(outline.selectedRowIndexes.contains(outline.clickedRow) ? selectedRows : [clicked])
            items.forEach(menu.addItem)
            if !items.isEmpty { menu.addItem(.separator()) }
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

/// An item of a menu that does something by itself.
final class DoingMenuItem: NSMenuItem {
    private let does: () -> Void

    init(_ title: String, does: @escaping () -> Void) {
        self.does = does
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("made in code alone") }

    @objc private func choose() { does() }
}
