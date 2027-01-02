import XCTest
@testable import ResticBarCore

/// A whole run, from start to end, against the stand-in for restic.
final class BackupRunTests: XCTestCase {
    private var home: TestHome!
    private var power: FakePower!
    private var awake: FakeKeepAwake!
    private var web: FakeWeb!
    private var launchctl: FakeLaunchctl!
    /// The time a run sees. nil is the real one.
    private var clock: Date?
    /// The data protection class a run gets for every file. nil is the real reader.
    private var fileClass: ((String) -> Int?)?

    private let statusLine = #"{"message_type":"status","percent_done":0.42,"seconds_remaining":180,"bytes_done":420,"total_bytes":1000,"files_done":4,"total_files":10}"#
    private let summaryLine = #"{"message_type":"summary","files_new":3,"files_changed":1,"data_added":300,"total_files_processed":40,"total_bytes_processed":4000,"total_duration":12.5,"snapshot_id":"0123abcd0123abcd"}"#

    override func setUpWithError() throws {
        home = try TestHome()
        power = FakePower()
        awake = FakeKeepAwake()
        web = FakeWeb()
        launchctl = FakeLaunchctl()
        clock = nil
        fileClass = nil
    }

    override func tearDown() {
        home.remove()
    }

    private func makeRun(_ set: String = "home") -> BackupRun {
        let fixed = clock
        return BackupRun(setName: set, environment: RunEnvironment(locations: home.locations, secrets: home.secrets, power: power, keepAwake: awake,
                                                                  clock: { fixed ?? Date() }, setLockPatience: 0.3,
                                                                  timeZone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_GB"),
                                                                  web: web, launchctl: launchctl,
                                                                  protectionClass: fileClass ?? FileProtection.protectionClass(ofFileAt:)))
    }

    private func alerts() -> AlertsState? {
        home.store.read(AlertsState.self, from: home.store.alertsFile)
    }

    private func messages() -> [OwnerMessage] {
        OwnerMessages(store: home.store).all()
    }

    private func last(_ set: String = "home") -> LastResult? {
        home.store.read(LastResult.self, from: home.store.lastFile(set: set))
    }

    private func runState() -> RunState? {
        home.store.read(RunState.self, from: home.store.runFile(set: "home"))
    }

    private func repository() -> RepositoryState? {
        home.store.read(RepositoryState.self, from: home.store.repositoryFile)
    }

    private func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    /// The commands the stand-in was called with, in order.
    private func commands() -> [String] {
        home.calls().map { String($0.split(separator: " ").first ?? "") }
    }

    private func goodBackup() throws {
        try home.fake("backup.stdout", statusLine + "\n" + summaryLine + "\n")
    }

    // MARK: - nothing to back up

    private func twoSets() throws -> [String: Any] {
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        var second = sets[0]
        second["name"] = "photos"
        second["title"] = "Photos"
        second["paths"] = ["~/photos"]
        sets.append(second)
        object["sets"] = sets
        try home.writeSettings(object)
        return object
    }

    /// One folder that is gone fails its own set and says which it is. The other set goes on.
    func testAFolderThatIsGoneFailsItsOwnSetOnly() throws {
        _ = try twoSets()
        try goodBackup()
        XCTAssertEqual(makeRun("photos").run(), 44)
        let result = try XCTUnwrap(last("photos"))
        XCTAssertEqual(result.outcome, .noFiles)
        XCTAssertEqual(result.message, "The folder “~/photos” can’t be found.")
        XCTAssertFalse(commands().contains("backup"))
        XCTAssertEqual(messages().map { $0.text }, ["The folder “~/photos” can’t be found. Nothing was backed up."])
        XCTAssertEqual(ProblemText.line(for: result), "nothing to back up")
        // The folder's name isn't in what goes to the phone.
        XCTAssertFalse(ProblemText.phoneMessage(for: result).contains("photos"))
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
    }

    /// Without the access a folder can look as if it weren't there.
    func testMissingAccessComesBeforeAMissingFolder() throws {
        _ = try twoSets()
        try FileManager.default.createDirectory(at: home.locations.protectedFolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: home.locations.protectedFolder.path)
        XCTAssertEqual(makeRun("photos").run(), 40)
    }

    /// restic ends well with a backup that has no file in it. That is one nobody could restore from.
    func testABackupWithoutAFileIsAFailure() throws {
        try home.fake("backup.stdout", summaryLine.replacingOccurrences(of: #""total_files_processed":40,"#, with: "") + "\n")
        XCTAssertEqual(makeRun().run(), 44)
        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .noFiles)
        XCTAssertNotNil(result.stored)
        XCTAssertNil(result.lastOk)
        XCTAssertEqual(ProblemText.message(for: result), "The backup contains no files: its folders are empty or everything in them is excluded.")
        // Without a summary nothing is known, and the exit code stands.
        try home.fake("backup.stdout", statusLine + "\n")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
    }

    // MARK: - settings that change while a run waits

    /// Starts a run while another holds the turn, does something, and lets it go on.
    private func whileItWaits(_ set: String = "home", _ body: () throws -> Void) throws -> Int32 {
        try home.store.makeFolder()
        let turn = try XCTUnwrap(FileLock.tryLock(at: home.store.runLockFile))
        let run = makeRun(set)
        let done = expectation(description: "the run ends")
        var code: Int32 = -1
        Thread.detachNewThread {
            code = run.run()
            done.fulfill()
        }
        let file = home.store.runFile(set: set)
        XCTAssertTrue(eventually { self.home.store.read(RunState.self, from: file)?.phase == .waiting })
        try body()
        turn.unlock()
        wait(for: [done], timeout: 15)
        return code
    }

    func testARunThatWaitedGoesOnWithTheSettingsAsTheyAreThen() throws {
        try goodBackup()
        XCTAssertEqual(try whileItWaits {
            var object = home.settingsObject()
            object["repository"] = ["host": "another-name", "lockWaitMinutes": 7]
            try home.writeSettings(object)
            home.secrets[.repository] = "another-address"
        }, 0)
        let backup = try XCTUnwrap(home.calls().first { $0.hasPrefix("backup") })
        XCTAssertTrue(backup.contains("--host another-name --retry-lock 7m"), backup)
        XCTAssertEqual(Set(home.given()), ["another-address made-up-password-0"])
    }

    func testASetThatIsRemovedWhileItWaits() throws {
        _ = try twoSets()
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent("photos"), withIntermediateDirectories: true)
        XCTAssertEqual(try whileItWaits("photos") { try home.writeSettings(home.settingsObject()) }, 41)
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertFalse(exists(home.store.runFile(set: "photos")))
        XCTAssertNil(last("photos"))
        // The turn is free again.
        XCTAssertFalse(FileLock.isHeld(at: home.store.runLockFile))
        try goodBackup()
        XCTAssertEqual(makeRun().run(), 0)
    }

