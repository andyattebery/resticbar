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
        resticbar-helper secrets write        saves the passwords and keys on its input, as JSON, in the keychain
        resticbar-helper check-settings       says what is wrong with the saved settings, and which key the keychain doesn't give
        resticbar-helper checks               asks Healthchecks for the server's checks, and prints them as JSON
        resticbar-helper silence              one round of work on the silence of a pause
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

    /// The line on this process's stderr.
    public static func toStderr(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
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
