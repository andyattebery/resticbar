import XCTest
@testable import ResticBarCore

/// What the menu shows for each state of the files, rule by rule.
final class MenuStateTests: XCTestCase {
    /// A Wednesday noon.
    private let now = at("2026-01-07T12:00:00Z")
    private let home = RepositoryState.SetState(time: at("2026-01-07T11:00:00Z"), snapshotId: "0123abcd")
    private let containers = RepositoryState.SetState(time: at("2026-01-06T12:30:00Z"), snapshotId: "4567cdef")

    private func jobs(home: (Bool, BackgroundStatus) = (true, .enabled), containers: (Bool, BackgroundStatus) = (true, .enabled),
                      files: Bool = true) -> [JobState] {
        [JobState(set: "home", fileExists: files, loaded: home.0, background: home.1),
         JobState(set: "containers", fileExists: files, loaded: containers.0, background: containers.1)]
    }

    /// Both sets backed up, both jobs loaded and allowed, nothing wrong.
    private func idle() -> StatusInputs {
        StatusInputs(settings: .ok(madeUpSettings()), jobs: jobs(),
                     repository: RepositoryState(asked: at("2026-01-07T11:01:00Z"), sets: ["home": home, "containers": containers]))
    }

    private func run(_ set: String, _ phase: RunState.Phase, percent: Double? = nil, seconds: Int? = nil) -> RunState {
        let began = at("2026-01-07T11:59:00Z")
        let progress = percent.map { ResticStatus(percentDone: $0, secondsRemaining: seconds, bytesDone: 0, totalBytes: 0,
                                                  filesDone: 0, totalFiles: 0, errorCount: 0) }
        return RunState(set: set, started: began, phase: phase, since: began, progress: progress)
    }

    private func failure(_ set: String, _ outcome: Outcome, message: String = "", unreadable: Int = 0) -> AlertsState.Failure {
        AlertsState.Failure(since: at("2026-01-07T09:00:00Z"), reported: outcome == .unreadable ? .unreadable : .nothingStored,
                            result: madeUpResult(set: set, outcome: outcome, ended: at("2026-01-07T11:00:00Z"), message: message,
                                                 unreadable: unreadable))
    }

    /// With a 24-hour locale unless a test names another, so that a text here doesn't depend on the machine that runs it.
    private func make(_ inputs: StatusInputs, locale: Locale? = nil) -> MenuState {
        MenuState.make(inputs, now: now, calendar: utcCalendar, locale: locale ?? Locale(identifier: "en_GB"))
    }

    /// An alert as a line of the menu or a notification opens it. Most have "Back Up Now".
    private func alert(_ title: String, _ text: String, _ step: MenuState.Step? = .backUpNow) -> MenuState.Click {
        .alert(MenuState.Alert(title: title, text: text, step: step))
    }

    // MARK: - idle

    func testIdle() {
        let menu = make(idle())
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertNil(menu.headline)
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today at 11:00", "Containers: yesterday at 12:30"])
        XCTAssertEqual(menu.setLines.map { $0.id }, ["home", "containers"])
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertTrue(menu.notes.isEmpty)
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today at 11:00 | Containers: yesterday at 12:30 | Back Up Now | Pause for… 1")
    }

