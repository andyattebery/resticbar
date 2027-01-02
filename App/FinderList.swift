import AppKit
import UniformTypeIdentifiers

/// What the tables of the window "Backups" have in common, which is what Finder's list has: the names in the text's own colour and
/// everything beside them grey, grey headings but for the one that the list is sorted by, "Name" above the names, and no scroll bar below
/// a list whose columns fit.
enum FinderList {
    static let beside = NSColor.secondaryLabelColor

    /// Once the columns are there, and whenever the order changes. AppKit draws a heading in the colour of its attributed text alone,
    /// and it makes the one of the order's column bold only in a plain text.
    static func colourHeadings(of table: NSTableView) {
        let sorted = table.sortDescriptors.first?.key
        for column in table.tableColumns {
            let cell = column.headerCell, title = column.title
            guard column.sortDescriptorPrototype?.key != sorted else {
                cell.stringValue = title
                continue
            }
            let style = NSMutableParagraphStyle()
            style.alignment = cell.alignment
            style.lineBreakMode = .byTruncatingTail
            cell.attributedStringValue = NSAttributedString(string: title, attributes: [
                .foregroundColor: beside, .font: cell.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium), .paragraphStyle: style,
            ])
        }
        table.headerView?.needsDisplay = true
    }

    /// The heading of the names, which stands above them and not above the pictures before them. AppKit draws a line before the first
    /// heading, which Finder's list doesn't have: it is taken away again. Only the interior may be drawn here. With more of its own a
    /// heading gets an opaque header behind it.
    final class NameHeading: NSTableHeaderCell {
        private var inset: CGFloat = 0

        convenience init(_ title: String, inset: CGFloat) {
            self.init(textCell: title)
            self.inset = inset
        }

        override func drawInterior(withFrame frame: NSRect, in view: NSView) {
            if let first = (view as? NSTableHeaderView)?.headerRect(ofColumn: 0) {
                NSRect(x: first.minX - 1, y: first.minY, width: 2, height: first.height - 2).fill(using: .clear)
            }
            super.drawInterior(withFrame: NSRect(x: frame.minX + inset, y: frame.minY, width: max(0, frame.width - inset), height: frame.height), in: view)
        }
    }

    /// A list that comes with many rows has the columns' widths that were kept, and the bar at its side from the start: AppKit doesn't
    /// fit the one to the other then, and a second bar would show below. So whenever the list gets wider or narrower, columns that miss
    /// it by no more than that bar are fitted. Those that somebody made wider than the window stay as they are.
    static func fitsBesideTheScrollBar(_ scroll: NSScrollView, _ table: NSTableView) -> NSObjectProtocol {
        // Not when only its height changes, as by the bar below while a column is dragged wider: that column would be pulled back.
        var known: CGFloat = 0
        scroll.contentView.postsFrameChangedNotifications = true
        return NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: nil) { [weak scroll, weak table] _ in
            // After AppKit's own share.
            DispatchQueue.main.async {
                guard let scroll, let table, scroll.contentView.bounds.width > 0, scroll.contentView.bounds.width != known else { return }
                known = scroll.contentView.bounds.width
                let over = table.frame.width - known
                if over != 0, abs(over) <= NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 1 { table.sizeToFit() }
            }
        }
    }

    /// How wide a column has to be for its longest value and its heading, for a double-click on the line between two headings. `texts` has
    /// each value with the room in front of it, `beside` is what a cell has around its text. Of many only the longest by their letters are
    /// measured: the widest is among them but for a few points.
    static func width(for texts: [(text: String, before: CGFloat)], beside: CGFloat, heading: String, font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)) -> CGFloat {
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let longest = texts.sorted { CGFloat($0.text.count) * 7 + $0.before > CGFloat($1.text.count) * 7 + $1.before }.prefix(200)
        // A label keeps two points free at each side of its text, and a heading needs room for the arrow of the order.
        return max(longest.map { width($0.text) + $0.before + beside + 4 }.max() ?? 0, width(heading) + 28)
    }

    /// The Mac's own picture for a folder, and for a file by the ending of its name. One for each ending is kept: a folder can hold
    /// thousands of files.
    static func picture(of name: String, isFolder: Bool, size: CGFloat) -> NSImage {
        let ending = isFolder ? "/" : (name as NSString).pathExtension.lowercased(), key = "\(Int(size)) \(ending)"
        if let known = pictures[key] { return known }
        let type: UTType = isFolder ? .folder : UTType(filenameExtension: ending) ?? .data
        let image = NSWorkspace.shared.icon(for: type).copy() as? NSImage ?? NSImage()
        image.size = NSSize(width: size, height: size)
        pictures[key] = image
        return image
    }

    private static var pictures: [String: NSImage] = [:]
}
