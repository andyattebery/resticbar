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

    func run(_ command: ResticCommand, onBytes: @escaping (UnsafeRawBufferPointer) -> Void) -> Int32 {
        finish(command) { $0.run(onStdoutBytes: onBytes, onStderr: { complain(ResticOutput.readable(line: $0)) }) }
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
            complain("restic was ended by signal \(signal)")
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
    /// How many backups one restic looks through for a file. Each costs it memory.
    static let backupsAtOnce = 5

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

    func search(text: String, backups: [String]) -> Int32 {
        let wanted = PathText.folded(text)
        for backup in backups {
            var hits = 0, more = false
            var splitter = MatchSplitter()
            let command = ResticCommand.search(settings: settings, text: text, backup: backup)
            let process = session.process(command)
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
                continue
            }
            guard code == 0 else { return code }
            var line = HelperLine(.searched)
            line.backup = backup
            line.hits = hits
            line.more = more
            line.incomplete = splitter.hadText
            session.lines.write(line)
        }
        return 0
    }

    private static func item(_ match: Data) -> BackupItem? {
        ((try? JSONSerialization.jsonObject(with: match)) as? [String: Any]).flatMap { BackupItem(json: $0) }
    }

    // MARK: - versions

    func versions(file: String, backups: [String]) -> Int32 {
        var rest = backups[...]
        while !rest.isEmpty {
            let batch = Array(rest.prefix(BackupReading.backupsAtOnce))
            rest = rest.dropFirst(batch.count)
            var incomplete = false
            var code = readVersions(file: file, backups: batch, &incomplete)
            // restic finds nothing at all when one of the backups is gone, as after a cleanup.
            if code != 0, let gone = gone(of: batch), !gone.isEmpty {
                say(gone)
                let rest = batch.filter { !gone.contains($0) }
                code = rest.isEmpty ? 0 : readVersions(file: file, backups: rest, &incomplete)
            }
            guard code == 0 else { return code }
            var line = HelperLine(.read)
            line.backups = batch.count
            line.incomplete = incomplete
            session.lines.write(line)
        }
        return 0
    }

    private func readVersions(file: String, backups: [String], _ incomplete: inout Bool) -> Int32 {
        var splitter = MatchSplitter()
        var found: [BackupItem] = []
        let code = session.run(.find(settings: settings, paths: [file], backups: backups), onBytes: { bytes in
            splitter.feed(bytes) { part in
                switch part {
                case .match(let data):
                    // In a backup where this is a folder, restic also finds what is in it.
                    if let item = BackupReading.item(data), item.kind == .file, item.path == file { found.append(item) }
                case .backup(let id):
                    for item in found {
                        var line = HelperLine(.version, item: item)
                        line.kind = nil
                        // As the caller gave it: that can be the beginning of the whole one.
                        line.backup = backups.first { id.hasPrefix($0) } ?? id
                        session.lines.write(line)
                    }
                    found = []
                }
            }
        })
        incomplete = splitter.hadText
        return code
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

    // MARK: - compare

    func compare(older: String, newer: String) -> Int32 {
        var changes: [(path: String, change: HelperLine.Change, isOfAnotherKind: Bool)] = []
        // For a folder it can't load restic says an error, and ends with exit code 0 all the same.
        var compared = HelperLine(.compared)
        compared.incomplete = false
        var code = session.run(.compare(settings: settings, older: older, newer: newer), onLine: { line in
            guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  json["message_type"] as? String == "change", let path = json["path"] as? String, let modifier = json["modifier"] as? String,
                  let change = BackupReading.change(modifier) else { return }
            // A folder has a slash at its end.
            changes.append((PathText.clean(path) ?? path, change, modifier.contains("T")))
        }, onError: { _ in compared.incomplete = true })
        guard code == 0 else { return code }
        // restic says only the names. What they are, their size and their date is in each backup's listing.
        var inNewer: [String: BackupItem] = [:], inOlder: [String: BackupItem] = [:]
        code = look(backup: newer, paths: changes.filter { $0.change != .gone }.map { $0.path }, into: &inNewer)
        guard code == 0 else { return code }
        code = look(backup: older, paths: changes.filter { $0.change == .gone || $0.isOfAnotherKind }.map { $0.path }, into: &inOlder)
        guard code == 0 else { return code }
        for (path, change, isOfAnotherKind) in changes {
            write(change, path, (change == .gone ? inOlder : inNewer)[path])
            guard isOfAnotherKind else { continue }
            // Where a folder became a file, or a file a folder, restic doesn't say what was in the folder, or is.
            for (backup, was, change) in [(older, inOlder[path], HelperLine.Change.gone), (newer, inNewer[path], .new)] where was?.kind == .folder {
                code = session.run(.list(settings: settings, backup: backup, paths: [path], everything: true)) { line in
                    guard let item = BackupItem(line: line), item.path != path else { return }
                    write(change, item.path, item)
                }
                guard code == 0 else { return code }
            }
        }
        session.lines.write(compared)
        return 0
    }

    private func write(_ change: HelperLine.Change, _ path: String, _ item: BackupItem?) {
        var line = item.map { HelperLine(.change, item: $0) } ?? HelperLine(.change, path: path)
        line.change = change
        session.lines.write(line)
    }

    private static func change(_ modifier: String) -> HelperLine.Change? {
        if modifier == "+" { return .new }
        if modifier == "-" { return .gone }
        return modifier.contains("M") || modifier.contains("T") ? .changed : nil
    }

    private func look(backup: String, paths: [String], into found: inout [String: BackupItem]) -> Int32 {
        let wanted = Set(paths)
        var items: [String: BackupItem] = [:]
        // The folders that hold them: many changes share one.
        let folders = Set(paths.map(PathText.parent)).sorted()
        let code = self.items(backup: backup, paths: folders) { if wanted.contains($0.path) { items[$0.path] = $0 } }
        found = items
        return code
    }

    // MARK: - fetch

    /// One file's content into a new file. `size` is what the backup's listing says: anything else isn't that file.
    func fetch(backup: String, file: String, size: Int, target: String, clock: () -> Date = Date.init) -> Int32 {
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
            withoutActuallyEscaping(clock) { clock in
                process.run(onStdoutBytes: { piece in
                    guard trouble == nil else { return }
                    bytes += piece.count
                    if bytes > size {
                        trouble = "\(file) isn't a file of \(size) bytes in this backup"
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
        }
        close(descriptor)
        var code = trouble == nil || session.cancellation.isCancelled ? session.code(end) : 1
        if code == 0, bytes != size {
            trouble = "\(file) isn't a file of \(size) bytes in this backup"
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
