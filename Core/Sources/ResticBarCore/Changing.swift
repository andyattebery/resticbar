import Foundation

/// What the settings window has the background program do: change one thing, save keys, try a repository. Each is checked before
/// anything is saved, what is said never holds a secret or the repository's address, and each returns what the helper exits with.
public enum Changing {
    /// How long one of these waits for another program that saves settings or loads jobs. Loading can take a job's 65 seconds.
    public static let lockPatience: TimeInterval = 70
    /// How long restic may take to open a repository before its owner is told that there is no answer.
    public static let repositoryPatience: TimeInterval = 30
    /// How long it has to stop after that before it is ended.
    public static let repositoryGrace: TimeInterval = 5

    static let busyText = "a backup is running"
    static let notSavedText = "the settings couldn’t be saved"

    /// Does something while no other program saves settings or loads jobs. nil: another one kept at it for too long.
    public static func alone<T>(locations: Locations, patience: TimeInterval = lockPatience, _ body: () -> T) -> T? {
        let store = StateStore(folder: locations.stateFolder)
        try? store.makeFolder()
        guard let lock = FileLock.lock(at: store.settingsLockFile, patience: patience) else { return nil }
        defer { lock.unlock() }
        return body()
    }

    /// Does something while no backup runs and none can start: a run that starts meanwhile waits for its turn, and reads the
    /// settings anew then. nil: a backup is running, or a helper is still at work on a set. One that has ended its backup asks
    /// the repository for the newest ones, and would write down those of the old address or the old folders after the change.
    static func quietly<T>(locations: Locations, _ body: () -> T) -> T? {
        let store = StateStore(folder: locations.stateFolder)
        try? store.makeFolder()
        guard let lock = FileLock.tryLock(at: store.runLockFile) else { return nil }
        defer { lock.unlock() }
        guard !aHelperWorks(store) else { return nil }
        return body()
    }

