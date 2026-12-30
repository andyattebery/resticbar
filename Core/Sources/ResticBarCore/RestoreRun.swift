import Foundation

/// `resticbar-helper restore check` and `restore write`.
///
/// Into a new folder restic restores by itself. Into a folder that exists it never writes: it restores into a folder of its
/// own, what came out is checked there, and `SetAside` moves each thing to its place.
public final class RestoreRun {
    private let request: RestoreRequest
    private let session: ResticSession
    private let locations: Locations
    private let store: StateStore
    private let log: Log
    private let power: PowerSource
    private let keepAwake: KeepAwake
    private let heartbeat: TimeInterval
    private let canMove: (String) -> Bool
    private let clock: () -> Date
    /// How long a start waits for the lock: the menu bar item takes it for an instant to see whether a restore runs.
    static let lockPatience: TimeInterval = 2
    /// Where a test steps in, before the first move and at each step of an exchange.
    var onMoving: (() -> Void)?
    var onStep: ((SetAside.Step) throws -> Void)?
    var flush: ((String) -> Bool)?

    private let lock = NSLock()
    private var phase: HelperLine.Phase?
    private var results: [(result: HelperLine.Result, relative: String, why: String?)] = []
    private var keptAside: [SetAside.KeptAside] = []
    private var leftovers: [String] = []

    init(request: RestoreRequest, session: ResticSession, locations: Locations, clock: @escaping () -> Date = Date.init,
         power: PowerSource = SystemPowerSource(), keepAwake: KeepAwake = SystemKeepAwake(name: "ResticBar restore"),
         heartbeat: TimeInterval = 5, canMove: @escaping (String) -> Bool = SetAside.diskCanMove) {
        self.request = request
        self.session = session
        self.locations = locations
        self.store = StateStore(folder: locations.stateFolder)
        self.log = Log(file: locations.logFile, clock: clock)
        self.power = power
        self.keepAwake = keepAwake
        self.heartbeat = heartbeat
        self.canMove = canMove
        self.clock = clock
    }

    private var library: String { locations.home.appendingPathComponent("Library").path }

    /// Says what a restore would do, and writes nothing.
    func check() -> Int32 {
        do {
            let plan = try RestorePlan.make(request: request, session: session, library: library)
            plan.lines().forEach(session.lines.write)
            return session.cancellation.isCancelled ? Outcome.exitCancelled : 0
        } catch {
            return ended(error)
        }
    }

    /// Says what is in the folder of a restore into a new folder that didn't finish, file by file, as it is on the disk
    /// now: a `result` for each file and link that the restore was to bring, with `why` as `notThere`, `partlyThere` (a
    /// file of another size than the backup's), `wholeSize` (a file of the backup's size) or `there` (a link). It asks
    /// restic for the backup's listing and `lstat` for the folder, and no more: no content is read, so none of it says
    /// that a file is whole. It writes nothing, not a line in the log either, takes no lock, and asks nothing of the
    /// record: the request names the folder.
    func look() -> Int32 {
        do {
            guard request.isFinish else { throw RestoreStop.refused("only the folder of a restore that didn't finish is looked at") }
            let plan = try RestorePlan.make(request: request, session: session, library: library, comparing: false)
            // Every file and link that the restore was to bring. restic can't make a socket, so none is expected.
            let leaves = plan.entries.filter { $0.isLeaf && !$0.item.isSocket }.sorted { $0.relative < $1.relative }
            for entry in leaves {
                let why: String
                if case .missing = entry.state {
                    why = "notThere"
                } else if entry.state == .leftAlone {
                    // Something else stands where it or a folder above it should be: the file itself isn't there.
                    why = "notThere"
                } else if entry.item.kind != .file {
                    why = "there"
                } else {
                    why = FileLook.at(plan.place + entry.relative).look?.size == entry.item.size ? "wholeSize" : "partlyThere"
                }
                var line = HelperLine(.result, path: plan.path(entry.relative), why: why)
                line.result = .unfinished
                line.source = PathText.join(plan.folder, entry.relative)
                line.size = entry.item.kind == .file ? entry.item.size : nil
                session.lines.write(line)
            }
            var end = HelperLine(.end)
            end.unfinished = leaves.count
            session.lines.write(end)
            return session.cancellation.isCancelled ? Outcome.exitCancelled : 0
        } catch RestoreStop.refused(let why) {
            session.lines.write(HelperLine(.refused, why: why))
            return Outcome.exitRefused
        } catch RestoreStop.ended(let code) {
            return code
        } catch {
            session.complain(error.localizedDescription)
            return 1
        }
    }

