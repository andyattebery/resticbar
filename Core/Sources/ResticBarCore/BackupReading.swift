import Foundation

/// What every command that reads a backup or restores needs: restic with the repository's address and password, one stop for
/// all it starts, and where its words go.
public struct ResticSession {
    let settings: Settings
    let access: RepositoryAccess
    /// The helper's own environment, unless a test gives another.
    let environment: [String: String]?
    let cancellation: Cancellation
    let lines: LineWriter
    /// Gets restic's own words, and why a command couldn't do its work.
    let complain: (String) -> Void

    /// Runs restic to its end and returns its exit code, or 130 when the command was cancelled.
    /// `onError` gets each line of restic's stderr as well: a restore's errors are there.
    func run(_ command: ResticCommand, onLine: @escaping (String) -> Void, onError: @escaping (String) -> Void = { _ in }) -> Int32 {
        finish(command) {
            $0.run(onStdout: onLine, onStderr: { line in
                onError(line)
                complain(ResticOutput.readable(line: line))
            })
        }
    }

    /// The process for a command, for whoever has to end it early.
    func process(_ command: ResticCommand) -> ChildProcess {
        var environment = ResticCommand.environment(base: environment ?? ProcessInfo.processInfo.environment)
        // restic refuses a host beside a backup's identifier, and in a terminal one can be set.
        environment["RESTIC_HOST"] = nil
        return ChildProcess(command: command, access: access, environment: environment)
    }

    func finish(_ command: ResticCommand, _ start: (ChildProcess) -> ChildProcess.End) -> Int32 {
        code(cancellation.run(process(command), start))
    }

    func code(_ end: ChildProcess.End) -> Int32 {
        if cancellation.isCancelled { return Outcome.exitCancelled }
        switch end {
        case .exit(let code): return code
        case .signal(let signal):
            complain("restic was terminated by signal \(signal)")
            return 1
        case .notStarted(let why):
            complain("restic could not be started: \(why)")
            return 1
        }
    }
}

/// The helper's commands that read a backup and write nothing. Each returns what the helper exits with.
public struct BackupReading {
    /// A search for "a" would find most of what there is.
    static let mostHits = 5000

    let session: ResticSession
    private var settings: Settings { session.settings }

    // MARK: - list

    /// The asked paths, and what is directly in those that are folders.
    func list(backup: String, paths: [String]) -> Int32 {
        var absent = Set(paths)
        let code = items(backup: backup, paths: paths) { item in
            absent.remove(item.path)
            session.lines.write(HelperLine(.item, item: item))
        }
        guard code == 0 else { return code }
        // restic says nothing about a path that isn't there. The root has no entry of its own.
        for path in paths where path != "/" && absent.contains(path) { session.lines.write(HelperLine(.absent, path: path)) }
        return 0
    }

    /// Lists the paths in as many starts as their names take, and hands on each asked path and each thing directly in one.
    private func items(backup: String, paths: [String], _ found: @escaping (BackupItem) -> Void) -> Int32 {
        for batch in PathText.batches(paths) {
            let asked = Set(batch)
            let code = session.run(.list(settings: settings, backup: backup, paths: batch)) { line in
                // With two folders asked for, one inside the other, restic also prints what is deeper.
                guard let item = BackupItem(line: line), asked.contains(item.path) || asked.contains(PathText.parent(item.path)) else { return }
                found(item)
            }
            guard code == 0 else { return code }
        }
        return 0
    }

    // MARK: - search

    /// What a search of one backup came to.
    private enum Searched {
        /// It was read, and its restic took this much memory.
        case read(peak: Int)
        case gone
        /// What the helper exits with.
        case failed(Int32)
    }

    /// The first backup alone. The memory that its restic took says, through `width`, how many of the others run at once.
    /// The lines of those come as they are found, mixed, and each names its backup.
    func search(text: String, backups: [String], width: (Int) -> Int = SearchWidth.of) -> Int32 {
        var rest = backups[...]
        var peak: Int?
        while peak == nil, let backup = rest.popFirst() {
            switch search(text, in: backup) {
            case .read(let taken): peak = taken
            // It says nothing of the memory, so the next one runs alone too.
            case .gone: break
            case .failed(let code): return code
            }
        }
        guard let peak, !rest.isEmpty else { return 0 }
        let queue = SearchQueue(Array(rest))
        DispatchQueue.concurrentPerform(iterations: max(1, min(width(peak), rest.count))) { _ in
            while let backup = queue.next() {
                if case .failed(let code) = search(text, in: backup) { queue.fail(code) }
            }
        }
        return queue.code
    }

    /// The backups that are still to be searched, for several threads. After a failure there are none.
    private final class SearchQueue {
        private let lock = NSLock()
        private var rest: ArraySlice<String>
        private var failure: Int32 = 0

