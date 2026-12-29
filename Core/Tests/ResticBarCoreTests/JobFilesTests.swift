import XCTest
@testable import ResticBarCore

final class JobFilesTests: XCTestCase {
    private var home: TestHome!
    private var launchctl: FakeLaunchctl!
    private var background: FakeBackgroundItems!
    private var jobs: JobFiles!
    private let label = "io.github.andyattebery.resticbar.backup.home"

    override func setUpWithError() throws {
        home = try TestHome()
        launchctl = FakeLaunchctl()
        background = FakeBackgroundItems()
        jobs = JobFiles(locations: home.locations, launchctl: launchctl, backgroundItems: background,
                        helperPath: "/Applications/ResticBar.app/Contents/MacOS/resticbar-helper")
    }

    override func tearDown() {
        home.remove()
    }

    private func jobFile(_ set: String = "home") -> URL { home.locations.jobFile(forSet: set) }

    private func twoSets() throws -> Settings {
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        var second = sets[0]
        second["name"] = "containers"
        second["schedule"] = [["hour": 12, "minute": 30], ["weekday": 0, "day": 1, "month": 6]]
        sets.append(second)
        object["sets"] = sets
        try home.writeSettings(object)
        return try home.settings()
    }

    func testTheJobFileKeyByKey() throws {
        let settings = try twoSets()
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: jobs.plist(for: settings.sets[1]), format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, "io.github.andyattebery.resticbar.backup.containers")
        XCTAssertEqual(plist["AssociatedBundleIdentifiers"] as? String, "io.github.andyattebery.resticbar")
        XCTAssertEqual(plist["ProgramArguments"] as? [String],
                       ["/Applications/ResticBar.app/Contents/MacOS/resticbar-helper", "run", "containers"])
        XCTAssertEqual(plist["StartCalendarInterval"] as? [[String: Int]],
                       [["Hour": 12, "Minute": 30], ["Weekday": 0, "Day": 1, "Month": 6]])
        XCTAssertEqual(plist["ExitTimeOut"] as? Int, 60)
        let log = home.root.path + "/Library/Logs/ResticBar/launchd-containers.log"
        XCTAssertEqual(plist["StandardOutPath"] as? String, log)
        XCTAssertEqual(plist["StandardErrorPath"] as? String, log)
        XCTAssertNil(plist["RunAtLoad"])
        XCTAssertEqual(plist["ProcessType"] as? String, JobFiles.processType)
        XCTAssertEqual(plist.count, JobFiles.processType == nil ? 7 : 8)

