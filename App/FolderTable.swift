import AppKit
import ResticBarCore
import SwiftUI

/// The folders of the picked backup, or the results of a search, as a table like Finder's list view: AppKit's outline view,
/// which keeps the columns' widths exactly and holds thousands of rows. What it shows, in which order, is the model's
/// `BackupsFlow`.
struct FolderTable: NSViewRepresentable {
    /// The results are a plain list, with one column more: nothing in it opens in place.
    enum List { case folders, results }

    @ObservedObject var model: BackupsModel
    let list: List

    func makeCoordinator() -> Coordinator { Coordinator(model: model, list: list) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    /// One row. The outline view knows its rows by these objects, so each path keeps its own.
    final class Node: NSObject {
        var item: FolderItem
        init(item: FolderItem) { self.item = item }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        private static let titles: [FolderBrowser.Column: String] = [.name: "Name", .folder: "Folder", .modified: "Date Modified", .size: "Size", .onThisMac: "On This Mac"]
        private let list: List
        private let autosaveName: String

        let scroll = NSScrollView()
        private let outline = CopyingOutlineView()
        private let model: BackupsModel
        private var version = -1
        private var nodes: [String: Node] = [:]
        private var children: [String: [Node]] = [:]
        /// The folder at the top as it was drawn, and nothing for the results: what the outline asks for between two drawings is of the one before.
        private var top = ""
        /// The outline is being filled from the model: what it says meanwhile isn't the owner's doing.
        private var isFilling = false
        private var hasSizedColumns: Bool
        private var dates = Coordinator.newDates()
        private var observers: [NSObjectProtocol] = []
        /// A click on a heading: once the rows are in their new order, the selected row is in view, or the top of the list.
        private var showsTheTopNext = false
        /// How often a row was brought into view, by the model's count.
        private var revealed: Int
        /// What a right-click was on, and in which backup. Results that arrive while the menu is open move the rows, and the row under the
        /// pointer would be another file by then.
        private var underTheMenu: Set<String> = []
        private var backupUnderTheMenu: String?
        /// Which of its two names the menu had: a file can come to Quick Look while the menu is open.
        private var closesQuickLook = false

        init(model: BackupsModel, list: List) {
            self.model = model
            self.list = list
            autosaveName = list == .folders ? "backups-folders" : "backups-results"
            hasSizedColumns = UserDefaults.standard.object(forKey: "NSTableView Columns v3 " + autosaveName) != nil
            revealed = model.browser.revealed
            super.init()
            for column in list == .folders ? [FolderBrowser.Column.name, .modified, .size, .onThisMac] : [.name, .folder, .modified, .size, .onThisMac] {
                let made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
                let title = Coordinator.titles[column] ?? ""
                // As far from the names' beginning as in Finder's list. The folders have room for a triangle before each.
                if column == .name { made.headerCell = FinderList.NameHeading(title, inset: list == .folders ? 33 : 29) } else { made.title = title }
                // A name keeps this much in the smallest window, and the table scrolls sideways for the rest.
                made.minWidth = column == .name ? (list == .results ? 160 : 120) : 60
                made.width = column == .name ? (list == .folders ? 360 : 240) : column == .folder ? 140 : 120
                made.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column.startsAscending)
                if column == .size { made.headerCell.alignment = .right }
                made.resizingMask = column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
                outline.addTableColumn(made)
            }
            outline.outlineTableColumn = outline.tableColumns[0]
            outline.allowsMultipleSelection = true
            outline.usesAlternatingRowBackgroundColors = true
            // As close as Finder's list view at its usual text size: a row of 18 points with 2 between rows.
            outline.rowSizeStyle = .custom
            outline.rowHeight = 18
            // The results have a column more than the folders. Closer together, their names keep more room.
            outline.intercellSpacing = NSSize(width: list == .folders ? outline.intercellSpacing.width : 10, height: 2)
            outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            outline.dataSource = self
            outline.delegate = self
            outline.target = self
            outline.doubleAction = #selector(doubleClicked(_:))
            outline.setAccessibilityLabel(list == .folders ? "Folders" : "Search Results")
            // A plain list: no room for triangles.
            if list == .results { outline.indentationPerLevel = 0 }
            let menu = NSMenu()
            menu.delegate = self
            outline.menu = menu
            outline.copyText = { [weak self] in self?.selectedPaths.sorted().joined(separator: "\n") ?? "" }
            outline.onCancel = { [weak model] in model?.escape() }
            outline.onSpace = { [weak model] in model?.look() }
            outline.onOpen = { [weak model] in model?.openSelection() }
            outline.onLook = { [weak self] in self?.lookAt(row: $0) ?? false }
            // The other list, or this one again, comes in its place.
            outline.onLeavingWithTheKeyboard = { [weak model] in DispatchQueue.main.async { model?.giveTheListTheKeyboard() } }
            // AppKit keeps the widths under this name, in the app's preferences. The sort order is the model's.
            outline.autosaveName = autosaveName
            outline.autosaveTableColumns = true
            let sort = list == .folders ? model.browser.sort : model.flow.resultSort
            isFilling = true
            outline.sortDescriptors = [NSSortDescriptor(key: sort.column.rawValue, ascending: sort.ascending)]
            isFilling = false
            FinderList.colourHeadings(of: outline)
            // What was "Today" is "Yesterday" from midnight on, also in a window that stays open.
            observers.append(NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.drawTheDatesAgain() })
            scroll.documentView = outline
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            observers.append(FinderList.fitsBesideTheScrollBar(scroll, outline))
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        /// Made anew for every filling: the Mac's clock can go over to 24 hours meanwhile.
        private static func newDates() -> ListDates { ListDates(calendar: .current, locale: .autoupdatingCurrent) }

        private func drawTheDatesAgain() {
            outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: IndexSet(integer: outline.column(withIdentifier: NSUserInterfaceItemIdentifier(FolderBrowser.Column.modified.rawValue))))
        }

