import XCTest
@testable import ResticBarCore

/// The commands behind the settings window, against stand-ins for the preferences, the keychain, launchd and restic.
final class ChangingTests: XCTestCase {
    private var home: TestHome!
    private var launchctl: FakeLaunchctl!
    private var jobs: JobFiles!
    private var said: [String] = []
    /// How often a command said that nothing may stop it any more, and what had been said by then.
    private var began: [[String]] = []
    private let label = "io.github.andyattebery.resticbar.backup."

    override func setUpWithError() throws {
        home = try TestHome()
        launchctl = FakeLaunchctl()
        jobs = JobFiles(locations: home.locations, launchctl: launchctl, backgroundItems: FakeBackgroundItems(), helperPath: "/a/helper", patience: 0.5)
        said = []
        began = []
        try FileManager.default.createDirectory(at: home.root.appendingPathComponent("photos"), withIntermediateDirectories: true)
        var object = try home.settingsWithPushover()
        object["sets"] = object["sets"] as! [[String: Any]] + [["name": "photos", "title": "Photos", "paths": ["~/photos"], "excludeFiles": ["~/excludes"],
                                                                "skipCloudOnlyFiles": false, "schedule": [["hour": 12, "minute": 30]]]]
        try home.writeSettings(object)
        _ = jobs.write(settings: try home.settings())
        _ = jobs.load(settings: try home.settings())
        launchctl.calls = []
    }

    override func tearDown() {
        home.remove()
    }

    private func change(_ change: SettingsChange, patience: TimeInterval = 5) throws -> Int32 {
        said = []
        return Changing.change(json: try JSONEncoder().encode(change), locations: home.locations, jobs: jobs, patience: patience,
                               beforeSaving: { self.began.append(self.said) }) { self.said.append($0) }
    }

    /// The sets whose schedule launchd doesn't have.
    private func withoutSchedule() throws -> [String] {
        JobState.read(settings: try home.settings(), locations: home.locations, launchctl: launchctl, backgroundItems: FakeBackgroundItems())
            .filter { !$0.hasSchedule }.map { $0.set }
    }

    private let nine = ScheduleChoice.hourly(minute: 9).entries!

    // MARK: - one change

    /// Only the job of the set that changed is loaded anew.
    func testANewScheduleIsLoadedAtOnce() throws {
        XCTAssertEqual(try change(.schedule(set: "home", entries: nine)), 0)
        XCTAssertEqual(said, ["changed: sets", "written: \(label)home.plist", "unchanged: \(label)photos.plist", "loaded: \(label)home", "already loaded: \(label)photos"])
        XCTAssertEqual(launchctl.calls, ["bootout \(label)home", "bootstrap \(label)home"])
        XCTAssertEqual(began, [[]])
        XCTAssertEqual(try withoutSchedule(), [])
        // The same once more: nothing to do.
        launchctl.calls = []
        XCTAssertEqual(try change(.schedule(set: "home", entries: nine)), 0)
        XCTAssertEqual(said.first, "settings: unchanged")
        XCTAssertEqual(launchctl.calls, [])
    }

    /// Another title is no reason to touch a job, whatever state it is in.
    func testOtherChangesLeaveTheJobsAlone() throws {
        home.store.remove(home.store.jobsFile)
        for one in [SettingsChange.title(set: "home", title: "X"), .openAtLogin(false), .skipCloudOnlyFiles(set: "home", skip: false), .folders(set: "photos", folders: ["~/photos", "~/data"]),
                    .excluded(set: "home", list: home.root.path + "/excludes", removing: ["x"], adding: ["*.tmp"])] {
            XCTAssertEqual(try change(one), 0)
        }
        XCTAssertEqual(said, ["changed: excludes"])
        XCTAssertEqual(try String(contentsOf: home.root.appendingPathComponent("excludes"), encoding: .utf8), "*.tmp\n")
        XCTAssertEqual(launchctl.calls, [])
    }

