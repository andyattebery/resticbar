import Foundation

/// What a run needs from outside itself, so that a test can stand in for each part.
public struct RunEnvironment {
    public var locations: Locations
    /// The keychain. It has no default: a test that forgets its stand-in must not reach the real one.
    public var secrets: SecretStore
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
    /// The form of times in a message for the owner.
    public var locale: Locale
    /// The network, for the phone's messages and the ping.
    public var web: WebTransport
    /// launchd, which is asked to start the other sets when a pause is over.
    public var launchctl: Launchctl
    /// A file's data protection class, read without opening it.
    public var protectionClass: (String) -> Int?
    /// The owner's script at a pause's end, by its path.
    public var pauseScript: (String, Locations) -> PauseScript

    public init(locations: Locations, secrets: SecretStore, power: PowerSource = SystemPowerSource(),
                keepAwake: KeepAwake = SystemKeepAwake(), clock: @escaping () -> Date = Date.init,
                baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
                setLockPatience: TimeInterval = 2, timeZone: TimeZone = .current, locale: Locale = .current,
                web: WebTransport = SystemWebTransport(), launchctl: Launchctl = SystemLaunchctl(),
                protectionClass: @escaping (String) -> Int? = FileProtection.protectionClass(ofFileAt:),
                pauseScript: @escaping (String, Locations) -> PauseScript = { PauseScript(path: $0, locations: $1) }) {
        self.protectionClass = protectionClass
        self.pauseScript = pauseScript
        self.web = web
        self.launchctl = launchctl
        self.locations = locations
        self.secrets = secrets
        self.power = power
        self.keepAwake = keepAwake
        self.clock = clock
        self.baseEnvironment = baseEnvironment
        self.setLockPatience = setLockPatience
        self.timeZone = timeZone
        self.locale = locale
    }
}

/// `resticbar-helper run <set>`: one backup of one set.
public final class BackupRun {
    private let setName: String
    private let environment: RunEnvironment
    private let store: StateStore
    private let log: Log

    private let lock = NSLock()
    /// How a stop that was asked for ends the run: `cancelled` by the owner, `interrupted` by macOS. nil: nobody asked.
    private var stopped: Outcome?
    private var child: ChildProcess?

    public init(setName: String, environment: RunEnvironment) {
        self.setName = setName
        self.environment = environment
        self.store = StateStore(folder: environment.locations.stateFolder)
        self.log = Log(file: environment.locations.logFile, clock: environment.clock)
    }

    /// Stops the run: a running restic gets SIGINT if `passOn` says so, and a run that waits for its turn gives up.
    /// It can be called from any thread, and from a signal's handler queue.
    /// `cutOff` is for macOS, which ends the jobs at a restart. The first stop says how the run ended.
    public func cancel(passOn: Bool = true, cutOff: Bool = false) {
        lock.lock()
        stopped = stopped ?? (cutOff ? .interrupted : .cancelled)
        let running = child
        lock.unlock()
        if passOn {
            running?.interrupt()
        }
    }

