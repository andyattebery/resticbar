import XCTest
@testable import ResticBarCore

final class JobFilesTests: XCTestCase {
    private var home: TestHome!
    private var launchctl: FakeLaunchctl!
    private var jobs: JobFiles!
    private let label = "io.github.andyattebery.resticbar.backup.home"

    override func setUpWithError() throws {
        home = try TestHome()
        launchctl = FakeLaunchctl()
        jobs = JobFiles(locations: home.locations, launchctl: launchctl, helperPath: "/Applications/ResticBar.app/Contents/MacOS/resticbar-helper")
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

    func testLoadWithoutAJobFile() throws {
        XCTAssertEqual(jobs.load(settings: try home.settings()), ["no job file for home: run `jobs write` first"])
        XCTAssertTrue(launchctl.calls.isEmpty)
    }

    func testUnloadAndStatus() throws {
        let settings = try home.settings()
        XCTAssertEqual(jobs.status(settings: settings), ["\(label): file missing, not loaded"])
        _ = jobs.write(settings: settings)
        _ = jobs.load(settings: settings)
        XCTAssertEqual(jobs.status(settings: settings), ["\(label): file there, loaded"])
        XCTAssertEqual(jobs.unload(settings: settings), ["unloaded: \(label)"])
        XCTAssertEqual(jobs.unload(settings: settings), ["not loaded: \(label)"])
        XCTAssertEqual(jobs.status(settings: settings), ["\(label): file there, not loaded"])
        // Nothing is on record as loaded any more, so the next load is a plain load.
        launchctl.calls = []
        _ = jobs.load(settings: settings)
        XCTAssertEqual(launchctl.calls, ["bootstrap \(label)"])
    }
}
