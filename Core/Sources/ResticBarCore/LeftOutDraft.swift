import Foundation

/// The lists of one set while the owner changes them in the settings window. Nothing of it counts before it is saved.
public struct LeftOutDraft: Equatable {
    /// One entry, with "~" for the home folder.
    public struct Row: Equatable, Identifiable {
        public let id: Int
        /// The file of the list it is in.
        public let list: String
        public var text: String
        /// As it is in the list. nil for a new one.
        let line: String?
    }

    public private(set) var rows: [Row]
    /// The rows of the entries that it was started with, for the sheet to select.
    public let added: Set<Int>
    /// The set's lists: first those of all sets, and the one of this set alone at the end, also when there is nothing in it yet.
    public let lists: [SettingsValues.List]
    private let set: Settings.BackupSet
    private let settings: Settings
    private let home: String
    private var nextID: Int

    /// `ownList` is the file for a list of this set alone, for a set that has none. `adding` are new entries for that list, in restic's
    /// form, as the window with the files that couldn't be read hands them over.
    public init(set: String, values: SettingsValues, home: String, ownList: String, adding: [String] = []) {
        self.home = home
        settings = values.settings
        self.set = values.settings.set(named: set) ?? Settings.BackupSet(name: set, title: set, paths: [], excludeFiles: [], skipCloudOnlyFiles: false, schedule: [])
        let all = values.lists(of: set), known = values.settings.set(named: set) != nil
        let alone = all.filter { $0.sets.count == 1 }
        lists = all.filter { $0.sets.count > 1 }.sorted { $0.sets.count > $1.sets.count }
            + (alone.isEmpty && known ? [SettingsValues.List(file: ownList, sets: [set], entries: [])] : alone)
        var rows: [Row] = []
        for list in lists {
            for line in list.entries { rows.append(Row(id: rows.count, list: list.file, text: LeftOut.shown(line, home: home), line: line)) }
        }
        var added: Set<Int> = []
        if let own = lists.last {
            for line in adding {
                // One that is there already isn't put in twice.
                if let known = rows.first(where: { $0.list == own.file && ($0.line ?? LeftOut.line(typed: $0.text, home: home)).isSame(line) }) {
                    added.insert(known.id)
                } else {
                    added.insert(rows.count)
                    rows.append(Row(id: rows.count, list: own.file, text: LeftOut.shown(line, home: home), line: nil))
                }
            }
        }
        self.rows = rows
        self.added = added
        nextID = rows.count
    }

    public func rows(in list: SettingsValues.List) -> [Row] { rows.filter { $0.list == list.file } }

    /// Which sets a list is for: "All Backups", "Home and Containers", or this one's title.
    public func heading(of list: SettingsValues.List) -> String {
        let titles = list.sets.map { settings.set(named: $0)?.title ?? $0 }
        // With a single backup its own list is the one for all.
        if titles.count == settings.sets.count, titles.count > 1 { return "All Backups" }
        guard titles.count > 1 else { return titles.first ?? set.title }
        return "\(titles.dropLast().joined(separator: ", ")) and \(titles.last!)"
    }

    // MARK: - changing it

    /// Adds an entry at the end of a list. The new row's identifier.
    @discardableResult
    public mutating func add(_ text: String, to list: SettingsValues.List) -> Int {
        let row = Row(id: nextID, list: list.file, text: text, line: nil)
        nextID += 1
        rows.append(row)
        return row.id
    }

    /// A file or folder that was chosen. Why it can't be added, or nil and its row.
    public mutating func add(chosen path: String, to list: SettingsValues.List) -> (row: Int?, problem: String?) {
        let path = LeftOut.onDisk(path)
        guard set.paths.contains(where: { path.hasPrefix($0 == "/" ? "/" : $0 + "/") }) else {
            return (nil, "“\(LeftOut.shown(path, home: home))” isn’t in a folder of \(set.title).")
        }
        return (add(LeftOut.shown(LeftOut.line(chosen: path), home: home), to: list), nil)
    }

    public mutating func change(_ id: Int, to text: String) {
        if let index = rows.firstIndex(where: { $0.id == id }) { rows[index].text = text }
    }

    public mutating func remove(_ ids: Set<Int>) { rows.removeAll { ids.contains($0.id) } }

    // MARK: - what comes of it

    /// The entry as restic will read it. One that wasn't touched stays as it is.
    public func line(of row: Row) -> String {
        if let line = row.line, LeftOut.shown(line, home: home).isSame(row.text) { return line }
        return LeftOut.line(typed: row.text, home: home)
    }

    /// Why an entry can't be saved, by its row. One that was in the list before is no mistake of now.
    public var problems: [Int: String] {
        var found: [Int: String] = [:]
        for row in rows where row.line.map({ !$0.isSame(line(of: row)) }) ?? true {
            let users = lists.first { $0.file == row.list }?.sets ?? []
            let sets = settings.sets.filter { users.contains($0.name) }
            if let problem = LeftOut.problem(line(of: row), sets: sets) { found[row.id] = problem }
        }
        return found
    }

    /// One change for each list that differs.
    public var changes: [SettingsChange] {
        lists.compactMap { list in
            let now = rows(in: list).map(line)
            let removing = list.entries.filter { !now.hasSame($0) }
            var adding: [String] = []
            for line in now where !list.entries.hasSame(line) && !adding.hasSame(line) { adding.append(line) }
            return removing.isEmpty && adding.isEmpty ? nil : .excluded(set: set.name, list: list.file, removing: removing, adding: adding)
        }
    }

    /// The entries that were taken off, as restic read them: what they meant is in the next backup. One whose place another
    /// entry still leaves out isn't among them. That one has to count for the same backups, and it has to be right: a refused
    /// entry isn't saved.
    public var takenOff: [String] {
        let refused = problems
        let now = rows.filter { refused[$0.id] == nil }.map { row in (line: line(of: row), sets: lists.first { $0.file == row.list }?.sets ?? []) }
        var gone: [String] = []
        for list in lists {
            for line in list.entries where !gone.hasSame(line) {
                let isLeftOut = now.contains { Set(list.sets).isSubset(of: $0.sets) && ($0.line.isSame(line) || LeftOut.covers($0.line, line)) }
                if !isLeftOut { gone.append(line) }
            }
        }
        return gone
    }
}

extension LeftOut {
    /// Whether everything that `line` means is left out for `other` as well. Only told of a line that names one place.
    static func covers(_ other: String, _ line: String) -> Bool {
        guard let place = Pattern(line).place else { return false }
        return matches(other, path: place)
    }
}