    private var stop: Outcome? {
        lock.lock()
        defer { lock.unlock() }
        return stopped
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
        guard var (settings, set) = readSettings(setLock) else { return Outcome.exitBadSettings }

        // The phone: what is still to be sent. Before the pause, so a paused start sends it too.
        sendToThePhone(settings: settings)

        // The pause.
        let now = environment.clock()
        if let pause = Pause.read(store: store), pause.isOn(now) {
            log.write(set: setName, "paused until \(TimeText.stamp(pause.ends, zone: environment.timeZone)): no backup")
            return 0
        }
        let pauseIsOver = noticeAPauseThatIsOver(settings: settings, now: now)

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
        // The other sets go on meanwhile, and this one waits for it: so the menu says.
        if pauseIsOver, let script = settings.pauseScript {
            _ = environment.pauseScript(script, environment.locations).run(.resumed, store: store, now: environment.clock()) { self.log.write(set: self.setName, $0) }
        }
        guard let runLock = FileLock.lock(at: store.runLockFile, giveUp: { self.stop != nil }) else {
            log.write(set: setName, "cancelled while it waited for its turn")
            _ = finish(started: started, outcome: stop ?? .cancelled, resticExitCode: nil, message: "")
            return 0
        }
        // It is this set's turn, maybe after hours. The settings can have been changed meanwhile, the repository's address
        // with them, and that can't happen from here on: whoever changes them holds this lock.
        guard let now = readSettings(setLock) else {
            store.remove(store.runFile(set: setName))
            runLock.unlock()
            return Outcome.exitBadSettings
        }
        (settings, set) = now
        // What comes before restic's backup can take a while, and is part of the run.
        let running = RunState(set: setName, started: started, phase: .running, since: environment.clock(), progress: nil)
        writeRun(running)

        var outcome: Outcome
        var exitCode: Int32?
        var message = ""
        var unreadable = LastResult.Unreadable(count: 0, items: [])
        var applesOwn = LastResult.Unreadable(count: 0, items: [])
        var summary: ResticSummary?
        // On mains power until the run ends, the ping included.
        var awake = false
        defer { if awake { environment.keepAwake.end() } }
        var refusal: SecretsMissing?
        // The repository's address and password. Only now: a run can wait for hours for its turn.
        var access: RepositoryAccess?

        switch RepositoryAccess.read(from: environment.secrets) {
        case .failure(let missing):
            // A keychain can take its time, and a stop that was asked for meanwhile is what ended the run.
            if let stop {
                outcome = stop
            } else {
                outcome = .keychainRefused
                message = missing.message
                refusal = missing
            }
        case .success(let read):
            access = read
            if FullDiskAccess.isRefused(folder: environment.locations.protectedFolder) {
                // Without Full Disk Access restic isn't started: it would store a backup with most files missing.
                log.write(set: setName, "no Full Disk Access: restic isn't started")
                outcome = .noFullDiskAccess
                break
            }
            // After the access: a protected folder can look as if it weren't there.
            if let gone = set.paths.first(where: { !FileManager.default.fileExists(atPath: $0) }) {
                outcome = .noFiles
                message = ProblemText.missingFolder(environment.locations.shorten(gone))
                break
            }
            awake = environment.power.isOnMains()
            if awake { environment.keepAwake.begin() }

            removeStaleLocks(settings: settings, access: read)

            if let stop {
                outcome = stop
                break
            }
            let result = backUp(settings: settings, access: read, set: set, state: running)
            unreadable = result.unreadable
            applesOwn = result.applesOwn
            summary = result.summary
            switch result.end {
            case .exit(let code):
                exitCode = code
                outcome = Outcome(resticExitCode: code, unreadable: unreadable.count, applesOwn: applesOwn.count)
                // A run that restic ended with a warning, and that is a good one all the same, has no message.
                message = code != 0 && outcome == .ok ? "" : result.message
                // restic takes a backup without a file for a good one.
                if outcome == .ok, let summary, summary.totalFilesProcessed == 0 {
                    outcome = .noFiles
                    message = ProblemText.emptyBackup
                }
            case .signal(let signal):
                outcome = .failed
                message = "restic was terminated by signal \(signal)."
            case .notStarted(let why):
                outcome = .failed
                message = "restic could not be started: \(why)."
            }
            // A stop that was asked for is a cancel, whatever restic's last word was. A backup that had
            // already ended well stays what it is.
            if let stop, outcome != .ok {
                outcome = stop
                exitCode = nil
                message = ""
            }
        }

        // The result.
        var firstLine = message.split(separator: "\n").first.map(String.init) ?? ""
        if outcome == .ok, applesOwn.count > 0 { firstLine = "\(applesOwn.count) of Apple's own files couldn't be read" }
        log.write(set: setName, "ended: \(outcome.rawValue)" + (firstLine.isEmpty ? "" : ", \(firstLine)"))
        let result = finish(started: started, outcome: outcome, resticExitCode: exitCode, message: message,
                            unreadable: unreadable, applesOwn: applesOwn, stored: summary, keychain: refusal)
        runLock.unlock()

        // Whether the result is news for the owner, and for the phone.
        tellTheOwner(result, title: set.title, forThePhone: settings.pushover)
        sendToThePhone(settings: settings)

        // The newest backups, as the repository lists them. Asking reads no protected folder.
        if outcome != .cancelled, outcome != .interrupted, let access {
            askRepository(settings: settings, access: access)
        }
        if outcome == .ok { ping(set) }
        return outcome.helperExitCode(resticExitCode: exitCode)
    }

    // MARK: - the steps

    /// The settings and this run's set. nil when there is nothing to run: what is wrong is said and written then.
    private func readSettings(_ setLock: FileLock) -> (Settings, Settings.BackupSet)? {
        switch SettingsReader.read(locations: environment.locations) {
        case .wrong(let problems):
            let now = environment.clock()
            log.write(set: setName, "the settings are wrong: " + problems.joined(separator: "; "))
            let result = finish(started: now, outcome: .badSettings, resticExitCode: nil, message: problems.joined(separator: "\n"))
            // The settings can't say the set's title, so the message for the owner has its name.
            tellTheOwner(result, title: setName)
            return nil
        case .ok(let settings):
            if let set = settings.set(named: setName) { return (settings, set) }
            log.write(set: setName, "the settings have no set of this name")
            setLock.unlock()
            store.remove(store.setLockFile(set: setName))
            return nil
        }
    }

    /// Ends a pause that has run out, and asks launchd to start every other set. Only the one caller that notices does that, and
    /// gets true: the pause script is its to run.
    private func noticeAPauseThatIsOver(settings: Settings, now: Date) -> Bool {
        guard Pause.finishIfOver(store: store, now: now) else { return false }
        log.write(set: setName, "the pause is over: starting the other sets")
        for other in settings.sets where other.name != setName {
            if !environment.launchctl.kickstart(label: Locations.label(forSet: other.name)) {
                log.write(set: setName, "launchd didn't start \(other.name)")
            }
        }
        return true
    }

