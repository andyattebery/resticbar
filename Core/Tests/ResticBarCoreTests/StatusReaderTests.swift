import XCTest
@testable import ResticBarCore

final class StatusReaderTests: XCTestCase {
    private var home: TestHome!
    private var launchctl: FakeLaunchctl!
    private var background: FakeBackgroundItems!
    private var reader: StatusReader!
    private let began = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        home = try TestHome()
        launchctl = FakeLaunchctl()
        background = FakeBackgroundItems()
        reader = StatusReader(locations: home.locations, launchctl: launchctl, backgroundItems: background)
    }

    override func tearDown() {
        home.remove()
    }

    private func writeRun(_ set: String, _ phase: RunState.Phase = .running) throws {
        try home.store.makeFolder()
        try home.store.write(RunState(set: set, started: began, phase: phase, since: began, progress: nil), to: home.store.runFile(set: set))
    }

    private func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    func testAHomeWithNothingButSettings() throws {
        let inputs = reader.read()
        XCTAssertEqual(inputs.settings, .ok(try home.settings()))
        XCTAssertTrue(inputs.liveRuns.isEmpty)
        XCTAssertTrue(inputs.lastResults.isEmpty)
        XCTAssertNil(inputs.repository)
        XCTAssertEqual(inputs.alerts, AlertsState())
        XCTAssertEqual(inputs.jobs, [JobState(set: "home", fileExists: false, loaded: false, background: .enabled)])
        XCTAssertFalse(exists(home.locations.stateFolder))
    }

    func testEveryFileIsRead() throws {
        try home.store.makeFolder()
        let result = madeUpResult(outcome: .locked, ended: began, exitCode: 11, lastOk: began.addingTimeInterval(-3600))
        try home.store.write(result, to: home.store.lastFile(set: "home"))
        let repository = RepositoryState(asked: began, sets: ["home": RepositoryState.SetState(time: began, snapshotId: "0123abcd")])
        try home.store.write(repository, to: home.store.repositoryFile)
        let alerts = AlertsState(sets: ["home": AlertsState.Failure(since: began, reported: .nothingStored, result: result)])
        try home.store.write(alerts, to: home.store.alertsFile)
        launchctl.loaded = ["io.github.andyattebery.resticbar.backup.home"]
        background.answer = .requiresApproval

        let inputs = reader.read()
        XCTAssertEqual(inputs.lastResults, ["home": result])
        XCTAssertEqual(inputs.repository, repository)
        XCTAssertEqual(inputs.alerts, alerts)
        XCTAssertEqual(inputs.jobs, [JobState(set: "home", fileExists: false, loaded: true, background: .requiresApproval)])
    }

    func testARunWhoseSetsLockIsHeldIsLive() throws {
        try writeRun("home")
        let holder = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        let inputs = reader.read()
        holder.unlock()
        XCTAssertEqual(inputs.liveRuns.map { $0.set }, ["home"])
        XCTAssertTrue(inputs.finishing.isEmpty)
    }

    /// A helper that holds its set's lock with no run on record: at its very start, or after its result.
    func testAHelperWithoutARunOnRecordIsFinishing() throws {
        try home.store.makeFolder()
        let holder = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        let inputs = reader.read()
        holder.unlock()
        XCTAssertTrue(inputs.liveRuns.isEmpty)
        XCTAssertEqual(inputs.finishing, ["home"])
        XCTAssertTrue(reader.read().finishing.isEmpty)
    }

    func testARunFileThatIsNotItsSetsIsPassedOver() throws {
        try home.store.makeFolder()
        // A file whose name isn't a set's name, and one whose content names another set.
        try home.store.write(RunState(set: "home", started: began, phase: .running, since: began, progress: nil),
                             to: home.store.folder.appendingPathComponent("run-Not A Set.json"))
        try home.store.write(RunState(set: "other", started: began, phase: .running, since: began, progress: nil),
                             to: home.store.runFile(set: "home"))
        let holder = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        let inputs = reader.read()
        holder.unlock()
        XCTAssertTrue(inputs.liveRuns.isEmpty)
    }

    func testARunThatWasLeftOverIsNotShownAndNotDeleted() throws {
        try writeRun("home")
        // The killed run's lock file is there, and nobody holds it.
        try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home"))).unlock()
        XCTAssertTrue(reader.read().liveRuns.isEmpty)
        XCTAssertTrue(exists(home.store.runFile(set: "home")))
    }

    func testARunFileWithoutALockFileIsNotShownAndNoLockFileIsMade() throws {
        try writeRun("home")
        XCTAssertTrue(reader.read().liveRuns.isEmpty)
        XCTAssertFalse(exists(home.store.setLockFile(set: "home")))
    }

    func testALiveRunIsReadAlsoWithWrongSettingsAndForASetTheSettingsDoNotHave() throws {
        try writeRun("home")
        try writeRun("old-set", .waiting)
        let first = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        let second = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "old-set")))
        XCTAssertEqual(reader.read().liveRuns.map { $0.set }, ["home", "old-set"])

        var object = home.settingsObject()
        object["version"] = 1
        try home.writeSettings(object)
        let inputs = reader.read()
        guard case .wrong = inputs.settings else { return XCTFail("the settings should be wrong") }
        XCTAssertEqual(inputs.liveRuns.map { $0.set }, ["home", "old-set"])
        XCTAssertTrue(inputs.jobs.isEmpty)
        XCTAssertTrue(launchctl.calls.isEmpty)
        first.unlock()
        second.unlock()
    }

    func testAFileThatIsNotJSONCountsAsAbsent() throws {
        try home.store.makeFolder()
        for file in [home.store.lastFile(set: "home"), home.store.repositoryFile, home.store.alertsFile, home.store.runFile(set: "home")] {
            try Data("not json".utf8).write(to: file)
        }
        let holder = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        let inputs = reader.read()
        holder.unlock()
        XCTAssertTrue(inputs.liveRuns.isEmpty)
        XCTAssertTrue(inputs.lastResults.isEmpty)
        XCTAssertNil(inputs.repository)
        XCTAssertEqual(inputs.alerts, AlertsState())
    }

    func testOnlyTheStateIsReadAgain() throws {
        var inputs = reader.read()
        background.asked = []
        try writeRun("home")
        let holder = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        inputs = reader.readState(into: inputs)
        holder.unlock()
        XCTAssertEqual(inputs.liveRuns.map { $0.set }, ["home"])
        // Neither launchd nor macOS was asked again.
        XCTAssertTrue(background.asked.isEmpty)
        XCTAssertTrue(launchctl.calls.isEmpty)
    }

    func testThePauseIsReadAndABrokenFileIsNoPause() throws {
        try home.store.makeFolder()
        XCTAssertNil(reader.read().pause)
        let pause = PauseState(started: began, ends: began.addingTimeInterval(86400))
        try home.store.write(pause, to: home.store.pauseFile)
        XCTAssertEqual(reader.read().pause, pause)
        XCTAssertEqual(reader.readState(into: StatusInputs(settings: .wrong(["x"]))).pause, pause)
        try Data("not json".utf8).write(to: home.store.pauseFile)
        XCTAssertNil(reader.read().pause)
    }


    func testThePingsAndThePauseScriptAreRead() throws {
        try home.store.makeFolder()
        XCTAssertEqual(reader.read().pings, [:])
        XCTAssertNil(reader.read().pauseScript)
        let ping = PingState(time: began, failed: "timed out"), script = PauseScriptState(event: .paused, time: began, failed: "x")
        try home.store.write(ping, to: home.store.pingFile(set: "home"))
        try home.store.write(script, to: home.store.pauseScriptFile)
        XCTAssertEqual(reader.read().pauseScript, script)
        // A call without an end: nothing to say while a helper still makes it, and cut off once nobody does.
        try home.store.write(PauseScriptState(event: .resumed, time: began), to: home.store.pauseScriptFile)
        let lock = try XCTUnwrap(FileLock.tryLock(at: home.store.pauseScriptLockFile))
        XCTAssertNil(reader.read().pauseScript)
        lock.unlock()
        XCTAssertEqual(reader.read().pauseScript, PauseScriptState(event: .resumed, time: began, failed: "The script was interrupted."))
        // Without a URL in the settings a ping that was left over says nothing.
        XCTAssertEqual(reader.read().pings, [:])
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        sets[0]["pingURL"] = "https://ping.example.com/abc"
        object["sets"] = sets
        try home.writeSettings(object)
        XCTAssertEqual(reader.read().pings, ["home": ping])
    }

    func testARestoreThatDidNotFinishIsReadWhileNoneRuns() throws {
        try home.store.makeFolder()
        XCTAssertNil(reader.read().unfinishedRestore)
        let look = try XCTUnwrap(FileLook.at(home.root.path).look)
        let record = RestoreRecord(backup: "0123abcd", items: ["/data/alex/notes"], place: home.root.path, started: began, files: 2, bytes: 3,
                                   device: look.device, inode: look.inode)
        XCTAssertTrue(record.save(store: home.store))
        XCTAssertEqual(reader.read().unfinishedRestore, record)
        XCTAssertEqual(reader.readState(into: StatusInputs(settings: .wrong(["x"]))).unfinishedRestore, record)
        // What the menu bar item keeps in memory is left as it was.
        var inputs = StatusInputs(settings: .wrong(["x"]))
        inputs.restore = RestoreStatus(running: "Restoring 1 of 2 files", cancelAsksFirst: true, last: "x")
        XCTAssertEqual(reader.readState(into: inputs).restore, inputs.restore)
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        XCTAssertNil(reader.read().unfinishedRestore)
        held.unlock()
        XCTAssertNil(reader.read().unreadableRestoreRecord)
        try Data("not json".utf8).write(to: home.store.restoreFile)
        XCTAssertNil(reader.read().unfinishedRestore)
        // It isn't passed over: its path is handed on.
        XCTAssertEqual(reader.read().unreadableRestoreRecord, home.store.restoreFile.path)
    }
}