    func testASetWithoutAScheduleHasAPlainLine() {
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["containers"]))
        inputs.notes = ["Notifications are turned off"]
        let menu = make(inputs)
        // Its job is loaded: no clock starts it, and that is no problem.
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.notes, ["Containers: backs up manually", "Notifications are turned off"])
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today at 11:00 | Containers: yesterday at 12:30 | "
            + "Containers: backs up manually | Notifications are turned off | Back Up Now | Pause for… 1")
    }

    /// The line goes by the schedule alone: it is there during a pause, and beside the problem of a job that isn't loaded.
    func testTheScheduleLineDuringAPauseAndWithoutAJob() {
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["containers"]))
        inputs.pause = pause()
        XCTAssertEqual(make(inputs).icon, .paused)
        XCTAssertEqual(make(inputs).notes, ["Containers: backs up manually"])
        inputs.pause = nil
        inputs.jobs = jobs(containers: (false, .enabled))
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Containers: not scheduled"])
        XCTAssertEqual(menu.notes, ["Containers: backs up manually"])
    }

    func testASetWithAScheduleHasNoSuchLine() {
        XCTAssertTrue(make(idle()).notes.isEmpty)
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["home", "containers"]))
        XCTAssertEqual(make(inputs).notes, ["Home: backs up manually",
                                            "Containers: backs up manually"])
    }

    func testNoBackupYet() {
        var inputs = idle()
        inputs.repository = RepositoryState(asked: now, sets: ["home": home])
        XCTAssertEqual(make(inputs).setLines.map { $0.text }, ["Home: today at 11:00", "Containers: no backup yet"])
        inputs.repository = nil
        XCTAssertEqual(make(inputs).setLines.map { $0.text }, ["Home: no backup yet", "Containers: no backup yet"])
        XCTAssertEqual(make(inputs).icon, .idle)
    }

    // MARK: - this Mac's own record

    /// It is a backup like any other. If the repository stays away, the next one fails, and that is said.
    func testAGoodBackupTheRepositoryWasNotAskedAboutCounts() {
        var inputs = idle()
        inputs.repository = RepositoryState(asked: at("2026-01-07T10:00:00Z"), askFailed: at("2026-01-07T11:05:00Z"),
                                            sets: ["home": RepositoryState.SetState(time: at("2026-01-07T09:00:00Z"), snapshotId: "a"),
                                                   "containers": containers])
        inputs.lastResults = ["home": madeUpResult(outcome: .ok, lastOk: at("2026-01-07T11:04:00Z")),
                              "containers": madeUpResult(set: "containers", outcome: .ok, lastOk: at("2026-01-06T12:31:00Z"))]
        // Home's good run is newer than the last answer. Containers' is older: the repository's time stands.
        XCTAssertEqual(make(inputs).setLines.map { $0.text },
                       ["Home: today at 11:04", "Containers: yesterday at 12:30"])
    }

    func testWithoutAFailedAskingTheRepositorysTimeStands() {
        var inputs = idle()
        inputs.lastResults = ["home": madeUpResult(outcome: .ok, lastOk: at("2026-01-07T11:30:00Z"))]
        XCTAssertEqual(make(inputs).setLines[0].text, "Home: today at 11:00")
    }

    func testTheFirstAskingFailed() {
        var inputs = idle()
        inputs.repository = RepositoryState(askFailed: at("2026-01-07T11:05:00Z"))
        inputs.lastResults = ["home": madeUpResult(outcome: .ok, lastOk: at("2026-01-07T11:04:00Z"))]
        XCTAssertEqual(make(inputs).setLines.map { $0.text }, ["Home: today at 11:04", "Containers: no backup yet"])
    }

    // MARK: - a backup runs

    func testBackingUpWithAPercentageAndTheTimeLeft() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running, percent: 0.429, seconds: 170)]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .backingUp)
        XCTAssertEqual(menu.headline, "Backing up Home: 42%, about 3 minutes left")
        XCTAssertEqual(menu.action, .cancel)
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today at 11:00", "Containers: yesterday at 12:30"])
    }

    func testBackingUpWithoutATimeLeft() {
        var inputs = idle()
        // Files grew since restic counted them. It isn't done.
        inputs.liveRuns = [run("home", .running, percent: 1.671, seconds: nil)]
        XCTAssertEqual(make(inputs).headline, "Backing up Home: 99%")
        inputs.liveRuns = [run("home", .running, percent: 1, seconds: nil)]
        XCTAssertEqual(make(inputs).headline, "Backing up Home: 99%")
        inputs.liveRuns = [run("home", .running, percent: 0.999, seconds: nil)]
        XCTAssertEqual(make(inputs).headline, "Backing up Home: 99%")
        inputs.liveRuns = [run("home", .running, percent: 0.5, seconds: 0)]
        XCTAssertEqual(make(inputs).headline, "Backing up Home: 50%")
    }

    func testBackingUpBeforeResticsFirstStatus() {
        var inputs = idle()
        inputs.liveRuns = [run("containers", .running)]
        XCTAssertEqual(make(inputs).headline, "Preparing to back up Containers…")
    }

    func testOneRunsAndTheOtherWaits() {
        var inputs = idle()
        inputs.liveRuns = [run("containers", .waiting), run("home", .running, percent: 0.1, seconds: 30)]
        let menu = make(inputs)
        XCTAssertEqual(menu.headline, "Backing up Home: 10%, less than a minute left")
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today at 11:00", "Containers: yesterday at 12:30 · waiting"])
        XCTAssertEqual(menu.action, .cancel)
    }

    func testOnlyWaitingRunsNameTheFirstInTheSettingsOrder() {
        var inputs = idle()
        inputs.liveRuns = [run("containers", .waiting), run("home", .waiting)]
        let menu = make(inputs)
        XCTAssertEqual(menu.headline, "Waiting to back up Home")
        XCTAssertEqual(menu.icon, .backingUp)
        // Nobody runs, so no set's line says that it waits for another.
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today at 11:00", "Containers: yesterday at 12:30"])
    }

    func testBackingUpWinsOverAProblem() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running)]
        inputs.alerts = AlertsState(sets: ["containers": failure("containers", .locked)])
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .backingUp)
        XCTAssertEqual(menu.problems.count, 1)
    }

    func testARunOfASetTheSettingsDoNotHaveGoesByItsName() {
        var inputs = idle()
        inputs.liveRuns = [run("old-set", .running, percent: 0.5, seconds: 61)]
        let menu = make(inputs)
        XCTAssertEqual(menu.headline, "Backing up old-set: 50%, about 2 minutes left")
        XCTAssertEqual(menu.action, .cancel)
    }

    /// A helper that has written its result and still asks the repository: launchd would start no new run.
    func testWhileAHelperIsFinishingNothingCanBeStarted() {
        var inputs = idle()
        inputs.finishing = ["containers"]
        let menu = make(inputs)
        XCTAssertEqual(menu.headline, "Finishing backup of Containers…")
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
        // A run that is live is what the first line is about.
        inputs.liveRuns = [run("home", .running)]
        XCTAssertEqual(make(inputs).headline, "Preparing to back up Home…")
        XCTAssertEqual(make(inputs).action, .cancel)
    }

    func testThePercentageIsRoundedDown() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running, percent: 0.29, seconds: nil)]
        XCTAssertEqual(make(inputs).headline, "Backing up Home: 29%")
    }

    // MARK: - wrong settings

    func testWrongSettingsAreTheOnlyProblem() {
        var inputs = idle()
        inputs.settings = .wrong(["first mistake", "second mistake"])
        inputs.jobs = []
        inputs.alerts = AlertsState(sets: ["home": failure("home", .locked)])
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        XCTAssertTrue(menu.setLines.isEmpty)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Settings error"])
        XCTAssertEqual(menu.problems[0].kind, .settings)
        // The settings window says what is wrong.
        XCTAssertEqual(menu.problems[0].click, .settings(.lastPane))
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
        XCTAssertEqual(menu.logLine, "menu: problem | ! Settings error | Back Up Now (can't be clicked)")
    }

    func testWrongSettingsWhileABackupRuns() {
        var inputs = StatusInputs(settings: .wrong(["a mistake"]))
        inputs.liveRuns = [run("home", .running, percent: 0.2, seconds: 600)]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .backingUp)
        XCTAssertEqual(menu.headline, "Backing up home: 20%, about 10 minutes left")
        XCTAssertEqual(menu.action, .cancel)
        XCTAssertEqual(menu.problems.map { $0.kind }, [.settings])
    }

    func testAFailureFromWrongSettingsIsNoProblemOnceTheSettingsAreRight() {
        var inputs = idle()
        inputs.alerts = AlertsState(sets: ["home": failure("home", .badSettings, message: "a mistake")])
        let menu = make(inputs)
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.icon, .idle)
    }

    // MARK: - the jobs

    func testSwitchedOffIsOneLineForTheApp() {
        var inputs = idle()
        inputs.jobs = jobs(home: (false, .requiresApproval), containers: (false, .requiresApproval))
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Background App Activity is turned off"])
        XCTAssertEqual(menu.problems[0].kind, .switchedOff)
        XCTAssertEqual(menu.problems[0].click, alert("Background App Activity is turned off.", "To run backups, turn on every ResticBar and resticbar-helper item.",
                                                     .systemSettings(.backgroundActivity)))
        XCTAssertEqual(menu.icon, .problem)
        // launchd has dropped the jobs, so there is nothing to start.
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
    }

    func testSwitchedOffForOneSetAndNotLoadedForTheOther() {
        var inputs = idle()
        inputs.jobs = jobs(home: (false, .requiresApproval), containers: (false, .enabled))
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.switchedOff, .notScheduled])
        XCTAssertEqual(make(inputs).problems.map { $0.text },
                       ["Background App Activity is turned off", "Containers: not scheduled"])
    }

    func testNotScheduled() {
        var inputs = idle()
        inputs.jobs = jobs(home: (true, .enabled), containers: (false, .enabled))
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Containers: not scheduled"])
        XCTAssertEqual(menu.problems[0].id, "not-scheduled-containers")
        XCTAssertEqual(menu.problems[0].click, .settings(.backup("containers")))
        XCTAssertEqual(menu.icon, .problem)
        // One job is loaded, so there is something to start.
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))

        inputs.jobs = jobs(home: (false, .notRegistered), containers: (false, .notFound))
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["Home: not scheduled", "Containers: not scheduled"])
        XCTAssertEqual(make(inputs).action, .backUpNow(enabled: false))
    }

    /// What the settings window dims.
    func testWhatCanNotBeChangedNow() {
        var inputs = idle()
        XCTAssertFalse(make(inputs).isBusy)
        inputs.liveRuns = [run("home", .waiting)]
        XCTAssertTrue(make(inputs).isBusy)
        inputs = idle()
        inputs.finishing = ["home"]
        XCTAssertTrue(make(inputs).isBusy)
        inputs = idle()
        inputs.pause = pause()
        XCTAssertFalse(make(inputs).isBusy)
    }

    /// launchd starts it, by another schedule than the settings say. A click opens the settings, where it can be loaded.
    func testAScheduleThatIsNotLoaded() {
        var inputs = idle()
        inputs.behind = ["containers"]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Containers: new schedule not applied"])
        XCTAssertEqual(menu.problems.map { $0.click }, [.settings(.backup("containers"))])
        // A job that isn't there, or is switched off, is said as that.
        inputs.jobs = jobs(containers: (false, .enabled))
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.notScheduled])
        XCTAssertEqual(make(inputs).problems.map { $0.click }, [.settings(.backup("containers"))])
        inputs.jobs = jobs(containers: (true, .requiresApproval))
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.switchedOff])
    }

    func testAJobThatIsLoadedAndHasNoFileIsNotScheduled() {
        var inputs = idle()
        inputs.jobs = jobs(files: false)
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.notScheduled, .notScheduled])
    }

    // MARK: - failures

    /// Each failure has its line, and behind it what can be done about it.
    func testAFailureOnForEachOutcome() {
        let title = "“Home” couldn’t be backed up."
        let rows: [(AlertsState.Failure, String, MenuState.Click)] = [
            (failure("home", .unreadable, unreadable: 2), "2 files couldn’t be read", .files(set: "home")),
            (failure("home", .unreadable, unreadable: 1), "1 file couldn’t be read", .files(set: "home")),
            (failure("home", .locked), "repository locked", alert(title, "The repository is locked.")),
            (failure("home", .failed, message: "Fatal: unable to open config file: Head \"x\": dial tcp 192.0.2.10:8000: i/o timeout"), "backup failed", alert(title, "The repository can’t be reached: timed out.")),
            (failure("home", .failed, message: "Fatal: it broke\nin two lines"), "backup failed", alert(title, "Fatal: it broke\nin two lines")),
            (failure("home", .wrongPassword), "incorrect repository password", alert(title, "The repository password is incorrect.", .settings(.general))),
            (failure("home", .noRepository), "repository not found", alert(title, "The repository can’t be found.", .settings(.general))),
            (failure("home", .noFiles, message: "The folder “~/Projects” can’t be found."), "nothing to back up", alert(title, "The folder “~/Projects” can’t be found.", .settings(.backup("home")))),
            (failure("home", .noFullDiskAccess), "no Full Disk Access", alert(title, "ResticBar needs Full Disk Access.", .systemSettings(.fullDiskAccess))),
        ]
        for (failure, text, click) in rows {
            var inputs = idle()
            inputs.alerts = AlertsState(sets: ["home": failure])
            let menu = make(inputs)
            XCTAssertEqual(menu.problems.map { $0.text }, ["Home: " + text])
            XCTAssertEqual(menu.problems.map { $0.id }, ["failure-home"])
            XCTAssertEqual(menu.problems[0].kind, .failure)
            XCTAssertEqual(menu.problems[0].click, click, text)
            XCTAssertEqual(menu.icon, .problem)
            XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        }
    }

    /// What a password in the settings puts right opens them. A keychain that is locked or too slow can be asked again.
    func testEachWayTheKeychainRefuses() {
        let rows: [(SecretsMissing?, MenuState.Step)] = [
            (SecretsMissing(secret: .password, why: .missing), .settings(.general)), (SecretsMissing(secret: .repository, why: .refused(-25293)), .settings(.general)),
            (SecretsMissing(secret: .repository, why: .locked), .backUpNow), (SecretsMissing(secret: .password, why: .noAnswer), .backUpNow),
            // A record from before 0.7.1 doesn't say which way it was.
            (nil, .settings(.general)),
        ]
        for (refusal, step) in rows {
            var failed = failure("home", .keychainRefused, message: refusal?.message ?? "as it was written")
            failed.result.keychain = refusal
            var inputs = idle()
            inputs.alerts = AlertsState(sets: ["home": failed])
            let problem = make(inputs).problems[0]
            XCTAssertEqual(problem.text, "Home: keychain couldn’t be read")
            XCTAssertEqual(problem.click, alert("“Home” couldn’t be backed up.", refusal.map { _ in ProblemText.reason(for: failed.result) } ?? "as it was written", step))
        }
    }

    /// A button that would do nothing isn't there: the alert has "OK" alone then.
    func testBackUpNowIsOnlyOfferedWhereItWouldStartTheBackup() {
        func step(_ change: (inout StatusInputs) -> Void, _ outcome: Outcome = .locked) -> MenuState.Step? {
            var inputs = idle()
            inputs.alerts = AlertsState(sets: ["home": failure("home", outcome)])
            change(&inputs)
            guard case .alert(let alert)? = make(inputs).problems.first(where: { $0.kind == .failure })?.click else { return nil }
            return alert.step
        }
        XCTAssertEqual(step { _ in }, .backUpNow)
        XCTAssertNil(step { $0.pause = self.pause() })
        XCTAssertNil(step { $0.liveRuns = [self.run("home", .running)] })
        XCTAssertNil(step { $0.liveRuns = [self.run("containers", .running)] })
        XCTAssertNil(step { $0.liveRuns = [self.run("containers", .waiting)] })
        XCTAssertNil(step { $0.finishing = ["containers"] })
        // Its own job isn't there. The other set's wouldn't help, and the other way round it doesn't matter.
        XCTAssertNil(step { $0.jobs = self.jobs(home: (false, .enabled)) })
        XCTAssertEqual(step { $0.jobs = self.jobs(containers: (false, .enabled)) }, .backUpNow)
        // What opens settings works at any time.
        XCTAssertEqual(step({ $0.pause = self.pause() }, .wrongPassword), .settings(.general))
        XCTAssertEqual(step({ $0.liveRuns = [self.run("home", .running)] }, .noFullDiskAccess), .systemSettings(.fullDiskAccess))
        XCTAssertEqual([MenuState.Step.backUpNow, .settings(.general), .systemSettings(.notifications)].map { $0.title }, ["Back Up Now", "Open Settings…", "Open System Settings…"])
    }

    func testAFailureForASetTheSettingsDoNotHaveIsPassedOver() {
        var inputs = idle()
        inputs.alerts = AlertsState(sets: ["old-set": failure("old-set", .failed)])
        XCTAssertTrue(make(inputs).problems.isEmpty)
        XCTAssertEqual(make(inputs).icon, .idle)
    }

    // MARK: - plain lines

    func testPlainLinesAreShownAndAreNoProblem() {
        var inputs = idle()
        inputs.notes = ["Notifications are turned off", "Containers couldn’t be started"]
        let menu = make(inputs)
        XCTAssertEqual(menu.notes, inputs.notes)
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today at 11:00 | Containers: yesterday at 12:30 | "
                       + "Notifications are turned off | Containers couldn’t be started | Back Up Now | Pause for… 1")
    }

    func testTheLogsLineDoesNotChangeWithThePercentage() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running, percent: 0.1, seconds: 100)]
        let first = make(inputs).logLine
        inputs.liveRuns = [run("home", .running, percent: 0.9, seconds: 10)]
        XCTAssertEqual(make(inputs).logLine, first)
        XCTAssertEqual(first, "menu: backing up | Home: today at 11:00 | Containers: yesterday at 12:30 | Cancel Backup | Pause for… 1")
    }

    // MARK: - the pause

    private func pause() -> PauseState { PauseState(started: at("2026-01-07T10:00:00Z"), ends: at("2026-01-08T12:00:00Z")) }

    /// The settings have a pause script, and it failed an hour ago at a pause's end.
    private func withAFailedScript(_ inputs: inout StatusInputs, _ event: PauseScriptState.Event = .resumed) {
        guard case .ok(var settings) = inputs.settings else { return XCTFail("wrong settings") }
        settings.pauseScript = "/data/alex/bin/pause"
        inputs.settings = .ok(settings)
        inputs.pauseScript = PauseScriptState(event: event, time: at("2026-01-07T11:00:00Z"), failed: "no network")
    }

    func testAPauseScriptThatFailed() throws {
        var inputs = idle()
        withAFailedScript(&inputs)
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        let problem = try XCTUnwrap(menu.problems.first)
        XCTAssertEqual(menu.problems.count, 1)
        XCTAssertEqual(problem.id, MenuState.pauseScriptID)
        XCTAssertEqual(problem.kind, .pauseScript)
        XCTAssertEqual(problem.text, "Pause script failed")
        XCTAssertEqual(problem.click, alert("The pause script failed.", "no network", .settings(.general)))
        // At the start of a pause it is said while that one is on, beside the pause's icon, and not after it.
        withAFailedScript(&inputs, .paused)
        XCTAssertEqual(make(inputs).problems, [])
        inputs.pause = pause()
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["Pause script failed"])
        XCTAssertEqual(make(inputs).icon, .paused)
        // Taken out of the settings there is nothing to look at any more.
        inputs.settings = idle().settings
        XCTAssertEqual(make(inputs).problems, [])
    }

    /// For the settings window alone: the menu is as it is without it.
    func testAPingThatFailedIsNotInTheMenu() {
        var inputs = idle()
        inputs.pings = ["home": PingState(time: now, failed: "server returned 404"), "containers": PingState(time: now)]
        var menu = make(inputs)
        XCTAssertEqual(menu.failedPings, ["home": "Last ping failed: server returned 404"])
        menu.failedPings = [:]
        XCTAssertEqual(menu, make(idle()))
    }

    func testAPauseThatIsOn() {
        var inputs = idle()
        inputs.pause = pause()
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .paused)
        XCTAssertEqual(menu.headline, "Paused until tomorrow at 12:00")
        XCTAssertNil(menu.action)
        XCTAssertEqual(menu.pauseRow, .end)
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today at 11:00", "Containers: yesterday at 12:30"])
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.logLine, "menu: paused | Paused until tomorrow at 12:00 | Home: today at 11:00 | Containers: yesterday at 12:30 | End Pause")
    }

    func testABackupThatStillRunsDuringAPauseShowsAsRunningAndCanBeCancelled() {
        var inputs = idle()
        inputs.pause = pause()
        inputs.liveRuns = [run("home", .running, percent: 0.42, seconds: 180)]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .backingUp)
        XCTAssertEqual(menu.headline, "Backing up Home: 42%, about 3 minutes left")
        XCTAssertEqual(menu.action, .cancel)
        XCTAssertEqual(menu.pauseRow, .end)
    }

    func testAFailuresLineStaysDuringAPauseAndTheIconShowsThePause() {
        var inputs = idle()
        inputs.pause = pause()
        inputs.alerts = AlertsState(sets: ["home": failure("home", .locked)])
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .paused)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Home: repository locked"])
    }

    func testWithoutAPauseTheMenuOffersTheSettingsLengths() {
        XCTAssertEqual(make(idle()).pauseRow, .offer([1]))
        XCTAssertEqual(make(idle()).logLine, "menu: idle | Home: today at 11:00 | Containers: yesterday at 12:30 | Back Up Now | Pause for… 1")
        XCTAssertEqual(MenuState.daysText(1), "1 day")
        XCTAssertEqual(MenuState.daysText(3), "3 days")
        // The submenu's items are titles.
        XCTAssertEqual(MenuState.daysTitle(1), "1 Day")
        XCTAssertEqual(MenuState.daysTitle(3), "3 Days")
        // A pause that has run out is no pause for the menu, though nobody has noticed it yet.
        var inputs = idle()
        inputs.pause = PauseState(started: at("2026-01-06T10:00:00Z"), ends: at("2026-01-07T12:00:00Z"))
        XCTAssertEqual(make(inputs).icon, .idle)
        XCTAssertEqual(make(inputs).pauseRow, .offer([1]))
        XCTAssertEqual(make(inputs).action, .backUpNow(enabled: true))
        XCTAssertNil(make(inputs).headline)
    }

    func testWithWrongSettingsNoPauseIsOfferedAndOneThatIsOnCanBeEnded() {
        var inputs = StatusInputs(settings: .wrong(["x"]))
        XCTAssertEqual(make(inputs).pauseRow, MenuState.PauseRow.none)
        inputs.pause = pause()
        inputs.pauseScript = PauseScriptState(event: .paused, time: now, failed: "x")
        let menu = make(inputs)
        XCTAssertEqual(menu.pauseRow, .end)
        XCTAssertEqual(menu.icon, .paused)
        // The settings' line still stands alone.
        XCTAssertEqual(menu.problems.map { $0.kind }, [.settings])
    }

    // MARK: - the locale

    /// Every time in the menu has the clock of the locale it is given: the one that follows System Settings.
    func testTheMenusTimesFollowTheLocale() {
        func plain(_ text: String?) -> String? {
            text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let twelve = Locale(identifier: "en_US")
        var inputs = idle()
        inputs.pause = pause()
        let menu = make(inputs, locale: twelve)
        XCTAssertEqual(plain(menu.headline), "Paused until tomorrow at 12:00 PM")
        XCTAssertEqual(menu.setLines.map { plain($0.text) }, ["Home: today at 11:00 AM", "Containers: yesterday at 12:30 PM"])
        // This Mac's own record of a good backup, and when an overdue one was due.
        var own = idle()
        own.repository = RepositoryState(asked: at("2026-01-07T10:00:00Z"), askFailed: at("2026-01-07T11:05:00Z"), sets: ["home": home])
        own.lastResults = ["home": madeUpResult(set: "home", outcome: .ok, ended: at("2026-01-07T11:30:00Z"), lastOk: at("2026-01-07T11:30:00Z"))]
        own.late = [overdue("home")]
        XCTAssertEqual(plain(make(own, locale: twelve).setLines.first?.text), "Home: today at 11:30 AM")
        guard case .alert(let late)? = make(own, locale: twelve).problems.first?.click else { return XCTFail("no alert") }
        XCTAssertEqual(plain(late.text), "It was due today at 10:30 AM.")
        // The same inputs with hours to 23.
        XCTAssertEqual(make(inputs).headline, "Paused until tomorrow at 12:00")
    }

    // MARK: - the phone

    private func message(_ number: Int, _ time: String) -> OwnerMessage {
        OwnerMessage(number: number, time: at(time), set: "home", kind: .failure, title: "t", text: "x")
    }

    /// One that waits for the next start of a backup is no news: what it is about is in the menu. It is noon.
    func testAMessageThatWaitsForThePhoneIsSaidAfterADayOrWhenPushoverRefusedIt() {
        var settings = madeUpSettings()
        settings.pushover = true
        var inputs = idle()
        inputs.settings = .ok(settings)
        func notes(_ times: [String], refused: String? = nil, notSentSince: String? = nil) -> [String] {
            inputs.alerts = AlertsState(unsent: times.enumerated().map { message($0.offset, $0.element) }, refused: refused.map(at), notSentSince: notSentSince.map(at))
            return make(inputs).notes
        }
        XCTAssertEqual(notes(["2026-01-07T11:00:00Z"]), [])
        XCTAssertEqual(notes(["2026-01-06T12:00:01Z"]), [])
        XCTAssertEqual(notes(["2026-01-06T12:00:00Z"]), [MenuState.phoneNote])
        // The oldest counts.
        XCTAssertEqual(notes(["2026-01-07T11:00:00Z", "2026-01-05T11:00:00Z"]), [MenuState.phoneNote])
        XCTAssertEqual(notes(["2026-01-07T11:00:00Z"], refused: "2026-01-07T11:00:02Z"), [MenuState.phoneNote])
        // A refusal from long ago, as before Pushover was switched off for a while, says nothing of today's message.
        XCTAssertEqual(notes(["2026-01-07T11:00:00Z"], refused: "2025-11-20T11:00:02Z"), [])
        // The messages change while none gets through, as with a backup that fails and is good again in turn.
        XCTAssertEqual(notes(["2026-01-07T11:00:00Z"], notSentSince: "2026-01-06T12:00:01Z"), [])
        XCTAssertEqual(notes(["2026-01-07T11:00:00Z"], notSentSince: "2026-01-06T12:00:00Z"), [MenuState.phoneNote])
        // Refused, and nothing waits any more, as after seven days.
        XCTAssertEqual(notes([], refused: "2026-01-07T11:00:02Z"), [])
    }

    func testAMessageThatWaitsForThePhoneIsAPlainLineOnlyWithPushoverInTheSettings() {
        let waiting = message(3, "2026-01-05T11:00:00Z")
        var inputs = idle()
        inputs.alerts = AlertsState(unsent: [waiting])
        inputs.notes = ["Notifications are turned off"]
        XCTAssertEqual(make(inputs).notes, ["Notifications are turned off"])

        var settings = madeUpSettings()
        settings.pushover = true
        inputs.settings = .ok(settings)
        XCTAssertEqual(make(inputs).notes, ["Notifications are turned off", "Pushover notification not sent yet"])
        XCTAssertEqual(make(inputs).icon, .idle)
        inputs.alerts = AlertsState()
        XCTAssertEqual(make(inputs).notes, ["Notifications are turned off"])
    }

    // MARK: - Apple's own files that macOS keeps closed

    /// A good run of a set in which macOS kept this many of Apple's own files closed.
    private func resultWithApplesOwn(_ set: String, _ count: Int, outcome: Outcome = .ok, kept: Int? = nil) -> LastResult {
        var result = madeUpResult(set: set, outcome: outcome, ended: at("2026-01-07T11:00:00Z"), exitCode: 3)
        let base = "/private/tmp/example/Library/Group Containers/group.com.apple.example/Caches/"
        let items = (0..<(kept ?? count)).map {
            LastResult.UnreadableItem(item: base + "file-\($0).bin", message: "open \(base)file-\($0).bin: operation not permitted", protectionClass: 6)
        }
        result.applesOwn = LastResult.Unreadable(count: count, items: items)
        return result
    }

    /// They are the settings window's, each with its set. The menu has nothing of them.
    func testApplesOwnFilesAreNotInTheMenu() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2), "containers": resultWithApplesOwn("containers", 1)]
        let menu = make(inputs)
        XCTAssertEqual(menu.applesOwnLines.map { $0.text },
                       ["2 protected macOS files", "1 protected macOS file"])
        XCTAssertEqual(menu.applesOwnLines.map { $0.set }, ["home", "containers"])
        var without = menu
        without.applesOwnLines = []
        XCTAssertEqual(without, make(idle()))
        XCTAssertEqual(menu.logLine, make(idle()).logLine)
        // A run without such files has no line.
        inputs.lastResults = ["home": madeUpResult(set: "home", outcome: .ok)]
        XCTAssertTrue(make(inputs).applesOwnLines.isEmpty)
        XCTAssertTrue(make(idle()).applesOwnLines.isEmpty)
    }

    /// For the sheet of the settings window.
    func testTheLineForApplesOwnFilesHasThemAll() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 700, kept: 2)]
        let line = make(inputs).applesOwnLines[0]
        XCTAssertEqual(line.title, "700 protected macOS files skipped")
        XCTAssertEqual(line.files, inputs.lastResults["home"]?.applesOwn)
    }

    /// A failure's line counts its own files alone.
    func testAFailureAndApplesOwnFilesInTheSameRun() {
        var inputs = idle()
        var failed = failure("home", .unreadable, unreadable: 1)
        failed.result.applesOwn = resultWithApplesOwn("home", 2).applesOwn
        inputs.alerts = AlertsState(sets: ["home": failed])
        inputs.lastResults = ["home": failed.result]
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Home: 1 file couldn’t be read"])
        XCTAssertEqual(menu.applesOwnLines.map { $0.text }, ["2 protected macOS files"])
        XCTAssertEqual(menu.icon, .problem)
    }

    func testWithWrongSettingsApplesOwnFilesAreNotShown() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2)]
        inputs.settings = .wrong(["no settings file"])
        XCTAssertTrue(make(inputs).applesOwnLines.isEmpty)
    }

    // MARK: - an overdue backup

    private func overdue(_ set: String, never: Bool = false, said: Bool = true) -> LateBackup {
        LateBackup(set: set, lastEnded: never ? nil : at("2026-01-06T12:31:00Z"), lastOutcome: never ? nil : .ok, scheduled: at("2026-01-07T10:30:00Z"), overdue: said)
    }

    /// Late and not yet said: no problem, no line, nothing in the log.
    func testALateBackupIsNoProblemYet() {
        var inputs = idle()
        inputs.late = [overdue("home", said: false)]
        XCTAssertEqual(make(inputs).icon, .idle)
        XCTAssertTrue(make(inputs).problems.isEmpty)
        XCTAssertEqual(make(inputs).logLine, make(idle()).logLine)
    }

    func testAnOverdueBackupIsAProblem() throws {
        var inputs = idle()
        inputs.late = [overdue("containers")]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        let problem = try XCTUnwrap(menu.problems.first)
        XCTAssertEqual(menu.problems.count, 1)
        XCTAssertEqual(problem.id, "overdue-containers")
        XCTAssertEqual(problem.kind, .overdue)
        XCTAssertEqual(problem.text, "Containers: backup overdue")
        XCTAssertEqual(problem.click, alert("The backup of “Containers” is overdue.", "It was due today at 10:30."))
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        // One that has never run.
        inputs.late = [overdue("home", never: true)]
        XCTAssertEqual(make(inputs).problems.first?.click, alert("The backup of “Home” is overdue.", "It was due today at 10:30. No backup has finished yet."))
        // One that was cut off. After wrong settings there is nothing to add: they are right again.
        var cutOff = overdue("home")
        cutOff.lastOutcome = .interrupted
        inputs.late = [cutOff]
        XCTAssertEqual(make(inputs).problems.first?.click, alert("The backup of “Home” is overdue.", "It was due today at 10:30. The last attempt was interrupted."))
        cutOff.lastOutcome = .badSettings
        inputs.late = [cutOff]
        XCTAssertEqual(make(inputs).problems.first?.click, alert("The backup of “Home” is overdue.", "It was due today at 10:30."))
        // Another set runs: there is nothing to start.
        inputs.liveRuns = [run("containers", .running)]
        XCTAssertEqual(make(inputs).problems.first?.click, alert("The backup of “Home” is overdue.", "It was due today at 10:30.", nil))
        inputs.liveRuns = []
        // It stands after the failures and before the rest.
        inputs.late = [overdue("home"), overdue("containers")]
        inputs.alerts = AlertsState(sets: ["containers": failure("containers", .locked)])
        withAFailedScript(&inputs)
        XCTAssertEqual(make(inputs).problems.map { $0.id }, ["failure-containers", "overdue-home", "overdue-containers", "pause-script"])
        // A set the settings don't have is passed over, and wrong settings stand alone.
        inputs = idle()
        inputs.late = [overdue("old-set")]
        XCTAssertTrue(make(inputs).problems.isEmpty)
        inputs.late = [overdue("home")]
        inputs.settings = .wrong(["x"])
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.settings])
    }

    /// What the notification about it says.
    func testTheWordsOfTheNotificationAboutAnOverdueBackup() {
        XCTAssertEqual(ProblemText.overdueTitle("Home"), "Backup overdue: Home")
        // It can be read days later, so its dates are whole.
        let british = Locale(identifier: "en_GB")
        XCTAssertEqual(ProblemText.overdueMessage(overdue("home"), calendar: utcCalendar, locale: british),
                       "The last attempt ended 6 Jan 2026 at 12:31. The next was due 7 Jan 2026 at 10:30.")
        XCTAssertEqual(ProblemText.overdueMessage(overdue("home", never: true), calendar: utcCalendar, locale: british),
                       "No backup has finished yet. The first was due 7 Jan 2026 at 10:30.")
        var other = overdue("containers")
        for (outcome, words) in [(Outcome.interrupted, "The last attempt was interrupted."), (.badSettings, "The last attempt failed with a settings error.")] {
            other.lastOutcome = outcome
            XCTAssertEqual(ProblemText.overdueMessage(other, calendar: utcCalendar, locale: british), words + " The next was due 7 Jan 2026 at 10:30.")
        }
    }

    // MARK: - the icon's name

    func testVoiceOverSaysTheIconsState() {
        var inputs = idle()
        XCTAssertEqual(make(inputs).iconLabel, "ResticBar")
        XCTAssertEqual(MenuState.starting.iconLabel, "ResticBar")
        inputs.late = [overdue("home")]
        XCTAssertEqual(make(inputs).iconLabel, "ResticBar, problem")
        inputs.pause = pause()
        XCTAssertEqual(make(inputs).iconLabel, "ResticBar, paused")
        inputs.liveRuns = [run("home", .running)]
        XCTAssertEqual(make(inputs).iconLabel, "ResticBar, backing up")
    }

    // MARK: - a click on a notification

    /// It opens what the menu's line would, as things are now: the settings when they are wrong, else the set's failure, else its other problems.
    func testWhatAClickOnANotificationOpens() {
        let locked = alert("“Home” couldn’t be backed up.", "The repository is locked."), late = alert("The backup of “Home” is overdue.", "It was due today at 10:30.")
        let switchedOff = alert("Background App Activity is turned off.", "To run backups, turn on every ResticBar and resticbar-helper item.", .systemSettings(.backgroundActivity))
        let cases: [(String, (inout StatusInputs) -> Void, MenuState.Click)] = [
            ("a failure", { $0.alerts.sets["home"] = self.failure("home", .locked) }, locked),
            ("files", { $0.alerts.sets["home"] = self.failure("home", .unreadable, unreadable: 2) }, .files(set: "home")),
            ("overdue", { $0.late = [self.overdue("home")] }, late),
            ("both", { $0.alerts.sets["home"] = self.failure("home", .locked); $0.late = [self.overdue("home")] }, locked),
            ("no job", { $0.jobs = self.jobs(home: (false, .enabled)) }, .settings(.backup("home"))),
            ("no job, and a failure", { $0.jobs = self.jobs(home: (false, .enabled)); $0.alerts.sets["home"] = self.failure("home", .wrongPassword) },
             alert("“Home” couldn’t be backed up.", "The repository password is incorrect.", .settings(.general))),
            ("switched off", { $0.jobs = self.jobs(home: (false, .requiresApproval)) }, switchedOff),
            ("wrong settings", { $0.settings = .wrong(["a mistake"]); $0.alerts.sets["home"] = self.failure("home", .locked) }, .settings(.lastPane)),
            // Over by now, or something that is another set's alone.
            ("nothing", { _ in }, .backups),
            ("another set's", { $0.alerts.sets["containers"] = self.failure("containers", .locked); $0.late = [self.overdue("containers")] }, .backups),
            // The settings are right again, and the next backup says how it is.
            ("the settings were wrong", { $0.alerts.sets["home"] = self.failure("home", .badSettings, message: "a mistake") }, .backups),
            ("the pause script", { self.withAFailedScript(&$0) }, .backups),
        ]
        for (name, change, click) in cases {
            var inputs = idle()
            change(&inputs)
            // The same whatever the notification was about.
            for overdue in [false, true] { XCTAssertEqual(make(inputs).click(set: "home", overdue: overdue), click, "\(name), \(overdue)") }
        }
        XCTAssertEqual(make(idle()).click(set: "old-set", overdue: false), .backups)
    }

    /// The app was quit and a click on the notification starts it: its count begins anew, so the menu doesn't say it yet. The
    /// backup is as late as before, and "over by now" would be false.
    func testAClickOnTheNotificationAboutABackupThatIsLateAndNotSaidYet() {
        var inputs = idle()
        inputs.late = [overdue("containers", said: false)]
        XCTAssertEqual(make(inputs).problems, [])
        XCTAssertEqual(make(inputs).click(set: "containers", overdue: true), alert("The backup of “Containers” is overdue.", "It was due today at 10:30."))
        // One about a failure that is over says nothing of that.
        XCTAssertEqual(make(inputs).click(set: "containers", overdue: false), .backups)
        XCTAssertEqual(make(inputs).click(set: "home", overdue: true), .backups)
        // The other set runs: this one is late all the same.
        inputs.liveRuns = [run("home", .running)]
        XCTAssertEqual(make(inputs).click(set: "containers", overdue: true), alert("The backup of “Containers” is overdue.", "It was due today at 10:30.", nil))
        // It isn't said during a pause, and not while it is being backed up.
        inputs.liveRuns = [run("containers", .waiting)]
        XCTAssertEqual(make(inputs).click(set: "containers", overdue: true), .backups)
        inputs.liveRuns = []
        inputs.pause = pause()
        XCTAssertEqual(make(inputs).click(set: "containers", overdue: true), .backups)
    }

    /// One that is about no set carries its problem's identifier.
    func testAClickOnTheNotificationAboutThePauseScript() {
        var inputs = idle()
        XCTAssertEqual(make(inputs).click(problem: MenuState.pauseScriptID), .backups)
        withAFailedScript(&inputs)
        XCTAssertEqual(make(inputs).click(problem: MenuState.pauseScriptID), alert("The pause script failed.", "no network", .settings(.general)))
        inputs.settings = .wrong(["a mistake"])
        XCTAssertEqual(make(inputs).click(problem: MenuState.pauseScriptID), .settings(.lastPane))
    }

    /// The menu has the two words of its item, and the log the plain ones, by which it is searched.
    func testTheItemAboutNotifications() {
        XCTAssertEqual(MenuState.notificationsTitle, "Turn On Notifications…")
        var inputs = idle()
        inputs.notes = [MenuState.notificationsOffText]
        XCTAssertEqual(make(inputs).icon, .idle)
        XCTAssertTrue(make(inputs).logLine.contains("| Notifications are turned off |"))
    }

    // MARK: - the log's line, word for word

    /// The line of the log is searched for by its words, so it stays as it is whatever the menu looks like.
    func testTheLogsLineWordForWord() {
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["containers"]))
        inputs.jobs = jobs(home: (true, .enabled), containers: (false, .requiresApproval))
        inputs.alerts = AlertsState(sets: ["home": failure("home", .unreadable, unreadable: 2)])
        inputs.late = [overdue("home")]
        withAFailedScript(&inputs)
        inputs.lastResults = ["home": resultWithApplesOwn("home", 1)]
        inputs.notes = [MenuState.notificationsOffText]
        XCTAssertEqual(make(inputs).logLine, "menu: problem | Home: today at 11:00 | Containers: yesterday at 12:30 "
            + "| ! Background App Activity is turned off | ! Home: 2 files couldn’t be read | ! Home: backup overdue "
            + "| ! Pause script failed "
            + "| Containers: backs up manually | Notifications are turned off | Back Up Now | Pause for… 1")
    }

    func testTheErrorOfOpeningAtLoginIsCut() {
        XCTAssertEqual(MenuState.loginItemNote(error: "Operation not permitted"), "Open at Login couldn’t be turned on: Operation not permitted")
        XCTAssertEqual(MenuState.loginItemNote(error: String(repeating: "x", count: 80)), "Open at Login couldn’t be turned on: " + String(repeating: "x", count: 80))
        XCTAssertEqual(MenuState.loginItemNote(error: String(repeating: "x", count: 81)), "Open at Login couldn’t be turned on: " + String(repeating: "x", count: 80) + "…")
    }


    // MARK: - a restore

    private let unfinished = RestoreRecord(backup: "0123abcd", items: ["/data/alex/Projects/notes"], place: "/data/alex/Restored/2026-01-05 15-00 Home",
                                           started: at("2026-01-07T10:00:00Z"), files: 214, bytes: 38_000_000, device: 1, inode: 2)

    func testWithoutARestoreThereIsNoLine() {
        XCTAssertNil(make(idle()).restoreLine)
        XCTAssertNil(MenuState.starting.restoreLine)
        // A record that can't be read comes after an unfinished restore and before the last one's end.
        var unreadable = idle()
        unreadable.unreadableRestoreRecord = "/data/alex/state/restore.json"
        unreadable.restore = RestoreStatus(last: "Restored 2 files to ~/Restored/x")
        XCTAssertEqual(make(unreadable).restoreLine, .unreadableRecord)
        XCTAssertEqual(make(unreadable).restoreLine?.text, "Restore record is damaged")
        XCTAssertEqual(make(unreadable).icon, make(idle()).icon)
    }

    func testARunningRestoreHasItsLineAndWhetherCancelAsks() {
        var inputs = idle()
        inputs.restore = RestoreStatus(running: "Restoring 120 of 214 files", cancelAsksFirst: true)
        XCTAssertEqual(make(inputs).restoreLine, .running("Restoring 120 of 214 files", cancelAsksFirst: true))
        XCTAssertEqual(make(inputs).restoreLine?.text, "Restoring 120 of 214 files")
        inputs.restore = RestoreStatus(running: "Preparing to restore…")
        XCTAssertEqual(make(inputs).restoreLine, .running("Preparing to restore…", cancelAsksFirst: false))
        // It comes before a record, which is there while a restore into a new folder runs, and before the last one's end.
        inputs.restore.last = "Restored 3 files to ~/Restored/x"
        inputs.unfinishedRestore = unfinished
        XCTAssertEqual(make(inputs).restoreLine, .running("Preparing to restore…", cancelAsksFirst: false))
        // Also with wrong settings: the restore runs all the same.
        inputs.settings = .wrong(["x"])
        XCTAssertEqual(make(inputs).restoreLine, .running("Preparing to restore…", cancelAsksFirst: false))
    }

    func testARestoreThatDidNotFinishHasItsLineUntilItIsFinishedOrLeft() {
        var inputs = idle()
        inputs.unfinishedRestore = unfinished
        XCTAssertEqual(make(inputs).restoreLine, .unfinished)
        XCTAssertEqual(make(inputs).restoreLine?.text, "Unfinished restore")
        // The end of the restore that was stopped says less than that.
        inputs.restore.last = "The restore was stopped"
        XCTAssertEqual(make(inputs).restoreLine, .unfinished)
        inputs.unfinishedRestore = nil
        XCTAssertEqual(make(inputs).restoreLine, .last("The restore was stopped"))
    }

    func testTheLastRestoresLineStaysUntilTheNextOne() {
        var inputs = idle()
        inputs.restore = RestoreStatus(last: "Restored 214 files to ~/Restored/2026-01-05 15-00 Home")
        XCTAssertEqual(make(inputs).restoreLine, .last("Restored 214 files to ~/Restored/2026-01-05 15-00 Home"))
        XCTAssertEqual(make(inputs).restoreLine?.text, "Restored 214 files to ~/Restored/2026-01-05 15-00 Home")
        inputs.restore.running = "Preparing to restore…"
        XCTAssertEqual(make(inputs).restoreLine?.text, "Preparing to restore…")
    }

    /// The icon's four states are about backups.
    func testARestoreChangesNeitherTheIconNorWhatABackupMayDo() {
        let plain = make(idle())
        for (restore, record) in [(RestoreStatus(running: "Restoring 1 of 2 files", cancelAsksFirst: true), nil), (RestoreStatus(), unfinished),
                                  (RestoreStatus(last: "Restored 2 files"), nil)] as [(RestoreStatus, RestoreRecord?)] {
            var inputs = idle()
            inputs.restore = restore
            inputs.unfinishedRestore = record
            var menu = make(inputs)
            XCTAssertNotNil(menu.restoreLine)
            XCTAssertEqual(menu.icon, .idle)
            XCTAssertEqual(menu.iconLabel, "ResticBar")
            menu.restoreLine = nil
            XCTAssertEqual(menu, plain)
        }
    }

    func testTheLogsLineHasARestoresEndAndNotItsProgress() {
        var inputs = idle()
        let plain = make(inputs).logLine
        inputs.restore = RestoreStatus(running: "Restoring 120 of 214 files", last: "Restored 2 files")
        XCTAssertEqual(make(inputs).logLine, plain)
        inputs.restore.running = nil
        XCTAssertEqual(make(inputs).logLine, plain.replacingOccurrences(of: " | Back Up Now", with: " | Restored 2 files | Back Up Now"))
        inputs.unfinishedRestore = unfinished
        XCTAssertEqual(make(inputs).logLine, plain.replacingOccurrences(of: " | Back Up Now", with: " | Unfinished restore | Back Up Now"))
    }
}
