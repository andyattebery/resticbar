import Foundation

/// The helper's commands other than `run` and `jobs`. Each returns what the helper exits with.
public enum Commands {
    public static let usage = """
        resticbar-helper run <set>            one backup of one set; this is what launchd starts
        resticbar-helper restic <arguments…>  restic with the repository and the password from the settings
        resticbar-helper snapshots            lists the backups as JSON, and refreshes state/repository.json
        resticbar-helper jobs write           writes one launchd job file for each set, from the settings
        resticbar-helper jobs load            loads the job files into launchd
        resticbar-helper jobs unload          unloads them
        resticbar-helper jobs status          for each job: its file, whether it is loaded, and what macOS says
        resticbar-helper settings check       checks the settings on its input, as JSON, and saves nothing
        resticbar-helper settings write       checks the settings on its input, as JSON, and saves them
        resticbar-helper settings change      makes one change to the saved settings, as JSON on its input. For the settings window
        resticbar-helper settings changes     what was changed since an installer saved the settings, as JSON
        resticbar-helper secrets write        saves the passwords and keys on its input, as JSON, in the keychain
        resticbar-helper secrets set          saves one or more of the services' keys on its input. For the settings window
        resticbar-helper secrets status       which of the passwords and keys the keychain gives
        resticbar-helper secrets show         the passwords and keys, as JSON. For the settings window: only the app gets an answer
        resticbar-helper repository set       tries an address, a password or a host name on its input, and saves them. For the settings window
        resticbar-helper sizes                measures the entries on its input, as a JSON list. For the settings window
        resticbar-helper check-settings       says what is wrong with the saved settings, and which key the keychain doesn't give
        resticbar-helper checks               asks Healthchecks for the server's checks, and prints them as JSON
        resticbar-helper silence              one round of work on the silence of a pause
        resticbar-helper list <backup> <path>…       what is in these folders of a backup
        resticbar-helper search <text> <backup>…     what has the text in its name, one backup after the other
        resticbar-helper versions <file> <backup>…   the file as each of these backups has it
        resticbar-helper compare <older> <newer>     what is new, changed and gone from one backup to another
        resticbar-helper fetch <backup> <file> <size> <target>
                                              one file's content into a new file
        resticbar-helper restore check        says what the restore on its input, as JSON, would do
        resticbar-helper restore write        does the restore on its input, as JSON
        resticbar-helper restore look         says what is in the folder of the unfinished restore on its input, as JSON
        resticbar-helper version
        """

    public static func version() -> String {
        "resticbar-helper \(ResticBarVersion.current)"
    }

