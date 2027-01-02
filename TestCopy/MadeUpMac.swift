import AppKit
@testable import ResticBarCore

/// The Mac that the test copy works on: a home folder, settings, a keychain and launchd, all in the run's folder or in memory.
final class MadeUpMac {
    static let shared = MadeUpMac()

    let locations: Locations
    let preferences = MadeUpPreferences()
    let keychain = MadeUpKeychain()
    let launchd = MadeUpLaunchd()
    let backgroundItems = MadeUpBackgroundItems()
    var notificationsAreOn = true
    /// Why the pause script fails, and whether pings do.
    var scriptFails: String?
    var pingsFail = false
    /// Added to the time that the Mac has been awake. An overdue backup is said only after a while of that.
    var laterBy: TimeInterval = 0

    var home: String { locations.home.path }
    var store: StateStore { StateStore(folder: locations.stateFolder) }
    var jobs: JobFiles { JobFiles(locations: locations, launchctl: launchd, backgroundItems: backgroundItems, helperPath: "/made-up/resticbar-helper", patience: 1) }

    static let password = "made-up-password"
    let asking = DispatchQueue(label: "made-up-mac")

    private init() {
        if let why = Refusal.why(identifier: Bundle.main.bundleIdentifier, home: Run.path("home"), repository: Run.path("repo")) {
            fputs("The test copy doesn't start: \(why)\n", stderr)
            exit(Refusal.exitCode)
        }
        locations = Locations(home: URL(fileURLWithPath: Run.path("home"), isDirectory: true), preferences: preferences)
        // For every restic that is started from here.
        setenv("RESTIC_CACHE_DIR", Run.path("cache"), 1)
        setenv("TMPDIR", Run.path("tmp") + "/", 1)
        try? store.makeFolder()
        setUp()
    }

    private var list: URL { locations.supportFolder.appendingPathComponent("excludes") }
    /// What is excluded from Home. A state about files that couldn't be read starts with this again, whatever was excluded since.
    func writeTheList() { try? "\(home)/Library/Caches\n\(home)/Big\n*.tmp\n".write(to: list, atomically: true, encoding: .utf8) }

    /// What an installer does: the settings, the secrets, and a job for each set.
    private func setUp() {
        keychain.values = [.repository: Run.path("repo"), .password: MadeUpMac.password]
        writeTheList()
        let script = home + "/.local/bin/backup-pause"
        try? FileManager.default.createDirectory(atPath: home + "/.local/bin", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: script, contents: Data("#!/bin/sh\n# The test copy never starts it.\n".utf8), attributes: [.posixPermissions: 0o755])
        let settings: [String: Any] = [
            "version": 2, "restic": Run.path("restic"), "repository": ["host": "example-mac", "lockWaitMinutes": 360], "openAtLogin": true, "pauseChoicesDays": [1, 3, 7],
            "pauseScript": "~/.local/bin/backup-pause",
            "sets": [
                ["name": "home", "title": "Home", "paths": ["~"], "excludeFiles": [list.path], "skipCloudOnlyFiles": true, "schedule": [["minute": 0]],
                 "pingURL": "https://healthchecks.example.com/ping/0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"] as [String: Any],
                ["name": "containers", "title": "Containers", "paths": ["~/Library/Containers"], "excludeFiles": [String](), "skipCloudOnlyFiles": true,
                 "schedule": [["hour": 12, "minute": 30]]],
            ],
        ]
        let code = Installing.writeSettings(json: (try? JSONSerialization.data(withJSONObject: settings)) ?? Data(), locations: locations) { Run.note("settings write: \($0)") }
        if code != 0 { Run.note("!! the made-up settings are wrong") }
        loadTheJobs()
    }

    func loadTheJobs() {
        guard case .ok(let settings) = SettingsReader.read(locations: locations) else { return }
        _ = jobs.write(settings: settings)
        _ = jobs.load(settings: settings)
    }

    // MARK: - a broken Mac

    private var whole: (settings: [String: Any], secrets: [Secret: String])?

    /// Before a state takes settings or secrets away: they are put back with the next state.
    func remember() { whole = (preferences.values, keychain.values) }

    func mend() {
        for name in ["locked", "gone"] { flag(name, false) }
        letFoldersBeRead(true)
        laterBy = 0
        scriptFails = nil
        pingsFail = false
        notificationsAreOn = true
        backgroundItems.switchedOff = []
        keychain.isLocked = false
        if let whole {
            preferences.values = whole.settings
            keychain.values = whole.secrets
        }
        whole = nil
        loadTheJobs()
    }

    /// The restic of the settings looks for these (`TestCopy/restic`).
    func flag(_ name: String, _ on: Bool = true) {
        if on { FileManager.default.createFile(atPath: Run.path(name), contents: nil) } else { unlink(Run.path(name)) }
    }