    /// Calls the set's ping URL, and notes how that went. Not while a pause is on, which can have begun during the run: a ping could
    /// start a monitor again that the pause script has just paused.
    /// The URL is the one that is saved by now: it can have been changed during the run.
    private func ping(_ set: Settings.BackupSet) {
        func saved() -> URL? {
            guard case .ok(let now) = SettingsReader.read(locations: environment.locations) else { return set.pingURL }
            return now.set(named: setName)?.pingURL
        }
        guard let url = saved() else { return store.remove(store.pingFile(set: setName)) }
        let now = environment.clock()
        if let pause = Pause.read(store: store), pause.isOn(now) { return log.write(set: setName, "ping: skipped, backups are paused") }
        let failed = Ping.send(url, transport: environment.web)
        log.write(set: setName, failed.map { "ping: failed, \($0)" } ?? "ping: sent")
        // What is known of one URL says nothing about the next.
        if saved() == url { try? store.write(PingState(time: now, failed: failed), to: store.pingFile(set: setName)) }
    }

    private func removeStaleLocks(settings: Settings, access: RepositoryAccess) {
        let unlock = ChildProcess(command: .unlock(settings: settings), access: access, environment: environment.baseEnvironment)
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
        var applesOwn: LastResult.Unreadable
        var summary: ResticSummary?
    }

    private func backUp(settings: Settings, access: RepositoryAccess, set: Settings.BackupSet, state running: RunState) -> BackupResult {
        var state = running
        var lastWrite = Date.distantPast
        var unreadable = LastResult.Unreadable(count: 0, items: [])
        var applesOwn = LastResult.Unreadable(count: 0, items: [])
        let home = environment.locations.home.path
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
                // macOS gives a file's class also when the file can't be opened.
                let fileClass = self.environment.protectionClass(item)
                let entry = LastResult.UnreadableItem(item: item, message: text, protectionClass: fileClass)
                if let fileClass, ProtectedFiles.isApplesOwnAndClosed(item: item, message: text, protectionClass: fileClass, home: home,
                                                                      folders: settings.applesOwnFolders) {
                    // One of Apple's own that macOS keeps closed: named, and no failure.
                    applesOwn.count += 1
                    if applesOwn.items.count < LastResult.maxUnreadableItems {
                        applesOwn.items.append(entry)
                        self.log.write(set: self.setName, "couldn't be read, Apple's own (protection class \(fileClass)): \(item)")
                    }
                } else {
                    unreadable.count += 1
                    if unreadable.items.count < LastResult.maxUnreadableItems {
                        unreadable.items.append(entry)
                        self.log.write(set: self.setName, "couldn't be read: \(item): \(text)")
                    }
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
        let backup = ChildProcess(command: .backup(settings: settings, set: set, stateFolder: store.folder.path),
                                  access: access, environment: ResticCommand.environment(base: environment.baseEnvironment))
        setChild(backup)
        let end = backup.run(onStdout: handle, onStderr: handle)
        setChild(nil)
        return BackupResult(end: end, message: exitMessage ?? lastPlainLine, unreadable: unreadable, applesOwn: applesOwn,
                            summary: summary)
    }

    /// After wrong settings nothing goes to the phone: they say whether there is Pushover at all.
    private func tellTheOwner(_ result: LastResult, title: String, forThePhone: Bool = false) {
        AlertPolicy.record(result: result, title: title, store: store, now: environment.clock(), zone: environment.timeZone,
                           locale: environment.locale, forThePhone: forThePhone, complain: { self.log.write(set: self.setName, $0) })
    }

    private func sendToThePhone(settings: Settings) {
        let client = settings.pushover ? PushoverClient(secrets: environment.secrets, transport: environment.web) : nil
        PhoneMessages.sendPending(client: client, store: store, now: environment.clock(),
                                  say: { self.log.write(set: self.setName, $0) })
    }

    private func askRepository(settings: Settings, access: RepositoryAccess) {
        let began = environment.clock()
        var output = Data()
        let ask = ChildProcess(command: .snapshots(settings: settings, latestOnly: true), access: access,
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
        let stop = stopped != nil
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
                        applesOwn: LastResult.Unreadable = LastResult.Unreadable(count: 0, items: []),
                        stored: ResticSummary? = nil, keychain: SecretsMissing? = nil) -> LastResult {
        let ended = environment.clock()
        let before = store.read(LastResult.self, from: store.lastFile(set: setName))
        let result = LastResult(set: setName, started: started, ended: ended, outcome: outcome,
                                resticExitCode: resticExitCode, message: message, unreadable: unreadable,
                                applesOwn: applesOwn, stored: stored, lastOk: outcome == .ok ? ended : before?.lastOk, keychain: keychain)
        do {
            try store.write(result, to: store.lastFile(set: setName))
        } catch {
            log.write(set: setName, "the result couldn't be written: \(error.localizedDescription)")
        }
        store.remove(store.runFile(set: setName))
        return result
    }
}