        let hourly = try XCTUnwrap(PropertyListSerialization.propertyList(from: jobs.plist(for: settings.sets[0]), format: nil) as? [String: Any])
        XCTAssertEqual(hourly["StartCalendarInterval"] as? [[String: Int]], [["Minute": 0]])
    }

    /// A set with an empty schedule has a job without a start time: launchd never starts it by itself.
    func testAnEmptyScheduleLeavesTheStartTimeOut() throws {
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        sets[0]["schedule"] = [[String: Int]]()
        object["sets"] = sets
        try home.writeSettings(object)
        let settings = try home.settings()
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: jobs.plist(for: settings.sets[0]), format: nil) as? [String: Any])
        XCTAssertNil(plist["StartCalendarInterval"])
        XCTAssertNil(plist["RunAtLoad"])
        XCTAssertEqual(plist["Label"] as? String, label)
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/Applications/ResticBar.app/Contents/MacOS/resticbar-helper", "run", "home"])
        XCTAssertEqual(plist.count, JobFiles.processType == nil ? 6 : 7)
        // It is written and loaded like any other, so "Back Up Now" can start it.
        XCTAssertEqual(jobs.write(settings: settings).count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: jobFile().path))
    }

    func testWriteMakesTheFoldersAndOneFileForEachSet() throws {
        let settings = try twoSets()
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.locations.logFolder.path))
        let said = jobs.write(settings: settings)
        XCTAssertEqual(said, ["written: \(label).plist", "written: io.github.andyattebery.resticbar.backup.containers.plist"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.locations.logFolder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.locations.stateFolder.path))
        XCTAssertEqual(FileManager.default.contents(atPath: jobFile().path), jobs.plist(for: settings.sets[0]))
        XCTAssertTrue(launchctl.calls.isEmpty)
    }

    func testAnUnchangedFileIsNotWrittenAgain() throws {
        let settings = try home.settings()
        _ = jobs.write(settings: settings)
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: jobFile().path)
        XCTAssertEqual(jobs.write(settings: settings), ["unchanged: \(label).plist"])
        let after = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: jobFile().path)[.modificationDate] as? Date)
        XCTAssertEqual(after, old)
    }

    func testASetThatIsGoneIsUnloadedAndDeleted() throws {
        let both = try twoSets()
        _ = jobs.write(settings: both)
        _ = jobs.load(settings: both)
        launchctl.calls = []
        try home.writeSettings(home.settingsObject())
        let said = jobs.write(settings: try home.settings())
        XCTAssertTrue(said.contains("removed: io.github.andyattebery.resticbar.backup.containers.plist, its set is gone from the settings"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: jobFile("containers").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: jobFile().path))
        XCTAssertEqual(launchctl.calls, ["bootout io.github.andyattebery.resticbar.backup.containers"])
    }

    /// A job file of another program in the same folder is never touched.
    func testOtherProgramsJobFilesAreLeftAlone() throws {
        let other = home.locations.launchAgentsFolder.appendingPathComponent("com.example.other.plist")
        try FileManager.default.createDirectory(at: home.locations.launchAgentsFolder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: other)
        _ = jobs.write(settings: try home.settings())
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testLoad() throws {
        let settings = try home.settings()
        _ = jobs.write(settings: settings)

        XCTAssertEqual(jobs.load(settings: settings), ["loaded: \(label)"])
        XCTAssertEqual(launchctl.calls, ["bootstrap \(label)"])

        // Unchanged and loaded: left alone.
        launchctl.calls = []
        XCTAssertEqual(jobs.load(settings: settings), ["already loaded: \(label)"])
        XCTAssertTrue(launchctl.calls.isEmpty)

        // Its file changed: unloaded and loaded again.
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        sets[0]["schedule"] = [["minute": 15]]
        object["sets"] = sets
        try home.writeSettings(object)
        let changed = try home.settings()
        _ = jobs.write(settings: changed)
        XCTAssertEqual(jobs.load(settings: changed), ["loaded: \(label)"])
        XCTAssertEqual(launchctl.calls, ["bootout \(label)", "bootstrap \(label)"])

        // Loaded by something else, so with no record of what was loaded: it counts as changed.
        launchctl.calls = []
        home.store.remove(home.store.jobsFile)
        XCTAssertEqual(jobs.load(settings: changed), ["loaded: \(label)"])
        XCTAssertEqual(launchctl.calls, ["bootout \(label)", "bootstrap \(label)"])
    }

    /// A job whose backup has to stop first goes only after a while, and the new one is loaded then.
    func testAJobThatTakesItsTimeToEnd() throws {
        let settings = try home.settings()
        _ = jobs.write(settings: settings)
        _ = jobs.load(settings: settings)
        home.store.remove(home.store.jobsFile)
        launchctl.lingers = 0.5
        var began = Date()
        XCTAssertEqual(jobs.load(settings: settings), ["loaded: \(label)"])
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        // One that doesn't end at all isn't waited for forever.
        home.store.remove(home.store.jobsFile)
        launchctl.lingers = 60
        began = Date()
        let impatient = JobFiles(locations: home.locations, launchctl: launchctl, backgroundItems: background, helperPath: jobs.helperPath, patience: 0.5)
        XCTAssertEqual(impatient.load(settings: settings), ["launchd refused to load \(label)"])
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        XCTAssertGreaterThan(jobs.patience, 60)
    }

    func testAScheduleThatLaunchdDoesNotHave() throws {
        let settings = try twoSets()
        func without(_ settings: Settings) -> [String] {
            JobState.read(settings: settings, locations: home.locations, launchctl: launchctl, backgroundItems: background).filter { !$0.hasSchedule }.map { $0.set }
        }
        // Without a file or a loaded job that is another problem.
        XCTAssertEqual(without(settings), [])
        _ = jobs.write(settings: settings)
        XCTAssertEqual(without(settings), [])
        _ = jobs.load(settings: settings)
        XCTAssertEqual(without(settings), [])
        var changed = settings
        changed.sets[0].schedule = [Settings.ScheduleEntry(minute: 15)]
        changed.sets[1].title = "Another title"
        XCTAssertEqual(without(changed), ["home"])
        // Written, and not loaded yet.
        _ = jobs.write(settings: changed)
        XCTAssertEqual(without(changed), ["home"])
        // While something is being changed nothing is amiss.
        let lock = try XCTUnwrap(FileLock.tryLock(at: home.store.settingsLockFile))
        XCTAssertEqual(without(changed), [])
        lock.unlock()
        _ = jobs.load(settings: changed)
        XCTAssertEqual(without(changed), [])
        // One that no clock starts any more.
        changed.sets[0].schedule = []
        XCTAssertEqual(without(changed), ["home"])
    }

    /// Only what lasts is said, by the time that the Mac is awake.
    func testAScheduleThatIsMissingForAWhile() throws {
        let settings = try twoSets()
        func inputs(_ missing: String...) -> StatusInputs {
            StatusInputs(settings: .ok(settings), jobs: settings.sets.map {
                JobState(set: $0.name, fileExists: true, loaded: true, background: .enabled, hasSchedule: !missing.contains($0.name))
            })
        }
        let first = settings.sets[0].name, second = settings.sets[1].name
        var watch = ScheduleWatch()
        XCTAssertEqual(watch.look(inputs(first), uptime: 100), [])
        XCTAssertEqual(watch.look(inputs(first, second), uptime: 124), [])
        XCTAssertEqual(watch.look(inputs(first, second), uptime: 125), [first])
        XCTAssertEqual(watch.look(inputs(second), uptime: 155), [second])
        // Once it is right the count begins anew.
        XCTAssertEqual(watch.look(inputs(first), uptime: 160), [])
        XCTAssertLessThan(ScheduleWatch.patience, 30)
    }

    func testLoadWithoutAJobFile() throws {
        XCTAssertEqual(jobs.load(settings: try home.settings()), ["no job file for home: run `jobs write` first"])
        XCTAssertTrue(launchctl.calls.isEmpty)
    }

    func testUnloadAndStatus() throws {
        let settings = try home.settings()
        background.answer = .notRegistered
        XCTAssertEqual(jobs.status(settings: settings), ["\(label): file missing, not loaded, macOS: not registered"])
        background.answer = .enabled
        _ = jobs.write(settings: settings)
        _ = jobs.load(settings: settings)
        XCTAssertEqual(jobs.status(settings: settings), ["\(label): file there, loaded, macOS: enabled"])
        XCTAssertEqual(jobs.unload(settings: settings), ["unloaded: \(label)"])
        XCTAssertEqual(jobs.unload(settings: settings), ["not loaded: \(label)"])
        XCTAssertEqual(jobs.status(settings: settings), ["\(label): file there, not loaded, macOS: enabled"])
        // Nothing is on record as loaded any more, so the next load is a plain load.
        launchctl.calls = []
        _ = jobs.load(settings: settings)
        XCTAssertEqual(launchctl.calls, ["bootstrap \(label)"])
    }

    func testStatusSaysEachOfMacOSsWords() throws {
        let settings = try home.settings()
        let words: [(BackgroundStatus, String)] = [(.enabled, "enabled"), (.requiresApproval, "requires approval"),
                                                   (.notRegistered, "not registered"), (.notFound, "not found"), (.unknown, "unknown")]
        for (answer, word) in words {
            background.answer = answer
            XCTAssertEqual(jobs.status(settings: settings), ["\(label): file missing, not loaded, macOS: \(word)"])
        }
        XCTAssertEqual(background.asked, Array(repeating: jobFile().path, count: 5))
    }

    func testTheStatesOfTheJobs() throws {
        let settings = try twoSets()
        _ = jobs.write(settings: settings)
        try FileManager.default.removeItem(at: jobFile("containers"))
        launchctl.loaded = [label]
        background.answer = .requiresApproval
        let written = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: jobFile().path)
        let states = JobState.read(settings: settings, locations: home.locations, launchctl: launchctl, backgroundItems: background)
        XCTAssertEqual(states, [JobState(set: "home", fileExists: true, loaded: true, background: .requiresApproval, written: written),
                                JobState(set: "containers", fileExists: false, loaded: false, background: .requiresApproval)])
    }
}
