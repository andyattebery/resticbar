import Foundation

/// What a run needs from outside itself, so that a test can stand in for each part.
public struct RunEnvironment {
    public var locations: Locations
    public var power: PowerSource
    public var keepAwake: KeepAwake
    public var clock: () -> Date
    /// The helper's own environment, which restic gets with one addition.
    public var baseEnvironment: [String: String]
    /// How long a run tries for its set's own lock. The menu bar item takes that lock for an instant
    /// to tell a live run from a record that was left over, and a start in that instant must not be skipped.
    public var setLockPatience: TimeInterval
    /// The zone for times in a message for the owner.
    public var timeZone: TimeZone

    public init(locations: Locations = Locations(), power: PowerSource = SystemPowerSource(),
                keepAwake: KeepAwake = SystemKeepAwake(), clock: @escaping () -> Date = Date.init,
                baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
                setLockPatience: TimeInterval = 2, timeZone: TimeZone = .current) {
        self.locations = locations
        self.power = power
        self.keepAwake = keepAwake
        self.clock = clock
        self.baseEnvironment = baseEnvironment
        self.setLockPatience = setLockPatience
        self.timeZone = timeZone
    }
}

/// `resticbar-helper run <set>`: one backup of one set.
public final class BackupRun {
    private let setName: String
    private let environment: RunEnvironment
    private let store: StateStore
    private let log: Log

    private let lock = NSLock()
    private var cancelled = false
    private var child: ChildProcess?

    public init(setName: String, environment: RunEnvironment) {
        self.setName = setName
        self.environment = environment
        self.store = StateStore(folder: environment.locations.stateFolder)
        self.log = Log(file: environment.locations.logFile, clock: environment.clock)
    }

    /// Stops the run: a running restic gets SIGINT if `passOn` says so, and a run that waits for its turn gives up.
    /// It can be called from any thread, and from a signal's handler queue.
    public func cancel(passOn: Bool = true) {
        lock.lock()
        cancelled = true
        let running = child
        lock.unlock()
        if passOn {
            running?.interrupt()
        }
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Does the run and returns what the helper exits with.
    public func run() -> Int32 {
        guard Settings.isValidSetName(setName) else { return Outcome.exitUsage }
        do {
            try store.makeFolder()
        } catch {
            log.write(set: setName, "the state folder can't be made: \(error.localizedDescription)")
            return 1
        }

        // The set's lock. If another process keeps it, the set is being worked on already.
        let patienceEnds = Date().addingTimeInterval(environment.setLockPatience)
        guard let setLock = FileLock.tryLock(at: store.setLockFile(set: setName))
                ?? FileLock.lock(at: store.setLockFile(set: setName), giveUp: { Date() >= patienceEnds }) else { return 0 }
        defer { setLock.unlock() }

        // Settings.
        let settings: Settings
        switch SettingsReader.read(locations: environment.locations) {
        case .wrong(let problems):
            let now = environment.clock()
            log.write(set: setName, "the settings are wrong: " + problems.joined(separator: "; "))
            let result = finish(started: now, outcome: .badSettings, resticExitCode: nil, message: problems.joined(separator: "\n"))
            // The settings can't say the set's title, so the message for the owner has its name.
            tellTheOwner(result, title: setName)
            return Outcome.exitBadSettings
        case .ok(let read):
            settings = read
        }
        guard let set = settings.set(named: setName) else {
            log.write(set: setName, "the settings have no set of this name")
            setLock.unlock()
            store.remove(store.setLockFile(set: setName))
            return Outcome.exitBadSettings
        }

        // A run that died: its writer is gone, since this process holds the set's lock.
        if let leftOver = store.read(RunState.self, from: store.runFile(set: setName)) {
            log.write(set: setName, "the run that started \(ISO8601DateFormatter().string(from: leftOver.started)) was interrupted")
            _ = finish(started: leftOver.started, outcome: .interrupted, resticExitCode: nil, message: "")
        } else {
            store.remove(store.runFile(set: setName))
        }

        // One at a time.
        let started = environment.clock()
        writeRun(RunState(set: setName, started: started, phase: .waiting, since: started, progress: nil))
        guard let runLock = FileLock.lock(at: store.runLockFile, giveUp: { self.isCancelled }) else {
            log.write(set: setName, "cancelled while it waited for its turn")
            _ = finish(started: started, outcome: .cancelled, resticExitCode: nil, message: "")
            return 0
        }
        // It is this set's turn. What comes before restic's backup can take a while, and is part of the run.
        let running = RunState(set: setName, started: started, phase: .running, since: environment.clock(), progress: nil)
        writeRun(running)

        var outcome: Outcome
        var exitCode: Int32?
        var message = ""
        var unreadable = LastResult.Unreadable(count: 0, items: [])
        var summary: ResticSummary?

        if FullDiskAccess.isRefused(folder: environment.locations.protectedFolder) {
            // Without Full Disk Access restic isn't started: it would store a backup with most files missing.
            log.write(set: setName, "no Full Disk Access: restic isn't started")
            outcome = .noFullDiskAccess
        } else {
            let awake = environment.power.isOnMains()
            if awake { environment.keepAwake.begin() }
            defer { if awake { environment.keepAwake.end() } }

            removeStaleLocks(settings: settings)

            if isCancelled {
                outcome = .cancelled
            } else {
                let result = backUp(settings: settings, set: set, state: running)
                unreadable = result.unreadable
                summary = result.summary
                switch result.end {
                case .exit(let code):
                    exitCode = code
                    outcome = Outcome(resticExitCode: code)
                    message = result.message
                case .signal(let signal):
                    outcome = .failed
                    message = "restic was ended by signal \(signal)"
                case .notStarted(let why):
                    outcome = .failed
                    message = "restic could not be started: \(why)"
                }
                // A stop that was asked for is a cancel, whatever restic's last word was. A backup that had
                // already ended well stays what it is.
                if isCancelled, outcome != .ok {
                    outcome = .cancelled
                    exitCode = nil
                    message = ""
                }
            }
        }

        // The result.
        let firstLine = message.split(separator: "\n").first.map(String.init) ?? ""
        log.write(set: setName, "ended: \(outcome.rawValue)" + (firstLine.isEmpty ? "" : ", \(firstLine)"))
        let result = finish(started: started, outcome: outcome, resticExitCode: exitCode, message: message,
                            unreadable: unreadable, stored: summary)
        runLock.unlock()

        // Whether the result is news for the owner.
        tellTheOwner(result, title: set.title)

        // The newest backups, as the repository lists them. Asking reads no protected folder.
        if outcome != .cancelled {
            askRepository(settings: settings)
        }
        return outcome.helperExitCode(resticExitCode: exitCode)
    }

    // MARK: - the steps

    private func removeStaleLocks(settings: Settings) {
        let unlock = ChildProcess(command: .unlock(settings: settings), environment: environment.baseEnvironment)
        setChild(unlock)
        let note: (String) -> Void = { self.log.write(set: self.setName, "restic unlock: " + ResticOutput.readable(line: $0)) }
        let end = unlock.run(onStdout: note, onStderr: note)
        setChild(nil)
        if end != .exit(0) {
            log.write(set: setName, "restic unlock failed (\(end)); the backup goes on")
        }
    }

    private struct BackupResult {
        var end: ChildProcess.End
        var message: String
        var unreadable: LastResult.Unreadable
        var summary: ResticSummary?
    }

    private func backUp(settings: Settings, set: Settings.BackupSet, state running: RunState) -> BackupResult {
        var state = running
        var lastWrite = Date.distantPast
        var unreadable = LastResult.Unreadable(count: 0, items: [])
        var summary: ResticSummary?
        var exitMessage: String?
        var lastPlainLine = ""

        let handle: (String) -> Void = { line in
            switch ResticOutput.parse(line: line) {
            case .status(let status):
                state.progress = status
                // restic is asked for one status line a second. This only holds a restic back that sends more.
                if Date().timeIntervalSince(lastWrite) >= 0.5 {
                    self.writeRun(state)
                    lastWrite = Date()
                }
            case .summary(let read):
                summary = read
            case .unreadable(let item, let text):
                unreadable.count += 1
                if unreadable.items.count < LastResult.maxUnreadableItems {
                    unreadable.items.append(LastResult.UnreadableItem(item: item, message: text))
                    self.log.write(set: self.setName, "couldn't be read: \(item): \(text)")
                }
            case .exitError(_, let text):
                exitMessage = text
                self.log.write(set: self.setName, "restic: \(text)")
            case .passedOver:
                break
            case .notJSON(let text):
                if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                    lastPlainLine = text
                    self.log.write(set: self.setName, "restic: \(text)")
                }
            }
        }

        log.write(set: setName, "restic backup starts")
        let backup = ChildProcess(command: .backup(settings: settings, set: set),
                                  environment: ResticCommand.environment(base: environment.baseEnvironment))
        setChild(backup)
        let end = backup.run(onStdout: handle, onStderr: handle)
        setChild(nil)
        return BackupResult(end: end, message: exitMessage ?? lastPlainLine, unreadable: unreadable, summary: summary)
    }

