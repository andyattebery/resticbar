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

    // MARK: - idle

    func testIdle() {
        let menu = make(idle())
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertNil(menu.headline)
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today 11:00", "Containers: yesterday 12:30"])
        XCTAssertEqual(menu.setLines.map { $0.id }, ["home", "containers"])
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertTrue(menu.notes.isEmpty)
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today 11:00 | Containers: yesterday 12:30 | Back Up Now | Pause for… 1")
    }

    func testASetWithoutAScheduleHasAPlainLine() {
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["containers"]))
        inputs.notes = ["Notifications are switched off for ResticBar"]
        let menu = make(inputs)
        // Its job is loaded: no clock starts it, and that is no problem.
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.notes, ["Containers has no schedule: nothing starts it by itself", "Notifications are switched off for ResticBar"])
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today 11:00 | Containers: yesterday 12:30 | "
            + "Containers has no schedule: nothing starts it by itself | Notifications are switched off for ResticBar | Back Up Now | Pause for… 1")
    }

    /// The line goes by the schedule alone: it is there during a pause, and beside the problem of a job that isn't loaded.
    func testTheScheduleLineDuringAPauseAndWithoutAJob() {
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["containers"]))
        inputs.pause = pause()
        XCTAssertEqual(make(inputs).icon, .paused)
        XCTAssertEqual(make(inputs).notes, ["Containers has no schedule: nothing starts it by itself"])
        inputs.pause = nil
        inputs.jobs = jobs(containers: (false, .enabled))
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Containers isn't scheduled"])
        XCTAssertEqual(menu.notes, ["Containers has no schedule: nothing starts it by itself"])
    }

    func testASetWithAScheduleHasNoSuchLine() {
        XCTAssertTrue(make(idle()).notes.isEmpty)
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["home", "containers"]))
        XCTAssertEqual(make(inputs).notes, ["Home has no schedule: nothing starts it by itself",
                                            "Containers has no schedule: nothing starts it by itself"])
    }

    func testNoBackupYet() {
        var inputs = idle()
        inputs.repository = RepositoryState(asked: now, sets: ["home": home])
        XCTAssertEqual(make(inputs).setLines.map { $0.text }, ["Home: today 11:00", "Containers: no backup yet"])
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
                       ["Home: today 11:04", "Containers: yesterday 12:30"])
    }

    func testWithoutAFailedAskingTheRepositorysTimeStands() {
        var inputs = idle()
        inputs.lastResults = ["home": madeUpResult(outcome: .ok, lastOk: at("2026-01-07T11:30:00Z"))]
        XCTAssertEqual(make(inputs).setLines[0].text, "Home: today 11:00")
    }

    func testTheFirstAskingFailed() {
        var inputs = idle()
        inputs.repository = RepositoryState(askFailed: at("2026-01-07T11:05:00Z"))
        inputs.lastResults = ["home": madeUpResult(outcome: .ok, lastOk: at("2026-01-07T11:04:00Z"))]
        XCTAssertEqual(make(inputs).setLines.map { $0.text }, ["Home: today 11:04", "Containers: no backup yet"])
    }

    // MARK: - a backup runs

    func testBackingUpWithAPercentageAndTheTimeLeft() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running, percent: 0.429, seconds: 170)]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .backingUp)
        XCTAssertEqual(menu.headline, "Backing up Home: 42%, about 3 minutes left")
        XCTAssertEqual(menu.action, .cancel)
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today 11:00", "Containers: yesterday 12:30"])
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
        XCTAssertEqual(make(inputs).headline, "Backing up Containers: starting")
    }

    func testOneRunsAndTheOtherWaits() {
        var inputs = idle()
        inputs.liveRuns = [run("containers", .waiting), run("home", .running, percent: 0.1, seconds: 30)]
        let menu = make(inputs)
        XCTAssertEqual(menu.headline, "Backing up Home: 10%, less than a minute left")
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today 11:00", "Containers: yesterday 12:30 · waits for its turn"])
        XCTAssertEqual(menu.action, .cancel)
    }

    func testOnlyWaitingRunsNameTheFirstInTheSettingsOrder() {
        var inputs = idle()
        inputs.liveRuns = [run("containers", .waiting), run("home", .waiting)]
        let menu = make(inputs)
        XCTAssertEqual(menu.headline, "Home waits for its turn")
        XCTAssertEqual(menu.icon, .backingUp)
        // Nobody runs, so no set's line says that it waits for another.
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today 11:00", "Containers: yesterday 12:30"])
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
        XCTAssertEqual(menu.headline, "Containers: finishing its last run")
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
        // A run that is live is what the first line is about.
        inputs.liveRuns = [run("home", .running)]
        XCTAssertEqual(make(inputs).headline, "Backing up Home: starting")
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
        XCTAssertEqual(menu.problems.map { $0.text }, ["The settings are wrong"])
        XCTAssertEqual(menu.problems[0].kind, .settings)
        XCTAssertEqual(menu.problems[0].detail.text, "No backup runs until these are corrected.")
        XCTAssertEqual(menu.problems[0].detail.list, ["first mistake", "second mistake"])
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
        XCTAssertEqual(menu.logLine, "menu: problem | ! The settings are wrong | Back Up Now (can't be clicked)")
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
        XCTAssertEqual(menu.problems.map { $0.text }, ["ResticBar's background activity is switched off in System Settings"])
        XCTAssertEqual(menu.problems[0].kind, .switchedOff)
        XCTAssertEqual(menu.problems[0].detail.button, .backgroundActivity)
        XCTAssertEqual(menu.icon, .problem)
        // launchd has dropped the jobs, so there is nothing to start.
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
    }

    func testSwitchedOffForOneSetAndNotLoadedForTheOther() {
        var inputs = idle()
        inputs.jobs = jobs(home: (false, .requiresApproval), containers: (false, .enabled))
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.switchedOff, .notScheduled])
        XCTAssertEqual(make(inputs).problems.map { $0.text },
                       ["ResticBar's background activity is switched off in System Settings", "Containers isn't scheduled"])
    }

    func testNotScheduled() {
        var inputs = idle()
        inputs.jobs = jobs(home: (true, .enabled), containers: (false, .enabled))
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Containers isn't scheduled"])
        XCTAssertEqual(menu.problems[0].id, "not-scheduled-containers")
        XCTAssertEqual(menu.icon, .problem)
        // One job is loaded, so there is something to start.
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))

        inputs.jobs = jobs(home: (false, .notRegistered), containers: (false, .notFound))
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["Home isn't scheduled", "Containers isn't scheduled"])
        XCTAssertEqual(make(inputs).action, .backUpNow(enabled: false))
    }

    /// What the settings window dims.
    func testWhatCanNotBeChangedNow() {
        var inputs = idle()
        XCTAssertFalse(make(inputs).isBusy || make(inputs).hasOpenSilence)
        inputs.liveRuns = [run("home", .waiting)]
        XCTAssertTrue(make(inputs).isBusy)
        inputs = idle()
        inputs.finishing = ["home"]
        XCTAssertTrue(make(inputs).isBusy)
        // After a pause too, for as long as the file is there.
        inputs = idle()
        inputs.pause = pause(ended: "2026-01-07T10:00:00Z")
        XCTAssertTrue(make(inputs).hasOpenSilence)
        XCTAssertFalse(make(inputs).isBusy)
    }

    /// launchd starts it, by another schedule than the settings say. A click opens the settings, where it can be loaded.
    func testAScheduleThatIsNotLoaded() {
        var inputs = idle()
        inputs.behind = ["containers"]
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Containers: its schedule isn't loaded"])
        XCTAssertEqual(menu.problems.map { $0.setToSchedule }, ["containers"])
        XCTAssertEqual(menu.problems[0].detail.title, "Its schedule isn't loaded")
        XCTAssertEqual(menu.windowTitle(for: menu.problems[0].id, read: true), "Containers Backup")
        XCTAssertEqual(text(make(idle()).details(for: menu.problems[0].id, read: true)), "This is no longer a problem. | Containers | yesterday 12:30")
        // A job that isn't there, or is switched off, is said as that.
        inputs.jobs = jobs(containers: (false, .enabled))
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.notScheduled])
        XCTAssertEqual(make(inputs).problems.map { $0.setToSchedule }, ["containers"])
        inputs.jobs = jobs(containers: (true, .requiresApproval))
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.switchedOff])
        XCTAssertEqual(make(inputs).problems.map { $0.setToSchedule }, [nil])
        inputs = idle()
        inputs.alerts = AlertsState(sets: ["containers": failure("containers", .failed)])
        XCTAssertEqual(make(inputs).problems.map { $0.setToSchedule }, [nil])
    }

    func testAJobThatIsLoadedAndHasNoFileIsNotScheduled() {
        var inputs = idle()
        inputs.jobs = jobs(files: false)
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.notScheduled, .notScheduled])
    }

    // MARK: - failures

    func testAFailureOnForEachOutcome() {
        let rows: [(Outcome, Int, String)] = [
            (.unreadable, 2, "Home: 2 files couldn't be read"), (.unreadable, 1, "Home: 1 file couldn't be read"),
            (.locked, 0, "Home: the repository stayed locked"), (.wrongPassword, 0, "Home: the repository's password is wrong"),
            (.noRepository, 0, "Home: no repository at the address"), (.failed, 0, "Home: the backup failed"),
            (.noFullDiskAccess, 0, "Home: no Full Disk Access"),
            (.keychainRefused, 0, "Home: no password from the keychain"),
        ]
        for (outcome, unreadable, text) in rows {
            var inputs = idle()
            inputs.alerts = AlertsState(sets: ["home": failure("home", outcome, unreadable: unreadable)])
            let menu = make(inputs)
            XCTAssertEqual(menu.problems.map { $0.text }, [text])
            XCTAssertEqual(menu.problems[0].kind, .failure)
            XCTAssertEqual(menu.icon, .problem)
            XCTAssertEqual(menu.action, .backUpNow(enabled: true))
            // The one failure that is put right in System Settings.
            XCTAssertEqual(menu.problems[0].detail.button, outcome == .noFullDiskAccess ? .fullDiskAccess : nil)
        }
    }

    /// The run's own message says which secret and why. Details has it with what that means.
    func testTheDetailOfAKeychainThatRefuses() {
        let result = madeUpResult(outcome: .keychainRefused, message: "The repository's password isn't in the Mac's keychain. It can be typed in ResticBar's Settings.")
        var inputs = idle()
        inputs.alerts.sets["home"] = AlertsState.Failure(since: result.ended, reported: .nothingStored, result: result)
        let detail = make(inputs).problems[0].detail
        XCTAssertEqual(detail.title, "No password from the keychain")
        XCTAssertEqual(detail.text, "The repository's password isn't in the Mac's keychain. It can be typed in ResticBar's Settings. Nothing was backed up.")
        XCTAssertNil(detail.button)
    }

    func testAFailuresDetail() {
        var inputs = idle()
        var unreadable = failure("home", .unreadable, message: "Warning: at least one source file could not be read", unreadable: 2)
        unreadable.result.unreadable.count = 700
        inputs.alerts = AlertsState(sets: ["home": unreadable, "containers": failure("containers", .locked)])
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.id }, ["failure-home", "failure-containers"])
        let detail = menu.problems[0].detail
        XCTAssertEqual(detail.title, "700 files couldn't be read")
        XCTAssertEqual(detail.since, at("2026-01-07T09:00:00Z"))
        XCTAssertEqual(detail.lastTried, at("2026-01-07T11:00:00Z"))
        XCTAssertEqual(detail.text, "Warning: at least one source file could not be read")
        XCTAssertEqual(detail.unreadable.map { $0.item }, ["/data/file-0.txt", "/data/file-1.txt"])
        XCTAssertEqual(detail.more, 698)
        // A failure without words of restic's gets the message's own.
        XCTAssertEqual(menu.problems[1].detail.text, "The repository stayed locked for the whole wait. Nothing was backed up.")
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
        inputs.notes = ["Notifications are switched off for ResticBar", "Containers couldn't be started"]
        let menu = make(inputs)
        XCTAssertEqual(menu.notes, inputs.notes)
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today 11:00 | Containers: yesterday 12:30 | "
                       + "Notifications are switched off for ResticBar | Containers couldn't be started | Back Up Now | Pause for… 1")
    }

    func testTheLogsLineDoesNotChangeWithThePercentage() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running, percent: 0.1, seconds: 100)]
        let first = make(inputs).logLine
        inputs.liveRuns = [run("home", .running, percent: 0.9, seconds: 10)]
        XCTAssertEqual(make(inputs).logLine, first)
        XCTAssertEqual(first, "menu: backing up | Home: today 11:00 | Containers: yesterday 12:30 | Cancel Backup | Pause for… 1")
    }

    // MARK: - the pause

    /// A pause that began at 10:00 and ends tomorrow at noon.
    private func pause(silence: Bool = true, trouble: Bool = false, ended: String? = nil) -> PauseState {
        PauseState(started: at("2026-01-07T10:00:00Z"), ends: at("2026-01-08T12:00:00Z"), ended: ended.map(at),
                   silence: silence ? GrafanaClient.Silence(id: "made-1", endsAt: at("2026-01-08T14:00:00Z")) : nil,
                   trouble: trouble ? PauseState.Trouble(since: at("2026-01-07T10:00:05Z"), last: at("2026-01-07T11:59:35Z"),
                                                         text: "Making the silence: Grafana answered 403") : nil)
    }

    func testAPauseThatIsOn() {
        var inputs = idle()
        inputs.pause = pause()
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .paused)
        XCTAssertEqual(menu.headline, "Paused until tomorrow 12:00")
        XCTAssertNil(menu.action)
        XCTAssertEqual(menu.pauseRow, .end)
        XCTAssertEqual(menu.setLines.map { $0.text }, ["Home: today 11:00", "Containers: yesterday 12:30"])
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.logLine, "menu: paused | Paused until tomorrow 12:00 | Home: today 11:00 | Containers: yesterday 12:30 | End Pause")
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
        XCTAssertEqual(menu.problems.map { $0.text }, ["Home: the repository stayed locked"])
    }

    func testWithoutAPauseTheMenuOffersTheSettingsLengths() {
        XCTAssertEqual(make(idle()).pauseRow, .offer([1]))
        XCTAssertEqual(make(idle()).logLine, "menu: idle | Home: today 11:00 | Containers: yesterday 12:30 | Back Up Now | Pause for… 1")
        XCTAssertEqual(MenuState.daysText(1), "1 day")
        XCTAssertEqual(MenuState.daysText(3), "3 days")
        // The submenu's items are titles.
        XCTAssertEqual(MenuState.daysTitle(1), "1 Day")
        XCTAssertEqual(MenuState.daysTitle(3), "3 Days")
        // A pause that has ended, or has run out, is no pause for the menu, though its file is still there.
        var inputs = idle()
        inputs.pause = pause(ended: "2026-01-07T11:00:00Z")
        XCTAssertEqual(make(inputs).icon, .idle)
        XCTAssertEqual(make(inputs).pauseRow, .offer([1]))
        XCTAssertEqual(make(inputs).action, .backUpNow(enabled: true))
        inputs.pause = PauseState(started: at("2026-01-06T10:00:00Z"), ends: at("2026-01-07T12:00:00Z"))
        XCTAssertEqual(make(inputs).icon, .idle)
        XCTAssertNil(make(inputs).headline)
    }

    func testWithWrongSettingsNoPauseIsOfferedAndOneThatIsOnCanBeEnded() {
        var inputs = StatusInputs(settings: .wrong(["x"]))
        XCTAssertEqual(make(inputs).pauseRow, MenuState.PauseRow.none)
        inputs.pause = pause(trouble: true)
        let menu = make(inputs)
        XCTAssertEqual(menu.pauseRow, .end)
        XCTAssertEqual(menu.icon, .paused)
        // The settings' line still stands alone.
        XCTAssertEqual(menu.problems.map { $0.kind }, [.settings])
    }

    func testASilenceThatCouldNotBeSet() throws {
        var inputs = idle()
        inputs.pause = pause(silence: false, trouble: true)
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .paused)
        let problem = try XCTUnwrap(menu.problems.first)
        XCTAssertEqual(menu.problems.count, 1)
        XCTAssertEqual(problem.kind, .silence)
        XCTAssertEqual(problem.text, "The alert isn't silenced")
        XCTAssertEqual(problem.detail.since, at("2026-01-07T10:00:05Z"))
        XCTAssertEqual(problem.detail.lastTried, at("2026-01-07T11:59:35Z"))
        XCTAssertTrue(problem.detail.text.hasPrefix("Making the silence: Grafana answered 403\n"))
        XCTAssertTrue(menu.logLine.contains("| ! The alert isn't silenced |"))
    }

    func testASilenceThatCouldNotBeSetRight() {
        var inputs = idle()
        // After an early end, with the long silence still on record: the pause isn't on, so the icon shows the problem.
        inputs.pause = pause(trouble: true, ended: "2026-01-07T11:00:00Z")
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["The alert's silence isn't as it should be"])
        XCTAssertEqual(make(inputs).icon, .problem)
        // During a pause that has its silence: an older one couldn't be ended.
        inputs.pause = pause(trouble: true)
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["The alert's silence isn't as it should be"])
        XCTAssertEqual(make(inputs).icon, .paused)
        // A pause without a silence on record, and one that may have been made: not known, so not "isn't silenced".
        var unsure = pause(silence: false, trouble: true)
        unsure.unsure = [PauseState.Unsure(comment: "c", endsAt: at("2026-01-08T14:00:00Z"))]
        inputs.pause = unsure
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["The alert's silence isn't as it should be"])
        // After an end with nothing on record, the silence for the margin couldn't be made: the alert isn't silenced.
        inputs.pause = pause(silence: false, trouble: true, ended: "2026-01-07T11:00:00Z")
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["The alert isn't silenced"])
    }

    // MARK: - the server's side

    private func server(_ checks: [ServerCheck], missing: [String] = [], asked: String? = "2026-01-07T11:55:00Z",
                        askFailed: String? = nil) -> ServerResults {
        ServerResults(asked: asked.map(at), askFailed: askFailed.map(at), failedText: askFailed == nil ? nil : "Healthchecks answered 401",
                      checks: checks, missing: missing)
    }

    private let prune = ServerCheck(name: "nightly-prune", status: .up, lastPing: at("2026-01-07T08:34:00Z"))
    private let restore = ServerCheck(name: "restore-test", status: .up, lastPing: at("2026-01-04T09:00:00Z"))
    private let fullRead = ServerCheck(name: "full-read", status: .up, lastPing: at("2025-12-01T03:00:00Z"))

    /// A menu as it is without the server's side, but for the settings window's line.
    private func assertTheMenuHasNothingOfIt(_ menu: MenuState, summary: String, file: StaticString = #filePath, line: UInt = #line) {
        var expected = make(idle())
        expected.serverSummary = summary
        XCTAssertEqual(menu, expected, file: file, line: line)
        XCTAssertEqual(menu.logLine, make(idle()).logLine, file: file, line: line)
    }

    func testEveryCheckPassedAndTheMenuSaysNothing() {
        var inputs = idle()
        inputs.server = server([prune, restore, fullRead])
        assertTheMenuHasNothingOfIt(make(inputs), summary: "Checks passed, today 08:34")
    }

    func testACheckThatIsDownIsAProblem() throws {
        var inputs = idle()
        var down = restore
        down.status = .down
        down.downSince = at("2025-12-28T10:00:00Z")
        inputs.server = server([prune, down, fullRead])
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        let problem = try XCTUnwrap(menu.problems.first)
        XCTAssertEqual(menu.problems.count, 1)
        XCTAssertEqual(problem.kind, .server)
        XCTAssertEqual(problem.text, "Server: restore-test has been down since 28 Dec 2025 at 10:00")
        XCTAssertEqual(problem.detail.title, "restore-test is down")
        XCTAssertEqual(problem.detail.since, at("2025-12-28T10:00:00Z"))
        XCTAssertNil(problem.detail.lastTried)
        XCTAssertEqual(problem.detail.text, "Healthchecks calls this check down: its job reported a failure, or its report is overdue. Its last report was Sunday 09:00.")
        XCTAssertEqual(menu.serverSummary, "2 of 3 checks passed, today 08:34")
        XCTAssertEqual(problem.id, "server-restore-test")
        XCTAssertTrue(problem.detail.isProblem)
        XCTAssertTrue(menu.logLine.contains("| ! Server: restore-test has been down since 28 Dec 2025 at 10:00 |"))

        // Healthchecks didn't say since when.
        down.downSince = nil
        inputs.server = server([prune, down, fullRead])
        XCTAssertEqual(make(inputs).problems.map { $0.text }, ["Server: restore-test is down"])
        XCTAssertNil(make(inputs).problems.first?.detail.since)
    }

    func testACheckTheSettingsNameAndHealthchecksDoesNotListIsAProblem() {
        var inputs = idle()
        inputs.server = server([prune], missing: ["restore-test"])
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Server: no check called restore-test"])
        XCTAssertEqual(menu.serverSummary, "1 of 2 checks passed, today 08:34")
        XCTAssertEqual(menu.problems.map { $0.id }, ["server-restore-test"])
    }

    func testLateNewAndPausedChecksAreNotInTheMenu() {
        var inputs = idle()
        inputs.server = server([ServerCheck(name: "nightly-prune", status: .grace, started: true, lastPing: at("2026-01-06T08:34:00Z")),
                                ServerCheck(name: "restore-test", status: .new),
                                ServerCheck(name: "full-read", status: .paused, lastPing: at("2025-12-01T03:00:00Z")),
                                ServerCheck(name: "another", status: .unknown)])
        // None passed, so the settings window's line has no time.
        assertTheMenuHasNothingOfIt(make(inputs), summary: "0 of 4 checks passed")
    }

    /// Every time in the menu has the clock of the locale it is given: the one that follows System Settings.
    func testTheMenusTimesFollowTheLocale() {
        func plain(_ text: String?) -> String? {
            text?.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        let twelve = Locale(identifier: "en_US")
        var inputs = idle()
        inputs.pause = pause()
        var down = restore
        down.status = .down
        down.downSince = at("2026-01-07T09:00:00Z")
        inputs.server = server([prune, down], askFailed: "2026-01-06T11:56:00Z")
        let menu = make(inputs, locale: twelve)
        XCTAssertEqual(plain(menu.headline), "Paused until tomorrow 12:00 PM")
        XCTAssertEqual(menu.setLines.map { plain($0.text) }, ["Home: today 11:00 AM", "Containers: yesterday 12:30 PM"])
        XCTAssertEqual(plain(menu.serverSummary), "1 of 2 checks passed, today 8:34 AM")
        XCTAssertEqual(menu.notes.map { plain($0) }, ["Server: no answer from Healthchecks since yesterday 11:56 AM"])
        XCTAssertEqual(plain(menu.problems.first?.text), "Server: restore-test has been down since today 9:00 AM")
        XCTAssertTrue(plain(menu.problems.first?.detail.text)?.contains("Its last report was Sunday 9:00 AM.") ?? false)
        // This Mac's own record of a good backup, and when a run with Apple's own files ended.
        var own = idle()
        own.repository = RepositoryState(asked: at("2026-01-07T10:00:00Z"), askFailed: at("2026-01-07T11:05:00Z"), sets: ["home": home])
        var good = madeUpResult(set: "home", outcome: .ok, ended: at("2026-01-07T11:30:00Z"), lastOk: at("2026-01-07T11:30:00Z"))
        good.applesOwn = LastResult.Unreadable(count: 1, items: [])
        own.lastResults = ["home": good]
        XCTAssertEqual(plain(make(own, locale: twelve).setLines.first?.text), "Home: today 11:30 AM")
        XCTAssertTrue(plain(make(own, locale: twelve).applesOwnLines.first?.detail.text)?.contains("which ended today 11:30 AM.") ?? false)
        // The same inputs with hours to 23.
        XCTAssertEqual(make(inputs).headline, "Paused until tomorrow 12:00")
        XCTAssertEqual(make(inputs).serverSummary, "1 of 2 checks passed, today 08:34")
    }

    /// A Mac without a network is no news. After a day without an answer the menu says so, in a plain line.
    func testNoAnswerFromHealthchecksIsSaidAfterADay() {
        var inputs = idle()
        XCTAssertNil(make(inputs).serverSummary)
        // The first asking failed: nothing is known. It is noon.
        for (since, notes) in [("2026-01-07T11:40:00Z", []), ("2026-01-06T13:00:00Z", []), ("2026-01-06T12:00:01Z", []),
                               ("2026-01-06T12:00:00Z", ["Server: no answer from Healthchecks since yesterday 12:00"]),
                               ("2026-01-06T11:00:00Z", ["Server: no answer from Healthchecks since yesterday 11:00"])] as [(String, [String])] {
            inputs.server = server([], asked: nil, askFailed: since)
            XCTAssertEqual(make(inputs).notes, notes, since)
            XCTAssertNil(make(inputs).serverSummary)
            XCTAssertEqual(make(inputs).icon, .idle)
        }
        // A later asking failed: the last answer stays, with its problems.
        var down = restore
        down.status = .down
        inputs.server = server([prune, down], askFailed: "2026-01-06T11:56:00Z")
        let menu = make(inputs)
        XCTAssertEqual(menu.serverSummary, "1 of 2 checks passed, today 08:34")
        XCTAssertEqual(menu.problems.map { $0.text }, ["Server: restore-test is down"])
        XCTAssertEqual(menu.notes, ["Server: no answer from Healthchecks since yesterday 11:56"])
    }

    func testWithWrongSettingsTheServersSideIsNotShown() {
        var inputs = StatusInputs(settings: .wrong(["x"]))
        var down = restore
        down.status = .down
        inputs.server = server([down], missing: ["full-read"], askFailed: "2026-01-05T11:56:00Z")
        let menu = make(inputs)
        XCTAssertNil(menu.serverSummary)
        XCTAssertEqual(menu.problems.map { $0.kind }, [.settings])
        XCTAssertTrue(menu.notes.isEmpty)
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
        inputs.notes = ["Notifications are switched off for ResticBar"]
        XCTAssertEqual(make(inputs).notes, ["Notifications are switched off for ResticBar"])

        var settings = madeUpSettings()
        settings.pushover = true
        inputs.settings = .ok(settings)
        XCTAssertEqual(make(inputs).notes, ["Notifications are switched off for ResticBar", "A message for the phone hasn't been sent yet"])
        XCTAssertEqual(make(inputs).icon, .idle)
        inputs.alerts = AlertsState()
        XCTAssertEqual(make(inputs).notes, ["Notifications are switched off for ResticBar"])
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
                       ["2 of Apple's own files", "1 of Apple's own files"])
        XCTAssertEqual(menu.applesOwnLines.map { $0.set }, ["home", "containers"])
        XCTAssertEqual(menu.applesOwnLines.map { $0.id }, ["apples-own-home", "apples-own-containers"])
        var without = menu
        without.applesOwnLines = []
        XCTAssertEqual(without, make(idle()))
        XCTAssertEqual(menu.logLine, make(idle()).logLine)
        // A run without such files has no line.
        inputs.lastResults = ["home": madeUpResult(set: "home", outcome: .ok)]
        XCTAssertTrue(make(inputs).applesOwnLines.isEmpty)
        XCTAssertTrue(make(idle()).applesOwnLines.isEmpty)
    }

    func testTheLineForApplesOwnFilesHasTheWholeOfItBehindIt() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 700, kept: 2)]
        let detail = make(inputs).applesOwnLines[0].detail
        XCTAssertEqual(detail.title, "700 of Apple's own files weren't backed up")
        XCTAssertNil(detail.since)
        XCTAssertNil(detail.lastTried)
        XCTAssertEqual(detail.text, ProblemText.applesOwnDetail(ended: "today 11:00"))
        XCTAssertEqual(detail.unreadable.map { $0.protectionClass }, [6, 6])
        XCTAssertEqual(detail.more, 698)
    }

    /// A failure's line counts its own files alone.
    func testAFailureAndApplesOwnFilesInTheSameRun() {
        var inputs = idle()
        var failed = failure("home", .unreadable, unreadable: 1)
        failed.result.applesOwn = resultWithApplesOwn("home", 2).applesOwn
        inputs.alerts = AlertsState(sets: ["home": failed])
        inputs.lastResults = ["home": failed.result]
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Home: 1 file couldn't be read"])
        XCTAssertEqual(menu.problems[0].detail.unreadable.count, 1)
        XCTAssertEqual(menu.applesOwnLines.map { $0.text }, ["2 of Apple's own files"])
        XCTAssertEqual(menu.icon, .problem)
    }

    func testWithWrongSettingsApplesOwnFilesAreNotShown() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2)]
        inputs.settings = .wrong(["no settings file"])
        XCTAssertTrue(make(inputs).applesOwnLines.isEmpty)
    }

    /// A note that is seconds old is a request on its way, not a silence that may stand: while a refused making
    /// is tried again, the line stays "isn't silenced".
    func testANoteThatIsSecondsOldIsARequestOnItsWay() {
        var inputs = idle()
        let trouble = PauseState.Trouble(since: at("2026-01-07T11:00:00Z"), last: at("2026-01-07T11:59:30Z"),
                                         text: "Making the silence: Grafana answered 403")
        func line(noted: Date?) -> String? {
            inputs.pause = PauseState(started: at("2026-01-07T11:00:00Z"), ends: at("2026-01-08T11:00:00Z"),
                                      unsure: [PauseState.Unsure(comment: "c", endsAt: at("2026-01-08T13:00:00Z"), noted: noted)],
                                      trouble: trouble)
            return make(inputs).problems.first { $0.kind == .silence }?.text
        }
        XCTAssertEqual(line(noted: now.addingTimeInterval(-5)), MenuState.notSilencedText)
        XCTAssertEqual(line(noted: now.addingTimeInterval(-29)), MenuState.notSilencedText)
        // Older than a request can take: its answer was lost, and the silence may stand.
        XCTAssertEqual(line(noted: now.addingTimeInterval(-30)), MenuState.silenceNotRightText)
        XCTAssertEqual(line(noted: nil), MenuState.silenceNotRightText)
        XCTAssertEqual(line(noted: now.addingTimeInterval(60)), MenuState.silenceNotRightText)
        // A silence on record counts whatever the note's age.
        inputs.pause?.unsure[0].noted = now.addingTimeInterval(-5)
        inputs.pause?.old = [GrafanaClient.Silence(id: "old-1", endsAt: at("2026-01-08T13:00:00Z"))]
        XCTAssertEqual(make(inputs).problems.first { $0.kind == .silence }?.text, MenuState.silenceNotRightText)
    }

    /// The window behind the silence's line has Grafana's words, and that nothing has to be done for another try.
    func testTheSilencesDetailSaysThatItIsTriedAgain() {
        var inputs = idle()
        inputs.pause = pause(silence: false, trouble: true)
        let detail = make(inputs).problems.first { $0.kind == .silence }?.detail
        XCTAssertEqual(detail?.text, "Making the silence: Grafana answered 403\nResticBar keeps trying.")
    }

    // MARK: - an overdue backup

    private func overdue(_ set: String, never: Bool = false, said: Bool = true) -> LateBackup {
        LateBackup(set: set, lastEnded: never ? nil : at("2026-01-06T12:31:00Z"), lastOutcome: never ? nil : .ok, scheduled: at("2026-01-07T10:30:00Z"), overdue: said)
    }

    /// "Back Up Now starts it" is only said while the menu has that item to click.
    func testWhatStartsAnOverdueBackupIsOnlySaidWhereItCanBeClicked() {
        var inputs = idle()
        inputs.late = [overdue("containers")]
        let sentence = "Its last run ended yesterday 12:31. The next was due today 10:30."
        XCTAssertEqual(make(inputs).problems.first?.detail.text, sentence + " Back Up Now starts it.")
        // Another set runs, so the menu has "Cancel Backup".
        inputs.liveRuns = [run("home", .running)]
        XCTAssertEqual(make(inputs).problems.first?.detail.text, sentence)
        // A helper is still finishing: the item can't be clicked.
        inputs.liveRuns = []
        inputs.finishing = ["containers"]
        XCTAssertEqual(make(inputs).action, .backUpNow(enabled: false))
        XCTAssertEqual(make(inputs).problems.first?.detail.text, sentence)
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
        XCTAssertEqual(problem.text, "Containers: a backup is overdue")
        XCTAssertEqual(problem.detail.text, "Its last run ended yesterday 12:31. The next was due today 10:30. Back Up Now starts it.")
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        // One that has never run.
        inputs.late = [overdue("home", never: true)]
        XCTAssertEqual(make(inputs).problems.first?.detail.text, "No backup of it has ended yet. The first was due today 10:30. Back Up Now starts it.")
        // It stands after the failures and before the rest.
        inputs.late = [overdue("home"), overdue("containers")]
        inputs.alerts = AlertsState(sets: ["containers": failure("containers", .locked)])
        inputs.pause = pause(trouble: true, ended: "2026-01-07T11:00:00Z")
        XCTAssertEqual(make(inputs).problems.map { $0.id }, ["failure-containers", "overdue-home", "overdue-containers", "silence"])
        // A set the settings don't have is passed over, and wrong settings stand alone.
        inputs = idle()
        inputs.late = [overdue("old-set")]
        XCTAssertTrue(make(inputs).problems.isEmpty)
        inputs.late = [overdue("home")]
        inputs.settings = .wrong(["x"])
        XCTAssertEqual(make(inputs).problems.map { $0.kind }, [.settings])
    }

    /// What the notification about it says: the same words, without what to click.
    func testTheWordsOfTheNotificationAboutAnOverdueBackup() {
        XCTAssertEqual(ProblemText.overdueTitle("Home"), "Backup overdue: Home")
        // It can be read days later, so its dates are whole.
        let british = Locale(identifier: "en_GB")
        XCTAssertEqual(ProblemText.overdueMessage(overdue("home"), calendar: utcCalendar, locale: british),
                       "Its last run ended 6 Jan 2026 at 12:31. The next was due 7 Jan 2026 at 10:30.")
        XCTAssertEqual(ProblemText.overdueMessage(overdue("home", never: true), calendar: utcCalendar, locale: british),
                       "No backup of it has ended yet. The first was due 7 Jan 2026 at 10:30.")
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

    // MARK: - the window "Details"

    private func text(_ details: MenuState.Details) -> String {
        switch details {
        case .reading: return "reading"
        case .detail(let detail): return detail.title
        case .gone(let text, let set): return text + (set.map { " | \($0.title) | \($0.lastBackup)" } ?? "")
        }
    }

    /// Every line that opens the window is found again by its identifier.
    func testDetailsByIdentifier() {
        var inputs = idle()
        inputs.jobs = jobs(home: (true, .enabled), containers: (false, .requiresApproval))
        inputs.alerts = AlertsState(sets: ["home": failure("home", .locked)])
        inputs.late = [overdue("home")]
        inputs.pause = pause(trouble: true, ended: "2026-01-07T11:00:00Z")
        var down = restore
        down.status = .down
        inputs.server = server([prune, down], missing: ["full-read"])
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2)]
        inputs.notes = [MenuState.notificationsOffText]
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.id }, ["switched-off", "failure-home", "overdue-home", "silence", "server-restore-test", "server-full-read"])
        let titles = [
            "switched-off": MenuState.switchedOffText, "failure-home": "The repository stayed locked", "overdue-home": "A backup is overdue",
            "silence": MenuState.silenceNotRightText, "server-restore-test": "restore-test is down",
            "server-full-read": "No check called full-read",
            "apples-own-home": "2 of Apple's own files weren't backed up", "notifications": MenuState.notificationsOffText,
        ]
        for (id, title) in titles {
            XCTAssertEqual(text(menu.details(for: id, read: true)), title)
            XCTAssertNotEqual(menu.windowTitle(for: id, read: true), "ResticBar", id)
            // Before the first full read nothing is known.
            XCTAssertEqual(menu.details(for: id, read: false), .reading)
        }
        guard case .detail(let notifications) = menu.details(for: "notifications", read: true) else { return XCTFail("no detail") }
        XCTAssertEqual(notifications.button, .notifications)
        XCTAssertFalse(notifications.isProblem)
        XCTAssertEqual(menu.problems.map { $0.sets }, [["containers"], ["home"], ["home"], [], [], []])
        XCTAssertNil(make(idle()).notificationsDetail)
    }

    func testDetailsOfWhatIsOver() {
        let menu = make(idle())
        XCTAssertEqual(text(menu.details(for: "failure-home", read: true)), "This is no longer a problem. | Home | today 11:00")
        XCTAssertEqual(text(menu.details(for: "overdue-containers", read: true)), "This is no longer a problem. | Containers | yesterday 12:30")
        XCTAssertEqual(text(menu.details(for: "not-scheduled-home", read: true)), "This is no longer a problem. | Home | today 11:00")
        for id in ["settings", "switched-off", "silence", "notifications", "failure-old-set"] {
            XCTAssertEqual(text(menu.details(for: id, read: true)), "This is no longer a problem.", id)
        }
        // These never were a problem.
        XCTAssertEqual(text(menu.details(for: "apples-own-home", read: true)), "Nothing to show any more.")
        XCTAssertEqual(text(menu.details(for: nil, read: true)), "Nothing to show any more.")
        // A check: with an answer of Healthchecks it is known that it isn't down any more, and without one it isn't.
        XCTAssertEqual(text(menu.details(for: "server-restore-test", read: true)), "Nothing to show any more.")
        var answered = idle()
        answered.server = server([prune, restore])
        XCTAssertEqual(text(make(answered).details(for: "server-restore-test", read: true)), "This is no longer a problem.")
        // No backup yet.
        var none = idle()
        none.repository = nil
        XCTAssertEqual(text(make(none).details(for: "failure-home", read: true)), "This is no longer a problem. | Home | no backup yet")
    }

    func testDetailsWithWrongSettingsAreAlwaysTheSettings() {
        var inputs = idle()
        inputs.settings = .wrong(["a mistake"])
        for id in ["failure-home", "server-restore-test", "notifications", "settings"] {
            XCTAssertEqual(text(make(inputs).details(for: id, read: true)), MenuState.settingsText, id)
        }
        XCTAssertEqual(make(inputs).details(for: "failure-home", read: false), .reading)
    }

    /// What was wrong with a set is over and something else is wrong with it: that is shown, not that all is well.
    func testDetailsOfASetWithAnotherProblem() {
        var inputs = idle()
        inputs.alerts = AlertsState(sets: ["home": failure("home", .locked)])
        XCTAssertEqual(text(make(inputs).details(for: "overdue-home", read: true)), "The repository stayed locked")
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "This is no longer a problem. | Containers | yesterday 12:30")
        inputs = idle()
        inputs.jobs = jobs(home: (false, .requiresApproval))
        XCTAssertEqual(text(make(inputs).details(for: "overdue-home", read: true)), MenuState.switchedOffText)
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "This is no longer a problem. | Containers | yesterday 12:30")
    }

    /// "Back Up Now" takes an overdue backup off the menu as soon as its run is live: nothing is over yet.
    func testDetailsOfAnOverdueBackupThatIsRunningNow() {
        var inputs = idle()
        inputs.liveRuns = [run("home", .running), run("containers", .waiting)]
        XCTAssertEqual(text(make(inputs).details(for: "overdue-home", read: true)), "A backup of Home is running now. | Home | today 11:00")
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "A backup of Containers waits for its turn. | Containers | yesterday 12:30")
        XCTAssertEqual(text(make(inputs).details(for: "failure-home", read: true)), "This is no longer a problem. | Home | today 11:00")
    }

    /// The app was quit and a click on the notification starts it: its count begins anew, so the menu doesn't say it yet.
    /// The backup is as late as before.
    func testDetailsOfABackupThatIsLateAndNotSaidYet() {
        var inputs = idle()
        inputs.late = [overdue("containers", said: false)]
        let menu = make(inputs)
        XCTAssertEqual(menu.detailID(set: "containers", overdue: true), "overdue-containers")
        guard case .detail(let detail) = menu.details(for: "overdue-containers", read: true) else { return XCTFail("no detail") }
        // It can also be a few minutes after a wake, so it isn't called overdue yet.
        XCTAssertEqual(detail.title, "A backup is late")
        var other = overdue("containers")
        for (outcome, words) in [(Outcome.interrupted, "Its last run was cut off."), (.badSettings, "The settings were wrong at its last run.")] {
            other.lastOutcome = outcome
            XCTAssertEqual(ProblemText.overdueText(other, now: now, calendar: utcCalendar, locale: Locale(identifier: "en_GB")), words + " The next was due today 10:30.")
        }
        XCTAssertEqual(detail.text, "Its last run ended yesterday 12:31. The next was due today 10:30. Back Up Now starts it.")
        // During a pause nothing starts it, and that is what it says.
        inputs.pause = pause()
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "Backups are paused. | Containers | yesterday 12:30")
        // A cancelled run ended it, and stored nothing.
        inputs = idle()
        inputs.lastResults["containers"] = madeUpResult(set: "containers", outcome: .cancelled)
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "The last run was cancelled. | Containers | yesterday 12:30")
        inputs.lastResults["containers"] = madeUpResult(set: "containers", outcome: .ok)
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "This is no longer a problem. | Containers | yesterday 12:30")
    }

    /// The settings were wrong when the set last tried to run, and are right again: what was wrong before isn't known to be over.
    func testDetailsOfAFailureBeforeWrongSettings() {
        var inputs = idle()
        inputs.alerts = AlertsState(sets: ["home": failure("home", .badSettings, message: "a mistake")])
        XCTAssertEqual(text(make(inputs).details(for: "failure-home", read: true)),
                       "The settings are right again. The next backup shows whether this is over. | Home | today 11:00")
        XCTAssertEqual(text(make(inputs).details(for: "failure-containers", read: true)), "This is no longer a problem. | Containers | yesterday 12:30")
    }

    /// Switched on again, and launchd doesn't have the job yet: that is a problem still, of another name.
    func testDetailsOfWhatFollowsSwitchedOffJobs() {
        var inputs = idle()
        inputs.jobs = jobs(home: (true, .enabled), containers: (false, .enabled))
        XCTAssertEqual(text(make(inputs).details(for: "switched-off", read: true)), "Containers isn't scheduled")
        XCTAssertEqual(text(make(inputs).details(for: "overdue-containers", read: true)), "Containers isn't scheduled")
        XCTAssertEqual(text(make(inputs).details(for: "overdue-home", read: true)), "This is no longer a problem. | Home | today 11:00")
    }

    /// The window's title says what it is about, and its first line what is the matter. So neither repeats the other.
    func testTheWindowsTitle() {
        let titles = [
            "failure-home": "Home Backup", "overdue-containers": "Containers Backup", "not-scheduled-home": "Home Backup", "apples-own-home": "Home Backup",
            "server-restore-test": "Server Checks", "settings": "Settings", "switched-off": "Background Activity",
            "silence": "Alert Silence", "notifications": "Notifications", "failure-old-set": "Backup",
        ]
        // It goes by what the window was opened with, also when that is over.
        for (id, title) in titles {
            XCTAssertEqual(make(idle()).windowTitle(for: id, read: true), title, id)
            XCTAssertEqual(make(idle()).windowTitle(for: id, read: false), "ResticBar", id)
        }
        XCTAssertEqual(make(idle()).windowTitle(for: nil, read: true), "ResticBar")
        // Wrong settings are shown whatever it was opened with.
        XCTAssertEqual(make(StatusInputs(settings: .wrong(["x"]))).windowTitle(for: "failure-home", read: true), "Settings")
    }

    /// A window without rows is as big as its text, and one that says that all is over has a sign of its own.
    func testWhichDetailsHaveRowsAndWhichAreOver() {
        var inputs = idle()
        inputs.alerts = AlertsState(sets: ["home": failure("home", .unreadable, unreadable: 2), "containers": failure("containers", .locked)])
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2)]
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.detail.hasRows }, [true, false])
        XCTAssertEqual(menu.applesOwnLines.first?.detail.hasRows, true)
        inputs.settings = .wrong(["a mistake"])
        XCTAssertEqual(make(inputs).problems.first?.detail.hasRows, true)

        XCTAssertTrue(make(idle()).details(for: "failure-home", read: true).isOver)
        XCTAssertFalse(make(idle()).details(for: "apples-own-home", read: true).isOver)
        XCTAssertFalse(menu.details(for: "failure-home", read: true).isOver)
        XCTAssertFalse(menu.details(for: "failure-home", read: false).isOver)
        var running = idle()
        running.liveRuns = [run("home", .running)]
        XCTAssertFalse(make(running).details(for: "overdue-home", read: true).isOver)
    }

    /// While a click waits for the first read, the window has no identifier yet.
    func testDetailsBeforeAnythingIsKnown() {
        XCTAssertEqual(MenuState.starting.details(for: nil, read: false), .reading)
        XCTAssertEqual(MenuState.starting.details(for: "failure-home", read: false), .reading)
    }

    /// A click on a notification: the set's failure, then its overdue backup, else what the notification was about.
    func testWhatAClickOnANotificationOpens() {
        var inputs = idle()
        XCTAssertEqual(make(inputs).detailID(set: "home", overdue: false), "failure-home")
        XCTAssertEqual(make(inputs).detailID(set: "home", overdue: true), "overdue-home")
        inputs.late = [overdue("home")]
        XCTAssertEqual(make(inputs).detailID(set: "home", overdue: false), "overdue-home")
        inputs.alerts = AlertsState(sets: ["home": failure("home", .locked)])
        XCTAssertEqual(make(inputs).detailID(set: "home", overdue: true), "failure-home")
        XCTAssertEqual(make(inputs).detailID(set: "containers", overdue: true), "overdue-containers")
    }

    // MARK: - the log's line, word for word

    /// The line of the log is searched for by its words, so it stays as it is whatever the menu looks like.
    func testTheLogsLineWordForWord() {
        var inputs = idle()
        inputs.settings = .ok(madeUpSettings(unscheduled: ["containers"]))
        inputs.jobs = jobs(home: (true, .enabled), containers: (false, .requiresApproval))
        inputs.alerts = AlertsState(sets: ["home": failure("home", .unreadable, unreadable: 2)])
        inputs.late = [overdue("home")]
        inputs.server = server([prune, restore], missing: ["full-read"], askFailed: "2026-01-06T11:56:00Z")
        inputs.lastResults = ["home": resultWithApplesOwn("home", 1)]
        inputs.notes = [MenuState.notificationsOffText]
        XCTAssertEqual(make(inputs).logLine, "menu: problem | Home: today 11:00 | Containers: yesterday 12:30 "
            + "| ! ResticBar's background activity is switched off in System Settings | ! Home: 2 files couldn't be read | ! Home: a backup is overdue "
            + "| ! Server: no check called full-read "
            + "| Containers has no schedule: nothing starts it by itself | Notifications are switched off for ResticBar "
            + "| Server: no answer from Healthchecks since yesterday 11:56 | Back Up Now | Pause for… 1")
    }

    func testTheErrorOfOpeningAtLoginIsCut() {
        XCTAssertEqual(MenuState.loginItemNote(error: "Operation not permitted"), "ResticBar couldn't be set to open at login: Operation not permitted")
        XCTAssertEqual(MenuState.loginItemNote(error: String(repeating: "x", count: 80)), "ResticBar couldn't be set to open at login: " + String(repeating: "x", count: 80))
        XCTAssertEqual(MenuState.loginItemNote(error: String(repeating: "x", count: 81)), "ResticBar couldn't be set to open at login: " + String(repeating: "x", count: 80) + "…")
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
        XCTAssertEqual(make(unreadable).restoreLine?.text, "A restore's record can't be read")
        XCTAssertEqual(make(unreadable).icon, make(idle()).icon)
    }

    func testARunningRestoreHasItsLineAndWhetherCancelAsks() {
        var inputs = idle()
        inputs.restore = RestoreStatus(running: "Restoring 120 of 214 files", cancelAsksFirst: true)
        XCTAssertEqual(make(inputs).restoreLine, .running("Restoring 120 of 214 files", cancelAsksFirst: true))
        XCTAssertEqual(make(inputs).restoreLine?.text, "Restoring 120 of 214 files")
        inputs.restore = RestoreStatus(running: "Starting the restore")
        XCTAssertEqual(make(inputs).restoreLine, .running("Starting the restore", cancelAsksFirst: false))
        // It comes before a record, which is there while a restore into a new folder runs, and before the last one's end.
        inputs.restore.last = "Restored 3 files to ~/Restored/x"
        inputs.unfinishedRestore = unfinished
        XCTAssertEqual(make(inputs).restoreLine, .running("Starting the restore", cancelAsksFirst: false))
        // Also with wrong settings: the restore runs all the same.
        inputs.settings = .wrong(["x"])
        XCTAssertEqual(make(inputs).restoreLine, .running("Starting the restore", cancelAsksFirst: false))
    }

    func testARestoreThatDidNotFinishHasItsLineUntilItIsFinishedOrLeft() {
        var inputs = idle()
        inputs.unfinishedRestore = unfinished
        XCTAssertEqual(make(inputs).restoreLine, .unfinished)
        XCTAssertEqual(make(inputs).restoreLine?.text, "A restore didn't finish")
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
        inputs.restore.running = "Starting the restore"
        XCTAssertEqual(make(inputs).restoreLine?.text, "Starting the restore")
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
        XCTAssertEqual(make(inputs).logLine, plain.replacingOccurrences(of: " | Back Up Now", with: " | A restore didn't finish | Back Up Now"))
    }
}
