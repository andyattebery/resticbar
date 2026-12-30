import AppKit
import ResticBarCore
import SwiftUI
import UniformTypeIdentifiers

/// The folders of the picked backup, as a table like Finder's list view: AppKit's outline view, which keeps the columns'
/// widths exactly and holds thousands of rows. What it shows, in which order, is the model's `FolderBrowser`.
struct FolderTable: NSViewRepresentable {
    @ObservedObject var model: BackupsModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update() }

    /// One row. The outline view knows its rows by these objects, so each path keeps its own.
    final class Node: NSObject {
        var item: FolderItem
        init(item: FolderItem) { self.item = item }
    }

    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        static let autosaveName = "backups-folders"
        private static let columns: [(FolderBrowser.Column, String)] = [(.name, "Name"), (.modified, "Date Modified"), (.size, "Size"), (.onThisMac, "On This Mac")]

        let scroll = NSScrollView()
        private let outline = CopyingOutlineView()
        private let model: BackupsModel
        private var version = -1
        private var nodes: [String: Node] = [:]
        private var children: [String: [Node]] = [:]
        /// The outline is being filled from the model: what it says meanwhile isn't the owner's doing.
        private var isFilling = false
        private var hasSizedColumns: Bool
        /// A click on a heading: once the rows are in their new order, the selected row is in view, or the top of the list.
        private var showsTheTopNext = false

        init(model: BackupsModel) {
            self.model = model
            hasSizedColumns = UserDefaults.standard.object(forKey: "NSTableView Columns v3 " + Coordinator.autosaveName) != nil
            super.init()
            for (column, title) in Coordinator.columns {
                let made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
                made.title = title
                made.minWidth = 60
                made.width = column == .name ? 360 : 120
                made.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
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
            outline.intercellSpacing = NSSize(width: outline.intercellSpacing.width, height: 2)
            outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            outline.dataSource = self
            outline.delegate = self
            outline.target = self
            outline.doubleAction = #selector(doubleClicked(_:))
            outline.setAccessibilityLabel("Folders")
            let menu = NSMenu()
            menu.delegate = self
            outline.menu = menu
            outline.copyText = { [weak self] in self?.selectedPaths.sorted().joined(separator: "\n") ?? "" }
            outline.onCancel = { [weak model] in model?.escape() }
            // AppKit keeps the widths under this name, in the app's preferences. The sort order is the model's.
            outline.autosaveName = Coordinator.autosaveName
            outline.autosaveTableColumns = true
            isFilling = true
            outline.sortDescriptors = [NSSortDescriptor(key: model.browser.sort.column.rawValue, ascending: model.browser.sort.ascending)]
            isFilling = false
            scroll.documentView = outline
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
        }

        private var selectedPaths: Set<String> {
            Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item.path })
        }

        /// Draws anew when the model has something new: other rows, another order, other folders opened.
        func update() {
            guard version != model.tableVersion else { return }
            version = model.tableVersion
            isFilling = true
            defer { isFilling = false }
            children = [:]
            outline.reloadData()
            // A folder is opened before what is in it.
            for row in model.browser.rows where row.isOpen {
                if let node = nodes[row.id] { outline.expandItem(node) }
            }
            var selected = IndexSet()
            for row in 0..<outline.numberOfRows {
                if let node = outline.item(atRow: row) as? Node, model.browser.selection.contains(node.item.path) { selected.insert(row) }
            }
            outline.selectRowIndexes(selected, byExtendingSelection: false)
            if showsTheTopNext {
                showsTheTopNext = false
                outline.scrollRowToVisible(selected.first ?? 0)
            }
            if !hasSizedColumns, outline.numberOfRows > 0 {
                hasSizedColumns = true
                sizeColumns()
            }
        }

        /// The first time: the three narrow columns as wide as their longest value can be, and Name takes the rest. A date is
        /// tried with every month, since their names differ in width.
        private func sizeColumns() {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 16 }
            let months = (1...12).compactMap { Calendar.current.date(from: DateComponents(year: 2028, month: $0, day: 28, hour: 22, minute: 58)) }
            let longest: [FolderBrowser.Column: [String]] = [
                .modified: months.map { TimeText.full($0, calendar: .current, locale: .autoupdatingCurrent) },
                .size: [TimeText.size(888_800_000_000), TimeText.size(888), FolderTexts.noSize],
                .onThisMac: [OnThisMac.Status.missing.rawValue, OnThisMac.Status.different.rawValue],
            ]
            for column in outline.tableColumns.dropFirst() {
                guard let kind = FolderBrowser.Column(rawValue: column.identifier.rawValue) else { continue }
                column.width = ([column.title] + (longest[kind] ?? [])).map(width).max().map { $0 + 12 } ?? column.width
            }
            outline.sizeToFit()
        }

        private static func text(_ item: FolderItem, _ column: FolderBrowser.Column) -> String {
            switch column {
            case .name: return item.name
            case .modified: return item.dateText
            case .size: return item.sizeText
            case .onThisMac: return item.onThisMac?.rawValue ?? ""
            }
        }

        private func nodes(in folder: String) -> [Node] {
            if let known = children[folder] { return known }
            let made = (model.browser.children(of: folder) ?? []).map { item -> Node in
                if let node = nodes[item.path] {
                    node.item = item
                    return node
                }
                let node = Node(item: item)
                nodes[item.path] = node
                return node
            }
            children[folder] = made
            return made
        }

        // MARK: - the rows

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            nodes(in: (item as? Node)?.item.path ?? model.browser.shown).count
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            nodes(in: (item as? Node)?.item.path ?? model.browser.shown)[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? Node)?.item.isFolder ?? false
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? Node, let tableColumn, let column = FolderBrowser.Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTableCellView ?? Coordinator.makeCell(column, tableColumn.identifier)
            cell.textField?.stringValue = Coordinator.text(node.item, column)
            switch column {
            case .name:
                cell.imageView?.image = Coordinator.icon(for: node.item)
                cell.imageView?.setAccessibilityLabel(node.item.isFolder ? "Folder" : "File")
                // A long name is cut in its middle. This has all of it.
                cell.toolTip = node.item.name
            case .onThisMac:
                cell.toolTip = node.item.onThisMac?.explanation
            case .modified, .size:
                cell.toolTip = nil
            }
            return cell
        }

        /// The Mac's own picture for a folder, and for a file by the ending of its name, as Finder's list and the path bar
        /// have them. One for each ending is kept: a folder can hold thousands of files.
        private static var icons: [String: NSImage] = [:]

        private static func icon(for item: FolderItem) -> NSImage {
            let ending = item.isFolder ? "/" : (item.name as NSString).pathExtension.lowercased()
            if let known = icons[ending] { return known }
            let type: UTType = item.isFolder ? .folder : UTType(filenameExtension: ending) ?? .data
            let image = NSWorkspace.shared.icon(for: type).copy() as? NSImage ?? NSImage()
            image.size = NSSize(width: 16, height: 16)
            icons[ending] = image
            return image
        }

        private static func makeCell(_ column: FolderBrowser.Column, _ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
            text.alignment = column == .size ? .right : .natural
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
            model.select(selectedPaths)
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !isFilling, let first = outlineView.sortDescriptors.first, let column = first.key.flatMap(FolderBrowser.Column.init) else { return }
            showsTheTopNext = true
            model.sort(by: column, ascending: first.ascending)
        }

        /// A double-click on a folder shows it.
        @objc private func doubleClicked(_ sender: Any?) {
            guard outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? Node, node.item.isFolder else { return }
            model.go(to: node.item.path)
        }

        /// A right-click: the same Restore… as in the toolbar, for the row under the pointer or the selection it is part of.
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard outline.clickedRow >= 0, model.flow.canStartRestore(blocked: model.screen(now: Date()).blocksRestore != nil) else { return }
            let item = NSMenuItem(title: "Restore…", action: #selector(restoreClicked(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        @objc private func restoreClicked(_ sender: Any?) {
            let row = outline.clickedRow
            if row >= 0, !outline.selectedRowIndexes.contains(row) {
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            model.select(selectedPaths)
            model.offerRestore()
        }
    }
}