    /// The owner's script: nothing is started, whatever file is chosen.
    func pauseScript(_ path: String, _ locations: Locations) -> PauseScript {
        var script = PauseScript(path: path, locations: locations)
        script.standIn = { event in
            Run.note("the pause script would be started: \(event.arguments.joined(separator: " "))")
            return self.scriptFails
        }
        return script
    }

    /// Full Disk Access: whether the folder can be listed by which the app tells it.
    func letFoldersBeRead(_ allowed: Bool) {
        try? FileManager.default.createDirectory(at: locations.protectedFolder, withIntermediateDirectories: true)
        chmod(locations.protectedFolder.path, allowed ? 0o700 : 0)
    }

    /// Something new in the home folder, so that there is a backup to watch.
    func record(megabytes: Int) {
        let folder = home + "/Movies/Recordings"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        var bytes = Data(count: megabytes * 1_000_000)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        try? bytes.write(to: URL(fileURLWithPath: folder + "/latest recording.mov"))
    }
}

final class MadeUpPreferences: PreferenceStore {
    private let lock = NSLock()
    private var kept: [String: Any] = [:]
    var values: [String: Any] {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }

    func read(_ keys: [String]) -> [String: Any] { values.filter { keys.contains($0.key) } }

    func write(_ new: [String: Any], removing keys: [String]) -> Bool {
        lock.withLock {
            kept.merge(new) { $1 }
            keys.forEach { kept[$0] = nil }
        }
        return true
    }
}

final class MadeUpKeychain: SecretStore {
    private let lock = NSLock()
    private var kept: [Secret: String] = [:]
    private var locked = false
    var values: [Secret: String] {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }
    var isLocked: Bool {
        get { lock.withLock { locked } }
        set { lock.withLock { locked = newValue } }
    }

    func read(_ secret: Secret) -> Result<String, SecretRefusal> { isLocked ? .failure(.locked) : values[secret].map { .success($0) } ?? .failure(.missing) }
    func save(_ value: String, as secret: Secret) -> SecretRefusal? {
        guard !isLocked else { return .locked }
        values[secret] = value
        return nil
    }
    func remove(_ secret: Secret) -> Result<Bool, SecretRefusal> {
        guard !isLocked else { return .failure(.locked) }
        defer { values[secret] = nil }
        return .success(values[secret] != nil)
    }
    func remove(named name: String) -> Result<Bool, SecretRefusal> { isLocked ? .failure(.locked) : .success(false) }
    func written(_ secret: Secret) -> Date? { nil }
}

/// launchd's part: a start runs the core's own code for a backup in this process, with the real restic. No clock starts one.
final class MadeUpLaunchd: Launchctl {
    private let lock = NSLock()
    private var loaded: Set<String> = []
    private var running: [String: BackupRun] = [:]

    func isLoaded(label: String) -> Bool { lock.withLock { loaded.contains(label) } }
    func bootstrap(file: URL) -> Bool {
        lock.withLock { _ = loaded.insert(file.deletingPathExtension().lastPathComponent) }
        return true
    }
    func bootout(label: String) -> Bool { lock.withLock { loaded.remove(label) != nil } }

    func kickstart(label: String) -> Bool {
        guard isLoaded(label: label) else { return false }
        let mac = MadeUpMac.shared, set = String(label.dropFirst(Locations.jobLabelPrefix.count))
        // restic's upload is slowed down, so this takes some seconds to back up: fewer for the trial.
        if set == "home" { mac.record(megabytes: Run.trial == nil ? 120 : 30) }
        let run = BackupRun(setName: set, environment: RunEnvironment(locations: mac.locations, secrets: mac.keychain, keepAwake: NoKeepAwake(), web: MadeUpWeb(), launchctl: self, pauseScript: mac.pauseScript))
        lock.withLock { running[label] = run }
        Thread.detachNewThread {
            let code = run.run()
            self.lock.withLock { if self.running[label] === run { self.running[label] = nil } }
            Run.note("a backup of \(set) ended with \(code)")
        }
        return true
    }

    func kill(label: String, signal: String) -> Bool {
        let run = lock.withLock { running[label] }
        run?.cancel()
        return run != nil
    }
}

final class MadeUpBackgroundItems: BackgroundItems {
    /// The names of job files that the owner has switched off in System Settings.
    var switchedOff: Set<String> = []
    func status(ofJobFile file: URL) -> BackgroundStatus { switchedOff.contains(file.lastPathComponent) ? .requiresApproval : .enabled }
}

struct NoKeepAwake: KeepAwake {
    func begin() {}
    func end() {}
}

/// Nothing leaves the Mac. A ping is taken, so that a good one can be seen, and everything else gets no answer.
struct MadeUpWeb: WebTransport {
    func send(_ request: WebRequest) -> Result<WebAnswer, WebFailure> {
        guard request.method == "GET" else { return .failure(WebFailure("no network in the test copy")) }
        return .success(WebAnswer(status: MadeUpMac.shared.pingsFail ? 404 : 200))
    }
}
