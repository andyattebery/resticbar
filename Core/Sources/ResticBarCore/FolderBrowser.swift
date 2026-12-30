import Foundation

/// One thing in a folder of a backup, with every text the table shows of it. The texts are made once, when the listing is read.
public struct FolderItem: Equatable, Identifiable {
    public var path: String
    public var name: String
    public var kind: ItemKind
    /// Only a file has one.
    public var size: Int?
    public var modified: FileTime?
    public var dateText: String
    public var sizeText: String
    public var onThisMac: OnThisMac.Status?

    public var id: String { path }
    public var isFolder: Bool { kind == .folder }
}

/// Makes the table's texts: a date as `TimeText.full` has it, with one formatter for a whole listing.
public final class FolderTexts {
    private let formatter = DateFormatter()
    public static let noSize = "--"

    public init(calendar: Calendar, locale: Locale) {
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
    }

    /// nil for a line that isn't about an item.
    public func item(_ line: HelperLine, disk: DiskLook) -> FolderItem? {
        guard line.type == .item, let path = line.path, let kind = line.kind else { return nil }
        let modified = line.modified.flatMap(FileTime.init)
        let size = kind == .file ? line.size ?? 0 : nil
        return FolderItem(path: path, name: path == "/" ? "/" : PathText.name(path), kind: kind, size: size, modified: modified,
                          dateText: modified.map { formatter.string(from: $0.date) } ?? "", sizeText: size.map(TimeText.size) ?? FolderTexts.noSize,
                          onThisMac: OnThisMac.status(path: path, kind: kind, size: size, modified: modified, disk: disk))
    }
}

/// What one call of the helper's `list` gave: for each asked folder that the backup has, what is in it.
public struct FolderListing: Equatable {
    public var backup: String
    public var folders: [String: [FolderItem]]
    /// Asked paths that the backup doesn't have, or that aren't folders in it.
    public var absent: Set<String>

    /// Reads the lines, and looks at the Mac for each item. For a big folder that takes a while: not for the main thread.
    public static func read(_ lines: [HelperLine], backup: String, asked: [String], texts: FolderTexts, disk: DiskLook) -> FolderListing {
        let wanted = Set(asked)
        var folders: [String: [FolderItem]] = [:]
        var found: Set<String> = []
        var seen: Set<String> = []
        for line in lines {
            // Each thing once, should a folder and the one above it both name it.
            guard line.type == .item, let path = line.path, seen.insert(path).inserted, let item = texts.item(line, disk: disk) else { continue }
            if wanted.contains(item.path), item.isFolder { found.insert(item.path) }
            let above = PathText.parent(item.path)
            if item.path != "/", wanted.contains(above) { folders[above, default: []].append(item) }
        }
        // The root has no line of its own, and an empty folder none for what is in it.
        for path in wanted where path == "/" || found.contains(path) { folders[path] = folders[path] ?? [] }
        return FolderListing(backup: backup, folders: folders, absent: wanted.subtracting(folders.keys))
    }
}

/// The right side of the window with the backups, as plain state: which backup and which folder are shown, which folders
/// are opened in place, which rows are selected, what has been read, and the rows in the order they show.
public struct FolderBrowser {
    /// The backup that is shown, with where its folders begin.
    public struct Target: Equatable {
        public var backup: String
        /// The sidebar's section it is in.
        public var section: String
        public var root: String
        public var rootTitle: String

        public init(backup: String, section: String, root: String, rootTitle: String) {
            self.backup = backup
            self.section = section
            self.root = root
            self.rootTitle = rootTitle
        }

        /// The root is the set's path when it has one, else the deepest folder that holds all of the backup's paths. It is
        /// shown under the set's title, or under its own name without a set.
        public init(backup: BackupSidebar.Backup, set: Settings.BackupSet?) {
            let paths = Snapshots.normalised(set.map { $0.paths } ?? backup.paths)
            var parts = paths.first.map(PathText.parts) ?? []
            for path in paths.dropFirst() {
                parts = zip(parts, PathText.parts(path)).prefix { $0.utf8.elementsEqual($1.utf8) }.map { $0.0 }
            }
            let root = "/" + parts.joined(separator: "/")
            self.init(backup: backup.id, section: backup.section, root: root, rootTitle: set?.title ?? (root == "/" ? "Backup" : PathText.name(root)))
        }
    }

    /// One call of the helper's `list` that the window has to make.
    public struct Request: Equatable {
        public var backup: String
        public var paths: [String]
    }

    public enum Column: String, Equatable { case name, modified, size, onThisMac }

    public struct Sort: Equatable {
        public var column: Column
        public var ascending: Bool

