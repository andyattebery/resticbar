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

    /// What an installer does: the settings, the secrets, and a job for each set.
    private func setUp() {
        keychain.values = [.repository: Run.path("repo"), .password: MadeUpMac.password]
        let list = locations.supportFolder.appendingPathComponent("excludes").path
        try? "\(home)/Library/Caches\n\(home)/Big\n*.tmp\n".write(toFile: list, atomically: true, encoding: .utf8)
        let settings: [String: Any] = [
            "version": 2, "restic": Run.path("restic"), "repository": ["host": "example-mac", "lockWaitMinutes": 360], "openAtLogin": true, "pauseChoicesDays": [1, 3, 7],
            "sets": [
                ["name": "home", "title": "Home", "paths": ["~"], "excludeFiles": [list], "skipCloudOnlyFiles": true, "schedule": [["minute": 0]]] as [String: Any],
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
        let run = BackupRun(setName: set, environment: RunEnvironment(locations: mac.locations, secrets: mac.keychain, keepAwake: NoKeepAwake(), web: NoNetwork(), launchctl: self))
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

struct NoNetwork: WebTransport {
    func send(_ request: WebRequest) -> Result<WebAnswer, WebFailure> { .failure(WebFailure("no network in the test copy")) }
}