    func testANewSetGetsItsListAndItsJob() throws {
        XCTAssertEqual(try change(.add(title: "Music", folders: ["~/data", "~/photos"], entries: nine)), 0)
        XCTAssertEqual(launchctl.calls, ["bootstrap \(label)music"])
        XCTAssertEqual(try String(contentsOf: home.locations.listFile(forSet: "music"), encoding: .utf8), "")
        XCTAssertEqual(try home.settings().sets.map { $0.name }, ["home", "photos", "music"])
    }

    func testARemovedSetLosesItsJob() throws {
        XCTAssertEqual(try change(.remove(set: "photos")), 0)
        XCTAssertEqual(launchctl.calls, ["bootout \(label)photos"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.locations.jobFile(forSet: "photos").path))
        XCTAssertEqual(try change(.remove(set: "photos")), 0)
        XCTAssertEqual(try change(.remove(set: "home")), 41)
        XCTAssertEqual(said, ["At least one backup is required."])
    }

    /// launchd has the old schedule then, and the same change can be sent again.
    func testAJobThatLaunchdDoesNotLoad() throws {
        launchctl.refuses = true
        XCTAssertEqual(try change(.schedule(set: "home", entries: nine)), 45)
        XCTAssertEqual(said.last { $0.hasPrefix("launchd") }, "launchd refused to load \(label)home")
        XCTAssertEqual(try home.settings().sets[0].schedule, nine)
        // An old job that doesn't go in time stays loaded, with the old schedule: that has to show too.
        launchctl.refuses = false
        _ = try change(.schedule(set: "home", entries: nine))
        launchctl.lingers = 60
        XCTAssertEqual(try change(.schedule(set: "home", entries: ScheduleChoice.hourly(minute: 10).entries!)), 45)
        XCTAssertEqual(try withoutSchedule(), ["home"])
        launchctl.lingers = 0
        launchctl.loaded.remove("\(label)home")
        XCTAssertEqual(try change(.schedule(set: "home", entries: nine)), 0)
        XCTAssertTrue(launchctl.loaded.contains("\(label)home"))
    }

    /// Then nothing is changed at all: the settings go back to what launchd has.
    func testAJobFileThatCanNotBeWritten() throws {
        let folder = home.locations.launchAgentsFolder.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        let before = try home.settings()
        XCTAssertEqual(try change(.schedule(set: "home", entries: nine)), 1)
        XCTAssertTrue(said.contains { $0.hasPrefix("could not write \(label)home.plist") })
        XCTAssertEqual(try home.settings(), before)
        XCTAssertEqual(launchctl.calls, [])
        XCTAssertEqual(try withoutSchedule(), [])
    }

    func testWhatIsRefusedOrNotSaved() throws {
        let before = home.preferences.writes
        XCTAssertEqual(try change(.title(set: "home", title: "")), 41)
        XCTAssertEqual(said, ["Enter a name."])
        XCTAssertEqual(began, [])
        XCTAssertEqual(home.preferences.writes, before)
        XCTAssertEqual(Changing.change(json: Data("{}".utf8), locations: home.locations, jobs: jobs) { self.said.append($0) }, 64)
        home.preferences.refuses = true
        XCTAssertEqual(try change(.openAtLogin(false)), 1)
        XCTAssertEqual(said, ["the settings couldn’t be saved"])
    }

    // MARK: - what must not happen at the same time

    /// While a backup runs or waits, or a helper is at work on the set, nothing that would disturb it is changed. The rest is.
    func testWhileABackupRuns() throws {
        try home.store.makeFolder()
        let quiet: [SettingsChange] = [.schedule(set: "home", entries: nine), .folders(set: "home", folders: ["~/data", "~/photos"]), .remove(set: "home"),
                                       .add(title: "Music", folders: ["~/data", "~/photos"], entries: nine)]
        let before = try home.settings()
        var lock = try XCTUnwrap(FileLock.tryLock(at: home.store.runLockFile))
        for one in quiet {
            XCTAssertEqual(try change(one), 75, "\(one)")
            XCTAssertEqual(said, ["a backup is running"])
        }
        XCTAssertEqual(try repository(.init(password: "x")), 75)
        XCTAssertEqual(try change(.openAtLogin(true)), 0)
        lock.unlock()
        lock = try XCTUnwrap(FileLock.tryLock(at: home.store.setLockFile(set: "home")))
        XCTAssertEqual(try change(quiet[0]), 75)
        // Another set's helper as well: it asks the repository for every set's newest backups.
        XCTAssertEqual(try change(.folders(set: "photos", folders: ["~/data", "~/photos"])), 75)
        XCTAssertEqual(try repository(.init(host: "other-mac")), 75)
        XCTAssertEqual(try change(.title(set: "home", title: "Home")), 0)
        lock.unlock()
        XCTAssertEqual(try home.settings().sets, before.sets)
        XCTAssertEqual(launchctl.calls, [])
        XCTAssertEqual(try change(quiet[0]), 0)
        // It lets go of both.
        XCTAssertFalse(FileLock.isHeld(at: home.store.runLockFile) || FileLock.isHeld(at: home.store.settingsLockFile))
    }