    private func tellTheOwner(_ result: LastResult, title: String) {
        AlertPolicy.record(result: result, title: title, store: store, now: environment.clock(), zone: environment.timeZone,
                           complain: { self.log.write(set: self.setName, $0) })
    }

    private func askRepository(settings: Settings) {
        let began = environment.clock()
        var output = Data()
        let ask = ChildProcess(command: .snapshots(settings: settings, latestOnly: true),
                               environment: environment.baseEnvironment)
        let end = ask.run(onStdout: { output.append(Data(($0 + "\n").utf8)) },
                          onStderr: { self.log.write(set: self.setName, "restic snapshots: " + ResticOutput.readable(line: $0)) })
        if end != .exit(0) {
            log.write(set: setName, "the repository couldn't be asked for its newest backups (\(end))")
        }
        Snapshots.record(output: end == .exit(0) ? output : nil, settings: settings, store: store,
                         began: began, now: environment.clock())
    }

    // MARK: - the state files

    /// A child that runs when a cancel has already come gets its signal at once.
    private func setChild(_ process: ChildProcess?) {
        lock.lock()
        child = process
        let stop = cancelled
        lock.unlock()
        if stop {
            process?.interrupt()
        }
    }

    private func writeRun(_ state: RunState) {
        try? store.write(state, to: store.runFile(set: setName))
    }

    /// Writes last-<set>.json, deletes run-<set>.json, and returns what it wrote.
    private func finish(started: Date, outcome: Outcome, resticExitCode: Int32?, message: String,
                        unreadable: LastResult.Unreadable = LastResult.Unreadable(count: 0, items: []),
                        stored: ResticSummary? = nil) -> LastResult {
        let ended = environment.clock()
        let before = store.read(LastResult.self, from: store.lastFile(set: setName))
        let result = LastResult(set: setName, started: started, ended: ended, outcome: outcome,
                                resticExitCode: resticExitCode, message: message, unreadable: unreadable,
                                stored: stored, lastOk: outcome == .ok ? ended : before?.lastOk)
        do {
            try store.write(result, to: store.lastFile(set: setName))
        } catch {
            log.write(set: setName, "the result couldn't be written: \(error.localizedDescription)")
        }
        store.remove(store.runFile(set: setName))
        return result
    }
}
