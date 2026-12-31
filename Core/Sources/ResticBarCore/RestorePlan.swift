import Foundation

/// Why a restore, or its check, goes no further.
enum RestoreStop: Error, Equatable {
    /// It wouldn't be safe or right.
    case refused(String)
    /// What the helper exits with. Why has been said.
    case ended(Int32)
}

/// What a restore would do: what is selected in the backup, what is at its places on the Mac, and restic's own dry run,
/// which has to agree about what is selected. Making one writes nothing.
struct RestorePlan {
    enum State: Equatable {
        case missing
        /// A file or a link that is there.
        case there
        case leftAlone
        /// A folder that is there.
        case folder
    }

    struct Entry {
        var item: BackupItem
        /// Below the backup's folder and below the place. It starts with "/".
        var relative: String
        var state: State
        var isLeaf: Bool { item.kind != .folder }
    }

    struct LeftAlone: Equatable {
        enum Why: String { case otherKind, unreadable, cantBeRestored }

        var relative: String
        /// What the backup has.
        var kind: ItemKind
        var why: Why
    }

    let request: RestoreRequest
    /// The folder in the backup that the place stands for.
    let folder: String
    /// The new folder, or the folder of the restore that is being finished.
    let place: String
    /// The items, below the folder.
    let items: [String]
    private(set) var entries: [Entry] = []
    private(set) var leftAlone: [LeftAlone] = []

    /// A restore into a new folder is being finished: the folder is there, with what the first run left in it.
    private let isFinish: Bool

    // MARK: - making it

    /// `comparing`: restic's dry run has to agree about what is selected. It compares what is there with the backup, which reads
    /// every file whose size or date isn't the backup's. Without it the plan knows only what `lstat` says: what is there, and of
    /// what kind.
    static func make(request: RestoreRequest, session: ResticSession, library: String, comparing: Bool = true) throws -> RestorePlan {
        var plan = try RestorePlan(request: request, library: library)
        let selected = try plan.selected(session)
        plan.lookAtThePlace(selected)
        guard comparing else { return plan }
        try plan.compare(session)
        return plan
    }

    private init(request: RestoreRequest, library: String) throws {
        self.request = request
        folder = request.folder
        let base = folder
        items = request.items.compactMap { PathText.relative($0, to: base) }
        isFinish = request.isFinish
        place = request.place
        if isFinish {
            // By `lstat`: a link of that name isn't the folder that the restore made.
            guard FileLook.at(place).look?.kind == .folder else { throw RestoreStop.refused("\(place) isn't a folder") }
        } else {
            guard FileLook.at(place) == .missing else { throw RestoreStop.refused("\(place) is there already") }
        }
        guard !LibraryRule.forbids(place, library: library) else { throw RestoreStop.refused("nothing is restored into ~/Library") }
    }

    /// Everything that is selected, folders before what is in them.
    private func selected(_ session: ResticSession) throws -> [BackupItem] {
        var found: [BackupItem] = []
        for batch in PathText.batches(request.items) {
            let code = session.run(.list(settings: session.settings, backup: request.backup, paths: batch, everything: true)) { line in
                if let item = BackupItem(line: line) { found.append(item) }
            }
            guard code == 0 else { throw RestoreStop.ended(code) }
        }
        let paths = Set(found.map { $0.path })
        if let absent = request.items.first(where: { !paths.contains($0) }) { throw RestoreStop.refused("\(absent) isn't in this backup") }
        return found
    }

    /// What a folder on the way is.
    private enum Way { case there, missing, leftAlone }

    private mutating func lookAtThePlace(_ selected: [BackupItem]) {
        var ways: [String: Way] = ["/": .there]
        // The folders between the place and the items. They aren't selected, but a link among them would lead elsewhere.
        for item in items {
            var path = ""
            for part in PathText.parts(PathText.parent(item)) {
                path += "/" + part
                if ways[path] == nil { ways[path] = look(path, kind: .folder, ways: ways) }
            }
        }
        for item in selected {
            guard let relative = PathText.relative(item.path, to: folder) else { continue }
            let way = item.isSocket ? alone(relative, item.kind, .cantBeRestored) : look(relative, kind: item.kind, ways: ways)
            let state: State
            switch way {
            case .there: state = item.kind == .folder ? .folder : .there
            case .missing: state = .missing
            case .leftAlone: state = .leftAlone
            }
            if item.kind == .folder { ways[relative] = way }
            entries.append(Entry(item: item, relative: relative, state: state))
        }
    }

    private mutating func alone(_ relative: String, _ kind: ItemKind, _ why: LeftAlone.Why) -> Way {
        leftAlone.append(LeftAlone(relative: relative, kind: kind, why: why))
        return .leftAlone
    }

    private mutating func look(_ relative: String, kind: ItemKind, ways: [String: Way]) -> Way {
        let above = PathText.parent(relative)
        switch ways[above] {
        case .some(.missing), .some(.leftAlone): return ways[above]!
        case .some(.there): break
        // The backup's listing names a folder before what is in it.
        case nil: return alone(relative, kind, .unreadable)
        }
        // In a new folder nothing is there.
        switch isFinish ? FileLook.at(place + relative) : .missing {
        case .missing: return .missing
        case .unknown: return alone(relative, kind, .unreadable)
        case .there(let look): return look.kind == kind ? .there : alone(relative, kind, .otherKind)
        }
    }

    /// restic's dry run: it has to name what is selected and nothing else.
    private func compare(_ session: ResticSession) throws {
        var outcome = RestoreOutcome()
        for batch in PathText.batches(items) {
            let code = session.run(.restore(settings: session.settings, backup: request.backup, folder: folder, items: batch, target: place,
                                            mode: .dryRun(everyFile: false)), onLine: { outcome.take(RestoreLine($0)) })
            guard code == 0 else { throw RestoreStop.ended(code) }
        }
        if let unknown = outcome.unknown.first { throw RestoreStop.refused("restic printed something this app doesn't know: \(unknown)") }
        var ways: Set<String> = []
        for item in items {
            var above = PathText.parent(item)
            while above != "/" { ways.insert(above); above = PathText.parent(above) }
        }
        var expected: Set<String> = []
        for entry in entries where !entry.item.isSocket {
            expected.insert(entry.relative)
            guard outcome.named[entry.relative] != nil else { throw RestoreStop.refused("restic wouldn't restore \(entry.relative), which is selected") }
        }
        if let other = outcome.named.keys.filter({ !expected.contains($0) && !ways.contains($0) }).min() {
            throw RestoreStop.refused("restic would also restore \(other), which isn't selected")
        }
    }

    /// What stands in the way of finishing a restore: something of another kind than the backup has there, which restic would
    /// delete, or something that can't be looked at.
    var inTheWayOfAFinish: LeftAlone? {
        leftAlone.first { $0.why == .otherKind || $0.why == .unreadable }
    }

    // MARK: - what it says

    /// The path on the Mac.
    func path(_ relative: String) -> String { PathText.join(place, relative) }

    /// The lines of `restore check`.
    func lines() -> [HelperLine] {
        let lines = leftAlone.map { leftAlone in
            var line = HelperLine(.leftAlone, path: path(leftAlone.relative), why: leftAlone.why.rawValue)
            line.kind = leftAlone.kind
            return line
        }
        let leaves = entries.filter { $0.isLeaf }
        var counts = HelperLine(.counts)
        counts.leftAlone = leftAlone.count
        counts.files = leaves.count
        counts.bytes = leaves.reduce(0) { $0 + ($1.item.size ?? 0) }
        return lines + [counts]
    }
}