    private static func aHelperWorks(_ store: StateStore) -> Bool {
        let locks = ((try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)) ?? []).filter { $0.hasPrefix("run-") && $0.hasSuffix(".lock") }
        return locks.contains { name in
            let file = store.folder.appendingPathComponent(name)
            guard FileLock.isHeld(at: file) else { return false }
            // The menu bar item has it for an instant when it looks.
            Thread.sleep(forTimeInterval: 0.2)
            return FileLock.isHeld(at: file)
        }
    }

    // MARK: - one setting

    /// `resticbar-helper settings change`. `beforeSaving` is called once nothing may cut it off any more.
    /// The same change a second time brings launchd's jobs in line without saving anything.
    public static func change(json: Data, locations: Locations, jobs: JobFiles, patience: TimeInterval = lockPatience,
                              beforeSaving: () -> Void = {}, say: (String) -> Void) -> Int32 {
        guard let change = try? JSONDecoder().decode(SettingsChange.self, from: json) else {
            say("invalid input: expected a settings change")
            return Outcome.exitUsage
        }
        let code = alone(locations: locations, patience: patience) { () -> Int32 in
            guard change.needsQuiet else { return save(change, locations: locations, jobs: jobs, beforeSaving: beforeSaving, say: say) }
            return quietly(locations: locations) {
                save(change, locations: locations, jobs: jobs, beforeSaving: beforeSaving, say: say)
            } ?? busy(say)
        }
        return code ?? tooLong(say)
    }

    private static func save(_ change: SettingsChange, locations: Locations, jobs: JobFiles, beforeSaving: () -> Void, say: (String) -> Void) -> Int32 {
        let editor = SettingsEditor(locations: locations)
        let next: SettingsEditor.Next
        switch editor.next(change) {
        case .failure(let refused):
            // Removed already, and only launchd doesn't know it yet.
            if case .remove(let set) = change, case .ok(let settings) = SettingsReader.read(locations: locations), settings.set(named: set) == nil {
                beforeSaving()
                return load(jobs, settings, say: say)
            }
            refused.problems.forEach(say)
            return Outcome.exitBadSettings
        case .success(let read): next = read
        }
        let before = locations.preferences.read(SettingsReader.keys)
        let setsBefore = SettingsReader.asFarAsReadable(before, locations: locations)?.sets ?? []
        beforeSaving()
        // First the list: settings that name one which isn't there would stop every backup.
        if let list = next.list {
            guard LeftOut.write(list.text, to: list.file, stateFolder: locations.stateFolder) else {
                say("the list couldn’t be saved")
                return 1
            }
            if case .excluded = change { say("changed: \(list.file.lastPathComponent)") }
        }
        guard let changed = editor.save(next) else {
            say(notSavedText)
            return 1
        }
        if changed.isEmpty, next.list == nil { say("settings: unchanged") }
        changed.forEach { say(next.settings[$0] == nil ? "removed: \($0)" : "changed: \($0)") }
        guard case .ok(let settings) = SettingsReader.read(locations: locations) else { return 0 }

        // Another folder: the backups there are belong to the old one.
        let moved = settings.sets.filter { set in
            setsBefore.contains { $0.name == set.name && Snapshots.normalised($0.paths) != Snapshots.normalised(set.paths) }
        }.map { $0.name }
        Snapshots.forget(sets: moved, store: StateStore(folder: locations.stateFolder))
        Ping.forget(before: setsBefore, after: settings.sets, store: StateStore(folder: locations.stateFolder))
        guard change.touchesJobs else { return 0 }
        let code = load(jobs, settings, say: say)
        if code == 1 {
            // No job file could be written, so launchd still has the old schedule. The settings go back to it.
            var back = next
            back.settings = before
            _ = editor.save(back)
        }
        return code
    }

    /// 0, 1 when a job file couldn't be written, or that launchd didn't load one.
    private static func load(_ jobs: JobFiles, _ settings: Settings, say: (String) -> Void) -> Int32 {
        let written = jobs.write(settings: settings)
        written.forEach(say)
        if written.contains(where: JobFiles.isFailure) { return 1 }
        let loaded = jobs.load(settings: settings)
        loaded.forEach(say)
        return loaded.contains(where: JobFiles.isFailure) ? Outcome.exitJobNotLoaded : 0
    }

    private static func busy(_ say: (String) -> Void) -> Int32 {
        say(busyText)
        return Outcome.exitBusy
    }

    private static func tooLong(_ say: (String) -> Void) -> Int32 {
        say("another program is changing ResticBar’s settings")
        return 1
    }

    // MARK: - what the window makes of an answer

    /// Why `settings change`, `secrets set` or `repository set` didn't do it, in words for the owner. nil: it did.
    /// `lines` is what it said. A schedule that launchd didn't load is saved all the same: the pane and the menu say that it isn't
    /// loaded, for as long as that is so.
    public static func problem(exit code: Int32, lines: [String]) -> String? {
        let last = lines.last { !$0.isEmpty }.map { ($0.prefix(1).uppercased() + $0.dropFirst()) } ?? ""
        switch code {
        case 0, Outcome.exitJobNotLoaded: return nil
        case Outcome.exitBadSettings where !lines.isEmpty: return lines.joined(separator: "\n")
        case Outcome.exitBusy: return "A backup is running. Try again later."
        case 1 where lines.contains { $0.hasPrefix("could not write ") }: return "The schedule couldn’t be saved."
        case 1, 10, 12, Outcome.exitKeychain, Outcome.exitUsage:
            return last.isEmpty ? "The change couldn’t be saved." : last.hasSuffix(".") ? last : last + "."
        default: return "resticbar-helper exited with code \(code)."
        }
    }

    // MARK: - what was changed since an installer saved the settings

    /// `resticbar-helper settings changes`: what differs, and all that is saved, as JSON, for whoever takes it over into an
    /// installer.
    public static func changes(locations: Locations, say: (String) -> Void) -> Int32 {
        let saved = locations.preferences.read(SettingsReader.keys)
        guard !saved.isEmpty else {
            say("no settings found: run the installer")
            return Outcome.exitBadSettings
        }
        let extra = locations.preferences.read(SettingsEditor.Extra.all)
        guard let record = extra[SettingsEditor.Extra.installerSettings] as? [String: Any] else {
            say("no installer has saved settings")
            return 0
        }
        var settings: [String: Any] = [:]
        for key in SettingsReader.keys {
            var one: [String: Any] = [:]
            if let old = record[key] { one["installer"] = old }
            if let new = saved[key] { one["now"] = new }
            guard !one.isEmpty else { continue }
            if let old = record[key], let new = saved[key], !SettingsEditor.differ(old, new) { continue }
            settings[key] = one
        }
        var lists: [String: Any] = [:]
        for (file, text) in extra[SettingsEditor.Extra.installerLists] as? [String: String] ?? [:] {
            let then = LeftOut.entries(text), now = LeftOut.entries(SettingsEditor.text(of: file))
            let added = now.filter { !then.hasSame($0) }, removed = then.filter { !now.hasSame($0) }
            if !added.isEmpty || !removed.isEmpty { lists[URL(fileURLWithPath: file).lastPathComponent] = ["added": added, "removed": removed] }
        }
        // A list that was made here belongs to a set that was added here.
        let known = Set((extra[SettingsEditor.Extra.installerLists] as? [String: String] ?? [:]).keys)
        if case .ok(let read) = SettingsReader.read(locations: locations) {
            for list in SettingsEditor.lists(of: read) where !known.contains(list.file) {
                lists[URL(fileURLWithPath: list.file).lastPathComponent] = ["added": list.entries, "removed": [String]()]
            }
        }
        let keys = (extra[SettingsEditor.Extra.keysChangedHere] as? [String] ?? []).sorted()
        guard !settings.isEmpty || !lists.isEmpty || !keys.isEmpty else {
            say("no changes")
            return 0
        }
        let all: [String: Any] = ["settings": settings, "lists": lists, "keys": keys, "saved": saved]
        let json = (try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])) ?? Data()
        say(String(decoding: json, as: UTF8.self))
        return 0
    }

    // MARK: - the secrets

    /// Which of the secrets the keychain gives, one on a line.
    public static func secretsStatus(secrets: SecretStore, say: (String) -> Void) -> Int32 {
        for secret in Secret.allCases {
            switch secrets.read(secret) {
            case .success: say("\(secret.rawValue): saved")
            case .failure(.missing): say("\(secret.rawValue): missing")
            case .failure(let why):
                say("\(secret.rawValue): \(why.words)")
                // The next one would wait as long again.
                if why == .noAnswer { return 0 }
            }
        }
        return 0
    }

    /// `resticbar-helper secrets show`: those that the keychain gives, as JSON, for the settings window and nobody else.
    public static func showSecrets(secrets: SecretStore, toTheApp isTheApp: Bool, say: (String) -> Void) -> Int32 {
        guard isTheApp else {
            say("only ResticBar itself is shown the passwords and keys")
            return Outcome.exitRefused
        }
        var values: [String: String] = [:]
        for secret in Secret.allCases {
            switch secrets.read(secret) {
            case .success(let value): values[secret.rawValue] = value
            // The next one would wait as long again.
            case .failure(.noAnswer): return Outcome.exitKeychain
            case .failure: break
            }
        }
        say(String(decoding: (try? JSONEncoder().encode(values)) ?? Data("{}".utf8), as: UTF8.self))
        return 0
    }

    /// `resticbar-helper secrets set`: one or both of Pushover's keys, as JSON. The others stay.
    public static func setSecrets(json: Data, locations: Locations, secrets: SecretStore, lockPatience: TimeInterval = Changing.lockPatience,
                                  beforeSaving: () -> Void = {}, say: (String) -> Void) -> Int32 {
        guard let given = (try? JSONSerialization.jsonObject(with: json)) as? [String: String], !given.isEmpty else {
            say("invalid input: expected a list of keys")
            return Outcome.exitUsage
        }
        var values: [Secret: String] = [:]
        for (name, value) in given {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let secret = Secret(rawValue: name), !Secret.ofTheRepository.contains(secret), !value.isEmpty else {
                say(Secret(rawValue: name) == nil ? "unknown key: \(name)" : value.isEmpty ? "\(name) is empty" : "\(name) is the repository's")
                return Outcome.exitUsage
            }
            values[secret] = value
        }
        return alone(locations: locations, patience: lockPatience) { () -> Int32 in
            guard !secrets.isLocked else {
                say(SecretRefusal.locked.words)
                return Outcome.exitKeychain
            }
            beforeSaving()
            guard let saved = replace(values, in: secrets, say: say) else { return Outcome.exitKeychain }
            noteKeys(saved, locations: locations)
            return 0
        } ?? tooLong(say)
    }

    /// Saves these, or none of them: what was there before is put back when one can't be saved. An item is deleted before it is
    /// saved anew, so without that a failure would lose it. nil: not saved. Else those that differed.
    private static func replace(_ values: [Secret: String], in secrets: SecretStore, say: (String) -> Void) -> [Secret]? {
        var before: [Secret: String] = [:]
        for secret in Secret.allCases where values[secret] != nil {
            switch secrets.read(secret) {
            case .success(let old): before[secret] = old
            // There is none, or it is of a build that is gone, and nobody can read it any more.
            case .failure(.missing), .failure(.refused): break
            // There may be one, and it couldn't be put back.
            case .failure(let why):
                say("could not save \(secret.rawValue): \(why.words)")
                return nil
            }
        }
        var touched: [Secret] = []
        for secret in Secret.allCases {
            guard let value = values[secret] else { continue }
            if before[secret] == value {
                say("unchanged: \(secret.rawValue)")
                continue
            }
            touched.append(secret)
            let refusal = secrets.save(value, as: secret) ?? { () -> SecretRefusal? in
                switch secrets.read(secret) {
                case .success(let read): return read == value ? nil : .missing
                case .failure(let why): return why
                }
            }()
            if let refusal {
                say("could not save \(secret.rawValue): \(refusal.words)")
                for secret in touched {
                    if let old = before[secret] {
                        if secrets.save(old, as: secret) != nil { say("the old \(secret.rawValue) couldn't be put back") }
                    } else {
                        _ = secrets.remove(secret)
                    }
                }
                return nil
            }
            say("saved: \(secret.rawValue)")
        }
        return touched
    }

    /// Notes that these were saved in the window, for `settings changes`.
    private static func noteKeys(_ secrets: [Secret], locations: Locations) {
        guard !secrets.isEmpty else { return }
        let key = SettingsEditor.Extra.keysChangedHere
        let before = locations.preferences.read([key])[key] as? [String] ?? []
        _ = locations.preferences.write([key: Array(Set(before).union(secrets.map { $0.rawValue })).sorted()], removing: [])
    }

    // MARK: - the repository

    /// What the window hands over. What is left out stays as it is saved.
    public struct NewRepository: Codable, Equatable {
        public var address: String?
        public var password: String?
        public var host: String?
        /// Save it although the repository has no backups under this name.
        public var anyway: Bool?

        public init(address: String? = nil, password: String? = nil, host: String? = nil, anyway: Bool = false) {
            self.address = address
            self.password = password
            self.host = host
            self.anyway = anyway
        }
    }

    /// Says that a try of a repository is to end. After that nothing is saved.
    public final class Trial {
        private let lock = NSLock()
        private var stopped = false

        public init() {}

        public func stop() { lock.withLock { stopped = true } }
        var isStopped: Bool { lock.withLock { stopped } }
    }

    /// `resticbar-helper repository set`: restic opens the repository with the new address, password or name before anything is
    /// saved. What it prints is never passed on: with an address that it can't read it prints the whole of it, login and all.
    public static func setRepository(json: Data, locations: Locations, secrets: SecretStore, trial: Trial = Trial(),
                                     patience: TimeInterval = repositoryPatience, grace: TimeInterval = repositoryGrace,
                                     lockPatience: TimeInterval = Changing.lockPatience, beforeSaving: () -> Void = {}, say: (String) -> Void) -> Int32 {
        guard let new = try? JSONDecoder().decode(NewRepository.self, from: json) else {
            say("invalid input: expected an address, password or host")
            return Outcome.exitUsage
        }
        func given(_ text: String?) -> String? {
            let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        let address = given(new.address), password = given(new.password), host = given(new.host)
        guard address != nil || password != nil || host != nil else {
            say("invalid input: no address, password or host")
            return Outcome.exitUsage
        }
        let code = alone(locations: locations, patience: lockPatience) { () -> Int32 in
            guard case .ok(var settings) = SettingsReader.read(locations: locations) else {
                say("settings error")
                return Outcome.exitBadSettings
            }
            return quietly(locations: locations) { () -> Int32 in
                guard !secrets.isLocked else {
                    say(SecretRefusal.locked.words)
                    return Outcome.exitKeychain
                }
                var pair: [Secret: String] = [:]
                for (secret, value) in [(Secret.repository, address), (.password, password)] {
                    if let value {
                        pair[secret] = value
                    } else {
                        switch secrets.read(secret) {
                        case .success(let saved): pair[secret] = saved
                        case .failure(let why):
                            say(SecretsMissing(secret: secret, why: why).message)
                            return Outcome.exitKeychain
                        }
                    }
                }
                let hostBefore = settings.repository.host
                settings.repository.host = host ?? hostBefore
                let access = RepositoryAccess(address: pair[.repository]!, password: pair[.password]!)
                let found = count(settings: settings, access: access, trial: trial, patience: patience, grace: grace)
                guard case .backups(let number) = found else {
                    say(found.words)
                    return found.code
                }
                say(number == 1 ? "1 backup under this name" : "\(number) backups under this name")
                if number == 0, new.anyway != true { return Outcome.exitNoBackupsThere }
                guard !trial.isStopped else { return Outcome.exitCancelled }

                beforeSaving()
                let before: [(Secret, String?)] = Secret.ofTheRepository.map { secret in
                    if case .success(let old) = secrets.read(secret) { return (secret, old) }
                    return (secret, nil)
                }
                var values: [Secret: String] = [:]
                if let address { values[.repository] = address }
                if let password { values[.password] = password }
                guard let saved = replace(values, in: secrets, say: say) else { return Outcome.exitKeychain }
                if settings.repository.host != hostBefore, !save(host: settings.repository.host, locations: locations) {
                    for (secret, old) in before where values[secret] != nil {
                        if let old, secrets.save(old, as: secret) != nil { say("the old \(secret.rawValue) couldn't be put back") }
                    }
                    say(notSavedText)
                    return 1
                }
                noteKeys(saved, locations: locations)
                if address != nil || settings.repository.host != hostBefore {
                    Snapshots.forget(sets: settings.sets.map { $0.name }, store: StateStore(folder: locations.stateFolder))
                }
                say("saved")
                return 0
            } ?? busy(say)
        }
        return code ?? tooLong(say)
    }

    private static func save(host: String, locations: Locations) -> Bool {
        var repository = locations.preferences.read(["repository"])["repository"] as? [String: Any] ?? [:]
        repository["host"] = host
        return locations.preferences.write(["repository": repository], removing: [])
    }

    private enum Found {
        case backups(Int)
        case none(Int32)
        /// The server wants another login.
        case refused
        case noAnswer(TimeInterval)
        case stopped

        var words: String {
            switch self {
            case .backups: return ""
            case .none(10): return "The repository can’t be found."
            case .none(12): return "Incorrect repository password."
            case .none(let code): return "restic couldn’t open the repository (exit code \(code))."
            case .refused: return "Incorrect user name or server password."
            case .noAnswer(let seconds): return "The repository didn’t respond within \(Int(seconds)) seconds."
            case .stopped: return "stopped"
            }
        }

        var code: Int32 {
            switch self {
            case .backups: return 0
            case .none(let code): return [10, 12].contains(code) ? code : 1
            case .refused, .noAnswer: return 1
            case .stopped: return Outcome.exitCancelled
            }
        }
    }

    /// What a try came to, handed over from its own thread.
    private final class Answer {
        private let lock = NSLock()
        private var value: (end: ChildProcess.End, output: Data)?
        private var refused = false
        func give(_ end: ChildProcess.End, _ output: Data) { lock.withLock { value = (end, output) } }
        var given: (end: ChildProcess.End, output: Data)? { lock.withLock { value } }

        /// restic's words are only looked through and never passed on: they can hold an address.
        func read(_ line: String) {
            guard line.contains("unexpected HTTP response (401)") || line.contains("unexpected HTTP response (403)") else { return }
            lock.withLock { refused = true }
        }
        var isRefused: Bool { lock.withLock { refused } }
    }

    /// Opens the repository and counts this Mac's backups in it. While it does no backup can start, so it has an end whatever
    /// restic does: SIGINT once the time is up or the owner cancels, SIGKILL `grace` seconds later, and as long after that it isn't
    /// waited for any more. An `ssh` that restic started can outlive it and keep its output open.
    private static func count(settings: Settings, access: RepositoryAccess, trial: Trial, patience: TimeInterval, grace: TimeInterval) -> Found {
        let child = ChildProcess(command: .count(settings: settings), access: access)
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        Thread.detachNewThread {
            var output = Data()
            let end = child.run(onStdout: { output.append(Data(($0 + "\n").utf8)) }, onStderr: answer.read)
            answer.give(end, output)
            done.signal()
        }
        let started = ProcessInfo.processInfo.systemUptime
        var told: TimeInterval?
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            let now = ProcessInfo.processInfo.systemUptime
            guard let since = told else {
                if trial.isStopped || now - started >= patience {
                    child.interrupt()
                    told = now
                }
                continue
            }
            if now - since >= grace { child.endAtOnce() }
            if now - since >= 2 * grace { break }
        }
        if trial.isStopped { return .stopped }
        guard let (end, output) = answer.given else { return .noAnswer(patience) }
        switch end {
        case .exit(0):
            guard let list = try? Snapshots.parse(output) else { return .none(0) }
            return .backups(list.count)
        case _ where told != nil: return .noAnswer(patience)
        case .exit(1) where answer.isRefused: return .refused
        case .exit(let code): return .none(code)
        case .signal, .notStarted: return .none(1)
        }
    }
}