        public init(column: Column = .name, ascending: Bool = true) {
            self.column = column
            self.ascending = ascending
        }
    }

    public struct Row: Equatable, Identifiable {
        public var item: FolderItem
        /// 0 for what is directly in the folder that is shown.
        public var depth: Int
        public var isOpen: Bool
        public var id: String { item.path }
    }

    /// One part of the path below the table.
    public struct PathPart: Equatable, Identifiable {
        public var title: String
        public var path: String
        public var id: String { path }
    }

    private enum Move: Equatable { case flip, go, back, forward }

    /// What is asked for and not shown yet. Until it is read, what was read before stays on screen.
    private struct Pending: Equatable {
        var target: Target
        var wanted: String
        var move: Move
        /// Another section's backup: without the folder it shows its own root, and no line says so.
        var otherSection: Bool
    }

    public private(set) var target: Target?
    /// The folder that is shown.
    public private(set) var shown = "/"
    public private(set) var opened: Set<String> = []
    public var selection: Set<String> = []
    public var sort = Sort()
    /// A line above the table: this backup doesn't have the folder that was asked for.
    public private(set) var note: String?

    private var pending: Pending?
    /// What was asked for when a call failed or was stopped, for "Try Again".
    private var gaveUp: Pending?
    private var listings: [String: [FolderItem]] = [:]
    private var absent: Set<String> = []
    private var back: [String] = []
    private var forward: [String] = []

    public init() {}

    private static func key(_ backup: String, _ folder: String) -> String { backup + "\n" + folder }

    // MARK: - what is asked of the helper

    /// Another backup is picked. With a backup of the same section the folder that is shown is kept, and so are the opened
    /// folders and the selection, as far as that backup has them: the answer is one call for the folder, every folder above
    /// it up to the root, and every opened folder. nil: all of it has been read before, and is shown now.
    public mutating func pick(_ next: Target) -> Request? {
        let other = target.map { $0.section != next.section } ?? true
        var wanted = target == nil ? next.root : (pending?.wanted ?? shown)
        if !PathText.isWithin(wanted, next.root) { wanted = next.root }
        pending = Pending(target: next, wanted: wanted, move: .flip, otherSection: other)
        return ask(for: opened.filter { PathText.isWithin($0, next.root) })
    }

