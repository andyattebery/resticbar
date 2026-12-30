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
        /// `top` is the topmost thing that is missing on the way, or the item itself.
        case missing(top: String)
        case unchanged
        case different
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
        enum Why: String { case otherKind, link, unreadable, cantBeRestored }

        var relative: String
        /// What the backup has.
        var kind: ItemKind
        var why: Why
        /// How many files and links of the backup are below it.
        var below = 0
    }

    let request: RestoreRequest
    /// The folder in the backup that the place stands for.
    let folder: String
    /// The place by the way that leads there without links.
    let place: String
    /// The items, below the folder.
    let items: [String]
    private(set) var entries: [Entry] = []
    /// What is missing with everything below it, topmost only, in the backup's order.
    private(set) var tops: [String] = []
    private(set) var leftAlone: [LeftAlone] = []

    /// A restore into a new folder is being finished: the folder is there, with what the first run left in it.
    private let isFinish: Bool

    /// What was found in the folders that both have, for telling what only the Mac has.
    private var seen: [String: Set<String>] = [:]
    private var inodes: Set<UInt64> = []

    // MARK: - making it

    /// `comparing`: restic also compares what is there with the backup, which reads every file whose size or date isn't the
    /// backup's. Without it the plan knows only what `lstat` says: what is there, and of what kind.
    static func make(request: RestoreRequest, session: ResticSession, library: String, comparing: Bool = true) throws -> RestorePlan {
        var plan = try RestorePlan(request: request, library: library)
        let selected = try plan.selected(session)
        plan.lookAtThePlace(selected)
        guard comparing else { return plan }
        try plan.compare(session)
        try plan.compareLinks(session)
        return plan
    }

    private init(request: RestoreRequest, library: String) throws {
        self.request = request
        folder = request.folder
        let base = folder
        items = request.items.compactMap { PathText.relative($0, to: base) }
        isFinish = request.isFinish
        if request.new {
            if isFinish {
                // By `lstat`: a link of that name isn't the folder that the restore made.
                guard FileLook.at(request.place).look?.kind == .folder else { throw RestoreStop.refused("\(request.place) isn't a folder") }
            } else {
                guard FileLook.at(request.place) == .missing else { throw RestoreStop.refused("\(request.place) is there already") }
            }
            place = request.place
            guard !LibraryRule.forbids(place, library: library) else { throw RestoreStop.refused("nothing is restored into ~/Library") }
        } else {
            guard let real = realpath(request.place, nil) else { throw RestoreStop.refused("\(request.place) isn't there") }
            place = String(cString: real)
            free(real)
            guard FileLook.at(place).look?.kind == .folder else { throw RestoreStop.refused("\(request.place) isn't a folder") }
            let target = place
            guard !items.contains(where: { LibraryRule.forbids(PathText.join(target, $0), library: library) }) else {
                throw RestoreStop.refused("nothing is restored in place in ~/Library, or over a folder that holds it")
            }
        }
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
    private enum Way { case there, missing(top: String), leftAlone(index: Int) }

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
            var state: State
            switch item.isSocket ? alone(relative, item.kind, .cantBeRestored) : look(relative, kind: item.kind, ways: ways) {
            case .there: state = item.kind == .folder ? .folder : .different
            case .missing(let top): state = .missing(top: top)
            case .leftAlone(let index):
                state = .leftAlone
                if leftAlone[index].relative != relative, item.kind != .folder { leftAlone[index].below += 1 }
                if item.kind == .folder { ways[relative] = .leftAlone(index: index) }
            }
            if item.kind == .folder {
                if state == .folder { ways[relative] = .there }
                if case .missing(let top) = state { ways[relative] = .missing(top: top) }
            }
            entries.append(Entry(item: item, relative: relative, state: state))
        }
    }

    private mutating func alone(_ relative: String, _ kind: ItemKind, _ why: LeftAlone.Why) -> Way {
        leftAlone.append(LeftAlone(relative: relative, kind: kind, why: why))
        return .leftAlone(index: leftAlone.count - 1)
    }

    private mutating func look(_ relative: String, kind: ItemKind, ways: [String: Way]) -> Way {
        let above = PathText.parent(relative)
        switch ways[above] {
        case .some(.missing), .some(.leftAlone): return ways[above]!
        case .some(.there): break
        // The backup's listing names a folder before what is in it.
        case nil: return alone(relative, kind, .unreadable)
        }
        switch request.new && !isFinish ? .missing : FileLook.at(place + relative) {
        case .missing:
            tops.append(relative)
            return .missing(top: relative)
        case .unknown:
            return alone(relative, kind, .unreadable)
        case .there(let look):
            seen[above, default: []].insert(PathText.folded(PathText.name(relative)))
            inodes.insert(look.inode)
            return look.kind == kind ? .there : alone(relative, kind, .otherKind)
        }
    }

    /// restic's dry run: it has to name what is selected and nothing else, and says which files differ by their content.
    private mutating func compare(_ session: ResticSession) throws {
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
        for index in entries.indices where !entries[index].item.isSocket {
            let relative = entries[index].relative
            expected.insert(relative)
            guard let action = outcome.named[relative] else { throw RestoreStop.refused("restic wouldn't restore \(relative), which is selected") }
            guard entries[index].state == .different, entries[index].item.kind == .file else { continue }
            entries[index].state = isSame(entries[index], by: action) ? .unchanged : .different
        }
        if let other = outcome.named.keys.filter({ !expected.contains($0) && !ways.contains($0) }).min() {
            throw RestoreStop.refused("restic would also restore \(other), which isn't selected")
        }
    }

    private func isSame(_ entry: Entry, by action: RestoreLine.Action) -> Bool {
        switch action {
        case .unchanged: return true
        case .updated: return false
        case .restored:
            // It is there, and restic didn't compare it: a second name of a file, or one that can't be read.
            guard let look = FileLook.at(place + entry.relative).look, let modified = entry.item.modified.flatMap(FileTime.init) else { return false }
            return look.size == entry.item.size && look.modified == modified
        }
    }

    /// A link has nothing but where it points, and restic says that only when it is asked for it by name.
    private mutating func compareLinks(_ session: ResticSession) throws {
        let there = entries.indices.filter { entries[$0].state == .different && entries[$0].item.kind != .file }
        let links = there.filter { entries[$0].item.kind == .link }
        var targets: [String: String] = [:]
        for batch in PathText.batches(links.map { entries[$0].item.path }) {
            var splitter = MatchSplitter()
            let code = session.run(.find(settings: session.settings, paths: batch, backups: [request.backup]), onBytes: { bytes in
                splitter.feed(bytes) { part in
                    guard case .match(let data) = part, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let item = BackupItem(json: json) else { return }
                    targets[item.path] = item.linkTarget
                }
            })
            guard code == 0 else { throw RestoreStop.ended(code) }
        }
        for index in there {
            let entry = entries[index]
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
            let length = readlink(place + entry.relative, &buffer, Int(MAXPATHLEN))
            if entry.item.kind == .link, length > 0, let target = targets[entry.item.path],
               target.utf8.elementsEqual(buffer[..<length].map { UInt8(bitPattern: $0) }) {
                entries[index].state = .unchanged
            } else if isFinish {
                // In the restore's own folder restic makes it again as the backup has it.
                entries[index].state = .different
            } else {
                entries[index].state = .leftAlone
                leftAlone.append(LeftAlone(relative: entry.relative, kind: entry.item.kind, why: entry.item.kind == .link ? .link : .otherKind))
            }
        }
    }

    /// What stands in the way of finishing a restore: something of another kind than the backup has there, which restic would
    /// delete, or something that can't be looked at.
    var inTheWayOfAFinish: LeftAlone? {
        leftAlone.first { $0.why == .otherKind || $0.why == .unreadable }
    }

    // MARK: - what it says

    /// The path on the Mac, spelled as it was asked for.
    func path(_ relative: String) -> String { PathText.join(request.place, relative) }

    /// The files and links that are in the Mac's folders and not in the backup's.
    func kept() -> [String] {
        var found: [String] = []
        func walk(_ relative: String, isShared: Bool) {
            guard let folder = OpenFolder(path: place + relative), let names = folder.names else { return }
            for name in names.sorted() {
                guard let look = FileLook.at(name, in: folder.descriptor).look else { continue }
                if isShared, inodes.contains(look.inode), seen[relative]?.contains(PathText.folded(name)) == true { continue }
                if look.kind == .folder { walk(relative + "/" + name, isShared: false) } else { found.append(relative + "/" + name) }
            }
        }
        for entry in entries where entry.state == .folder { walk(entry.relative, isShared: true) }
        return found
    }

    /// The lines of `restore check`.
    func lines() -> [HelperLine] {
        var lines = entries.filter { $0.isLeaf && $0.state == .different }.map { HelperLine(.different, item: $0.item, path: path($0.relative)) }
        for index in lines.indices { lines[index].kind = nil }
        let kept = kept()
        lines += kept.map { HelperLine(.kept, path: path($0)) }
        lines += leftAlone.map { leftAlone in
            var line = HelperLine(.leftAlone, path: path(leftAlone.relative), why: leftAlone.why.rawValue)
            line.kind = leftAlone.kind
            line.below = leftAlone.below
            return line
        }
        let leaves = entries.filter { $0.isLeaf }
        var counts = HelperLine(.counts)
        counts.missing = leaves.filter { if case .missing = $0.state { return true } else { return false } }.count
        counts.unchanged = leaves.filter { $0.state == .unchanged }.count
        counts.different = leaves.filter { $0.state == .different }.count
        counts.kept = kept.count
        counts.leftAlone = leftAlone.count
        counts.files = leaves.count
        counts.bytes = leaves.reduce(0) { $0 + ($1.item.size ?? 0) }
        return lines + [counts]
    }
}
