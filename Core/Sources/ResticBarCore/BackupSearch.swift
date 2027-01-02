import Foundation

/// One search by name in the window: what is searched, what was found, and how far it is, from the lines of the helper's
/// `search`. The lines of several backups come mixed.
public struct BackupSearch: Equatable {
    public enum Scope: String, Equatable, CaseIterable { case thisBackup, all }

    public enum State: Equatable {
        case running
        case done
        case stopped
        /// A backup couldn't be read, so no further one was.
        case failed(HelperAnswer.Problem)
    }

    public let text: String
    public let scope: Scope
    /// The backup that was shown when it was asked for: the one that "This Backup" means.
    public let origin: String
    /// The section of the sidebar that its backups are in.
    public let section: String
    /// The folder that the window shows as the set's top.
    private let root: String
    let home: String
    /// No name has a "/", and the helper refuses such a text: there is nothing to go through.
    private let hasSlash: Bool
    /// What it goes through, newest first.
    public private(set) var backups: [String]
    /// Those that were read to their end.
    private var searched: Set<String> = []
    /// Those that the helper called gone. The window's list can still have them.
    private var gone: Set<String> = []
    public private(set) var state: State
    /// Everything that was found, once: what several backups have alike is one of these.
    private(set) var items: [FolderItem] = []
    /// Where a thing stands in `items`, by its path, kind, size and date.
    private var places: [String: Int] = [:]
    /// What each backup has of `items`. A backup without results isn't in it.
    private var found: [String: Set<Int>] = [:]
    /// The one of them that the owner picked.
    var picked: String?
    private var isCut = false
    private var isIncomplete = false

    /// `backups` are those of the section, newest first. A search of one backup goes through `origin` alone.
    public init(text: String, scope: Scope, origin: String, section: String, root: String, home: String, backups: [String]) {
        self.text = text
        self.scope = scope
        self.origin = origin
        self.section = section
        self.root = root
        self.home = home
        hasSlash = text.utf8.contains(47)
        self.backups = hasSlash ? [] : scope == .all ? backups : [origin]
        state = self.backups.isEmpty ? .done : .running
    }

    /// Whether the other one asks for the same, so that what was found stands for it too. What one backup has is never shown as
    /// another's.
    public func isSame(as other: BackupSearch) -> Bool {
        text == other.text && scope == other.scope && section == other.section && (scope == .all || origin == other.origin)
    }

    // MARK: - what is found

    /// A line of the helper's. It looks at the Mac for what is new: not for the main thread.
    public mutating func take(_ line: HelperLine, disk: DiskLook) {
        take(line, item: isNew(line) ? FolderItem.found(line, home: home, disk: disk) : nil)
    }

    /// Whether the line is about something that no line was about before, so that `take` needs an item made for it.
    func isNew(_ line: HelperLine) -> Bool { key(line).map { places[$0] == nil } ?? false }

    /// `item` is the one that was made for this line, if it is about something new: the look at the Mac for it can take its time.
    mutating func take(_ line: HelperLine, item: FolderItem?) {
        guard let backup = line.backup else { return }
        switch line.type {
        case .hit:
            guard let key = key(line) else { return }
            if places[key] == nil, let item {
                places[key] = items.count
                items.append(item)
            }
            // A backup that was half read when the search was stopped is read again, and has each thing once.
            if let place = places[key] { found[backup, default: []].insert(place) }
        case .searched:
            searched.insert(backup)
            if line.more == true { isCut = true }
            if line.incomplete == true { isIncomplete = true }
        // restic can have named some of what is in it before it failed.
        case .gone:
            keepOnly(Set(backups).subtracting([backup]))
            gone.insert(backup)
        default: break
        }
    }