    /// A double-click on a folder, or a click on a part of the path.
    public mutating func go(to folder: String) -> Request? { move(to: folder, .go) }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }
    public var canGoUp: Bool { target.map { shown != $0.root && PathText.isWithin(shown, $0.root) } ?? false }

    /// Back and Forward go through the folders that were looked at, not through the backups.
    public mutating func goBack() -> Request? { back.last.flatMap { move(to: $0, .back) } }
    public mutating func goForward() -> Request? { forward.last.flatMap { move(to: $0, .forward) } }
    /// "Enclosing Folder" stops at the root.
    public mutating func goUp() -> Request? { canGoUp ? move(to: PathText.parent(shown), .go) : nil }

    private mutating func move(to folder: String, _ move: Move) -> Request? {
        guard let target, PathText.isWithin(folder, target.root) else { return nil }
        pending = Pending(target: target, wanted: folder, move: move, otherSection: false)
        return ask(for: [])
    }

    /// The folders on the way that haven't been read in the pending backup. With none, the pending folder is shown at once.
    private mutating func ask(for more: Set<String>) -> Request? {
        guard let pending else { return nil }
        var paths = [pending.wanted]
        while let last = paths.last, last != pending.target.root, last != "/" { paths.append(PathText.parent(last)) }
        paths += more.sorted().filter { !paths.contains($0) }
        let unread = paths.filter { !isKnown(pending.target.backup, $0) }
        if unread.isEmpty {
            settle()
            return nil
        }
        return Request(backup: pending.target.backup, paths: unread)
    }

    private func isKnown(_ backup: String, _ folder: String) -> Bool {
        listings[FolderBrowser.key(backup, folder)] != nil || absent.contains(FolderBrowser.key(backup, folder))
    }

    /// A triangle is opened. nil: what is in the folder has been read.
    public mutating func open(_ folder: String) -> Request? {
        guard let target else { return nil }
        opened.insert(folder)
        return isKnown(target.backup, folder) ? nil : Request(backup: target.backup, paths: [folder])
    }

    /// A folder is closed. What was selected inside it isn't on screen any more, so it isn't selected any more: "Restore…"
    /// takes what the list shows as selected.
    public mutating func close(_ folder: String) {
        opened.remove(folder)
        selection = selection.filter { !PathText.isWithin($0, folder) || $0 == folder }
    }

    /// What a call gave. What a backup holds never changes, so it is kept for as long as the window is open.
    public mutating func take(_ listing: FolderListing) {
        for (folder, items) in listing.folders { listings[FolderBrowser.key(listing.backup, folder)] = items }
        for folder in listing.absent { absent.insert(FolderBrowser.key(listing.backup, folder)) }
        if let pending, pending.target.backup == listing.backup { settle() }
    }

    /// The call for what is pending failed or was stopped: what is shown stays.
    public mutating func giveUp() {
        // Nothing pending: the call was a triangle's, and what was given up before it is no longer what failed last.
        gaveUp = pending
        pending = nil
    }

    /// "Try Again": what was asked for when the last call failed is asked for once more. Without such a thing, the opened
    /// folders that weren't read. nil with `isWaiting` false: nothing was left to ask.
    public mutating func retry() -> Request? {
        guard let again = gaveUp else { return unread }
        pending = again
        return ask(for: opened.filter { PathText.isWithin($0, again.target.root) })
    }

    /// Whether something is asked for and not shown yet.
    public var isWaiting: Bool { pending != nil }
    /// The backup that will be shown once it is read, for the sidebar's highlight.
    public var pendingBackup: String? { pending?.target.backup }

    /// The window is closed: what was read is dropped. What is shown and opened stays for the next opening.
    public mutating func forget() {
        listings = listings.filter { key, _ in target.map { key.hasPrefix($0.backup + "\n") } ?? false }
        absent = []
    }

    /// Shows what is pending, if all on its way is read: the deepest folder from the wanted one up that the backup has.
    private mutating func settle() {
        guard let pending else { return }
        let backup = pending.target.backup
        var folder = pending.wanted
        while listings[FolderBrowser.key(backup, folder)] == nil {
            guard isKnown(backup, folder) else { return }
            if folder == pending.target.root || folder == "/" { break }
            folder = pending.otherSection ? pending.target.root : PathText.parent(folder)
        }
        self.pending = nil
        gaveUp = nil
        let before = shown
        let hadTarget = target != nil
        target = pending.target
        shown = folder
        note = nil
        if folder != pending.wanted, !pending.otherSection {
            note = "This backup doesn't have “\(name(of: pending.wanted))”. This is “\(name(of: folder))”, the nearest folder above it that it has."
        }
        if hadTarget {
            switch pending.move {
            case .flip: break
            case .go:
                if before != folder {
                    back.append(before)
                    forward = []
                }
            case .back:
                if !back.isEmpty { back.removeLast() }
                if before != folder { forward.append(before) }
            case .forward:
                if !forward.isEmpty { forward.removeLast() }
                if before != folder { back.append(before) }
            }
        }
        // Another set's backup has another root: a folder outside it can't be gone back to.
        back = back.filter { PathText.isWithin($0, pending.target.root) }
        forward = forward.filter { PathText.isWithin($0, pending.target.root) }
        // Kept where this backup has them. A folder that hasn't been read yet stays opened: its triangle asks for it.
        opened = opened.filter { !absent.contains(FolderBrowser.key(backup, $0)) && PathText.isWithin($0, pending.target.root) }
        let there = Set(rows.map { $0.id })
        selection = selection.filter(there.contains)
    }

    private func name(of folder: String) -> String {
        folder == target?.root ? (target?.rootTitle ?? folder) : PathText.name(folder)
    }

    // MARK: - what is shown

    /// What is directly in the folder that is shown. nil before anything was read.
    public var items: [FolderItem]? { target.flatMap { listings[FolderBrowser.key($0.backup, shown)] } }

    /// Opened folders that the window still has to ask for, as after a flip to a backup where one wasn't read.
    public var unread: Request? {
        guard let target else { return nil }
        let paths = rows.filter { $0.isOpen && !isKnown(target.backup, $0.id) }.map { $0.id }
        return paths.isEmpty ? nil : Request(backup: target.backup, paths: paths)
    }

    /// The visible rows in order: the folder's own, sorted, and below each opened folder what is in it.
    public var rows: [Row] {
        guard let target else { return [] }
        var rows: [Row] = []
        func add(_ folder: String, _ depth: Int) {
            for item in FolderBrowser.sorted(listings[FolderBrowser.key(target.backup, folder)] ?? [], by: sort) {
                let isOpen = item.isFolder && opened.contains(item.path)
                rows.append(Row(item: item, depth: depth, isOpen: isOpen))
                if isOpen { add(item.path, depth + 1) }
            }
        }
        add(shown, 0)
        return rows
    }

    /// What is in a folder that was read, in the table's order, for a table that asks folder by folder.
    public func children(of folder: String) -> [FolderItem]? {
        target.flatMap { listings[FolderBrowser.key($0.backup, folder)] }.map { FolderBrowser.sorted($0, by: sort) }
    }

    /// Names as Finder sorts them, folders among files. Where two are alike in the column, the name decides. What has no
    /// value in the column is at the end both ways, by name.
    public static func sorted(_ items: [FolderItem], by sort: Sort) -> [FolderItem] {
        func byName(_ one: FolderItem, _ other: FolderItem) -> Bool {
            let order = one.name.localizedStandardCompare(other.name)
            return order == .orderedSame ? one.path < other.path : order == .orderedAscending
        }
        func rank(_ status: OnThisMac.Status?) -> Int { status == .different ? 1 : 2 }
        /// What has no value in the column, as a folder has no size, comes last, whichever way it is sorted.
        func hasValue(_ item: FolderItem) -> Bool {
            switch sort.column {
            case .name: return true
            case .modified: return item.modified != nil
            case .size: return item.size != nil
            case .onThisMac: return item.onThisMac != nil
            }
        }
        func compare(_ one: FolderItem, _ other: FolderItem) -> ComparisonResult {
            func order<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult { a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
            switch sort.column {
            case .name: return .orderedSame
            case .modified: return order(one.modified ?? FileTime(seconds: Int.min, nanoseconds: 0), other.modified ?? FileTime(seconds: Int.min, nanoseconds: 0))
            case .size: return order(one.size ?? -1, other.size ?? -1)
            case .onThisMac: return order(rank(one.onThisMac), rank(other.onThisMac))
            }
        }
        return items.sorted { one, other in
            if hasValue(one) != hasValue(other) { return hasValue(one) }
            if !hasValue(one) { return byName(one, other) }
            switch compare(one, other) {
            case .orderedSame: return sort.column == .name && !sort.ascending ? byName(other, one) : byName(one, other)
            case .orderedAscending: return sort.ascending
            case .orderedDescending: return !sort.ascending
            }
        }
    }

    /// The path below the table: the root under its title, then each folder down to the one that is shown.
    public var pathParts: [PathPart] {
        guard let target else { return [] }
        var parts = [PathPart(title: target.rootTitle, path: target.root)]
        guard let below = PathText.relative(shown, to: target.root) else { return parts }
        var path = target.root
        for part in PathText.parts(below) {
            path = PathText.join(path, part)
            parts.append(PathPart(title: part, path: path))
        }
        return parts
    }

    /// `5 items`, at the end of the path's line, as Finder counts: every row of the list, also those of folders that are
    /// opened in place. With rows selected: `2 of 5 selected`.
    public var countText: String {
        guard let target, items != nil else { return "" }
        var count = 0, selected = 0
        func add(_ folder: String) {
            for item in listings[FolderBrowser.key(target.backup, folder)] ?? [] {
                count += 1
                if selection.contains(item.path) { selected += 1 }
                if item.isFolder, opened.contains(item.path) { add(item.path) }
            }
        }
        add(shown)
        if selected > 0 { return "\(selected) of \(count) selected" }
        return count == 1 ? "1 item" : "\(count) items"
    }

    /// The set of the settings, other than the shown backup's own, that backs up the folder that is shown: the folder is one
    /// of its paths, or inside one. Only a set whose path is below this backup's root counts, as `~/Library/Containers` in a
    /// backup of the home folder: seen from that set's own backups, every folder would be inside the wider set's path.
    public func otherSet(settings: Settings) -> Settings.BackupSet? {
        guard let target else { return nil }
        return settings.sets.first { set in
            BackupSidebar.setSection(set.name) != target.section && Snapshots.normalised(set.paths).contains {
                PathText.isWithin(shown, $0) && $0 != target.root && PathText.isWithin($0, target.root)
            }
        }
    }

    /// The line about such a folder, with that set's backup nearest in time to link to.
    public struct OtherSetLine: Equatable {
        public var text: String
        public var linkTitle: String?
        public var backup: BackupSidebar.Backup?
    }

    public func otherSetLine(settings: Settings, sidebar: BackupSidebar, calendar: Calendar, locale: Locale) -> OtherSetLine? {
        guard let target, let set = otherSet(settings: settings) else { return nil }
        let text = "The set “\(set.title)” backs up this folder."
        guard let time = sidebar.backup(target.backup)?.time,
              let near = sidebar.nearest(inSection: BackupSidebar.setSection(set.name), to: time) else {
            return OtherSetLine(text: text + " It has no backup yet.")
        }
        return OtherSetLine(text: text, linkTitle: "Show Its Backup of \(TimeText.full(near.time, calendar: calendar, locale: locale))", backup: near)
    }
}