    /// Prints what is wrong with the saved settings and which of the secrets they need can't be read, or that nothing is.
    public static func checkSettings(locations: Locations, secrets: SecretStore, say: (String) -> Void) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        var refused = false
        for secret in Secret.needed(by: settings) {
            guard case .failure(let why) = secrets.read(secret) else { continue }
            refused = true
            say("the keychain doesn't give \(secret.rawValue): \(why.words)")
            // The next one would wait as long again.
            if why == .noAnswer { break }
        }
        if refused { return Outcome.exitKeychain }
        say("settings: ok")
        return 0
    }

    /// Any restic command with the app's repository and password, with the terminal's own input and output.
    /// `complain` gets why restic wasn't started, when the keychain is the reason: it isn't restic's output.
    public static func restic(arguments: [String], locations: Locations, secrets: SecretStore, say: (String) -> Void,
                              complain: (String) -> Void = toStderr) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        guard let access = access(secrets, complain: complain) else { return Outcome.exitKeychain }
        let child = ChildProcess(command: .passthrough(settings: settings, arguments: arguments), access: access)
        return code(child.runInherited(), say: say)
    }

    /// Asks Healthchecks once and prints its answer as one line of JSON. Only the helper can read the key, so the menu bar
    /// item has it asked this way. Without Healthchecks in the settings there is nothing to ask, and nothing is printed.
    public static func checks(locations: Locations, secrets: SecretStore, web: WebTransport, clock: () -> Date = Date.init,
                              say: (String) -> Void) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        guard let healthchecks = settings.healthchecks else { return 0 }
        let results = HealthchecksClient(settings: healthchecks, secrets: secrets, transport: web).ask(now: clock())
        say(String(decoding: results.json(), as: UTF8.self))
        return 0
    }

    /// One round of work on the silence of a pause, for the menu bar item. What it does is in the helper's log.
    public static func silence(locations: Locations, secrets: SecretStore, web: WebTransport, clock: @escaping () -> Date = Date.init,
                               say: (String) -> Void) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        let log = Log(file: locations.logFile, clock: clock)
        Pause.tend(grafana: settings.grafana, secrets: secrets, host: settings.repository.host, store: StateStore(folder: locations.stateFolder),
                   transport: web, now: clock(), say: { log.write(set: nil, $0) })
        return 0
    }

    /// Prints every backup the repository has under the settings' host name, as restic's JSON,
    /// and refreshes repository.json from it.
    public static func snapshots(locations: Locations, secrets: SecretStore, clock: () -> Date = Date.init, say: (String) -> Void,
                                 complain: (String) -> Void = toStderr) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        guard let access = access(secrets, complain: complain) else { return Outcome.exitKeychain }
        let store = StateStore(folder: locations.stateFolder)
        try? store.makeFolder()
        var output = Data()
        let began = clock()
        let child = ChildProcess(command: .snapshots(settings: settings, latestOnly: false), access: access)
        let end = child.run(onStdout: { output.append(Data(($0 + "\n").utf8)) },
                            onStderr: toStderr)
        Snapshots.record(output: end == .exit(0) ? output : nil, settings: settings, store: store, began: began, now: clock())
        if end == .exit(0) {
            say(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines))
        }
        return code(end, say: say)
    }

    /// The commands that read a backup or restore from one. nil: a wrong call, and nothing was started.
    /// `input` is read only by `restore`.
    public static func backup(arguments: [String], input: () -> Data, locations: Locations, secrets: SecretStore, lines: LineWriter,
                              cancellation: Cancellation, environment: [String: String]? = nil,
                              complain: @escaping (String) -> Void = toStderr) -> Int32? {
        guard let call = BackupCall(arguments: arguments) else { return nil }
        // Nobody reads: what is running is stopped.
        lines.onGone = { cancellation.cancel() }
        guard let settings = settings(locations: locations, say: complain) else { return Outcome.exitBadSettings }
        var request: RestoreRequest?
        if call.isRestore {
            do {
                request = try RestoreRequest.read(input())
            } catch {
                complain((error as? RestoreRequest.Wrong)?.why ?? error.localizedDescription)
                return Outcome.exitUsage
            }
        }
        guard let access = access(secrets, complain: complain) else { return Outcome.exitKeychain }
        let session = ResticSession(settings: settings, access: access, environment: environment, cancellation: cancellation, lines: lines, complain: complain)
        let reading = BackupReading(session: session)
        let code: Int32
        switch call {
        case .list(let backup, let paths): code = reading.list(backup: backup, paths: paths)
        case .search(let text, let backups): code = reading.search(text: text, backups: backups)
        case .versions(let file, let backups): code = reading.versions(file: file, backups: backups)
        case .compare(let older, let newer): code = reading.compare(older: older, newer: newer)
        case .fetch(let backup, let file, let size, let target): code = reading.fetch(backup: backup, file: file, size: size, target: target)
        case .restore(let writes):
            let run = RestoreRun(request: request!, session: session, locations: locations)
            return writes ? run.write() : run.check()
        case .restoreLook:
            return RestoreRun(request: request!, session: session, locations: locations).look()
        }
        // The last lines can have been the ones that nobody read.
        return code == 0 && cancellation.isCancelled ? Outcome.exitCancelled : code
    }

    /// The line on this process's stderr.
    public static func toStderr(_ text: String) {
        // Not with `FileHandle`, which ends the process when nobody reads any more.
        _ = LineWriter.write(Data((text + "\n").utf8), to: STDERR_FILENO)
    }

    private static func access(_ secrets: SecretStore, complain: (String) -> Void) -> RepositoryAccess? {
        switch RepositoryAccess.read(from: secrets) {
        case .success(let access):
            return access
        case .failure(let missing):
            complain(missing.message)
            return nil
        }
    }

    private static func settings(locations: Locations, say: (String) -> Void) -> Settings? {
        switch SettingsReader.read(locations: locations) {
        case .ok(let settings):
            return settings
        case .wrong(let problems):
            problems.forEach(say)
            return nil
        }
    }

    private static func code(_ end: ChildProcess.End, say: (String) -> Void) -> Int32 {
        switch end {
        case .exit(let code):
            return code
        case .signal(let signal):
            say("restic was ended by signal \(signal)")
            return 1
        case .notStarted(let why):
            say("restic could not be started: \(why)")
            return 1
        }
    }
}

/// One of the calls that read a backup or restore, with its arguments checked.
enum BackupCall: Equatable {
    case list(backup: String, paths: [String])
    case search(text: String, backups: [String])
    case versions(file: String, backups: [String])
    case compare(older: String, newer: String)
    case fetch(backup: String, file: String, size: Int, target: String)
    case restore(writes: Bool)
    /// What is in the folder of a restore that didn't finish. It writes nothing.
    case restoreLook

    /// It reads a restore's request on its input.
    var isRestore: Bool {
        switch self {
        case .restore, .restoreLook: return true
        default: return false
        }
    }

    init?(arguments: [String]) {
        guard let command = arguments.first else { return nil }
        let rest = Array(arguments.dropFirst())
        let areBackups = { (texts: ArraySlice<String>) in !texts.isEmpty && texts.allSatisfy(RestoreRequest.isBackup) }
        switch command {
        case "list":
            let paths = rest.dropFirst().compactMap(PathText.clean)
            guard areBackups(rest.prefix(1)), !paths.isEmpty, paths.count == rest.count - 1 else { return nil }
            self = .list(backup: rest[0], paths: paths)
        case "search":
            guard let text = rest.first, !text.isEmpty, !text.utf8.contains(47), areBackups(rest.dropFirst()) else { return nil }
            self = .search(text: text, backups: Array(rest.dropFirst()))
        case "versions":
            guard let file = rest.first.flatMap(PathText.clean), file != "/", areBackups(rest.dropFirst()) else { return nil }
            self = .versions(file: file, backups: Array(rest.dropFirst()))
        case "compare":
            guard rest.count == 2, areBackups(rest[...]) else { return nil }
            self = .compare(older: rest[0], newer: rest[1])
        case "fetch":
            guard rest.count == 4, areBackups(rest.prefix(1)), let file = PathText.clean(rest[1]), file != "/", let size = Int(rest[2]), size >= 0,
                  let target = PathText.clean(rest[3]), target != "/" else { return nil }
            self = .fetch(backup: rest[0], file: file, size: size, target: target)
        case "restore":
            guard rest == ["check"] || rest == ["write"] || rest == ["look"] else { return nil }
            self = rest == ["look"] ? .restoreLook : .restore(writes: rest == ["write"])
        default: return nil
        }
    }
}