    /// What a result is known by. A version of a file is one size and one date of last change, and a folder's date changes with every
    /// file that is put into it. The set's top, and what is above it, are found by their names too, and are no results: nobody could
    /// go on from those.
    private func key(_ line: HelperLine) -> String? {
        guard line.type == .hit, let path = line.path, let kind = line.kind, PathText.relative(path, to: root) != nil, let backup = line.backup, backups.contains(backup) else { return nil }
        let time = line.modified.flatMap(FileTime.init)
        return "\(path)\n\(kind.rawValue) \(line.size ?? 0) \(time?.seconds ?? 0).\(time?.nanoseconds ?? 0)"
    }

    // MARK: - which backup's results show

    /// The backups that have results, newest first.
    public var withResults: [String] { backups.filter { found[$0] != nil } }

    /// The backup whose results show. Of a search of all it is the one that the owner picked, and until then the newest that has any.
    public var shown: String? {
        if scope == .thisBackup { return origin }
        return picked.flatMap { found[$0] == nil ? nil : $0 } ?? withResults.first
    }

    /// What a backup has, in the order in which it was found.
    public func rows(in backup: String?) -> [FolderItem] { (backup.flatMap { found[$0] } ?? []).sorted().map { items[$0] } }
    public func count(in backup: String?) -> Int { backup.flatMap { found[$0]?.count } ?? 0 }

    // MARK: - how far it is

    public var isRunning: Bool { state == .running }
    /// Whether anything was found or read to its end.
    var hasBegun: Bool { !found.isEmpty || !searched.isEmpty }

    /// What isn't read yet, newest first.
    public var rest: [String] { backups.filter { !searched.contains($0) } }

    /// The helper has ended.
    public mutating func ended(_ answer: HelperAnswer) {
        // Stopped by the window: how the helper ends after that is no news.
        guard isRunning else { return }
        if answer == .stopped { state = .stopped } else { state = answer.problem.map { .failed($0) } ?? .done }
    }

    public mutating func stop() {
        if isRunning { state = .stopped }
    }

    /// It goes on with what isn't read yet, which is returned. With nothing left it doesn't run.
    public mutating func goOn() -> [String] {
        let rest = self.rest
        state = rest.isEmpty ? .done : .running
        return rest
    }

    private var done: Int { backups.count - rest.count }

    /// How much of it is done, for a bar. nil where there is nothing to count, or when it doesn't run.
    public var share: Double? {
        isRunning && scope == .all && !backups.isEmpty ? Double(done) / Double(backups.count) : nil
    }

    /// `12 of 87 backups` while it runs, and `Stopped at 12 of 87 backups` after a stop or a failure. nil when it is done, and
    /// while one backup is read.
    public var progressText: String? {
        let count = "\(done.formatted()) of \(backups.count.formatted()) \(backups.count == 1 ? "backup" : "backups")"
        switch state {
        case .running: return scope == .all ? count : nil
        case .done: return nil
        case .stopped, .failed: return scope == .all ? "Stopped at \(count)" : "Stopped"
        }
    }

    public var problem: HelperAnswer.Problem? {
        if case .failed(let problem) = state { return problem }
        return nil
    }

    public var emptyText: String? {
        // Whoever said that it is gone, the helper or a new list.
        if scope == .thisBackup, backups.isEmpty, !hasSlash { return "This backup is no longer available" }
        return state == .done && found.isEmpty ? "No results for “\(text)”" : nil
    }

    /// What the results don't have, a line for each.
    public var missingLines: [String] {
        (isCut ? ["Showing the first \(BackupReading.mostHits.formatted()) results of each backup."] : [])
            + (isIncomplete ? ["Some folders couldn’t be searched. Results may be incomplete."] : [])
    }

    // MARK: - the list of the backups changes

    /// Backups that are gone, as after a cleanup, take their results with them.
    public mutating func keepOnly(_ there: Set<String>) {
        backups.removeAll { !there.contains($0) }
        found = found.filter { there.contains($0.key) }
    }

    /// The list's backups as they are now: a new one is among what isn't read yet, and one that is gone takes its results with it.
    public mutating func takeIn(_ list: [String]) {
        guard scope == .all, !hasSlash else { return }
        keepOnly(Set(list))
        backups = list.filter { !gone.contains($0) }
    }
}
