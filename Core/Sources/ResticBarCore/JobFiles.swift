import CryptoKit
import Foundation

/// What the job files need from launchd. A test passes a stand-in.
public protocol Launchctl {
    func isLoaded(label: String) -> Bool
    func bootstrap(file: URL) -> Bool
    func bootout(label: String) -> Bool
    /// Starts a loaded job now, whatever its schedule says.
    func kickstart(label: String) -> Bool
    /// Sends a signal, named as launchctl names it, to a job that runs.
    func kill(label: String, signal: String) -> Bool
}

/// The real launchd, reached through /bin/launchctl. Only its exit code is used.
public struct SystemLaunchctl: Launchctl {
    public init() {}

    private var domain: String { "gui/\(getuid())" }

    public func isLoaded(label: String) -> Bool { run(["print", "\(domain)/\(label)"]) }
    public func bootstrap(file: URL) -> Bool { run(["bootstrap", domain, file.path]) }
    public func bootout(label: String) -> Bool { run(["bootout", "\(domain)/\(label)"]) }
    public func kickstart(label: String) -> Bool { run(["kickstart", "\(domain)/\(label)"]) }
    public func kill(label: String, signal: String) -> Bool { run(["kill", signal, "\(domain)/\(label)"]) }

    private func run(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// How one set's launchd job stands.
public struct JobState: Equatable {
    public var set: String
    public var fileExists: Bool
    public var loaded: Bool
    /// What macOS says about the job file: whether the owner has switched the app's background activity off.
    public var background: BackgroundStatus
    /// When its job file was written. nil without a file.
    public var written: Date?
    /// Whether launchd has the settings' schedule: the job file has it, and that file is the one that was loaded.
    /// Without a file or a loaded job that is another problem, and this says nothing of it.
    public var hasSchedule: Bool

    public init(set: String, fileExists: Bool, loaded: Bool, background: BackgroundStatus, written: Date? = nil,
                hasSchedule: Bool = true) {
        self.hasSchedule = hasSchedule
        self.written = written
        self.set = set
        self.fileExists = fileExists
        self.loaded = loaded
        self.background = background
    }

    /// The jobs of the settings' sets, in the settings' order.
    public static func read(settings: Settings, locations: Locations, launchctl: Launchctl,
                            backgroundItems: BackgroundItems) -> [JobState] {
        let store = StateStore(folder: locations.stateFolder)
        let hashes = JobFiles.loadedHashes(store)
        // Settings and jobs are saved one after the other. While that goes on nothing is amiss.
        let changing = FileLock.isHeld(at: store.settingsLockFile)
        return settings.sets.map { set in
            let file = locations.jobFile(forSet: set.name)
            let content = FileManager.default.contents(atPath: file.path)
            let loadedHash = hashes[Locations.label(forSet: set.name)]
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            return JobState(set: set.name, fileExists: attributes != nil,
                            loaded: launchctl.isLoaded(label: Locations.label(forSet: set.name)),
                            background: backgroundItems.status(ofJobFile: file),
                            written: attributes?[.modificationDate] as? Date,
                            hasSchedule: changing || content.map {
                                JobFiles.schedule(in: $0) == JobFiles.interval(set.schedule) && (loadedHash == nil || loadedHash == JobFiles.hash($0))
                            } ?? true)
        }
    }
}

/// Notices a schedule that launchd doesn't have, once that has lasted: a change takes a moment to get there.
public struct ScheduleWatch {
    /// How long it has to last while the Mac is awake. The menu bar item looks every 30 seconds.
    public static let patience: TimeInterval = 25
    private var seen: [String: TimeInterval] = [:]

    public init() {}

    /// One look at everything. `uptime` is a clock that stands still while the Mac sleeps. The sets, in the settings' order.
    public mutating func look(_ inputs: StatusInputs, uptime: TimeInterval) -> [String] {
        let now = inputs.jobs.filter { !$0.hasSchedule }.map { $0.set }
        seen = Dictionary(uniqueKeysWithValues: now.map { ($0, seen[$0] ?? uptime) })
        return now.filter { uptime - seen[$0]! >= ScheduleWatch.patience }
    }
}

/// The launchd job files, one for each set, written from the settings so that the schedule has one source.
public struct JobFiles {
    /// launchd's ProcessType for the jobs. nil leaves the key out.
    public static let processType: String? = nil

    public let locations: Locations
    public let launchctl: Launchctl
    public let backgroundItems: BackgroundItems
    /// The helper's own full path, which launchd starts.
    public let helperPath: String
    /// How long a job may take to end before it is loaded anew: restic has 60 seconds to stop (`ExitTimeOut`).
    public let patience: TimeInterval

    private var store: StateStore { StateStore(folder: locations.stateFolder) }

    public init(locations: Locations, launchctl: Launchctl, backgroundItems: BackgroundItems, helperPath: String, patience: TimeInterval = 65) {
        self.locations = locations
        self.launchctl = launchctl
        self.backgroundItems = backgroundItems
        self.helperPath = helperPath
        self.patience = patience
    }

    /// A schedule as launchd has it.
    static func interval(_ schedule: [Settings.ScheduleEntry]) -> [[String: Int]] {
        schedule.map { entry in
            var interval: [String: Int] = [:]
            interval["Minute"] = entry.minute
            interval["Hour"] = entry.hour
            interval["Day"] = entry.day
            interval["Weekday"] = entry.weekday
            interval["Month"] = entry.month
            return interval
        }
    }

    /// The schedule in a job file, in the same form.
    static func schedule(in file: Data) -> [[String: Int]] {
        let job = (try? PropertyListSerialization.propertyList(from: file, format: nil)) as? [String: Any]
        return job?["StartCalendarInterval"] as? [[String: Int]] ?? []
    }

    /// The job file of one set, as XML.
    public func plist(for set: Settings.BackupSet) -> Data {
        let log = locations.launchdLog(forSet: set.name).path
        var job: [String: Any] = [
            "Label": Locations.label(forSet: set.name),
            // This is what makes macOS count the job as the app's.
            "AssociatedBundleIdentifiers": Locations.bundleIdentifier,
            "ProgramArguments": [helperPath, "run", set.name],
            // Time for restic to stop cleanly before launchd kills the job.
            "ExitTimeOut": 60,
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
        // A set with an empty schedule has no start time: launchd never starts its job by itself, and
        // `launchctl kickstart` still does.
        if !set.schedule.isEmpty {
            job["StartCalendarInterval"] = JobFiles.interval(set.schedule)
        }
        if let type = JobFiles.processType {
            job["ProcessType"] = type
        }
        // A dictionary of strings, numbers and arrays always serializes.
        return (try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)) ?? Data()
    }

    /// `jobs write`: one file for each set. A file is replaced only when its content would change.
    /// A job file of the app whose set is gone from the settings is unloaded and deleted.
    public func write(settings: Settings) -> [String] {
        var said: [String] = []
        let manager = FileManager.default
        // launchd writes each job's own log file before the helper runs, so its folder has to be there.
        for folder in [locations.logFolder, locations.stateFolder, locations.launchAgentsFolder] {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for set in settings.sets {
            let file = locations.jobFile(forSet: set.name)
            let wanted = plist(for: set)
            if manager.contents(atPath: file.path) == wanted {
                said.append("unchanged: \(file.lastPathComponent)")
                continue
            }
            do {
                try wanted.write(to: file, options: .atomic)
                said.append("written: \(file.lastPathComponent)")
            } catch {
                said.append("could not write \(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let wantedNames = Set(settings.sets.map { locations.jobFile(forSet: $0.name).lastPathComponent })
        for name in ownJobFiles() where !wantedNames.contains(name) {
            let label = String(name.dropLast(".plist".count))
            if launchctl.isLoaded(label: label) { _ = launchctl.bootout(label: label) }
            try? manager.removeItem(at: locations.launchAgentsFolder.appendingPathComponent(name))
            forget(label: label)
            said.append("removed: \(name), its set is gone from the settings")
        }
        return said
    }

    /// `jobs load`: loads what isn't loaded. A loaded job whose file changed since it was loaded is unloaded
    /// and loaded again, which stops a run in progress. An unchanged one is left alone.
    public func load(settings: Settings) -> [String] {
        var said: [String] = []
        var hashes = loadedHashes()
        for set in settings.sets {
            let label = Locations.label(forSet: set.name)
            let file = locations.jobFile(forSet: set.name)
            guard let content = FileManager.default.contents(atPath: file.path) else {
                said.append("no job file for \(set.name): run `jobs write` first")
                continue
            }
            let hash = JobFiles.hash(content)
            if launchctl.isLoaded(label: label) {
                if hashes[label] == hash {
                    said.append("already loaded: \(label)")
                    continue
                }
                _ = launchctl.bootout(label: label)
                // launchd takes a moment to let a job go, and longer when its backup has to stop first.
                let end = Date().addingTimeInterval(patience)
                while launchctl.isLoaded(label: label), Date() < end {
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            if launchctl.bootstrap(file: file) {
                hashes[label] = hash
                said.append("loaded: \(label)")
            } else {
                // One that didn't go in time is still loaded, with its old schedule. Nothing has this for its hash.
                hashes[label] = launchctl.isLoaded(label: label) ? JobFiles.notThisOne : nil
                said.append("launchd refused to load \(label)")
            }
        }
        save(hashes)
        return said
    }

    /// `jobs unload`: unloads every job of the settings that is loaded.
    public func unload(settings: Settings) -> [String] {
        var said: [String] = []
        var hashes = loadedHashes()
        for set in settings.sets {
            let label = Locations.label(forSet: set.name)
            if launchctl.isLoaded(label: label) {
                said.append(launchctl.bootout(label: label) ? "unloaded: \(label)" : "launchd refused to unload \(label)")
            } else {
                said.append("not loaded: \(label)")
            }
            hashes[label] = nil
        }
        save(hashes)
        return said
    }

    /// `jobs status`: for each set, whether its job file exists, whether launchd has it loaded,
    /// and what macOS says about it.
    public func status(settings: Settings) -> [String] {
        JobState.read(settings: settings, locations: locations, launchctl: launchctl, backgroundItems: backgroundItems).map { job in
            "\(Locations.label(forSet: job.set)): file \(job.fileExists ? "there" : "missing"), "
                + "\(job.loaded ? "loaded" : "not loaded"), macOS: \(job.background.words)"
        }
    }

    // MARK: - what was loaded

    private func ownJobFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: locations.launchAgentsFolder.path)) ?? []
        return names.filter { $0.hasPrefix(Locations.jobLabelPrefix) && $0.hasSuffix(".plist") }.sorted()
    }

    /// state/jobs.json: for each label, the SHA-256 of the job file that was loaded.
    private func loadedHashes() -> [String: String] { JobFiles.loadedHashes(store) }

    static func loadedHashes(_ store: StateStore) -> [String: String] {
        store.read([String: String].self, from: store.jobsFile) ?? [:]
    }

    private func save(_ hashes: [String: String]) {
        try? store.makeFolder()
        try? store.write(hashes, to: store.jobsFile)
    }

    private func forget(label: String) {
        var hashes = loadedHashes()
        guard hashes[label] != nil else { return }
        hashes[label] = nil
        save(hashes)
    }

    /// Whether a line of `write` or `load` says that something didn't work. The commands exit with 0 all the same: `jobs write`
    /// goes on with the other sets.
    static func isFailure(_ line: String) -> Bool {
        ["could not write ", "launchd refused to load ", "no job file for "].contains { line.hasPrefix($0) }
    }

    private static let notThisOne = "-"

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
