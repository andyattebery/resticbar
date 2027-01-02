import Foundation

/// The files that a set's latest backup couldn't read: as rows of a table, and as the window that shows them.
public enum UnreadableFiles {
    public struct Row: Equatable, Identifiable {
        /// Its place in the record: a file can be in it twice.
        public var id: Int
        public var name: String
        /// The folder it is in, with "~" for the home folder. Empty for a path without one.
        public var folder: String
        public var reason: String
        /// What "Copy" takes: the whole path.
        public var path: String
        /// Whether it is a whole path. restic can name an item without its folder, or not at all: then nobody knows which file it is.
        var hasItsFolder: Bool { path.hasPrefix("/") }
    }

    /// The table's columns.
    public enum Column: String, Equatable, CaseIterable {
        case name, folder, reason

        public var title: String {
            switch self {
            case .name: return "Name"
            case .folder: return "Folder"
            case .reason: return "Reason"
            }
        }
    }

    public struct Sort: Equatable {
        public var column: Column
        public var ascending: Bool

        /// As the table starts.
        public init(column: Column = .name, ascending: Bool = true) {
            self.column = column
            self.ascending = ascending
        }
    }

    /// One for each file, in the order in which restic met them.
    public static func rows(_ items: [LastResult.UnreadableItem], home: String) -> [Row] {
        items.enumerated().map { index, item in
            let isInAFolder = item.item != "/" && item.item.contains("/")
            return Row(id: index, name: isInAFolder ? PathText.name(item.item) : item.item,
                       folder: isInAFolder ? PathText.shortened(PathText.parent(item.item), home: home) : "",
                       reason: ProblemText.reason(for: item), path: item.item)
        }
    }

    /// The rows in the table's order, as the restore's report has it. Names and folders as Finder sorts them. Where two are alike in
    /// the column, the name decides, and then the folder. What has no value in the column is at the end both ways.
    public static func sorted(_ rows: [Row], by sort: Sort) -> [Row] {
        func value(_ row: Row) -> String {
            switch sort.column {
            case .name: return row.name
            case .folder: return row.folder
            case .reason: return row.reason
            }
        }
        func byName(_ one: Row, _ other: Row) -> Bool {
            let order = one.name.localizedStandardCompare(other.name)
            if order != .orderedSame { return order == .orderedAscending }
            let folders = one.folder.localizedStandardCompare(other.folder)
            return folders == .orderedSame ? one.id < other.id : folders == .orderedAscending
        }
        return rows.sorted { one, other in
            let values = (value(one), value(other))
            if values.0.isEmpty != values.1.isEmpty { return !values.0.isEmpty }
            switch values.0.localizedStandardCompare(values.1) {
            case .orderedSame: return sort.column == .name && !sort.ascending ? byName(other, one) : byName(one, other)
            case .orderedAscending: return sort.ascending
            case .orderedDescending: return !sort.ascending
            }
        }
    }

    /// The table's last line when there are more files than rows: `and 4,712 more`.
    public static func moreText(_ count: Int, rows: Int) -> String? { count > rows ? "and \((count - rows).formatted()) more" : nil }

    // MARK: - the window

    /// What the window shows of one set.
    public struct Report: Equatable {
        /// `Home Backup`
        public let title: String
        /// How many files the backup couldn't read, which can be more than the record keeps.
        private let count: Int
        private let files: [Row]
        /// When the set's latest backup was, and whether that is one without these files.
        private let latest: Date?
        private let isWithoutThem: Bool
        private let since: Date?
        /// Those that no entry of the set's lists covers.
        public private(set) var rows: [Row]

        init(title: String, count: Int, files: [Row], latest: Date?, isWithoutThem: Bool, since: Date?) {
            self.title = title
            self.count = count
            self.files = files
            self.latest = latest
            self.isWithoutThem = isWithoutThem
            self.since = since
            rows = files
        }

        /// The same files with other lists: what an entry covers by now isn't in the table.
        public func excluding(_ entries: [String]) -> Report {
            let entries = LeftOut.Entries(entries)
            var next = self
            next.rows = files.filter { !entries.cover($0.path) }
            return next
        }

        /// `11 files couldn’t be read, 6 now excluded`, or nothing.
        public var subtitle: String {
            guard count > 0 else { return "" }
            let excluded = files.count - rows.count
            return "\(RestoreOffer.files(count)) couldn’t be read" + (excluded > 0 ? ", \(excluded.formatted()) now excluded" : "")
        }

        public var moreText: String? { UnreadableFiles.moreText(count, rows: files.count) }

        /// What stands in the middle of a table without a line.
        public var emptyText: String? {
            guard rows.isEmpty, moreText == nil else { return nil }
            return count == 0 ? "No Unreadable Files" : "All Files Excluded"
        }

        /// What stands above the table, in the menu's words.
        public func facts(now: Date, calendar: Calendar, locale: Locale) -> [BackupSidebar.Fact] {
            func time(_ date: Date) -> String { TimeText.time(date, now: now, calendar: calendar, locale: locale) }
            return [BackupSidebar.Fact(label: "Latest Backup", value: (latest.map(time) ?? MenuState.noBackupYet) + (isWithoutThem ? ", without these files" : ""))]
                + (since.map { [BackupSidebar.Fact(label: "Failing Since", value: time($0))] } ?? [])
        }
    }

    /// The window for a set, as things are now. nil: it keeps what it shows. That is after a later failure of another kind, which stored
    /// no backup, so that the files of the latest one are still these; with wrong settings; and for a set that the settings don't have.
    public static func report(of name: String, in inputs: StatusInputs, home: String) -> Report? {
        guard let set = inputs.sets.first(where: { $0.name == name }) else { return nil }
        let title = "\(set.title) Backup", latest = MenuState.latestBackup(of: name, inputs)
        guard let failure = inputs.alerts.sets[name] else { return Report(title: title, count: 0, files: [], latest: latest, isWithoutThem: false, since: nil) }
        guard failure.result.outcome == .unreadable else { return nil }
        let unreadable = failure.result.unreadable
        // The repository may not have been asked since: then an older backup is the latest one that is known, and it can have these files.
        return Report(title: title, count: unreadable.count, files: rows(unreadable.items, home: home), latest: latest,
                      isWithoutThem: latest.map { $0 >= failure.result.started } ?? false, since: failure.since)
    }

    // MARK: - "Show in Finder"

    /// What Finder shows.
    public enum InFinder: Equatable {
        /// These, selected in their folder.
        case files([String])
        /// What is in this folder: the files are gone.
        case folder(String)
    }

    /// Whether it can be chosen: for files of one folder. Each folder would open a window of its own.
    public static func canShowInFinder(_ rows: [Row]) -> Bool { rows.allSatisfy { $0.hasItsFolder } && Set(rows.map { PathText.parent($0.path) }).count == 1 }

    /// The files that are there, else the nearest folder that is.
    public static func inFinder(_ rows: [Row], exists: (String) -> Bool) -> InFinder? {
        guard canShowInFinder(rows), let first = rows.first else { return nil }
        let there = rows.map { $0.path }.filter(exists)
        if !there.isEmpty { return .files(there) }
        var folder = PathText.parent(first.path)
        while folder != "/", !exists(folder) { folder = PathText.parent(folder) }
        return .folder(folder)
    }
}