        private var selectedPaths: Set<String> { Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item.path }) }

        /// Draws anew when the model has something new: other rows, another order, other folders opened.
        func update() {
            takeTheKeyboard()
            let next = list == .folders ? model.tableVersion : model.resultsVersion
            guard version != next else { return }
            let isFirst = version == -1
            version = next
            isFilling = true
            defer { isFilling = false }
            children = [:]
            top = list == .folders ? model.browser.shown : ""
            dates = Coordinator.newDates()
            // Before anything else: what the outline asks for from here on is of the new rows.
            outline.reloadData()
            // A folder is opened before what is in it.
            if list == .folders {
                for row in model.browser.rows where row.isOpen {
                    if let node = nodes[row.id] { outline.expandItem(node) }
                }
            }
            let wanted = list == .folders ? model.browser.selection : model.flow.resultSelection
            var selected = IndexSet()
            if !wanted.isEmpty {
                for row in 0..<outline.numberOfRows {
                    if let node = outline.item(atRow: row) as? Node, wanted.contains(node.item.path) { selected.insert(row) }
                }
            }
            outline.selectRowIndexes(selected, byExtendingSelection: false)
            if showsTheTopNext {
                showsTheTopNext = false
                outline.scrollRowToVisible(selected.first ?? 0)
            }
            // A result that is shown in its folder, and what was selected when the list comes back.
            if let first = selected.first, isFirst || (list == .folders && revealed != model.browser.revealed) { bringIntoView(first) }
            if list == .folders { revealed = model.browser.revealed }
            // The results' columns before the first result, or they would change under the owner's eyes.
            if !hasSizedColumns, outline.numberOfRows > 0 || list == .results {
                hasSizedColumns = true
                sizeColumns()
            }
        }

        /// Once the list has its height: at its first drawing it has none.
        private func bringIntoView(_ row: Int) {
            DispatchQueue.main.async { [outline] in if row < outline.numberOfRows { outline.scrollRowToVisible(row) } }
        }

        /// The model asked for it, as after Return in the search field.
        private func takeTheKeyboard() {
            if let call = model.takeTheCall(list) { outline.takeTheKeyboard(call) }
        }

        /// The first time: the narrow columns as wide as their longest value can be, and Name takes the rest. A date is
        /// tried with every month, since their names differ in width. A folder's path can have any length.
        private func sizeColumns() {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            func width(_ text: String, _ room: CGFloat) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + room }
            let months = (1...12).compactMap { Calendar.current.date(from: DateComponents(year: 2028, month: $0, day: 28, hour: 22, minute: 58)) }
            let longest: [FolderBrowser.Column: [String]] = [
                .modified: (months + [Date(), Date(timeIntervalSinceNow: -86400)]).map { dates.text($0, now: Date()) },
                .size: [888_880_000_000, 888_800_000, 888, 0].map(TimeText.fileSize),
                .onThisMac: [OnThisMac.Status.missing.rawValue, OnThisMac.Status.different.rawValue],
            ]
            for column in outline.tableColumns.dropFirst() {
                guard let kind = FolderBrowser.Column(rawValue: column.identifier.rawValue), kind != .folder else { continue }
                // A title needs room for the arrow that shows the order.
                let values = (longest[kind] ?? []).map { width($0, list == .folders ? 28 : 10) }
                column.width = ([width(column.title, list == .folders ? 28 : 22)] + values).max() ?? column.width
            }
            outline.sizeToFit()
        }

        private func text(_ item: FolderItem, _ column: FolderBrowser.Column) -> String {
            switch column {
            case .name: return item.name
            case .modified: return item.modified.map { dates.text($0.date, now: Date()) } ?? ""
            case .size: return item.sizeText
            case .onThisMac: return item.onThisMac?.rawValue ?? ""
            case .folder: return item.folder
            }
        }

        private func nodes(in folder: String) -> [Node] {
            if let known = children[folder] { return known }
            let made = (list == .results ? model.flow.results : model.browser.children(of: folder) ?? []).map { item -> Node in
                if let node = nodes[item.path] {
                    node.item = item
                    return node
                }
                let node = Node(item: item)
                nodes[item.path] = node
                return node
            }
            children[folder] = made
            // Each search has its own, and there can be thousands.
            if list == .results { nodes = Dictionary(made.map { ($0.item.path, $0) }, uniquingKeysWith: { first, _ in first }) }
            return made
        }

        // MARK: - the rows

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            if list == .results, item != nil { return 0 }
            return nodes(in: (item as? Node)?.item.path ?? top).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            nodes(in: (item as? Node)?.item.path ?? top)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            list == .folders && (item as? Node)?.item.isFolder ?? false
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let tableColumn, let column = FolderBrowser.Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTableCellView ?? Coordinator.makeCell(column, tableColumn.identifier)
            cell.textField?.stringValue = text(node.item, column)
            switch column {
            case .name:
                cell.imageView?.image = FinderList.picture(of: node.item.name, isFolder: node.item.isFolder, size: 16)
                cell.imageView?.setAccessibilityLabel(node.item.isFolder ? "Folder" : "File")
                // A long name is cut in its middle. This has all of it.
                cell.toolTip = node.item.name
            case .onThisMac:
                cell.toolTip = node.item.onThisMac?.explanation
            case .folder:
                cell.toolTip = node.item.folder
            case .modified, .size:
                cell.toolTip = nil
            }
            return cell
        }

        private static func makeCell(_ column: FolderBrowser.Column, _ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = column == .name || column == .folder ? .byTruncatingMiddle : .byTruncatingTail
            text.alignment = column == .size ? .right : .natural
            if column != .name { text.textColor = FinderList.beside }
            if column == .size { text.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
            text.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(text)
            cell.textField = text
            var leading = text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2)
            if column == .name {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                NSLayoutConstraint.activate([image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                             image.widthAnchor.constraint(equalToConstant: 18)])
                leading = text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4)
            }
            NSLayoutConstraint.activate([leading, text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }

        // MARK: - what the owner does in it

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !isFilling, let node = notification.userInfo?["NSObject"] as? Node else { return }
            model.opened(node.item.path)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !isFilling, let node = notification.userInfo?["NSObject"] as? Node else { return }
            model.closed(node.item.path)
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !isFilling else { return }
            select(selectedPaths)
        }

        private func select(_ paths: Set<String>) {
            if list == .folders { model.select(paths) } else { model.selectResults(paths) }
        }

        /// What typing goes by: the names alone, as in Finder. By itself AppKit takes the words of every column, and "m" finds "Missing".
        func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
            tableColumn?.identifier.rawValue == FolderBrowser.Column.name.rawValue ? (item as? Node)?.item.name : nil
        }

        /// A double-click on the line between two headings makes the column as wide as its longest value.
        func outlineView(_ outlineView: NSOutlineView, sizeToFitWidthOfColumn index: Int) -> CGFloat {
            let made = outline.tableColumns[index]
            guard let column = FolderBrowser.Column(rawValue: made.identifier.rawValue) else { return made.width }
            let isName = column == .name
            // The picture before a name, and before that the room for a triangle, which grows with each folder that is opened in place.
            let first = isName && outline.numberOfRows > 0 ? outline.frameOfCell(atColumn: index, row: 0).minX - outline.rect(ofColumn: index).minX : 0
            let texts = (0..<outline.numberOfRows).compactMap { row in
                (outline.item(atRow: row) as? Node).map { (text($0.item, column), isName ? first + CGFloat(outline.level(forRow: row)) * outline.indentationPerLevel : 0) }
            }
            return FinderList.width(for: texts, beside: isName ? 26 : 4, heading: made.title)
        }

        /// As in Finder, "Name" stays the first.
        func outlineView(_ outlineView: NSOutlineView, shouldReorderColumn column: Int, toColumn target: Int) -> Bool { column != 0 && target != 0 }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isFilling, let first = outlineView.sortDescriptors.first, let column = first.key.flatMap(FolderBrowser.Column.init) else { return }
            FinderList.colourHeadings(of: outline)
            showsTheTopNext = true
            if list == .folders { model.sort(by: column, ascending: first.ascending) } else { model.sortResults(by: column, ascending: first.ascending) }
        }

        /// A double-click on a folder shows it, and one on a file opens it in Quick Look.
        @objc private func doubleClicked(_ sender: Any?) {
            guard outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
            guard node.item.isFolder else { return model.lookAt() }
            if list == .folders { model.go(to: node.item.path) } else { model.openResult(node.item.path) }
        }

        /// A firm press on a file: Quick Look for it, and it is the one that is selected then.
        private func lookAt(row: Int) -> Bool {
            guard let node = outline.item(atRow: row) as? Node, node.item.kind == .file else { return false }
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            model.lookAt()
            return true
        }

        /// A right-click: what the toolbar and the menus have, for the row under the pointer or the selection it is part of.
        /// Only what can be done with it.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node else { return }
            underTheMenu = selectedPaths.contains(node.item.path) ? selectedPaths : [node.item.path]
            if list == .results { model.stayWithTheResults() }
            backupUnderTheMenu = model.flow.listedBackup
            // As it would be with that selection: the row itself is selected only once something is chosen.
            var flow = model.flow
            if list == .folders { flow.select(underTheMenu) } else { flow.selectResults(underTheMenu) }
            func add(_ title: String, _ action: Selector) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            // Of a file "Quick Look" says the same.
            if case .folder? = flow.openTarget { add("Open", #selector(openClicked(_:))) }
            closesQuickLook = flow.lookTarget != nil && flow.lookTarget == model.shownInQuickLook
            if flow.lookTarget != nil { add(BackupsFlow.lookTitle(closes: closesQuickLook), #selector(lookClicked(_:))) }
            if flow.canShowEnclosing { add("Show in Enclosing Folder", #selector(enclosingClicked(_:))) }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            add("Copy", #selector(copyClicked(_:)))
            if flow.canStartRestore(blocked: model.screen(now: Date()).blocksRestore != nil) { add("Restore…", #selector(restoreClicked(_:))) }
        }

        /// False when the list is of another backup by now, as after a cleanup: nothing is done with a file of that one.
        private func selectWhatTheMenuWasOn() -> Bool {
            guard model.flow.listedBackup == backupUnderTheMenu else { return false }
            select(underTheMenu)
            isFilling = true
            outline.selectRowIndexes(IndexSet((0..<outline.numberOfRows).filter { row in (outline.item(atRow: row) as? Node).map { underTheMenu.contains($0.item.path) } ?? false }),
                                     byExtendingSelection: false)
            isFilling = false
            return true
        }

        @objc private func lookClicked(_ sender: Any?) {
            guard selectWhatTheMenuWasOn() else { return }
            if !closesQuickLook { model.lookAt() } else if model.shownInQuickLook != nil { model.look() }
        }
        @objc private func openClicked(_ sender: Any?) { if selectWhatTheMenuWasOn() { model.openSelection() } }
        @objc private func copyClicked(_ sender: Any?) { if selectWhatTheMenuWasOn() { outline.copy(nil) } }
        @objc private func enclosingClicked(_ sender: Any?) { if selectWhatTheMenuWasOn() { model.showEnclosing() } }
        @objc private func restoreClicked(_ sender: Any?) { if selectWhatTheMenuWasOn() { model.offerRestore() } }
    }
}