    func testOneAtATime() throws {
        try home.store.makeFolder()
        let lock = try XCTUnwrap(FileLock.tryLock(at: home.store.settingsLockFile))
        XCTAssertEqual(try change(.openAtLogin(false), patience: 0.3), 1)
        XCTAssertEqual(said, ["another program is changing ResticBar’s settings"])
        XCTAssertTrue(try home.settings().openAtLogin)
        XCTAssertNil(Changing.alone(locations: home.locations, patience: 0.3) { 1 })
        let keys = Data(#"{"pushover-token": "x"}"#.utf8), host = Data(#"{"host": "other-mac"}"#.utf8)
        XCTAssertEqual(Changing.setSecrets(json: keys, locations: home.locations, secrets: home.secrets, lockPatience: 0.3) { _ in }, 1)
        XCTAssertEqual(Changing.setRepository(json: host, locations: home.locations, secrets: home.secrets, lockPatience: 0.3) { _ in }, 1)
        XCTAssertNotEqual(home.secrets[.pushoverToken], "x")
        XCTAssertEqual(home.calls(), [])
        lock.unlock()
        XCTAssertEqual(try change(.openAtLogin(false)), 0)
    }

    // MARK: - what is known of the backups

    private func remember() throws {
        let time = at("2026-01-05T15:00:00Z")
        try home.store.makeFolder()
        try home.store.write(RepositoryState(asked: time, sets: ["home": .init(time: time, snapshotId: "a"), "photos": .init(time: time, snapshotId: "b")]), to: home.store.repositoryFile)
        for set in ["home", "photos"] { try home.store.write(madeUpResult(set: set, outcome: .ok, ended: time, lastOk: time), to: home.store.lastFile(set: set)) }
    }

    private func known() -> [String] {
        let listed = home.store.read(RepositoryState.self, from: home.store.repositoryFile)?.sets.keys.sorted() ?? []
        return listed + ["home", "photos"].filter { home.store.read(LastResult.self, from: home.store.lastFile(set: $0))?.lastOk != nil }.map { "\($0) ok" }
    }

    /// The backups that are there are of the old folder. The menu must not show their time for the new one.
    func testAnotherFolderForgetsTheBackupsOfTheOldOne() throws {
        try remember()
        XCTAssertEqual(try change(.title(set: "photos", title: "X")), 0)
        XCTAssertEqual(try change(.folders(set: "photos", folders: ["~/photos/"])), 0)
        XCTAssertEqual(known(), ["home", "photos", "home ok", "photos ok"])
        XCTAssertEqual(try change(.folders(set: "photos", folders: ["~/photos", "~/data"])), 0)
        XCTAssertEqual(known(), ["home", "home ok"])
        XCTAssertNotNil(home.store.read(LastResult.self, from: home.store.lastFile(set: "photos")))
    }

    // MARK: - the repository

    private func repository(_ new: Changing.NewRepository, trial: Changing.Trial = Changing.Trial(), patience: TimeInterval = 10) throws -> Int32 {
        said = []
        began = []
        return Changing.setRepository(json: try JSONEncoder().encode(new), locations: home.locations, secrets: home.secrets, trial: trial, patience: patience,
                                      beforeSaving: { self.began.append(self.said) }) { self.said.append($0) }
    }

    private var marks: [String] { home.preferences.values[SettingsEditor.Extra.keysChangedHere] as? [String] ?? [] }
    private var pair: [String?] { [home.secrets[.repository], home.secrets[.password]] }

    func testANewAddressAndPasswordAreTriedAndSaved() throws {
        try remember()
        XCTAssertEqual(try repository(.init(address: " new-address ", password: "new-password")), 0)
        XCTAssertEqual(said, ["1 backup under this name", "saved: repository", "saved: password", "saved"])
        XCTAssertEqual(began, [["1 backup under this name"]])
        XCTAssertEqual(home.given(), ["new-address new-password"])
        XCTAssertEqual(home.calls(), ["snapshots --json --no-lock --repository-file /dev/fd/3 --password-file /dev/fd/4 --host example-mac"])
        XCTAssertEqual(pair, ["new-address", "new-password"])
        XCTAssertEqual(marks, ["password", "repository"])
        XCTAssertEqual(known(), [])
    }

    /// What isn't handed over is the saved one. Another password is no other repository.
    func testOneOfTheTwo() throws {
        try remember()
        XCTAssertEqual(try repository(.init(password: "new-password")), 0)
        XCTAssertEqual(home.given(), ["made-up-address-0 new-password"])
        XCTAssertEqual(pair, ["made-up-address-0", "new-password"])
        XCTAssertEqual(marks, ["password"])
        XCTAssertEqual(known().count, 4)
        XCTAssertEqual(try repository(.init(address: "new-address", password: "")), 0)
        XCTAssertEqual(home.given().last, "new-address new-password")
        XCTAssertEqual(known(), [])
    }

    func testAnotherName() throws {
        try remember()
        XCTAssertEqual(try repository(.init(host: "other-mac")), 0)
        XCTAssertTrue(home.calls()[0].hasSuffix("--host other-mac"))
        XCTAssertEqual(try home.settings().repository, Settings.Repository(host: "other-mac", lockWaitMinutes: 360))
        XCTAssertEqual(known(), [])
        XCTAssertEqual(marks, [])
    }

    /// The one that opens can still be the wrong one.
    func testARepositoryWithoutBackupsOfThisMac() throws {
        try home.fake("snapshots.stdout", "[]\n")
        XCTAssertEqual(try repository(.init(address: "new-address")), 46)
        XCTAssertEqual(said, ["0 backups under this name"])
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
        XCTAssertEqual(try repository(.init(address: "new-address", anyway: true)), 0)
        XCTAssertEqual(pair, ["new-address", "made-up-password-0"])
    }

    /// Fixed sentences: restic prints an address that it can't read, with the login in it.
    func testARepositoryThatDoesNotOpen() throws {
        try home.fake("snapshots.stdout", "")
        try home.fake("snapshots.stderr", "Fatal: invalid: rest:http://alex:secret-login@backup.example.com/\n")
        for (exit, code, words) in [(10, 10, "The repository can’t be found."), (12, 12, "Incorrect repository password."),
                                    (1, 1, "restic couldn’t open the repository (exit code 1)."), (0, 1, "restic couldn’t open the repository (exit code 0).")] {
            try home.fake("snapshots.exit", "\(exit)")
            XCTAssertEqual(try repository(.init(address: "new-address", anyway: true)), Int32(code))
            XCTAssertEqual(said, [words])
        }
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
        XCTAssertEqual(began, [])
        try home.fake("snapshots.hold", "")
        XCTAssertEqual(try repository(.init(address: "new-address"), patience: 1), 1)
        XCTAssertEqual(said, ["The repository didn’t respond within 1 seconds."])
        XCTAssertEqual(home.calls().last, "INT")
    }

    /// What restic 0.20.0 prints for a wrong user name or server password. Its own words don't come out here either.
    func testAServerThatRefusesTheLogin() throws {
        try home.fake("snapshots.stdout", "")
        try home.fake("snapshots.exit", "1")
        for (answer, words) in [("401): 401 Unauthorized", "Incorrect user name or server password."), ("403): 403 Forbidden", "Incorrect user name or server password."),
                                ("500): 500 Internal Server Error", "restic couldn’t open the repository (exit code 1).")] {
            try home.fake("snapshots.stderr", "Stat(<config/>) failed: unexpected HTTP response (\(answer)\n"
                + #"{"message_type":"exit_error","code":1,"message":"Fatal: unable to open config file: unexpected HTTP response (\#(answer)\nrest:http://user:***@backup.example.com/"}"# + "\n")
            XCTAssertEqual(try repository(.init(address: "new-address")), 1)
            XCTAssertEqual(said, [words])
        }
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
    }

    /// No backup can start while a repository is tried. So the try has an end also when restic takes no notice of the signal, and
    /// when what restic started keeps its output open.
    func testAResticThatDoesNotStop() throws {
        let restic = home.resticFolder.appendingPathComponent("restic")
        try Data("#!/bin/bash\ntrap '' INT\nsleep 6 &\ntouch \"$0.began\"\nwait\nsleep 6\n".utf8).write(to: restic)
        var began = Date()
        XCTAssertEqual(Changing.setRepository(json: Data(#"{"address": "new-address"}"#.utf8), locations: home.locations, secrets: home.secrets, patience: 0.5, grace: 0.5) { self.said.append($0) }, 1)
        XCTAssertEqual(said, ["The repository didn’t respond within 0 seconds."])
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
        XCTAssertFalse(FileLock.isHeld(at: home.store.runLockFile))
        let trial = Changing.Trial()
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 0.5)
            trial.stop()
        }
        began = Date()
        XCTAssertEqual(Changing.setRepository(json: Data(#"{"address": "new-address"}"#.utf8), locations: home.locations, secrets: home.secrets, trial: trial, grace: 0.5) { _ in }, 130)
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
    }

    func testCancelledWhileItIsTried() throws {
        try home.fake("snapshots.hold", "")
        let trial = Changing.Trial()
        Thread.detachNewThread { [home] in
            _ = eventually { !home!.calls().isEmpty }
            trial.stop()
        }
        XCTAssertEqual(try repository(.init(address: "new-address"), trial: trial), 130)
        XCTAssertEqual(began, [])
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
        // One that was stopped before restic started.
        let early = Changing.Trial()
        early.stop()
        let asked = Date()
        XCTAssertEqual(try repository(.init(address: "new-address"), trial: early), 130)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 5)
        // And one that was stopped when restic had answered already.
        home.unfake("snapshots.hold")
        let late = Changing.Trial()
        said = []
        XCTAssertEqual(Changing.setRepository(json: Data(#"{"address": "new-address"}"#.utf8), locations: home.locations, secrets: home.secrets, trial: late,
                                              beforeSaving: { XCTFail("nothing is saved any more") }) { self.said.append($0); late.stop() }, 130)
        XCTAssertEqual(said, ["1 backup under this name"])
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
    }

    /// An item is deleted before it is saved anew. So whatever goes wrong, the old ones are put back.
    func testWhatCanNotBeSavedIsPutBack() throws {
        for unsavable in [Secret.repository, .password] {
            home.secrets.refusesOnce = [unsavable]
            XCTAssertEqual(try repository(.init(address: "new-address", password: "new-password")), 42)
            XCTAssertEqual(said.last, "could not save \(unsavable.rawValue): the keychain refused it (error -61)")
            XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"], unsavable.rawValue)
        }
        home.preferences.refuses = true
        XCTAssertEqual(try repository(.init(address: "new-address", host: "other-mac")), 1)
        home.preferences.refuses = false
        XCTAssertEqual(pair, ["made-up-address-0", "made-up-password-0"])
        XCTAssertEqual(try home.settings().repository.host, "example-mac")
        XCTAssertEqual(marks, [])
        home.secrets.isLocked = true
        home.secrets.forgetTheCalls()
        XCTAssertEqual(try repository(.init(address: "new-address")), 42)
        XCTAssertEqual(said, ["the keychain is locked"])
        XCTAssertTrue(home.secrets.calls.isEmpty)
    }

    /// A keychain that gives no answer to the read may still have the old one, and that couldn't be put back.
    func testAKeychainThatStallsLosesNothing() throws {
        home.secrets.silent = [.pushoverUser]
        XCTAssertEqual(try keys(["pushover-token": "a", "pushover-user": "b"]), 42)
        XCTAssertEqual(said, ["could not save pushover-user: \(SecretRefusal.noAnswer.words)"])
        XCTAssertEqual([home.secrets[.pushoverToken], home.secrets[.pushoverUser]], ["made-up-token-123", "made-up-user-456"])
        home.secrets.silent = []
        // The host can't be saved, and then the old address can't be either: that is said.
        home.preferences.refuses = true
        home.secrets.unsavableAfterwards = .repository
        XCTAssertEqual(try repository(.init(address: "new-address", host: "other-mac")), 1)
        XCTAssertEqual(said.suffix(2), ["the old repository couldn't be put back", "the settings couldn’t be saved"])
    }

    func testAnInputThatSaysNothing() throws {
        XCTAssertEqual(try repository(.init(address: " ", password: "")), 64)
        XCTAssertEqual(Changing.setRepository(json: Data("[]".utf8), locations: home.locations, secrets: home.secrets) { _ in }, 64)
        home.preferences.values["version"] = 1
        XCTAssertEqual(try repository(.init(address: "x")), 41)
    }

    // MARK: - Pushover's keys

    private func keys(_ object: Any) throws -> Int32 {
        said = []
        return Changing.setSecrets(json: try JSONSerialization.data(withJSONObject: object), locations: home.locations, secrets: home.secrets) { self.said.append($0) }
    }

    func testAKeyIsSavedAndTheOthersStay() throws {
        XCTAssertEqual(try keys(["pushover-token": " new-token\n"]), 0)
        XCTAssertEqual(said, ["saved: pushover-token"])
        XCTAssertEqual(home.secrets[.pushoverToken], "new-token")
        XCTAssertEqual(home.secrets[.pushoverUser], "made-up-user-456")
        XCTAssertEqual(marks, ["pushover-token"])
        // The same key once more is no change.
        XCTAssertEqual(try keys(["pushover-user": home.secrets[.pushoverUser]!]), 0)
        XCTAssertEqual(said, ["unchanged: pushover-user"])
        XCTAssertEqual(marks, ["pushover-token"])
        XCTAssertEqual(try keys(["pushover-token": "a", "pushover-user": "b"]), 0)
        XCTAssertEqual(marks, ["pushover-token", "pushover-user"])
        // An installer's are its own again.
        let all = Dictionary(uniqueKeysWithValues: Secret.allCases.map { ($0.rawValue, "x") })
        XCTAssertEqual(Installing.writeSecrets(json: try home.json(all), locations: home.locations, secrets: home.secrets) { _ in }, 0)
        XCTAssertEqual(marks, [])
    }

    func testKeysThatAreNotTaken() throws {
        let cases: [([String: String], String)] = [(["colour": "x"], "unknown key: colour"), (["password": "x"], "password is the repository's"),
                                                   (["pushover-token": " "], "pushover-token is empty"), (["grafana-token": "x"], "unknown key: grafana-token")]
        for (given, words) in cases {
            XCTAssertEqual(try keys(given), 64)
            XCTAssertEqual(said, [words])
        }
        XCTAssertEqual(try keys([String: String]()), 64)
        home.secrets.refusesOnce = [.pushoverUser]
        XCTAssertEqual(try keys(["pushover-token": "a", "pushover-user": "b"]), 42)
        XCTAssertEqual([home.secrets[.pushoverToken], home.secrets[.pushoverUser]], ["made-up-token-123", "made-up-user-456"])
        XCTAssertEqual(marks, [])
        // One that wasn't there before isn't left behind either.
        home.secrets[.pushoverToken] = nil
        home.secrets.refusesOnce = [.pushoverUser]
        XCTAssertEqual(try keys(["pushover-token": "a", "pushover-user": "b"]), 42)
        XCTAssertNil(home.secrets[.pushoverToken])
    }

    /// The window shows them. Any other program that starts the helper for them gets none.
    func testTheSecretsAreShownToTheAppAlone() throws {
        func show(_ isTheApp: Bool) -> (Int32, [String]) {
            said = []
            return (Changing.showSecrets(secrets: home.secrets, toTheApp: isTheApp) { self.said.append($0) }, said)
        }
        let refused = show(false)
        XCTAssertEqual(refused.0, 43)
        XCTAssertEqual(refused.1, ["only ResticBar itself is shown the passwords and keys"])
        XCTAssertTrue(home.secrets.calls.isEmpty)
        home.secrets[.pushoverToken] = nil
        let shown = show(true)
        XCTAssertEqual(shown.0, 0)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: Data(shown.1[0].utf8)), [
            "repository": "made-up-address-0", "password": "made-up-password-0", "pushover-user": "made-up-user-456"])
        home.secrets.silent = [.password]
        XCTAssertEqual(show(true).0, 42)
        XCTAssertEqual(said, [])
        // What started this test isn't ResticBar.
        XCTAssertFalse(Caller.isTheApp())
        XCTAssertEqual(Caller.text(identifier: "a.b", certificate: Data([1, 0xAB])), "identifier \"a.b\" and certificate leaf = H\"01ab\"")
    }

    func testWhichKeysTheKeychainGives() {
        func status() -> [String] {
            said = []
            XCTAssertEqual(Changing.secretsStatus(secrets: home.secrets) { self.said.append($0) }, 0)
            return said
        }
        home.secrets[.pushoverToken] = nil
        home.secrets.unreadable = [.password]
        XCTAssertEqual(status(), ["repository: saved", "password: the keychain refused it (error -25293)", "pushover-token: missing", "pushover-user: saved"])
        home.secrets.silent = [.password]
        XCTAssertEqual(status().count, 2)
    }

    // MARK: - what was changed since an installer

    private func changes() throws -> [String: Any]? {
        said = []
        XCTAssertEqual(Changing.changes(locations: home.locations) { self.said.append($0) }, 0)
        return try? JSONSerialization.jsonObject(with: Data(said.joined().utf8)) as? [String: Any]
    }

    func testWhatWasChangedSinceAnInstaller() throws {
        _ = try changes()
        XCTAssertEqual(said, ["no installer has saved settings"])
        XCTAssertEqual(Installing.writeSettings(json: try home.json(home.preferences.values), locations: home.locations) { _ in }, 0)
        _ = try changes()
        XCTAssertEqual(said, ["no changes"])

        _ = try change(.pauseChoices([2]))
        _ = try change(.pushover(false))
        _ = try change(.excluded(set: "home", list: home.root.path + "/excludes", removing: ["x"], adding: ["*.tmp"]))
        _ = try change(.add(title: "Music", folders: ["~/data", "~/photos"], entries: nine))
        _ = try change(.excluded(set: "music", list: home.locations.listFile(forSet: "music").path, removing: [], adding: ["*.bak"]))
        XCTAssertEqual(try keys(["pushover-token": "secret-x9"]), 0)
        let found = try XCTUnwrap(try changes())
        XCTAssertEqual((found["settings"] as? [String: Any])?.keys.sorted(), ["pauseChoicesDays", "pushover", "sets"])
        let settings = try XCTUnwrap(found["settings"] as? [String: [String: Any]])
        XCTAssertNil(settings["pauseChoicesDays"]?["installer"])
        XCTAssertEqual(settings["pauseChoicesDays"]?["now"] as? [Int], [2])
        XCTAssertEqual(settings["pushover"]?["installer"] as? Bool, true)
        XCTAssertNil(settings["pushover"]?["now"])
        XCTAssertEqual((settings["sets"]?["now"] as? [Any])?.count, 3)
        XCTAssertEqual(found["lists"] as? [String: [String: [String]]], ["excludes": ["added": ["*.tmp"], "removed": ["x"]], "excluded-music": ["added": ["*.bak"], "removed": []]])
        XCTAssertEqual(found["keys"] as? [String], ["pushover-token"])
        XCTAssertEqual((found["saved"] as? [String: Any])?.keys.sorted(), ["pauseChoicesDays", "repository", "restic", "sets", "version"])
        XCTAssertFalse(said.joined().contains("secret-x9"))
    }

    /// An installer's run forgets everything that was changed here.
    func testAnInstallerStartsAnew() throws {
        let object = home.preferences.values
        XCTAssertEqual(Installing.writeSettings(json: try home.json(object), locations: home.locations) { _ in }, 0)
        _ = try change(.pushover(false))
        said = []
        XCTAssertEqual(Installing.writeSettings(json: try home.json(object), locations: home.locations) { self.said.append($0) }, 0)
        XCTAssertEqual(said, ["changed: pushover"])
        _ = try changes()
        XCTAssertEqual(said, ["no changes"])
        // A list that the installer wrote itself meanwhile is its own, and its run says that no setting changed.
        try Data("y\n".utf8).write(to: home.root.appendingPathComponent("excludes"))
        XCTAssertNotNil(try changes())
        said = []
        XCTAssertEqual(Installing.writeSettings(json: try home.json(object), locations: home.locations) { self.said.append($0) }, 0)
        XCTAssertEqual(said, ["settings: unchanged"])
        _ = try changes()
        XCTAssertEqual(said, ["no changes"])
    }

    /// No address, password or key in anything that is said.
    func testNoSecretIsEverSaid() throws {
        var everything: [String] = []
        for refused in [Set<Secret>(), Set(Secret.ofTheRepository)] {
            home.secrets.refusesOnce = refused
            _ = try repository(.init(address: "address-x1", password: "password-x2"))
            everything += said
            _ = try keys(["pushover-user": "token-x3", "pushover-token": "token-x4"])
            everything += said
        }
        _ = Changing.secretsStatus(secrets: home.secrets) { everything.append($0) }
        XCTAssertGreaterThan(everything.count, 10)
        for value in ["x1", "x2", "x3", "x4", "made-up"] { XCTAssertFalse(everything.joined(separator: "\n").contains(value), value) }
    }

    func testWhatTheWindowSaysOfAnAnswer() {
        let cases: [(Int32, [String], String?)] = [
            (0, ["changed: sets"], nil), (41, ["Enter a name.", "And more."], "Enter a name.\nAnd more."),
            (45, ["changed: sets", "launchd refused to load x"], nil),
            (75, ["a backup is running"], "A backup is running. Try again later."),
            (1, ["changed: sets", "could not write x: y", "unchanged: z"], "The schedule couldn’t be saved."),
            (1, ["the settings couldn’t be saved"], "The settings couldn’t be saved."), (12, ["Incorrect repository password."], "Incorrect repository password."),
            (42, ["saved: repository", "could not save password: the keychain is locked"], "Could not save password: the keychain is locked."),
            (1, [], "The change couldn’t be saved."), (41, [], "resticbar-helper exited with code 41."), (9, ["x"], "resticbar-helper exited with code 9."),
        ]
        for (code, lines, words) in cases { XCTAssertEqual(Changing.problem(exit: code, lines: lines), words) }
    }

    /// What the window says of the last ping is about the URL that was called then.
    func testAnotherPingURLForgetsHowTheLastPingWent() throws {
        try home.store.makeFolder()
        func failed() throws { for set in ["home", "photos"] { try home.store.write(PingState(time: Date(), failed: "server returned 404"), to: home.store.pingFile(set: set)) } }
        func known() -> [Bool] { ["home", "photos"].map { FileManager.default.fileExists(atPath: home.store.pingFile(set: $0).path) } }
        try failed()
        XCTAssertEqual(try change(.title(set: "home", title: "Another")), 0)
        XCTAssertEqual(known(), [true, true])
        XCTAssertEqual(try change(.pingURL(set: "home", url: "https://ping.example.com/abc-x7")), 0)
        XCTAssertEqual(said, ["changed: sets"])
        XCTAssertEqual(known(), [false, true])
        // The same for an installer.
        try failed()
        var object = home.preferences.values
        XCTAssertEqual(Installing.writeSettings(json: try home.json(object), locations: home.locations) { _ in }, 0)
        XCTAssertEqual(known(), [true, true])
        var sets = object["sets"] as! [[String: Any]]
        sets[0]["pingURL"] = nil
        object["sets"] = sets
        XCTAssertEqual(Installing.writeSettings(json: try home.json(object), locations: home.locations) { _ in }, 0)
        XCTAssertEqual(known(), [false, true])
    }
}
