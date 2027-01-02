import Foundation

/// A restore that the menu bar item started, in plain values. It is in the menu bar item's memory: no file tells of it.
public struct RestoreStatus: Equatable {
    /// The line of the restore that runs now, as its window has it. nil when none runs.
    public var running: String?
    /// Whether "Cancel Restore" asks first: files are being written.
    public var cancelAsksFirst: Bool
    /// How the last restore ended, while nobody has seen that in its window (`BackupsFlow.hasUnseenEnd`).
    public var last: String?

    public init(running: String? = nil, cancelAsksFirst: Bool = false, last: String? = nil) {
        self.running = running
        self.cancelAsksFirst = cancelAsksFirst
        self.last = last
    }
}

/// Everything the menu shows, read at one moment.
public struct StatusInputs: Equatable {
    /// The settings, or the list of what is wrong with them.
    public var settings: SettingsResult
    /// The runs that a helper is working on right now, by set name.
    public var liveRuns: [RunState]
    /// The settings' sets whose helper is alive without a run on record: it is at its very start, or it has
    /// written its result and is still asking the repository. launchd starts no second one meanwhile.
    public var finishing: [String]
    /// The last finished run of each of the settings' sets.
    public var lastResults: [String: LastResult]
    /// The launchd job of each of the settings' sets, in the settings' order.
    public var jobs: [JobState]
    public var repository: RepositoryState?
    public var alerts: AlertsState
    /// pause.json, if there is one.
    public var pause: PauseState?
    /// pause-script.json: the last call of the pause script, when it failed or was cut off.
    public var pauseScript: PauseScriptState?
    /// The last ping of each of the settings' sets that has a ping URL.
    public var pings: [String: PingState]
    /// The sets whose next backup was due and hasn't come. The menu bar item keeps count of the time and puts them here.
    public var late: [LateBackup]
    /// The sets whose schedule launchd doesn't have, and hasn't had for a while. `ScheduleWatch` finds them.
    public var behind: [String]
    /// Plain lines from the menu bar item itself. They are shown as they are and are never a problem.
    public var notes: [String]
    /// The restore that runs, and the last one's line. The menu bar item keeps them in memory and puts them here.
    public var restore: RestoreStatus
    /// restore.json, when it is there and no restore runs: a restore into a new folder that didn't finish.
    public var unfinishedRestore: RestoreRecord?
    /// restore.json's path, when it is there, no restore runs, and it can't be read.
    public var unreadableRestoreRecord: String?

    public init(settings: SettingsResult, liveRuns: [RunState] = [], finishing: [String] = [],
                lastResults: [String: LastResult] = [:], jobs: [JobState] = [], repository: RepositoryState? = nil,
                alerts: AlertsState = AlertsState(), pause: PauseState? = nil, pauseScript: PauseScriptState? = nil, pings: [String: PingState] = [:],
                late: [LateBackup] = [], behind: [String] = [], notes: [String] = [], restore: RestoreStatus = RestoreStatus(),
                unfinishedRestore: RestoreRecord? = nil) {
        self.restore = restore
        self.unfinishedRestore = unfinishedRestore
        self.behind = behind
        self.late = late
        self.pause = pause
        self.pauseScript = pauseScript
        self.pings = pings
        self.settings = settings
        self.liveRuns = liveRuns
        self.finishing = finishing
        self.lastResults = lastResults
        self.jobs = jobs
        self.repository = repository
        self.alerts = alerts
        self.notes = notes
    }

    /// The settings' sets, or none when the settings are wrong.
    public var sets: [Settings.BackupSet] {
        if case .ok(let settings) = settings { return settings.sets }
        return []
    }
}

/// Reads what the menu shows from the settings, the state folder, launchd and macOS.
public struct StatusReader {
    public let locations: Locations
    public let launchctl: Launchctl
    public let backgroundItems: BackgroundItems

    private var store: StateStore { StateStore(folder: locations.stateFolder) }

    public init(locations: Locations, launchctl: Launchctl, backgroundItems: BackgroundItems) {
        self.locations = locations
        self.launchctl = launchctl
        self.backgroundItems = backgroundItems
    }

    /// Everything. It starts launchctl once for each set and asks macOS, so it isn't for the main thread.
    public func read() -> StatusInputs {
        let settings = SettingsReader.read(locations: locations)
        var jobs: [JobState] = []
        if case .ok(let right) = settings {
            jobs = JobState.read(settings: right, locations: locations, launchctl: launchctl, backgroundItems: backgroundItems)
        }
        return readState(into: StatusInputs(settings: settings, jobs: jobs))
    }

    /// Only the state files again, with the settings and the jobs as they were read before.
    /// This is what changes while a backup runs.
    public func readState(into inputs: StatusInputs) -> StatusInputs {
        var next = inputs
        next.liveRuns = liveRuns()
        next.finishing = inputs.sets.map { $0.name }.filter { name in
            !next.liveRuns.contains { $0.set == name } && FileLock.isHeld(at: store.setLockFile(set: name))
        }
        next.lastResults = [:]
        for set in inputs.sets {
            next.lastResults[set.name] = store.read(LastResult.self, from: store.lastFile(set: set.name))
        }
        next.repository = store.read(RepositoryState.self, from: store.repositoryFile)
        next.alerts = store.read(AlertsState.self, from: store.alertsFile) ?? AlertsState()
        next.pause = Pause.read(store: store)
        next.pauseScript = failedScript()
        next.pings = [:]
        for set in inputs.sets where set.pingURL != nil {
            next.pings[set.name] = store.read(PingState.self, from: store.pingFile(set: set.name))
        }
        next.unfinishedRestore = RestoreRecord.unfinished(store: store)
        next.unreadableRestoreRecord = RestoreRecord.unreadable(store: store)
        return next
    }

    /// A call of the pause script without an end is none while somebody still makes it. Else it was cut off.
    private func failedScript() -> PauseScriptState? {
        guard var state = store.read(PauseScriptState.self, from: store.pauseScriptFile) else { return nil }
        if state.failed == nil {
            guard !FileLock.isHeld(at: store.pauseScriptLockFile) else { return nil }
            // It can have ended since the file was read.
            guard store.read(PauseScriptState.self, from: store.pauseScriptFile) == state else { return failedScript() }
            state.failed = PauseScriptState.interruptedText
        }
        return state
    }

    /// The runs a helper is working on. They come from the state folder's own files, so a run is found
    /// also when the settings are wrong or no longer have its set. A `run-<set>.json` whose set's lock
    /// nobody holds was left over by a killed run: it isn't shown, and it isn't deleted, because the
    /// helper's next run records it as interrupted.
    func liveRuns() -> [RunState] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: store.folder.path)) ?? []
        var runs: [RunState] = []
        for name in names.sorted() where name.hasPrefix("run-") && name.hasSuffix(".json") {
            let set = String(name.dropFirst("run-".count).dropLast(".json".count))
            guard Settings.isValidSetName(set), FileLock.isHeld(at: store.setLockFile(set: set)),
                  let state = store.read(RunState.self, from: store.runFile(set: set)), state.set == set else { continue }
            runs.append(state)
        }
        return runs
    }
}
