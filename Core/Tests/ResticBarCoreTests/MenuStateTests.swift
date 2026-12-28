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

    func testAGoodBackupTheRepositoryWasNotAskedAboutIsMarked() {
        var inputs = idle()
        inputs.repository = RepositoryState(asked: at("2026-01-07T10:00:00Z"), askFailed: at("2026-01-07T11:05:00Z"),
                                            sets: ["home": RepositoryState.SetState(time: at("2026-01-07T09:00:00Z"), snapshotId: "a"),
                                                   "containers": containers])
        inputs.lastResults = ["home": madeUpResult(outcome: .ok, lastOk: at("2026-01-07T11:04:00Z")),
                              "containers": madeUpResult(set: "containers", outcome: .ok, lastOk: at("2026-01-06T12:31:00Z"))]
        // Home's good run is newer than the last answer. Containers' is older: the repository's time stands.
        XCTAssertEqual(make(inputs).setLines.map { $0.text },
                       ["Home: today 11:04 (this Mac's record)", "Containers: yesterday 12:30"])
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
        XCTAssertEqual(make(inputs).setLines.map { $0.text }, ["Home: today 11:04 (this Mac's record)", "Containers: no backup yet"])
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
        XCTAssertEqual(menu.problems.map { $0.text }, ["The settings file is wrong"])
        XCTAssertEqual(menu.problems[0].kind, .settings)
        XCTAssertEqual(menu.problems[0].detail.text, "first mistake\nsecond mistake")
        XCTAssertEqual(menu.action, .backUpNow(enabled: false))
        XCTAssertEqual(menu.logLine, "menu: problem | ! The settings file is wrong | Back Up Now (can't be clicked)")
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
        ]
        for (outcome, unreadable, text) in rows {
            var inputs = idle()
            inputs.alerts = AlertsState(sets: ["home": failure("home", outcome, unreadable: unreadable)])
            let menu = make(inputs)
            XCTAssertEqual(menu.problems.map { $0.text }, [text])
            XCTAssertEqual(menu.problems[0].kind, .failure)
            XCTAssertEqual(menu.icon, .problem)
            XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        }
    }

    func testAFailuresDetail() {
        var inputs = idle()
        var unreadable = failure("home", .unreadable, message: "Warning: at least one source file could not be read", unreadable: 2)
        unreadable.result.unreadable.count = 700
        inputs.alerts = AlertsState(sets: ["home": unreadable, "containers": failure("containers", .locked)])
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.id }, ["failure-home", "failure-containers"])
        let detail = menu.problems[0].detail
        XCTAssertEqual(detail.title, "Home: 700 files couldn't be read")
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

    func testEveryCheckPassed() throws {
        var inputs = idle()
        inputs.server = server([prune, restore, fullRead])
        let menu = make(inputs)
        let line = try XCTUnwrap(menu.serverLine)
        XCTAssertEqual(line.text, "Server: checks passed, today 08:34")
        XCTAssertEqual(line.detail.text, """
            nightly-prune: passed, last report today 08:34
            restore-test: passed, last report Sunday 09:00
            full-read: passed, last report 1 Dec 2025 03:00
            Healthchecks answered today 11:55.
            """)
        XCTAssertNil(line.detail.lastTried)
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.logLine, "menu: idle | Home: today 11:00 | Containers: yesterday 12:30 | Server: checks passed, today 08:34 | Back Up Now | Pause for… 1")
    }

    func testACheckThatIsDownIsAProblem() throws {
        var inputs = idle()
        var down = restore
        down.status = .down
        inputs.server = server([prune, down, fullRead])
        let menu = make(inputs)
        XCTAssertEqual(menu.icon, .problem)
        let problem = try XCTUnwrap(menu.problems.first)
        XCTAssertEqual(menu.problems.count, 1)
        XCTAssertEqual(problem.kind, .server)
        XCTAssertEqual(problem.text, "Server: restore-test is down")
        XCTAssertEqual(problem.detail.text, "Healthchecks calls this check down: its job reported a failure, or its report is overdue. Its last report was Sunday 09:00.")
        XCTAssertEqual(menu.serverLine?.text, "Server: 2 of 3 checks passed, today 08:34")
        XCTAssertTrue(menu.serverLine?.detail.text.contains("restore-test: down, last report Sunday 09:00") ?? false)
    }

    func testACheckTheSettingsNameAndHealthchecksDoesNotListIsAProblem() {
        var inputs = idle()
        inputs.server = server([prune], missing: ["restore-test"])
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Server: no check called restore-test"])
        XCTAssertEqual(menu.serverLine?.text, "Server: 1 of 2 checks passed, today 08:34")
        XCTAssertTrue(menu.serverLine?.detail.text.contains("\nrestore-test: Healthchecks lists no check of this name\n") ?? false)
    }

    func testLateNewAndPausedChecksAreSaidAndAreNoProblems() {
        var inputs = idle()
        inputs.server = server([ServerCheck(name: "nightly-prune", status: .grace, started: true, lastPing: at("2026-01-06T08:34:00Z")),
                                ServerCheck(name: "restore-test", status: .new),
                                ServerCheck(name: "full-read", status: .paused, lastPing: at("2025-12-01T03:00:00Z")),
                                ServerCheck(name: "another", status: .unknown)])
        let menu = make(inputs)
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertEqual(menu.icon, .idle)
        // None passed, so the line has no time.
        XCTAssertEqual(menu.serverLine?.text, "Server: 0 of 4 checks passed")
        XCTAssertEqual(menu.serverLine?.detail.text, """
            nightly-prune: late, last report yesterday 08:34, running now
            restore-test: no report yet
            full-read: paused, last report 1 Dec 2025 03:00
            another: unknown
            Healthchecks answered today 11:55.
            """)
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
        inputs.server = server([prune, down], askFailed: "2026-01-07T11:56:00Z")
        let menu = make(inputs, locale: twelve)
        XCTAssertEqual(plain(menu.headline), "Paused until tomorrow 12:00 PM")
        XCTAssertEqual(menu.setLines.map { plain($0.text) }, ["Home: today 11:00 AM", "Containers: yesterday 12:30 PM"])
        XCTAssertEqual(plain(menu.serverLine?.text), "Server: 1 of 2 checks passed, today 8:34 AM")
        XCTAssertEqual(menu.notes.map { plain($0) }, ["Server: no answer from Healthchecks since today 11:56 AM"])
        XCTAssertTrue(plain(menu.serverLine?.detail.text)?.contains("last report today 8:34 AM") ?? false)
        XCTAssertTrue(plain(menu.serverLine?.detail.text)?.contains("Healthchecks answered today 11:55 AM.") ?? false)
        XCTAssertTrue(plain(menu.problems.first?.detail.text)?.contains("Its last report was Sunday 9:00 AM.") ?? false)
        // This Mac's own record of a good backup, and when a run with Apple's own files ended.
        var own = idle()
        own.repository = RepositoryState(asked: at("2026-01-07T10:00:00Z"), askFailed: at("2026-01-07T11:05:00Z"), sets: ["home": home])
        var good = madeUpResult(set: "home", outcome: .ok, ended: at("2026-01-07T11:30:00Z"), lastOk: at("2026-01-07T11:30:00Z"))
        good.applesOwn = LastResult.Unreadable(count: 1, items: [])
        own.lastResults = ["home": good]
        XCTAssertEqual(plain(make(own, locale: twelve).setLines.first?.text), "Home: today 11:30 AM (this Mac's record)")
        XCTAssertTrue(plain(make(own, locale: twelve).applesOwnLines.first?.detail.text)?.contains("which ended today 11:30 AM.") ?? false)
        // The same inputs with hours to 23.
        XCTAssertEqual(make(inputs).headline, "Paused until tomorrow 12:00")
        XCTAssertEqual(make(inputs).serverLine?.text, "Server: 1 of 2 checks passed, today 08:34")
    }

    func testBeforeTheFirstAnswerThereIsNoLineAndAFailedAskingIsAPlainLine() {
        var inputs = idle()
        XCTAssertNil(make(inputs).serverLine)
        // The first asking failed: nothing is known, and the plain line says since when.
        inputs.server = server([], asked: nil, askFailed: "2026-01-07T11:40:00Z")
        XCTAssertNil(make(inputs).serverLine)
        XCTAssertEqual(make(inputs).notes, ["Server: no answer from Healthchecks since today 11:40"])
        XCTAssertEqual(make(inputs).icon, .idle)
        // A later asking failed: the last answer stays, with its problems.
        var down = restore
        down.status = .down
        inputs.server = server([prune, down], askFailed: "2026-01-07T11:56:00Z")
        let menu = make(inputs)
        XCTAssertEqual(menu.serverLine?.text, "Server: 1 of 2 checks passed, today 08:34")
        XCTAssertEqual(menu.problems.map { $0.text }, ["Server: restore-test is down"])
        XCTAssertEqual(menu.notes, ["Server: no answer from Healthchecks since today 11:56"])
    }

    func testWithWrongSettingsTheServersSideIsNotShown() {
        var inputs = StatusInputs(settings: .wrong(["x"]))
        var down = restore
        down.status = .down
        inputs.server = server([down], missing: ["full-read"], askFailed: "2026-01-07T11:56:00Z")
        let menu = make(inputs)
        XCTAssertNil(menu.serverLine)
        XCTAssertEqual(menu.problems.map { $0.kind }, [.settings])
        XCTAssertTrue(menu.notes.isEmpty)
    }

    // MARK: - the phone

    func testAMessageThatWaitsForThePhoneIsAPlainLineOnlyWithPushoverInTheSettings() {
        let waiting = OwnerMessage(number: 3, time: at("2026-01-07T11:00:00Z"), set: "home", kind: .failure, title: "t", text: "x")
        var inputs = idle()
        inputs.alerts = AlertsState(unsent: [waiting])
        inputs.notes = ["Notifications are switched off for ResticBar"]
        XCTAssertEqual(make(inputs).notes, ["Notifications are switched off for ResticBar"])

        var settings = madeUpSettings()
        settings.pushover = Settings.Pushover(tokenFile: "/s/t", userKeyFile: "/s/u")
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

    func testApplesOwnFilesAreAPlainLineOfTheirOwnAndNoProblem() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2), "containers": resultWithApplesOwn("containers", 1)]
        let menu = make(inputs)
        XCTAssertEqual(menu.applesOwnLines.map { $0.text },
                       ["Home: 2 of Apple's own files weren't backed up", "Containers: 1 of Apple's own files wasn't backed up"])
        XCTAssertEqual(menu.applesOwnLines.map { $0.id }, ["apples-own-home", "apples-own-containers"])
        XCTAssertEqual(menu.icon, .idle)
        XCTAssertTrue(menu.problems.isEmpty)
        XCTAssertTrue(menu.notes.isEmpty)
        XCTAssertEqual(menu.action, .backUpNow(enabled: true))
        // A run without such files has no line.
        inputs.lastResults = ["home": madeUpResult(set: "home", outcome: .ok)]
        XCTAssertTrue(make(inputs).applesOwnLines.isEmpty)
        XCTAssertTrue(make(idle()).applesOwnLines.isEmpty)
    }

    func testTheLineForApplesOwnFilesHasTheWholeOfItBehindIt() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 700, kept: 2)]
        let detail = make(inputs).applesOwnLines[0].detail
        XCTAssertEqual(detail.title, "Home: 700 of Apple's own files weren't backed up")
        XCTAssertNil(detail.since)
        XCTAssertNil(detail.lastTried)
        XCTAssertEqual(detail.text, ProblemText.applesOwnDetail(ended: "today 11:00"))
        XCTAssertEqual(detail.unreadable.map { $0.protectionClass }, [6, 6])
        XCTAssertEqual(detail.more, 698)
    }

    func testTheLineForApplesOwnFilesStandsAfterTheServersInTheLog() {
        var inputs = idle()
        inputs.lastResults = ["home": resultWithApplesOwn("home", 2)]
        inputs.server = server([prune, restore])
        inputs.notes = ["Notifications are switched off for ResticBar"]
        XCTAssertEqual(make(inputs).logLine, "menu: idle | Home: today 11:00 | Containers: yesterday 12:30 | Server: checks passed, today 08:34 "
                       + "| Home: 2 of Apple's own files weren't backed up | Notifications are switched off for ResticBar | Back Up Now | Pause for… 1")
    }

    /// A failure's line counts its own files alone, and the line for Apple's own stands beside it.
    func testAFailureAndApplesOwnFilesInTheSameRunAreTwoLines() {
        var inputs = idle()
        var failed = failure("home", .unreadable, unreadable: 1)
        failed.result.applesOwn = resultWithApplesOwn("home", 2).applesOwn
        inputs.alerts = AlertsState(sets: ["home": failed])
        inputs.lastResults = ["home": failed.result]
        let menu = make(inputs)
        XCTAssertEqual(menu.problems.map { $0.text }, ["Home: 1 file couldn't be read"])
        XCTAssertEqual(menu.problems[0].detail.unreadable.count, 1)
        XCTAssertEqual(menu.applesOwnLines.map { $0.text }, ["Home: 2 of Apple's own files weren't backed up"])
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

    /// What the window behind the silence's line says about trying again: also true for a set without a schedule,
    /// and after a request whose answer never came.
    func testTheSilencesDetailSaysHowItIsTriedAgain() {
        var inputs = idle()
        inputs.pause = pause(silence: false, trouble: true)
        let detail = make(inputs).problems.first { $0.kind == .silence }?.detail
        XCTAssertTrue(detail?.text.hasSuffix("\nResticBar tries again every 30 seconds while it runs, and whenever a backup is started. "
            + "After a request that got no answer, it first asks for two minutes whether the silence was made after all.") ?? false)
    }
}