    func testSettingsThatGoWrongWhileItWaits() throws {
        XCTAssertEqual(try whileItWaits { home.preferences.values["version"] = 1 }, 41)
        XCTAssertEqual(last()?.outcome, .badSettings)
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertFalse(FileLock.isHeld(at: home.store.runLockFile))
    }

    // MARK: - good runs

    func testAGoodRun() throws {
        try home.fake("backup.stdout", fixture: "backup-ok.stdout")
        try home.fake("backup.stderr", fixture: "backup-ok.stderr")
        XCTAssertEqual(makeRun().run(), 0)

        XCTAssertEqual(commands(), ["unlock", "backup", "snapshots"])
        let settings = try home.settings()
        XCTAssertEqual(home.calls()[1], ResticCommand.backup(settings: settings, set: settings.sets[0],
                                                             stateFolder: home.store.folder.path).arguments.joined(separator: " "))
        // The state folder this run writes into is the one restic is told to leave out.
        XCTAssertTrue(home.calls()[1].contains("--iexclude \(home.store.folder.path) "))
        XCTAssertTrue(home.store.folder.path.hasSuffix("/Library/Application Support/ResticBar/state"))
        XCTAssertEqual(home.calls()[2], ResticCommand.snapshots(settings: settings, latestOnly: true).arguments.joined(separator: " "))

        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .ok)
        XCTAssertEqual(result.resticExitCode, 0)
        XCTAssertEqual(result.stored?.totalFilesProcessed, 70)
        XCTAssertFalse(result.stored?.snapshotId?.isEmpty ?? true)
        XCTAssertEqual(result.lastOk, result.ended)
        XCTAssertEqual(result.unreadable.count, 0)
        XCTAssertFalse(exists(home.store.runFile(set: "home")))
        XCTAssertEqual(repository()?.sets["home"]?.snapshotId, "0123abcd0123abcd")
        XCTAssertNil(repository()?.askFailed)
        XCTAssertEqual(awake.begun, 1)
        XCTAssertEqual(awake.ended, 1)
        XCTAssertTrue(home.log().contains("home ended: ok"))
    }

    func testProgressIsSeenWhileResticRuns() throws {
        try goodBackup()
        try home.fake("backup.hold", "")
        let run = makeRun()
        let done = expectation(description: "the run ends")
        var code: Int32 = -1
        Thread.detachNewThread {
            code = run.run()
            done.fulfill()
        }
        XCTAssertTrue(eventually { self.runState()?.progress != nil })
        let state = try XCTUnwrap(runState())
        XCTAssertEqual(state.phase, .running)
        XCTAssertEqual(state.progress, ResticStatus(percentDone: 0.42, secondsRemaining: 180, bytesDone: 420, totalBytes: 1000,
                                                    filesDone: 4, totalFiles: 10, errorCount: 0))
        run.cancel()
        wait(for: [done], timeout: 15)
        XCTAssertEqual(code, 0)
    }

    func testOnBatteryTheMacIsNotKeptAwake() throws {
        try goodBackup()
        power.onMains = false
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(awake.begun, 0)
        XCTAssertEqual(awake.ended, 0)
    }

    func testTheProtectedFolderDoesNotExist() throws {
        try goodBackup()
        XCTAssertFalse(exists(home.locations.protectedFolder))
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
    }

    func testUnlockFailsAndTheBackupGoesOn() throws {
        try goodBackup()
        try home.fake("unlock.exit", "1")
        try home.fake("unlock.stderr", "Fatal: unable to open the repository\n")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertTrue(home.log().contains("restic unlock failed"))
        XCTAssertTrue(home.log().contains("restic unlock: Fatal: unable to open the repository"))
    }

    /// A message of several lines is in the result whole, and in the log's line for the end with its first line.
    func testTheLogsLineForTheEndHoldsTheMessagesFirstLine() throws {
        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        try home.fake("snapshots.stderr", fixture: "backup-locked.stderr")
        try home.fake("snapshots.exit", "11")
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertTrue(try XCTUnwrap(last()).message.contains("\nlock was created at"))
        let ends = home.log().split(separator: "\n").filter { $0.contains(" home ended: ") }
        XCTAssertEqual(ends.count, 1)
        XCTAssertTrue(ends[0].hasSuffix("by alex (UID 501, GID 20)"))
        // What restic said when the repository was asked is in the log as text, not as JSON.
        XCTAssertTrue(home.log().contains("home restic snapshots: unable to create lock in backend"))
        XCTAssertFalse(home.log().contains("message_type"))
    }

    // MARK: - failures

    func testUnreadable() throws {
        try home.fake("backup.stdout", fixture: "backup-unreadable.stdout")
        try home.fake("backup.stderr", fixture: "backup-unreadable.stderr")
        try home.fake("backup.exit", "3")
        XCTAssertEqual(makeRun().run(), 3)
        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .unreadable)
        XCTAssertEqual(result.resticExitCode, 3)
        XCTAssertEqual(result.unreadable.count, 2)
        XCTAssertEqual(result.unreadable.items.map { $0.item }.sorted(),
                       ["/private/tmp/resticbar-fixtures/data/a/file-0.txt", "/private/tmp/resticbar-fixtures/data/b/file-1.txt"])
        XCTAssertNotNil(result.stored?.snapshotId)
        XCTAssertNil(result.lastOk)
        XCTAssertEqual(commands(), ["unlock", "backup", "snapshots"])
    }

    func testEachFailureWithARecording() throws {
        let cases: [(String, Outcome)] = [("backup-no-repository", .noRepository), ("backup-locked", .locked),
                                          ("backup-wrong-password", .wrongPassword), ("backup-unreachable", .failed)]
        for (fixture, outcome) in cases {
            home.remove()
            home = try TestHome()
            let code = try fixtureExitCode(fixture)
            try home.fake("backup.stdout", fixture: fixture + ".stdout")
            try home.fake("backup.stderr", fixture: fixture + ".stderr")
            try home.fake("backup.exit", "\(code)")
            XCTAssertEqual(makeRun().run(), code, fixture)
            let result = try XCTUnwrap(last(), fixture)
            XCTAssertEqual(result.outcome, outcome, fixture)
            XCTAssertEqual(result.resticExitCode, code, fixture)
            XCTAssertFalse(result.message.isEmpty, "\(fixture) has no message")
            XCTAssertNil(result.stored, fixture)
        }
    }

    func testFailuresWithoutAnyOutput() throws {
        for code: Int32 in [2, 99] {
            home.remove()
            home = try TestHome()
            try home.fake("backup.exit", "\(code)")
            XCTAssertEqual(makeRun().run(), code)
            XCTAssertEqual(last()?.outcome, .failed)
            XCTAssertEqual(last()?.resticExitCode, code)
        }
    }

    func testResticEndedByASignal() throws {
        try home.fake("backup.stdout", statusLine + "\n")
        try home.fake("backup.kill", "")
        XCTAssertEqual(makeRun().run(), 1)
        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .failed)
        XCTAssertEqual(result.message, "restic was terminated by signal 9.")
        XCTAssertNil(result.resticExitCode)
    }

    /// As restic 0.20.0 printed it for a folder that can't be listed: once from the estimate, and once from the backup.
    func testAFolderThatCanNotBeListedCountsOnce() throws {
        let folder = home.dataFolder.path + "/closed"
        func line(_ during: String) -> String {
            #"{"message_type":"error","error":{"message":"openfile for readdirnames failed: open \#(folder): permission denied"},"during":"\#(during)","item":"\#(folder)"}"#
        }
        try resticCouldNotRead([line("scan"), line("archival")])
        XCTAssertEqual(makeRun().run(), 3)
        XCTAssertEqual(last()?.unreadable.count, 1)
        XCTAssertEqual(last()?.unreadable.items.map { $0.item }, [folder])
        XCTAssertEqual(messages().first?.text, "1 file couldn’t be read. Everything else was backed up.")
    }

    func testNoFullDiskAccess() throws {
        try goodBackup()
        try FileManager.default.createDirectory(at: home.locations.protectedFolder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: home.locations.protectedFolder.path)
        XCTAssertEqual(makeRun().run(), 40)
        XCTAssertEqual(last()?.outcome, .noFullDiskAccess)
        XCTAssertNil(last()?.resticExitCode)
        // restic isn't started for the backup. The repository is still asked: that reads no protected folder.
        XCTAssertEqual(commands(), ["snapshots"])
        XCTAssertEqual(awake.begun, 0)
        XCTAssertEqual(messages().map { $0.title }, ["Backup failed: Home"])
        XCTAssertTrue(try XCTUnwrap(messages().first?.text).hasPrefix("ResticBar needs Full Disk Access"))
    }

    func testWrongSettings() throws {
        var object = home.settingsObject()
        object["version"] = 1
        try home.writeSettings(object)
        XCTAssertEqual(makeRun().run(), 41)
        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .badSettings)
        XCTAssertTrue(result.message.contains("\"version\""))
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertNil(repository())
    }

    func testAnUnknownSet() throws {
        try goodBackup()
        XCTAssertEqual(makeRun("nosuch").run(), 41)
        XCTAssertFalse(exists(home.store.lastFile(set: "nosuch")))
        XCTAssertFalse(exists(home.store.setLockFile(set: "nosuch")))
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertTrue(home.log().contains("nosuch the settings have no set of this name"))
    }

    func testANameThatIsNotASetsName() throws {
        XCTAssertEqual(makeRun("../x").run(), 64)
        XCTAssertFalse(exists(home.locations.stateFolder))
    }

    /// Each way the keychain can fail to give the address or the password: restic isn't started at all, and the owner is told why.
    func testAKeychainThatDoesNotGiveTheRepositorysSecrets() throws {
        let cases: [(name: String, change: (FakeSecrets) -> Void, words: String, why: SecretsMissing)] = [
            ("missing", { $0[.password] = nil }, "The repository password can’t be found in the keychain. Enter it in ResticBar’s settings.", SecretsMissing(secret: .password, why: .missing)),
            ("no address", { $0[.repository] = nil }, "The repository address can’t be found in the keychain. Enter it in ResticBar’s settings.", SecretsMissing(secret: .repository, why: .missing)),
            ("locked", { $0.isLocked = true }, "The keychain is locked. Unlock it in Keychain Access, or log out and back in.", SecretsMissing(secret: .repository, why: .locked)),
            ("another build", { $0.build = 2 }, "ResticBar can’t access the repository address in the keychain (error -25293). Run the installer again, "
                + "or enter it in ResticBar’s settings.", SecretsMissing(secret: .repository, why: .refused(-25293))),
            ("no answer", { $0.silent = [.password] }, "The keychain didn’t respond within 20 seconds.", SecretsMissing(secret: .password, why: .noAnswer)),
        ]
        for (name, change, words, why) in cases {
            home.remove()
            home = try TestHome()
            try goodBackup()
            change(home.secrets)
            XCTAssertEqual(makeRun().run(), 42, name)
            let result = try XCTUnwrap(last(), name)
            XCTAssertEqual(result.outcome, .keychainRefused, name)
            XCTAssertEqual(result.message, words, name)
            // For the alert behind the menu's line, in the record that the menu reads too.
            XCTAssertEqual(result.keychain, why, name)
            XCTAssertEqual(alerts()?.sets["home"]?.result.keychain, why, name)
            XCTAssertNil(result.resticExitCode, name)
            XCTAssertTrue(home.calls().isEmpty, name)
            XCTAssertNil(repository(), name)
            XCTAssertEqual(messages().map { $0.title }, ["Backup failed: Home"], name)
            XCTAssertEqual(messages().first?.text, words + " Nothing was backed up.", name)
            XCTAssertEqual(alerts()?.sets["home"]?.reported, .nothingStored, name)
            XCTAssertFalse(FileLock.isHeld(at: home.store.runLockFile), name)
        }
    }

    /// At a restart macOS ends the run while the keychain still thinks. That is no failure of the keychain's.
    func testAStopWhileTheKeychainIsAskedIsAStop() throws {
        for (cutOff, outcome) in [(false, Outcome.cancelled), (true, .interrupted)] {
            home.remove()
            home = try TestHome()
            home.secrets.silent = [.repository]
            let run = makeRun()
            home.secrets.onRead = { run.cancel(cutOff: cutOff) }
            XCTAssertEqual(run.run(), 0)
            XCTAssertEqual(last()?.outcome, outcome)
            XCTAssertEqual(last()?.message, "")
            XCTAssertTrue(messages().isEmpty)
            XCTAssertNil(alerts())
        }
    }

    /// Pushover's keys are in the same keychain: the message waits, and the next run that gets them sends it.
    func testAKeychainThatRefusesEverythingIsToldToThePhoneLater() throws {
        try home.writeSettings(try home.settingsWithPushover())
        try goodBackup()
        home.secrets.build = 2
        XCTAssertEqual(makeRun().run(), 42)
        XCTAssertEqual(makeRun().run(), 42)
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(messages().count, 1)
        XCTAssertEqual(unsent(), ["Backup failed: Home"])
        XCTAssertTrue(home.log().contains("home phone: not sent, no key for Pushover: the keychain refused it (error -25293)"))

        // An installer saves them anew. This start sends what waited, and the good run after it.
        home.secrets.build = 1
        try web.answer("POST", pushover, fixture: "pushover-sent")
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(titlesSent(), ["Backup failed: Home", "Backup succeeded: Home"])
        XCTAssertEqual(FakeWeb.fields(web.requests[0])["message"], "The repository address or password couldn’t be read from the keychain. "
                       + "Nothing was backed up. See ResticBar on your Mac for details.")
        XCTAssertEqual(unsent(), [])
    }

    /// restic gets both in every call, and neither in its arguments.
    func testResticGetsTheAddressAndThePasswordInEachCall() throws {
        try goodBackup()
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(commands(), ["unlock", "backup", "snapshots"])
        XCTAssertEqual(home.given(), Array(repeating: "made-up-address-0 made-up-password-0", count: 3))
        XCTAssertFalse(home.calls().joined().contains("made-up"))
    }

    // MARK: - cancel, waiting, and runs that died

    func testCancelledWhileRunning() throws {
        try goodBackup()
        try home.fake("backup.hold", "")
        let run = makeRun()
        let done = expectation(description: "the run ends")
        var code: Int32 = -1
        Thread.detachNewThread {
            code = run.run()
            done.fulfill()
        }
        XCTAssertTrue(eventually { self.runState()?.progress != nil })
        run.cancel()
        wait(for: [done], timeout: 15)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(last()?.outcome, .cancelled)
        XCTAssertEqual(home.calls().last, "INT")
        XCTAssertFalse(commands().contains("snapshots"))
        XCTAssertFalse(exists(home.store.runFile(set: "home")))
        XCTAssertEqual(awake.ended, 1)
    }

    func testCancelledWhileItWaitsForItsTurn() throws {
        try goodBackup()
        try home.store.makeFolder()
        let other = try XCTUnwrap(FileLock.tryLock(at: home.store.runLockFile))
        let run = makeRun()
        let done = expectation(description: "the run ends")
        var code: Int32 = -1
        Thread.detachNewThread {
            code = run.run()
            done.fulfill()
        }
        XCTAssertTrue(eventually { self.runState()?.phase == .waiting })
        run.cancel()
        wait(for: [done], timeout: 15)
        other.unlock()
        XCTAssertEqual(code, 0)
        XCTAssertEqual(last()?.outcome, .cancelled)
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertFalse(exists(home.store.runFile(set: "home")))
    }

    func testOneAtATime() throws {
        try goodBackup()
        try home.store.makeFolder()
        let other = try XCTUnwrap(FileLock.tryLock(at: home.store.runLockFile))
        let run = makeRun()
        let done = expectation(description: "the run ends")
        Thread.detachNewThread {
            _ = run.run()
            done.fulfill()
        }
        XCTAssertTrue(eventually { self.runState()?.phase == .waiting })
        XCTAssertTrue(home.calls().isEmpty)
        other.unlock()
        wait(for: [done], timeout: 15)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(commands(), ["unlock", "backup", "snapshots"])
    }

    func testTheSetIsAlreadyBeingWorkedOn() throws {
        try goodBackup()
        try home.store.makeFolder()
        let other = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        XCTAssertEqual(makeRun().run(), 0)
        other.unlock()
        XCTAssertNil(last())
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertFalse(exists(home.store.runFile(set: "home")))
    }

    func testARunThatDied() throws {
        try goodBackup()
        try home.store.makeFolder()
        let began = Date(timeIntervalSince1970: 1_800_000_000)
        try home.store.write(RunState(set: "home", started: began, phase: .running, since: began, progress: nil),
                             to: home.store.runFile(set: "home"))
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertTrue(home.log().contains("home the run that started 2027-01-15T08:00:00Z was interrupted"))
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertFalse(exists(home.store.runFile(set: "home")))
    }

    func testLastOkIsCarriedOverAFailure() throws {
        try goodBackup()
        XCTAssertEqual(makeRun().run(), 0)
        let good = try XCTUnwrap(last()?.lastOk)
        try home.fake("backup.stdout", "")
        try home.fake("backup.exit", "1")
        XCTAssertEqual(makeRun().run(), 1)
        XCTAssertEqual(last()?.outcome, .failed)
        XCTAssertEqual(last()?.lastOk, good)
    }

    /// The set's own lock is tried for a while: the menu bar item takes it for an instant.
    func testTheSetsLockHeldForAMoment() throws {
        try goodBackup()
        try home.store.makeFolder()
        let other = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { other.unlock() }
        let run = BackupRun(setName: "home", environment: RunEnvironment(locations: home.locations, secrets: home.secrets, power: power, keepAwake: awake,
                                                                         setLockPatience: 2, locale: Locale(identifier: "en_GB"),
                                                                         web: web, launchctl: launchctl))
        XCTAssertEqual(run.run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(commands(), ["unlock", "backup", "snapshots"])
    }

    /// As soon as it is the set's turn, the record says running, before restic's backup has started.
    func testTheRecordSaysRunningBeforeTheBackupStarts() throws {
        try goodBackup()
        try home.fake("unlock.hold", "")
        let run = makeRun()
        let done = expectation(description: "the run ends")
        Thread.detachNewThread {
            _ = run.run()
            done.fulfill()
        }
        XCTAssertTrue(eventually { self.runState()?.phase == .running })
        XCTAssertNil(runState()?.progress)
        XCTAssertTrue(eventually { self.commands() == ["unlock"] })
        run.cancel()
        wait(for: [done], timeout: 15)
        XCTAssertEqual(last()?.outcome, .cancelled)
        XCTAssertFalse(commands().contains("backup"))
    }

    /// macOS ends the jobs when the Mac restarts. That is no cancel: nobody wanted this backup gone.
    func testARunThatMacOSCutsOffIsInterruptedAndNotCancelled() throws {
        try goodBackup()
        try home.fake("backup.hold", "")
        let run = makeRun()
        let done = expectation(description: "the run ends")
        Thread.detachNewThread {
            XCTAssertEqual(run.run(), 0)
            done.fulfill()
        }
        XCTAssertTrue(eventually { self.commands().contains("backup") })
        run.cancel(cutOff: true)
        // A cancel that comes after it changes nothing.
        run.cancel()
        wait(for: [done], timeout: 15)
        XCTAssertEqual(last()?.outcome, .interrupted)
        XCTAssertNil(last()?.resticExitCode)
        XCTAssertTrue(messages().isEmpty)
        // The Mac is going down: the repository isn't asked any more.
        XCTAssertFalse(commands().contains("snapshots"))
    }

    // MARK: - whether a result is news

    /// Since when it had failed, in the form of the Mac's own dates, for the Mac and for the phone.
    func testTheGoodAgainMessageHasTheDateAsTheLocaleWritesIt() throws {
        clock = at("2026-01-05T15:04:10Z")
        try home.fake("backup.exit", "1")
        XCTAssertEqual(makeRun().run(), 1)
        try goodBackup()
        try home.fake("backup.exit", "0")
        clock = at("2026-01-05T16:00:40Z")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(messages().last?.text, "Backups had been failing since 5 Jan 2026 at 15:04.")
    }

    func testAFailureIsReportedOnceAndAGoodRunAfterItOnce() throws {
        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(alerts()?.sets["home"]?.result.outcome, .locked)
        XCTAssertEqual(alerts()?.sets["home"]?.reported, .nothingStored)
        XCTAssertEqual(messages().map { $0.kind }, [.failure])
        XCTAssertEqual(messages().first?.title, "Backup failed: Home")
        XCTAssertEqual(messages().first?.text, "Timed out waiting for the locked repository. Nothing was backed up.")
        let since = try XCTUnwrap(alerts()?.sets["home"]?.since)

        // The failure lasts: nothing new, and it is on since the first.
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(messages().count, 1)
        XCTAssertEqual(alerts()?.sets["home"]?.since, since)

        // A cancelled run changes nothing.
        try home.fake("backup.stderr", "")
        try home.fake("backup.exit", "130")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .cancelled)
        XCTAssertEqual(messages().count, 1)
        XCTAssertNotNil(alerts()?.sets["home"])

        // Good again.
        try goodBackup()
        try home.fake("backup.exit", "0")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(messages().map { $0.kind }, [.failure, .goodAgain])
        XCTAssertEqual(messages().map { $0.number }, [1, 2])
        XCTAssertEqual(messages().last?.title, "Backup succeeded: Home")
        XCTAssertEqual(alerts()?.sets, [:])

        // A good run with no failure on is no news.
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(messages().count, 2)
    }

    func testWrongSettingsAreNewsUnderTheSetsName() throws {
        var object = home.settingsObject()
        object["version"] = 1
        try home.writeSettings(object)
        XCTAssertEqual(makeRun().run(), 41)
        XCTAssertEqual(messages().count, 1)
        XCTAssertEqual(messages().first?.title, "Backup failed: home")
        XCTAssertTrue(try XCTUnwrap(messages().first?.text).contains("\"version\""))
        XCTAssertEqual(alerts()?.sets["home"]?.result.outcome, .badSettings)
    }

    func testAnUnknownSetIsNoNews() throws {
        try goodBackup()
        XCTAssertEqual(makeRun("nosuch").run(), 41)
        XCTAssertNil(alerts())
        XCTAssertTrue(messages().isEmpty)
    }

    // MARK: - asking the repository

    func testTheAskingFails() throws {
        try goodBackup()
        XCTAssertEqual(makeRun().run(), 0)
        let before = try XCTUnwrap(repository())
        XCTAssertNotNil(before.sets["home"])
        try home.fake("snapshots.exit", "1")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        let after = try XCTUnwrap(repository())
        XCTAssertEqual(after.asked, before.asked)
        XCTAssertEqual(after.sets, before.sets)
        XCTAssertNotNil(after.askFailed)
    }

    func testTheFirstAskingFails() throws {
        try goodBackup()
        try home.fake("snapshots.exit", "1")
        XCTAssertEqual(makeRun().run(), 0)
        let state = try XCTUnwrap(repository())
        XCTAssertNil(state.asked)
        XCTAssertTrue(state.sets.isEmpty)
        XCTAssertNotNil(state.askFailed)
    }

    // MARK: - the phone

    private let pushover = "/1/messages.json"

    private func unsent() -> [String] {
        (alerts() ?? AlertsState()).unsent.map { $0.title }
    }

    private func titlesSent() -> [String] {
        web.requests.filter { $0.url.path == pushover }.map { FakeWeb.fields($0)["title"] ?? "" }
    }

    func testAFailureGoesToThePhoneOnceAndTheGoodRunAfterItOnce() throws {
        try home.writeSettings(try home.settingsWithPushover())
        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(titlesSent(), ["Backup failed: Home"])
        XCTAssertEqual(FakeWeb.fields(web.requests[0])["message"], "Timed out waiting for the locked repository. Nothing was backed up.")
        XCTAssertEqual(unsent(), [])
        XCTAssertTrue(home.log().contains("home phone: sent \"Backup failed: Home\""))

        // The failure lasts: no message.
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(titlesSent().count, 1)

        try goodBackup()
        try home.fake("backup.stderr", "")
        try home.fake("backup.exit", "0")
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(titlesSent(), ["Backup failed: Home", "Backup succeeded: Home"])
        XCTAssertEqual(unsent(), [])
    }

    func testAMessageThatWasRefusedIsSentAtTheNextStartOfTheOtherSet() throws {
        var object = try home.settingsWithPushover()
        var sets = object["sets"] as! [[String: Any]]
        var second = sets[0]
        second["name"] = "containers"
        second["title"] = "Containers"
        sets.append(second)
        object["sets"] = sets
        try home.writeSettings(object)

        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        try web.answer("POST", pushover, fixture: "pushover-refused")
        XCTAssertEqual(makeRun("home").run(), 11)
        XCTAssertEqual(unsent(), ["Backup failed: Home"])
        XCTAssertTrue(home.log().contains("home phone: not sent, Pushover answered 400: application token is invalid"))
        // The same failure again asks Pushover nothing: its refusal stands.
        XCTAssertEqual(makeRun("home").run(), 11)
        XCTAssertEqual(titlesSent().count, 1)

        // Somebody saves the token anew. Until then nothing would be sent again.
        home.secrets.clock = Date().addingTimeInterval(5)
        home.secrets[.pushoverToken] = "made-up-token-123"
        // The other set starts: before anything else it sends what waits. Its own failure follows.
        try web.answer("POST", pushover, fixture: "pushover-sent")
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun("containers").run(), 11)
        XCTAssertEqual(titlesSent(), ["Backup failed: Home", "Backup failed: Home", "Backup failed: Containers"])
        XCTAssertTrue(home.log().contains("containers phone: sent \"Backup failed: Home\""))
        XCTAssertEqual(unsent(), [])
        // What waited was sent before restic was started for the other set.
        let log = home.log()
        let sentAt = try XCTUnwrap(log.range(of: "containers phone: sent \"Backup failed: Home\""))
        let startedAt = try XCTUnwrap(log.range(of: "containers restic backup starts"))
        XCTAssertLessThan(sentAt.lowerBound, startedAt.lowerBound)
    }

    func testWithoutPushoverNothingIsAskedAndNothingWaits() throws {
        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(messages().count, 1)
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(unsent(), [])
    }

    func testWrongSettingsDoNotReachThePhone() throws {
        var object = try home.settingsWithPushover()
        object["version"] = 1
        try home.writeSettings(object)
        XCTAssertEqual(makeRun().run(), Outcome.exitBadSettings)
        XCTAssertEqual(messages().map { $0.kind }, [.failure])
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(unsent(), [])
    }

    func testNoSecretIsInAnyFile() throws {
        try home.writeSettings(try home.settingsWithPushover())
        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        // Refused, with both keys in the answer, as a careless service might send them back.
        web.answer("POST", pushover, status: 400, body: #"{"errors": ["token made-up-token-123 of made-up-user-456 is invalid"], "status": 0}"#)
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(unsent(), ["Backup failed: Home"])

        let keys = Secret.allCases.compactMap { home.secrets[$0] }
        XCTAssertEqual(keys.count, 4)
        // restic was given its two. The stand-in's own record of that is the one file they are in.
        XCTAssertEqual(Set(home.given()), ["made-up-address-0 made-up-password-0"])
        var searched = 0
        let files = try XCTUnwrap(FileManager.default.enumerator(at: home.root, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let file as URL in files where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            guard file.lastPathComponent != "given.log" else { continue }
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            searched += 1
            for key in keys {
                XCTAssertFalse(text.contains(key), "\(file.lastPathComponent) holds \(key)")
            }
        }
        // The search had something to read: the log and the state files among them.
        XCTAssertGreaterThan(searched, 6)
        XCTAssertTrue(home.log().contains("phone: not sent, Pushover answered 400: token <key> of <key> is invalid"))
    }

    // MARK: - the pause

    func testAStartDuringAPauseBacksUpNothing() throws {
        var object = home.settingsObject()
        object["pauseScript"] = try home.notingScript()
        try home.writeSettings(object)
        try goodBackup()
        let now = at("2026-01-05T15:00:00Z")
        clock = now.addingTimeInterval(3600)
        XCTAssertNotNil(Pause.start(days: 1, store: home.store, now: now))

        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(commands(), [])
        XCTAssertNil(last())
        XCTAssertNil(runState())
        XCTAssertNil(repository())
        XCTAssertTrue(home.log().contains("home paused until 2026-01-06 15:00: no backup"))
        XCTAssertNotNil(Pause.read(store: home.store))
        XCTAssertEqual(awake.begun, 0)
        XCTAssertTrue(launchctl.calls.isEmpty)
        XCTAssertEqual(home.scriptCalls(), [])
        // The set's lock was let go of: the next start isn't taken for a second helper.
        XCTAssertFalse(FileLock.isHeld(at: home.store.setLockFile(set: "home")))
    }

    func testAnUnsentMessageIsSentAtAPausedStart() throws {
        try home.writeSettings(try home.settingsWithPushover())
        try home.store.makeFolder()
        let waiting = OwnerMessage(number: 1, time: Date().addingTimeInterval(-600), set: "home", kind: .failure, title: "Backup failed: Home", text: "x")
        try home.store.write(AlertsState(unsent: [waiting]), to: home.store.alertsFile)
        try home.store.write(PauseState(started: Date(), ends: Date().addingTimeInterval(86400)), to: home.store.pauseFile)
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(titlesSent(), ["Backup failed: Home"])
        XCTAssertEqual(unsent(), [])
        XCTAssertEqual(commands(), [])
    }

    func testAPauseThatIsOverStartsTheOtherSetsAndBacksUp() throws {
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        var second = sets[0]
        second["name"] = "containers"
        second["title"] = "Containers"
        sets.append(second)
        object["sets"] = sets
        try home.writeSettings(object)
        try goodBackup()
        launchctl.loaded = ["io.github.andyattebery.resticbar.backup.containers"]
        try home.store.makeFolder()
        try home.store.write(PauseState(started: Date().addingTimeInterval(-90000), ends: Date().addingTimeInterval(-60)), to: home.store.pauseFile)

        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(launchctl.calls, ["kickstart io.github.andyattebery.resticbar.backup.containers"])
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertTrue(home.log().contains("home the pause is over: starting the other sets"))
        XCTAssertFalse(exists(home.store.pauseFile))

        // The next start finds no pause and starts nobody.
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(launchctl.calls.count, 1)
    }

    func testAStartThatLaunchdRefusesAfterAPauseIsInTheLog() throws {
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        var second = sets[0]
        second["name"] = "containers"
        sets.append(second)
        object["sets"] = sets
        try home.writeSettings(object)
        try goodBackup()
        try home.store.makeFolder()
        try home.store.write(PauseState(started: Date().addingTimeInterval(-90000), ends: Date().addingTimeInterval(-60)), to: home.store.pauseFile)
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertTrue(home.log().contains("home launchd didn't start containers"))
        XCTAssertEqual(last()?.outcome, .ok)
    }

    func testResticsWordsAboutTheDestinationDoNotGoToThePhone() throws {
        try home.writeSettings(try home.settingsWithPushover())
        try home.fake("backup.stderr", fixture: "backup-unreachable.stderr")
        try home.fake("backup.exit", "1")
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 1)
        XCTAssertNil(last()?.keychain)
        let sent = FakeWeb.fields(try XCTUnwrap(web.requests.first))
        XCTAssertEqual(sent["title"], "Backup failed: Home")
        XCTAssertEqual(sent["message"], "The backup failed. See ResticBar on your Mac for details.")
        // The Mac's own message says why, in plain words. The log has restic's.
        XCTAssertEqual(messages().first?.text, "The repository can’t be reached: connection refused.")
        XCTAssertTrue(home.log().contains("dial tcp 127.0.0.1:9: connect: connection refused"))
        let body = String(decoding: try XCTUnwrap(web.requests.first?.body), as: UTF8.self)
        for part in ["config", "dial", "127.0.0.1", "http"] {
            XCTAssertFalse(body.contains(part), part)
        }
    }

    // MARK: - Apple's own files that macOS keeps closed

    private let warningLine = #"{"message_type":"exit_error","code":3,"message":"Warning: at least one source file could not be read"}"#

    /// A path in a folder of the test's home that is named as Apple's are.
    private func applesOwn(_ name: String) -> String {
        home.root.path + "/Library/Group Containers/group.com.apple.example/Caches/" + name
    }

    /// restic's line for a file it was refused when it opened it, as in the recording.
    private func refused(_ path: String, _ why: String = "operation not permitted") -> String {
        #"{"message_type":"error","error":{"message":"open \#(path): \#(why)"},"during":"archival","item":"\#(path)"}"#
    }

    /// The stand-in for restic stores a backup, prints these lines, and ends with exit code 3.
    private func resticCouldNotRead(_ lines: [String]) throws {
        try home.fake("backup.stdout", summaryLine + "\n")
        try home.fake("backup.stderr", (lines + [warningLine]).joined(separator: "\n") + "\n")
        try home.fake("backup.exit", "3")
    }

    func testApplesOwnFilesAloneAreAGoodRun() throws {
        fileClass = { _ in 6 }
        try resticCouldNotRead([refused(applesOwn("a.bin")), refused(applesOwn("b.bin"))])
        XCTAssertEqual(makeRun().run(), 0)
        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .ok)
        XCTAssertEqual(result.resticExitCode, 3)
        XCTAssertEqual(result.message, "")
        XCTAssertEqual(result.unreadable, LastResult.Unreadable(count: 0, items: []))
        XCTAssertEqual(result.applesOwn.count, 2)
        XCTAssertEqual(result.applesOwn.items.map { $0.item }, [applesOwn("a.bin"), applesOwn("b.bin")])
        XCTAssertEqual(result.applesOwn.items.map { $0.protectionClass }, [6, 6])
        XCTAssertEqual(result.lastOk, result.ended)
        XCTAssertNotNil(result.stored?.snapshotId)
        // No failure, and nothing for the owner.
        XCTAssertEqual(alerts()?.sets.isEmpty ?? true, true)
        XCTAssertEqual(messages().count, 0)
        XCTAssertTrue(home.log().contains("home couldn't be read, Apple's own (protection class 6): \(applesOwn("a.bin"))"))
        XCTAssertTrue(home.log().contains("home ended: ok, 2 of Apple's own files couldn't be read"))
        XCTAssertFalse(home.log().contains("ended: ok, Warning"))
        XCTAssertEqual(commands(), ["unlock", "backup", "snapshots"])
    }

    func testApplesOwnAndAnotherUnreadableFileAreAFailureForTheOther() throws {
        fileClass = { _ in 6 }
        let letter = home.dataFolder.path + "/letter.txt"
        try resticCouldNotRead([refused(applesOwn("a.bin")), refused(letter, "permission denied")])
        XCTAssertEqual(makeRun().run(), 3)
        let result = try XCTUnwrap(last())
        XCTAssertEqual(result.outcome, .unreadable)
        XCTAssertEqual(result.unreadable.items.map { $0.item }, [letter])
        XCTAssertEqual(result.unreadable.count, 1)
        XCTAssertEqual(result.applesOwn.items.map { $0.item }, [applesOwn("a.bin")])
        XCTAssertNil(result.lastOk)
        XCTAssertEqual(messages().map { $0.kind }, [.failure])
        XCTAssertEqual(messages().first?.text, "1 file couldn’t be read. Everything else was backed up.")
        XCTAssertEqual(alerts()?.sets["home"]?.reported, .unreadable)
        // The log's last line is restic's own for a failure: the count of Apple's own is said for a good run alone.
        XCTAssertTrue(home.log().contains("home ended: unreadable, Warning: at least one source file could not be read"))
        XCTAssertFalse(home.log().contains("ended: unreadable, 1 of Apple's own"))
    }

    /// A run that restic ends another way keeps in its record what restic had met until then.
    func testARunThatEndsAnotherWayKeepsApplesOwnFilesInItsRecord() throws {
        fileClass = { _ in 6 }
        for (code, outcome) in [(Int32(130), Outcome.cancelled), (1, .failed)] {
            try home.fake("backup.stdout", "")
            try home.fake("backup.stderr", refused(applesOwn("a.bin")) + "\n"
                          + #"{"message_type":"exit_error","code":\#(code),"message":"restic gave up"}"# + "\n")
            try home.fake("backup.exit", "\(code)")
            _ = makeRun().run()
            XCTAssertEqual(last()?.outcome, outcome)
            XCTAssertEqual(last()?.applesOwn.items.map { $0.item }, [applesOwn("a.bin")], outcome.rawValue)
            XCTAssertEqual(last()?.unreadable.count, 0, outcome.rawValue)
        }
    }

    /// The same lines count when macOS gives the ordinary class, or none: then the file is refused for another reason.
    func testWithoutAClassThatClosesAFileTheSameFilesCount() throws {
        for given in [3, nil] as [Int?] {
            fileClass = { _ in given }
            try resticCouldNotRead([refused(applesOwn("a.bin")), refused(applesOwn("b.bin"))])
            XCTAssertEqual(makeRun().run(), 3)
            XCTAssertEqual(last()?.outcome, .unreadable)
            XCTAssertEqual(last()?.unreadable.count, 2)
            XCTAssertEqual(last()?.applesOwn.count, 0)
            XCTAssertEqual(last()?.unreadable.items.map { $0.protectionClass }, [given, given])
        }
    }

    func testAfterAFailureARunWithApplesOwnFilesAloneIsGoodAgain() throws {
        try home.writeSettings(try home.settingsWithPushover())
        fileClass = { _ in 1 }
        try home.fake("backup.stderr", fixture: "backup-locked.stderr")
        try home.fake("backup.exit", "11")
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 11)
        XCTAssertEqual(titlesSent(), ["Backup failed: Home"])

        try resticCouldNotRead([refused(applesOwn("a.bin"))])
        try web.answer("POST", pushover, fixture: "pushover-sent")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(messages().map { $0.kind }, [.failure, .goodAgain])
        XCTAssertEqual(titlesSent(), ["Backup failed: Home", "Backup succeeded: Home"])
        XCTAssertNil(alerts()?.sets["home"])

        // It lasts: such files are no news at all, on the Mac or on the phone.
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(messages().count, 2)
        XCTAssertEqual(titlesSent().count, 2)
        XCTAssertEqual(unsent(), [])
    }

    /// A folder of Apple's with a plain name counts as Apple's own once the settings list it.
    func testAFolderOfTheSettingsListCountsAsApplesOwn() throws {
        fileClass = { _ in 1 }
        let index = home.root.path + "/Library/Metadata/CoreSpotlight/store.db"
        try resticCouldNotRead([refused(index)])
        XCTAssertEqual(makeRun().run(), 3)
        XCTAssertEqual(last()?.outcome, .unreadable)

        var object = home.settingsObject()
        object["applesOwnFolders"] = ["~/Library/Metadata/CoreSpotlight"]
        try home.writeSettings(object)
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(last()?.applesOwn.items.map { $0.item }, [index])
    }

    func testOnlyTheFirst500OfApplesOwnFilesAreKeptAndAllAreCounted() throws {
        fileClass = { _ in 6 }
        try resticCouldNotRead((0..<502).map { refused(applesOwn("file-\($0).bin")) })
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(last()?.applesOwn.count, 502)
        XCTAssertEqual(last()?.applesOwn.items.count, 500)
    }

    /// With the real reader: a file that this test makes in class 6 in its own temporary home folder, and removes with it.
    func testARealFileThatMacOSKeepsClosedIsNoFailure() throws {
        let file = URL(fileURLWithPath: applesOwn("model.bin"))
        try makeProtectedFile(at: file, protectionClass: 6)
        try resticCouldNotRead([refused(file.path)])
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(last()?.applesOwn.items.map { $0.protectionClass }, [6])
        // The same line for an ordinary file is a failure: only the class tells the two apart.
        let plain = URL(fileURLWithPath: applesOwn("plain.bin"))
        try Data("x".utf8).write(to: plain)
        try resticCouldNotRead([refused(plain.path)])
        XCTAssertEqual(makeRun().run(), 3)
        XCTAssertEqual(last()?.outcome, .unreadable)
    }

    /// The menu bar item isn't running, and both sets start at the same minute. One of them notices that the pause is over: it
    /// starts the other, and the script hears of the end once, before the backup.
    func testThePauseScriptHearsOnceThatAPauseIsOver() throws {
        var object = try twoSets()
        object["pauseScript"] = try home.notingScript()
        try home.writeSettings(object)
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try goodBackup()
        try home.store.makeFolder()
        try home.store.write(PauseState(started: Date().addingTimeInterval(-90000), ends: Date().addingTimeInterval(-60)), to: home.store.pauseFile)
        let runs = [makeRun("home"), makeRun("photos")], done = DispatchGroup()
        for run in runs { done.enter(); Thread.detachNewThread { _ = run.run(); done.leave() } }
        done.wait()
        XCTAssertEqual([last("home")?.outcome, last("photos")?.outcome], [.ok, .ok])
        XCTAssertEqual(home.scriptCalls(), ["resumed"])
        XCTAssertEqual(launchctl.calls.count, 1)
        XCTAssertEqual(home.log().components(separatedBy: "pause script (end): ok").count, 2)
        XCTAssertFalse(exists(home.store.pauseScriptFile))
    }

    /// It can take a minute, and the menu goes by the run's file: this backup waits, and isn't finishing.
    func testTheRunWaitsWhileThePauseScriptRuns() throws {
        var object = home.settingsObject()
        object["pauseScript"] = try home.script(#"cp "\#(home.store.runFile(set: "home").path)" "\#(home.root.path)/calls""#)
        try home.writeSettings(object)
        try goodBackup()
        try home.store.makeFolder()
        try home.store.write(PauseState(started: Date().addingTimeInterval(-90000), ends: Date().addingTimeInterval(-60)), to: home.store.pauseFile)
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(home.store.read(RunState.self, from: home.root.appendingPathComponent("calls"))?.phase, .waiting)
        XCTAssertEqual(last()?.outcome, .ok)
    }

    func testAPauseScriptThatFailsStopsNoBackup() throws {
        var object = home.settingsObject()
        object["pauseScript"] = try home.script("echo no network; exit 1")
        try home.writeSettings(object)
        try goodBackup()
        try home.store.makeFolder()
        func pauseIsOver() throws { try home.store.write(PauseState(started: Date().addingTimeInterval(-90000), ends: Date().addingTimeInterval(-60)), to: home.store.pauseFile) }
        try pauseIsOver()
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        // Before this set's own backup.
        let log = home.log()
        XCTAssertLessThan(try XCTUnwrap(log.range(of: "home pause script (end): failed, no network")).lowerBound,
                          try XCTUnwrap(log.range(of: "home restic backup starts")).lowerBound)
        XCTAssertEqual(home.store.read(PauseScriptState.self, from: home.store.pauseScriptFile)?.failed, "no network")
        // Gone: the settings are right all the same, and the backup runs.
        try FileManager.default.removeItem(atPath: home.root.path + "/bin/pause")
        try pauseIsOver()
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertTrue(home.log().contains("home pause script (end): failed, The script “~/bin/pause” can’t be found."))
    }

    // MARK: - the ping

    private func pingURL(_ url: String?) throws {
        var object = home.settingsObject()
        var sets = object["sets"] as! [[String: Any]]
        sets[0]["pingURL"] = url
        object["sets"] = sets
        try home.writeSettings(object)
    }

    private func pingState() -> PingState? { home.store.read(PingState.self, from: home.store.pingFile(set: "home")) }

    func testAPingAfterASuccessfulBackupIsTheLastThingARunDoes() throws {
        try pingURL("https://ping.example.com/abc-123?rid=7")
        try goodBackup()
        web.answer("GET", "/abc-123", status: 200, body: "OK")
        web.onRequest = { _ in
            // Until then the Mac is kept awake: nobody sends a ping again that was lost in its sleep.
            XCTAssertEqual([self.awake.begun, self.awake.ended], [1, 0])
            XCTAssertEqual(self.commands(), ["unlock", "backup", "snapshots"])
            XCTAssertNotNil(self.repository())
            XCTAssertEqual(self.last()?.outcome, .ok)
        }
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(web.requests, [WebRequest(method: "GET", url: URL(string: "https://ping.example.com/abc-123?rid=7")!)])
        XCTAssertTrue(home.log().contains("home ping: sent"))
        XCTAssertNotNil(pingState())
        XCTAssertNil(pingState()?.failed)

        // One that fails changes nothing about the backup, and its URL is said nowhere.
        web.onRequest = nil
        web.answer("GET", "/abc-123", status: 404, body: "no abc-123 here")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertEqual(pingState()?.failed, "server returned 404")
        XCTAssertTrue(home.log().contains("home ping: failed, server returned 404"))
        for file in try FileManager.default.contentsOfDirectory(at: home.store.folder, includingPropertiesForKeys: nil) + [home.locations.logFile] {
            XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("abc-123"), file.lastPathComponent)
        }
        XCTAssertEqual([awake.begun, awake.ended], [2, 2])
        // Without a URL nothing is called, and what the last ping came to is forgotten.
        try pingURL(nil)
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(web.requests.count, 2)
        XCTAssertFalse(exists(home.store.pingFile(set: "home")))
    }

    /// Changed in the window while the backup runs, or during the ping itself.
    func testAPingURLThatIsChangedDuringTheRun() throws {
        try pingURL("https://ping.example.com/old")
        try goodBackup()
        home.secrets.onRead = { try? self.pingURL("https://ping.example.com/new") }
        web.answer("GET", "/new", status: 200)
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(web.asked, ["GET /new"])
        home.secrets.onRead = nil
        home.store.remove(home.store.pingFile(set: "home"))
        // What came of this one is about a URL that is saved no longer.
        web.onRequest = { _ in try? self.pingURL("https://ping.example.com/newer") }
        web.answer("GET", "/new", status: 404)
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(web.asked, ["GET /new", "GET /new"])
        XCTAssertNil(pingState())
    }

    func testNoOtherOutcomeIsPinged() throws {
        try pingURL("https://ping.example.com/abc")
        for (code, fixture) in [("3", "backup-unreadable"), ("11", "backup-locked"), ("12", "backup-wrong-password"), ("1", "backup-unreachable"), ("130", "backup-cancelled")] {
            try home.fake("backup.stdout", fixture: fixture + ".stdout")
            try home.fake("backup.stderr", fixture: fixture + ".stderr")
            try home.fake("backup.exit", code)
            _ = makeRun().run()
            XCTAssertNotEqual(last()?.outcome, .ok, fixture)
        }
        // An empty backup, which restic calls a good one.
        try home.fake("backup.stderr", "")
        try home.fake("backup.exit", "0")
        try home.fake("backup.stdout", #"{"message_type":"summary","total_files_processed":0,"snapshot_id":"0123abcd0123abcd"}"# + "\n")
        _ = makeRun().run()
        XCTAssertEqual(last()?.outcome, .noFiles)
        // The keychain, the access and a folder that is gone.
        home.secrets.isLocked = true
        _ = makeRun().run()
        XCTAssertEqual(last()?.outcome, .keychainRefused)
        XCTAssertEqual(web.requests, [])
        XCTAssertFalse(exists(home.store.pingFile(set: "home")))
    }

    /// A monitor that the pause script has paused would start again with the ping of a backup that was still running.
    func testARunThatEndsDuringAPauseIsNotPinged() throws {
        try pingURL("https://ping.example.com/abc")
        try goodBackup()
        try home.fake("backup.run", "#!/bin/sh\nprintf '{\"started\":\"2026-01-05T15:00:00Z\",\"ends\":\"2099-01-05T15:00:00Z\"}' > '\(home.store.pauseFile.path)'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.resticFolder.path + "/backup.run")
        XCTAssertEqual(makeRun().run(), 0)
        XCTAssertEqual(last()?.outcome, .ok)
        XCTAssertNotNil(Pause.read(store: home.store))
        XCTAssertEqual(web.requests, [])
        XCTAssertTrue(home.log().contains("home ping: skipped, backups are paused"))
    }
}