    func write() -> Int32 {
        do {
            try store.makeFolder()
        } catch {
            return ended(RestoreStop.refused("the app's own folder can't be used: \(error.localizedDescription)"))
        }
        guard let own = FileLock.lock(at: store.restoreLockFile, patience: RestoreRun.lockPatience) else {
            return ended(RestoreStop.refused("another restore is running"))
        }
        defer { own.unlock() }
        // Before anything is asked of restic: a restore that is refused here starts nothing.
        if let why = refusalByTheRecord() { return ended(RestoreStop.refused(why)) }
        if power.isOnMains() { keepAwake.begin() }
        defer { keepAwake.end() }
        say(.preparing)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "heartbeat"))
        timer.schedule(deadline: .now() + heartbeat, repeating: heartbeat)
        // Nothing else is printed while restic waits for a lock. This is what notices then that nobody reads any more.
        timer.setEventHandler { [weak self] in self?.sayAgain() }
        timer.resume()
        defer { timer.cancel() }
        var code: Int32
        do {
            clearLeftovers()
            let plan = try RestorePlan.make(request: request, session: session, library: library)
            code = request.isFinish ? try finish(plan) : request.new ? try intoANewFolder(plan) : try intoAFolderThatExists(plan)
            code = report(plan, code: code)
        } catch {
            code = ended(error)
        }
        return code
    }

    private func ended(_ error: Error) -> Int32 {
        sayWhatIsLeft()
        switch error as? RestoreStop {
        case .ended(let code): return code
        case .refused(let why):
            session.lines.write(HelperLine(.refused, why: why))
            log.write(set: nil, "restore refused: \(why)")
            return Outcome.exitRefused
        case nil:
            session.complain(error.localizedDescription)
            return 1
        }
    }

    // MARK: - restic's part

    /// What restic made of these files, and which of them can't be trusted, with why.
    private struct Restored {
        var code: Int32
        /// restic went through all of it, and nobody stopped it.
        var isWhole: Bool
        var bad: [String: String]
        /// What restic itself said went wrong with a file, also when it didn't reach its end.
        var errors: [String: String] = [:]
        /// After a stop: the files whose content restic had written by then, by what it said and by their size on the disk.
        var written: Set<String> = []
        /// After a stop: restic had ended by itself, so dates and permissions are set, and only the check was cut short.
        var datesAreSet = false
    }

    /// The files that restic named before it was stopped, and that are there in the backup's size. restic names a file
    /// once its content is written; its date and permissions come in a pass of their own at restic's end.
    private func written(_ named: [String: RestoreLine.Action], _ expected: [RestorePlan.Entry], in target: String) -> Set<String> {
        var found: Set<String> = []
        // Two of the backup's names that the disk can't tell apart are one file there: neither counts.
        var byInode: [UInt64: String] = [:]
        for entry in expected {
            guard named[entry.relative] != nil, let look = FileLook.at(target + entry.relative).look, look.kind == entry.item.kind else { continue }
            guard entry.item.kind != .file || look.size == entry.item.size else { continue }
            if look.links == 1, let other = byInode.updateValue(entry.relative, forKey: look.inode), other != entry.relative {
                found.remove(other)
                continue
            }
            found.insert(entry.relative)
        }
        return found
    }

    /// Has restic restore the items into a folder that is new or empty, and looks at what came out. `expected` are the files
    /// and links that have to be there then. With `finishing` the folder holds what an earlier run left, and restic writes
    /// over it: a file that it finds whole it calls unchanged, and one that it writes again updated.
    private func restore(_ items: [String], from plan: RestorePlan, into target: String, expected: [RestorePlan.Entry], finishing: Bool = false) -> Restored {
        let total = expected.reduce(0) { $0 + ($1.item.size ?? 0) }
        let leaves = Dictionary(expected.map { ($0.relative, $0.item.size ?? 0) }, uniquingKeysWith: { one, _ in one })
        var outcome = RestoreOutcome()
        var files = 0, doneBefore = 0
        say(.waiting)
        let batches = PathText.batches(items)
        for (index, batch) in batches.enumerated() {
            // The start before has given the folders the backup's permissions. This one gives them again to those it uses.
            if index > 0 { open(batch, in: target) }
            var part = RestoreOutcome()
            part.code = session.run(.restore(settings: session.settings, backup: request.backup, folder: plan.folder, items: batch, target: target,
                                             mode: finishing ? .finish : .write), onLine: { text in
                let line = RestoreLine(text)
                part.take(line)
                switch line {
                case .status(let bytes, _, _, _):
                    self.say(.restoring)
                    var progress = HelperLine(.progress)
                    progress.files = files
                    progress.totalFiles = leaves.count
                    progress.bytes = min(doneBefore + bytes, total)
                    progress.totalBytes = total
                    self.session.lines.write(progress)
                case .named(_, let item):
                    self.say(.restoring)
                    if leaves[item] != nil { files += 1 }
                case .summary: self.say(.checking)
                default: break
                }
            }, onError: { part.takeError(RestoreLine($0)) })
            outcome.named.merge(part.named) { one, _ in one }
            outcome.errors.merge(part.errors) { one, _ in one }
            doneBefore += part.named.keys.reduce(0) { $0 + (leaves[$1] ?? 0) }
            outcome.code = max(outcome.code, part.code)
            outcome.hasSummary = part.hasSummary
            guard part.hasSummary, !session.cancellation.isCancelled else {
                return Restored(code: session.cancellation.isCancelled ? Outcome.exitCancelled : part.code == 0 ? 1 : part.code, isWhole: false, bad: [:],
                                errors: errors(outcome, expected, in: target), written: written(outcome.named, expected, in: target), datesAreSet: part.hasSummary && index == batches.count - 1)
            }
        }
        // After an error restic ends without its check. So the files are compared with the backup by a run that writes nothing.
        var compared: [String: RestoreLine.Action]?
        if outcome.code != 0 {
            say(.checking)
            var second = RestoreOutcome()
            for batch in PathText.batches(items) {
                _ = session.run(.restore(settings: session.settings, backup: request.backup, folder: plan.folder, items: batch, target: target,
                                         mode: .dryRun(everyFile: true)), onLine: { second.take(RestoreLine($0)) })
            }
            compared = second.named
        }
        var bad: [String: String] = [:]
        for entry in expected {
            let look = FileLook.at(target + entry.relative).look
            if let message = outcome.error(of: entry.relative, target: target) {
                bad[entry.relative] = message
            } else if finishing ? outcome.named[entry.relative] == nil : outcome.named[entry.relative] != .restored {
                bad[entry.relative] = "not restored"
            } else if look?.kind != entry.item.kind || (entry.item.kind == .file && look?.size != entry.item.size) {
                bad[entry.relative] = "doesn't match backup"
            } else if let compared, entry.item.kind == .file, compared[entry.relative] != .unchanged {
                bad[entry.relative] = "not verified"
            }
        }
        // Two files of the backup whose names this disk can't tell apart: there is one file, and nobody knows which. The disk's own
        // rule for that isn't known here, so it is told by the file, which has one name and answers to two.
        var byInode: [UInt64: String] = [:]
        for entry in expected {
            guard let look = FileLook.at(target + entry.relative).look, look.links == 1, let other = byInode.updateValue(entry.relative, forKey: look.inode) else { continue }
            for relative in [entry.relative, other] { bad[relative] = "name conflict" }
        }
        let stopped = session.cancellation.isCancelled
        return Restored(code: stopped ? Outcome.exitCancelled : outcome.code, isWhole: !stopped, bad: bad, errors: errors(outcome, expected, in: target),
                        written: stopped ? written(outcome.named, expected, in: target) : [], datesAreSet: stopped)
    }

    private func errors(_ outcome: RestoreOutcome, _ expected: [RestorePlan.Entry], in target: String) -> [String: String] {
        var found: [String: String] = [:]
        for entry in expected {
            if let message = outcome.error(of: entry.relative, target: target) { found[entry.relative] = message }
        }
        return found
    }

    private func open(_ items: [String], in target: String) {
        for folder in Set(items.map(PathText.parent)) {
            var path = ""
            for part in PathText.parts(folder) {
                path += "/" + part
                guard let look = FileLook.at(target + path).look, look.kind == .folder else { break }
                if look.mode & 0o300 != 0o300 { chmod(target + path, look.mode | 0o700) }
            }
        }
    }

    private func intoANewFolder(_ plan: RestorePlan) throws -> Int32 {
        let parent = PathText.parent(plan.place)
        // The folder above it too, such as ~/Restored the first time, and no further: a path that is mistyped makes no folders.
        mkdir(parent, 0o755)
        // Made here, and not by restic: restic would also write into one that has appeared meanwhile.
        guard mkdir(plan.place, 0o700) == 0 else {
            throw RestoreStop.refused("\(plan.place) couldn't be made: \(String(cString: strerror(errno)))")
        }
        let expected = plan.entries.filter { $0.isLeaf && $0.state != .leftAlone }
        // From here on a file in the folder can be half written. The record says so until the restore has finished, and it is
        // on the disk before restic is started.
        let record = FileLook.at(plan.place).look.flatMap { made in
            made.kind == .folder ? RestoreRecord(backup: request.backup, items: request.items, place: plan.place, started: clock(), files: expected.count,
                                                 bytes: expected.reduce(0) { $0 + ($1.item.size ?? 0) }, device: made.device, inode: made.inode) : nil
        }
        guard let record, record.save(store: store) else {
            RestoreRecord.remove(store: store)
            rmdir(plan.place)
            throw RestoreStop.refused("the record of this restore couldn't be written, so nothing was restored")
        }
        var restored = restore(plan.items, from: plan, into: plan.place, expected: expected)
        // restic can have waited for hours for a lock, with the empty folder standing there. If it isn't the folder that
        // was made any more, nobody knows where restic wrote: nothing counts as restored, nothing is removed by its name,
        // and the record stays.
        guard record.folderIsItsOwn else {
            // Nothing began, as with a repository that stayed locked: the exit code says it all.
            if !restored.isWhole, [10, 11, 12].contains(restored.code) { throw RestoreStop.ended(restored.code) }
            if restored.isWhole {
                let why = "folder was replaced"
                restored = Restored(code: restored.code == 0 ? 1 : restored.code, isWhole: true, bad: Dictionary(expected.map { ($0.relative, why) }, uniquingKeysWith: { one, _ in one }))
            }
            return settle(restored, expected)
        }
        // Only a folder that is still empty can be removed this way: restic never wrote.
        if !restored.isWhole, rmdir(plan.place) == 0 {
            RestoreRecord.remove(store: store)
            throw RestoreStop.ended(restored.code)
        }
        return settle(restored, expected)
    }

    /// The results of a restore into a new folder, the first run or the one that finishes it. The record goes only when all
    /// of it is there: restic ended well by itself, and no file failed.
    private func settle(_ restored: Restored, _ expected: [RestorePlan.Entry], finishing: Bool = false) -> Int32 {
        for entry in expected {
            if !restored.isWhole, let message = restored.errors[entry.relative] {
                // restic said what went wrong with it before it was stopped or ended: that stands, whatever is on the disk.
                add(.failed, entry.relative, message)
            } else if !restored.isWhole {
                // What a restic that didn't reach its end leaves is said file by file, as far as it is known without reading
                // them all. A finish knows nothing of a file that it didn't get to: the run before it may have written it.
                let why = restored.written.contains(entry.relative) ? (restored.datesAreSet ? "unchecked" : "written") : finishing ? "notReached" : "notWritten"
                // Stopped by the owner, it is unfinished. A restic that ended by itself without its summary failed.
                add(restored.code == Outcome.exitCancelled ? .unfinished : .failed, entry.relative, why)
            } else {
                add(restored.bad[entry.relative] == nil ? .restored : .failed, entry.relative, restored.bad[entry.relative])
            }
        }
        if restored.isWhole, restored.code == 0, restored.bad.isEmpty { RestoreRecord.remove(store: store) }
        return restored.code
    }

    // MARK: - a restore into a new folder that didn't finish

    /// Why this restore can't start, by the record of one into a new folder, or nil.
    private func refusalByTheRecord() -> String? {
        // One look, for all that follows.
        let found = RestoreRecord.find(store: store)
        var record: RestoreRecord?
        if case .record(let read) = found { record = read }
        if request.isFinish {
            guard let record, record.isOf(request) else { return "no restore into \(request.place) is unfinished" }
            guard record.folderIsItsOwn else { return "\(request.place) isn't the folder that the restore made" }
            return nil
        }
        guard request.new else { return nil }
        guard let record else {
            // A file that is there and is no record is of a restore that nobody can name any more. It is kept under another
            // name before this restore writes its own, and never written over: if that can't be done, nothing is restored.
            if found == .unopened { return "the record of an earlier restore couldn't be opened" }
            if found == .damaged, RestoreRecord.putAsideIfUnreadable(store: store, clock: clock) == nil {
                return "the record of an earlier restore can't be read, and couldn't be put aside"
            }
            return nil
        }
        // A record without its folder is of nothing.
        if record.folderIsGone {
            RestoreRecord.remove(store: store)
            return nil
        }
        return "an earlier restore, into \(record.place), didn't finish"
    }

    /// Restores the whole selection again over the folder of a restore that didn't finish.
    private func finish(_ plan: RestorePlan) throws -> Int32 {
        if let inTheWay = plan.inTheWayOfAFinish {
            throw RestoreStop.refused("\(plan.path(inTheWay.relative)) isn't what the backup has there, and finishing would remove it")
        }
        guard let record = RestoreRecord.read(store: store), record.isOf(request), record.folderIsItsOwn else {
            throw RestoreStop.refused("\(request.place) isn't the folder that the restore made")
        }
        let expected = plan.entries.filter { $0.isLeaf && $0.state != .leftAlone }
        var restored = restore(plan.items, from: plan, into: plan.place, expected: expected, finishing: true)
        // Nothing began, as with a repository that is locked: the exit code says it all.
        if !restored.isWhole, [10, 11, 12].contains(restored.code) { throw RestoreStop.ended(restored.code) }
        // Right after restic: if the folder was exchanged meanwhile, nobody knows where it wrote.
        if !record.folderIsItsOwn {
            let why = "folder was replaced"
            restored = Restored(code: restored.code == 0 ? 1 : restored.code, isWhole: true, bad: Dictionary(expected.map { ($0.relative, why) }, uniquingKeysWith: { one, _ in one }))
        }
        return settle(restored, expected, finishing: true)
    }

    // MARK: - into a folder that exists

    private func intoAFolderThatExists(_ plan: RestorePlan) throws -> Int32 {
        var replacements: [String: SetAside.Replacement] = [:]
        let expected: [RestorePlan.Entry], items: [String]
        if request.replace != nil {
            replacements = try mayBeReplaced(plan)
            expected = plan.entries.filter { replacements[$0.relative] != nil }
            items = expected.map { $0.relative }
        } else {
            expected = plan.entries.filter { if case .missing = $0.state { return $0.isLeaf } else { return false } }
            items = plan.tops.flatMap { top in
                // A folder on the way to an item is missing itself, and other things in it aren't selected.
                plan.items.contains { PathText.isWithin(top, $0) } ? [top] : plan.items.filter { PathText.isWithin($0, top) }
            }
        }
        guard !items.isEmpty else { return 0 }
        let aside: SetAside
        do {
            aside = try SetAside(place: plan.place, store: store, canMove: canMove)
        } catch SetAside.Trouble.diskCannotMove {
            throw RestoreStop.refused("the disk of \(request.place) can't move a file without overwriting, so only a new folder can be restored to")
        } catch {
            throw RestoreStop.refused("no folder could be made to set files aside: \(error)")
        }
        aside.onStep = onStep
        if let flush { aside.flush = flush }
        defer { keptAside += aside.clearUp() }

        let restored = restore(items, from: plan, into: aside.folder, expected: expected)
        guard restored.isWhole else {
            for entry in expected { add(restored.code == Outcome.exitCancelled ? .unfinished : .failed, entry.relative, "interrupted") }
            // Nothing began, as with a repository that stayed locked: the exit code says it all.
            if [10, 11, 12].contains(restored.code) {
                results = []
                throw RestoreStop.ended(restored.code)
            }
            return restored.code
        }
        for (relative, why) in restored.bad {
            add(.failed, relative, why)
            aside.remove(relative)
        }
        guard aside.settle() else {
            for entry in expected where restored.bad[entry.relative] == nil { add(.failed, entry.relative, "can't write to disk") }
            return 1
        }
        say(.moving)
        onMoving?()
        if request.replace != nil {
            let code = exchange(replacements.filter { restored.bad[$0.key] == nil }, aside)
            if code != 0 { return code }
        } else {
            let good = expected.filter { restored.bad[$0.relative] == nil }
            move(plan.tops, good, aside)
        }
        return session.cancellation.isCancelled ? Outcome.exitCancelled : restored.code
    }

    private func move(_ tops: [String], _ files: [RestorePlan.Entry], _ aside: SetAside) {
        let below = Dictionary(grouping: files) { entry -> String in
            if case .missing(let top) = entry.state { return top }
            return ""
        }
        for top in tops {
            let files = below[top] ?? []
            guard !session.cancellation.isCancelled else {
                files.forEach { add(.unfinished, $0.relative, nil) }
                continue
            }
            // A file that failed has been taken out already.
            if files.isEmpty, aside.look(at: top) == nil { continue }
            let moved = aside.moveMissing(top)
            for file in files { add(moved, as: .restored, file.relative) }
            // A folder without a file in it is worth a word only when it isn't there.
            if files.isEmpty, moved != .moved { add(moved, as: .restored, top) }
        }
    }

    private func exchange(_ replacements: [String: SetAside.Replacement], _ aside: SetAside) -> Int32 {
        var ordered = replacements.values.sorted { $0.item < $1.item }
        // Once more: restic can have waited for hours, for a cleanup that removed that very backup.
        let held: [String: BackupItem]
        do {
            held = try look(in: request.before ?? "", for: ordered.map { $0.path })
        } catch {
            let isStopped = session.cancellation.isCancelled
            ordered.forEach { add(isStopped ? .unfinished : .failed, $0.item, isStopped ? nil : "can't read backup") }
            if case .ended(let code)? = error as? RestoreStop { return code }
            return 1
        }
        ordered = ordered.filter { file in
            let isHeld = held[file.path].map { RestoreRun.holds($0, file) } == true
            if !isHeld { add(.leftAlone, file.item, "notInTheBackupBefore") }
            return isHeld
        }
        guard aside.note(ordered, before: request.before ?? "") else {
            ordered.forEach { add(.failed, $0.item, "can't write to disk") }
            return 1
        }
        for replacement in ordered {
            guard !session.cancellation.isCancelled else {
                add(.unfinished, replacement.item, nil)
                continue
            }
            do {
                add(try aside.replace(replacement.item), as: .replaced, replacement.item)
            } catch {
                add(.failed, replacement.item, "\(error)")
            }
        }
        return 0
    }

    /// The files that were asked for and that the backup `before` holds as they are on the Mac now. The others are left alone.
    private func mayBeReplaced(_ plan: RestorePlan) throws -> [String: SetAside.Replacement] {
        let entries = Dictionary(plan.entries.map { ($0.relative, $0) }, uniquingKeysWith: { one, _ in one })
        guard let place = OpenFolder(path: plan.place) else { throw RestoreStop.refused("\(request.place) can't be opened") }
        var candidates: [SetAside.Replacement] = []
        // The folder of the file before: many files share one, and reading it anew for each would take long.
        var last: (path: String, folder: OpenFolder, truePath: String, names: [String])?
        for path in request.replace ?? [] {
            guard let relative = PathText.relative(path, to: request.place) ?? PathText.relative(path, to: plan.place),
                  let entry = entries[relative], entry.item.kind == .file else {
                throw RestoreStop.refused("\(path) isn't a file of what is selected")
            }
            switch entry.state {
            case .missing:
                add(.leftAlone, relative, "gone")
                continue
            case .unchanged:
                add(.leftAlone, relative, "unchanged")
                continue
            case .leftAlone, .folder:
                add(.leftAlone, relative, RestorePlan.LeftAlone.Why.otherKind.rawValue)
                continue
            case .different: break
            }
            let name = PathText.name(relative)
            let above = PathText.parent(relative)
            if last?.path != above {
                last = place.below(above).flatMap { folder in
                    guard let truePath = folder.truePath, let names = folder.names else { return nil }
                    return (above, folder, truePath, names)
                }
            }
            guard let (_, folder, truePath, names) = last, let look = FileLook.at(name, in: folder.descriptor).look, look.kind == .file,
                  let trueName = folder.trueName(of: name, inode: look.inode, names: names) else {
                add(.leftAlone, relative, "changedMeanwhile")
                continue
            }
            guard !look.isLocked else {
                add(.leftAlone, relative, "locked")
                continue
            }
            candidates.append(SetAside.Replacement(item: relative, path: PathText.join(truePath, trueName), size: look.size, modified: look.modified,
                                                   changed: look.changed, inode: look.inode))
        }
        guard !candidates.isEmpty, let before = request.before else { return [:] }
        let held = try look(in: before, for: candidates.map { $0.path })
        var found: [String: SetAside.Replacement] = [:]
        for candidate in candidates {
            if let item = held[candidate.path], RestoreRun.holds(item, candidate), item.changed.flatMap(FileTime.init) == candidate.changed {
                found[candidate.item] = candidate
            } else {
                add(.leftAlone, candidate.item, "notInTheBackupBefore")
            }
        }
        return found
    }

    /// These files, as a backup has them.
    private func look(in backup: String, for paths: [String]) throws -> [String: BackupItem] {
        var found: [String: BackupItem] = [:]
        for batch in PathText.batches(paths) {
            let code = session.run(.list(settings: session.settings, backup: backup, paths: batch)) { line in
                if let item = BackupItem(line: line) { found[item.path] = item }
            }
            guard code == 0 else { throw RestoreStop.ended(code) }
        }
        return found
    }

    private static func holds(_ item: BackupItem, _ file: SetAside.Replacement) -> Bool {
        item.kind == .file && item.path.utf8.elementsEqual(file.path.utf8) && item.size == file.size && item.modified.flatMap(FileTime.init) == file.modified
    }

    /// What a helper that was killed has left.
    private func clearLeftovers() {
        var place: String?
        if !request.new, let real = realpath(request.place, nil) {
            place = String(cString: real)
            free(real)
        }
        let left = SetAside.clearLeftovers(store: store, place: place) { file, before in
            guard let item = try? self.look(in: before, for: [file.path])[file.path] else { return false }
            return RestoreRun.holds(item, file)
        }
        keptAside += left.keptAside
        leftovers += left.unknown
    }

    // MARK: - what it says

    private func say(_ next: HelperLine.Phase) {
        lock.lock()
        let isNew = phase != next
        phase = next
        lock.unlock()
        if isNew { sayAgain() }
    }

    private func sayAgain() {
        lock.lock()
        var line = HelperLine(.phase)
        line.phase = phase
        lock.unlock()
        session.lines.write(line)
    }

    private func add(_ result: HelperLine.Result, _ relative: String, _ why: String?) {
        results.append((result, relative, why))
    }

    private func add(_ moved: SetAside.Moved, as good: HelperLine.Result, _ relative: String) {
        switch moved {
        case .moved: add(good, relative, nil)
        case .appeared: add(.leftAlone, relative, "appeared")
        case .changedMeanwhile: add(.leftAlone, relative, "changedMeanwhile")
        case .failed(let why): add(.failed, relative, why)
        }
    }

    private func sayWhatIsLeft() {
        for file in keptAside {
            var line = HelperLine(.keptAside, path: file.path)
            line.now = file.now
            session.lines.write(line)
            log.write(set: nil, "restore: a version of \(file.path) was kept: \(file.now)")
        }
        for path in leftovers { session.lines.write(HelperLine(.leftover, path: path)) }
        keptAside = []
        leftovers = []
    }

    private func report(_ plan: RestorePlan, code: Int32) -> Int32 {
        if request.replace == nil {
            for leftAlone in plan.leftAlone { add(.leftAlone, leftAlone.relative, leftAlone.why.rawValue) }
        }
        sayWhatIsLeft()
        // Only a file has a size in the backup's listing.
        let sizes = Dictionary(plan.entries.map { ($0.relative, $0.item.size) }, uniquingKeysWith: { one, _ in one })
        var counts: [HelperLine.Result: Int] = [:]
        for kind in [HelperLine.Result.failed, .unfinished, .leftAlone, .replaced, .restored] {
            let own = results.filter { $0.result == kind }.sorted { $0.relative < $1.relative }
            counts[kind] = own.count
            for result in own {
                var line = HelperLine(.result, path: plan.path(result.relative), why: result.why)
                line.result = kind
                line.source = PathText.join(plan.folder, result.relative)
                line.size = sizes[result.relative] ?? nil
                session.lines.write(line)
            }
        }
        var end = HelperLine(.end)
        end.failed = counts[.failed]
        end.unfinished = counts[.unfinished]
        end.leftAlone = counts[.leftAlone]
        end.replaced = counts[.replaced]
        end.restored = counts[.restored]
        session.lines.write(end)
        let final = code == 0 && counts[.failed]! > 0 ? 1 : code
        log.write(set: nil, "restore from \(request.backup.prefix(8)) of \(request.items.joined(separator: ", ")) to \(request.place): "
            + "\(counts[.restored]!) restored, \(counts[.replaced]!) replaced, \(counts[.leftAlone]!) left alone, \(counts[.failed]!) failed, "
            + "\(counts[.unfinished]!) unfinished, exit code \(final)")
        return final
    }
}