        init(_ backups: [String]) { rest = backups[...] }

        func next() -> String? { lock.withLock { failure == 0 ? rest.popFirst() : nil } }

        /// The first failure counts: another one can be the consequence of the same trouble.
        func fail(_ code: Int32) { lock.withLock { if failure == 0 { failure = code } } }

        var code: Int32 { lock.withLock { failure } }
    }

    private func search(_ text: String, in backup: String) -> Searched {
        let wanted = PathText.folded(text)
        var hits = 0, more = false
        var splitter = MatchSplitter()
        let process = session.process(.search(settings: settings, text: text, backup: backup))
        let end = session.cancellation.run(process) { process in
            process.run(onStdoutBytes: { bytes in
                guard !more else { return }
                splitter.feed(bytes) { part in
                    guard case .match(let data) = part, !more, let item = BackupReading.item(data),
                          // restic also finds whatever is in a folder of such a name.
                          PathText.folded(PathText.name(item.path)).range(of: wanted, options: .literal) != nil else { return }
                    if hits == BackupReading.mostHits {
                        more = true
                        process.interrupt()
                        return
                    }
                    hits += 1
                    var line = HelperLine(.hit, item: item)
                    line.backup = backup
                    session.lines.write(line)
                }
            }, onStderr: { if !more { session.complain(ResticOutput.readable(line: $0)) } })
        }
        // Stopped here, on purpose: that is no failure.
        let code = more && !session.cancellation.isCancelled ? 0 : session.code(end)
        if code != 0, let gone = gone(of: [backup]), !gone.isEmpty {
            say(gone)
            return .gone
        }
        guard code == 0 else { return .failed(code) }
        var line = HelperLine(.searched)
        line.backup = backup
        line.hits = hits
        line.more = more
        line.incomplete = splitter.hadText
        session.lines.write(line)
        return .read(peak: process.peakMemory)
    }

    private static func item(_ match: Data) -> BackupItem? {
        ((try? JSONSerialization.jsonObject(with: match)) as? [String: Any]).flatMap { BackupItem(json: $0) }
    }

    /// Those of the backups that the repository no longer has. nil when it couldn't be asked, and after a stop.
    private func gone(of backups: [String]) -> [String]? {
        guard !session.cancellation.isCancelled else { return nil }
        var output = ""
        guard session.run(.everyBackup(settings: settings), onLine: { output += $0 }) == 0,
              let there = (try? Snapshots.parse(Data(output.utf8)))?.map({ $0.id }) else { return nil }
        return backups.filter { id in !there.contains { $0.hasPrefix(id) } }
    }

    private func say(_ gone: [String]) {
        for id in gone {
            var line = HelperLine(.gone)
            line.backup = id
            session.lines.write(line)
        }
    }

    // MARK: - fetch

    /// One file's content into a new file. `size` is what the backup's listing says: anything else isn't that file.
    func fetch(backup: String, file: String, size: Int, target: String, clock: @escaping () -> Date) -> Int32 {
        let descriptor = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            session.lines.write(HelperLine(.refused, path: target, why: String(cString: strerror(errno))))
            return Outcome.exitRefused
        }
        var made = stat()
        fstat(descriptor, &made)
        var bytes = 0, trouble: String?
        var said = clock()
        let process = session.process(.dump(settings: settings, backup: backup, file: file))
        let end = session.cancellation.run(process) { process in
            process.run(onStdoutBytes: { piece in
                guard trouble == nil else { return }
                bytes += piece.count
                if bytes > size {
                    trouble = "“\(file)” doesn’t have the expected size of \(size) bytes"
                } else if !LineWriter.write(Data(piece), to: descriptor) {
                    trouble = "\(target): \(String(cString: strerror(errno)))"
                }
                guard trouble == nil else {
                    process.interrupt()
                    return
                }
                let now = clock()
                if now.timeIntervalSince(said) >= 0.5 {
                    said = now
                    var line = HelperLine(.progress)
                    line.bytes = bytes
                    line.totalBytes = size
                    session.lines.write(line)
                }
            }, onStderr: { if trouble == nil { session.complain(ResticOutput.readable(line: $0)) } })
        }
        close(descriptor)
        var code = trouble == nil || session.cancellation.isCancelled ? session.code(end) : 1
        if code == 0, bytes != size {
            trouble = "“\(file)” doesn’t have the expected size of \(size) bytes"
            code = 1
        }
        if code == 0 {
            session.lines.write(HelperLine(.fetched, path: target))
            if !session.cancellation.isCancelled { return 0 }
            code = Outcome.exitCancelled
        }
        if let trouble { session.complain(trouble) }
        // Only the file that was made here.
        if FileLook.at(target).look?.inode == made.st_ino { unlink(target) }
        return code
    }
}
