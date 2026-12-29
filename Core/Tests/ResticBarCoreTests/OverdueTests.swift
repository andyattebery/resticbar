import XCTest
@testable import ResticBarCore

/// When a backup counts as overdue. The time, the zone and the time awake are passed in, so a case is a list of moments.
final class OverdueTests: XCTestCase {
    private typealias Entry = Settings.ScheduleEntry
    private let hourly = [Entry(minute: 0)]
    private let daily = [Entry(minute: 30, hour: 12)]
    private let chicago = TimeZone(identifier: "America/Chicago")!
    private let utc = TimeZone(identifier: "UTC")!
    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 3600

    private var watch = OverdueWatch()

    override func setUp() {
        watch = OverdueWatch()
    }

    /// Home at every full hour, Containers at 12:30, both jobs loaded.
    private func inputs(home: String? = nil, containers: String? = nil, live: [RunState] = []) -> StatusInputs {
        var settings = madeUpSettings()
        settings.sets[0].schedule = hourly
        settings.sets[1].schedule = daily
        var inputs = StatusInputs(settings: .ok(settings), liveRuns: live, jobs: [
            JobState(set: "home", fileExists: true, loaded: true, background: .enabled, written: at("2026-01-01T00:00:00Z")),
            JobState(set: "containers", fileExists: true, loaded: true, background: .enabled, written: at("2026-01-01T00:00:00Z")),
        ])
        if let home { inputs.lastResults["home"] = madeUpResult(outcome: .ok, ended: at(home)) }
        if let containers { inputs.lastResults["containers"] = madeUpResult(set: "containers", outcome: .ok, ended: at(containers)) }
        return inputs
    }

    private func run(_ set: String, _ phase: RunState.Phase = .running) -> RunState {
        RunState(set: set, started: at("2026-01-07T12:00:00Z"), phase: phase, since: at("2026-01-07T12:00:00Z"), progress: nil)
    }

    /// The sets that are overdue at that moment, after that many minutes awake in all.
    private func look(_ inputs: StatusInputs, _ time: String, awake: Double, zone: TimeZone? = nil) -> [String] {
        watch.look(inputs, now: at(time), timeZone: zone ?? utc, uptime: awake * minute).late.filter { $0.overdue }.map { $0.set }
    }

    // MARK: - the schedule

    func testTheFirstStartAfterATime() {
        let rows: [(String, [Entry], String, String?)] = [
            ("every hour", hourly, "2026-01-07T12:04:10Z", "2026-01-07T13:00:00Z"),
            ("every hour, on the hour itself", hourly, "2026-01-07T12:00:00Z", "2026-01-07T13:00:00Z"),
            ("every hour, over midnight", hourly, "2026-01-07T23:10:00Z", "2026-01-08T00:00:00Z"),
            ("daily, before it", daily, "2026-01-07T12:10:00Z", "2026-01-07T12:30:00Z"),
            ("daily, after it", daily, "2026-01-07T12:31:00Z", "2026-01-08T12:30:00Z"),
            // A missing minute means every minute.
            ("an hour alone", [Entry(hour: 12)], "2026-01-07T12:10:20Z", "2026-01-07T12:11:00Z"),
            ("an hour alone, the last minute", [Entry(hour: 12)], "2026-01-07T12:59:20Z", "2026-01-08T12:00:00Z"),
            ("no field at all", [Entry()], "2026-01-07T12:10:20Z", "2026-01-07T12:11:00Z"),
            // 7 January 2026 is a Wednesday. 0 and 7 are both Sunday.
            ("a weekday", [Entry(minute: 0, hour: 9, weekday: 5)], "2026-01-07T12:00:00Z", "2026-01-09T09:00:00Z"),
            ("Sunday as 0", [Entry(minute: 0, hour: 9, weekday: 0)], "2026-01-07T12:00:00Z", "2026-01-11T09:00:00Z"),
            ("Sunday as 7", [Entry(minute: 0, hour: 9, weekday: 7)], "2026-01-07T12:00:00Z", "2026-01-11T09:00:00Z"),
            ("a day of the month", [Entry(minute: 0, hour: 9, day: 5)], "2026-01-07T12:00:00Z", "2026-02-05T09:00:00Z"),
            // With both, either one counts.
            ("a day or a weekday", [Entry(minute: 0, hour: 9, day: 10, weekday: 1)], "2026-01-07T12:00:00Z", "2026-01-10T09:00:00Z"),
            ("a weekday or a day", [Entry(minute: 0, hour: 9, day: 30, weekday: 1)], "2026-01-07T12:00:00Z", "2026-01-12T09:00:00Z"),
            ("a month", [Entry(minute: 0, hour: 9, day: 1, month: 6)], "2026-01-07T12:00:00Z", "2026-06-01T09:00:00Z"),
            ("two entries", daily + [Entry(minute: 15, hour: 18)], "2026-01-07T12:31:00Z", "2026-01-07T18:15:00Z"),
            ("the 29th of February", [Entry(minute: 0, hour: 9, day: 29, month: 2)], "2026-01-07T12:00:00Z", "2028-02-29T09:00:00Z"),
            ("a day that never comes", [Entry(minute: 0, hour: 9, day: 30, month: 2)], "2026-01-07T12:00:00Z", nil),
            ("no schedule", [], "2026-01-07T12:00:00Z", nil),
        ]
        for (name, schedule, after, first) in rows {
            XCTAssertEqual(Overdue.firstStart(after: at(after), schedule: schedule, timeZone: utc), first.map(at), name)
        }
        // 12:30 in Chicago, in winter.
        XCTAssertEqual(Overdue.firstStart(after: at("2026-01-07T12:31:00Z"), schedule: daily, timeZone: chicago), at("2026-01-07T18:30:00Z"))
    }

    func testTheLongestGapInASchedule() {
        let day = 24 * hour
        let rows: [(String, [Entry], TimeInterval?)] = [
            ("every hour", hourly, hour),
            ("daily", daily, day),
            ("no field at all", [Entry()], minute),
            ("an hour alone", [Entry(hour: 12)], 23 * hour + minute),
            ("twice a day", daily + [Entry(minute: 30, hour: 18)], 18 * hour),
            ("weekly", [Entry(minute: 0, hour: 9, weekday: 1)], 7 * day),
            ("Monday to Friday", (1...5).map { Entry(minute: 0, hour: 9, weekday: $0) }, 3 * day),
            ("monthly", [Entry(minute: 0, hour: 9, day: 1)], 31 * day),
            ("the 31st", [Entry(minute: 0, hour: 9, day: 31)], 61 * day),
            ("yearly", [Entry(minute: 0, hour: 9, day: 1, month: 6)], 366 * day),
            ("the 29th of February", [Entry(minute: 0, hour: 9, day: 29, month: 2)], 1461 * day),
            ("a day that never comes", [Entry(minute: 0, hour: 9, day: 30, month: 2)], nil),
            ("no schedule", [], nil),
        ]
        for (name, schedule, gap) in rows {
            XCTAssertEqual(Overdue.longestGap(schedule), gap, name)
        }
    }

    // MARK: - overdue, and when not

    /// The backup ended at 12:04, the next start is 13:00 and the hour's gap is over at 13:04.
    func testAnHourWithoutABackup() throws {
        let since = inputs(home: "2026-01-07T12:04:00Z", containers: "2026-01-07T12:36:00Z")
        XCTAssertEqual(look(since, "2026-01-07T13:03:00Z", awake: 0), [])
        XCTAssertEqual(look(since, "2026-01-07T13:04:30Z", awake: 1.5), [])
        XCTAssertEqual(look(since, "2026-01-07T14:34:00Z", awake: 91), [])
        let found = watch.look(since, now: at("2026-01-07T14:34:30Z"), timeZone: utc, uptime: 91.5 * minute)
        XCTAssertEqual(found.late, [LateBackup(set: "home", lastEnded: at("2026-01-07T12:04:00Z"), lastOutcome: .ok, scheduled: at("2026-01-07T13:00:00Z"), overdue: true)])
        XCTAssertEqual(found.new, found.late)
        // It stays, and is new only once.
        let later = watch.look(since, now: at("2026-01-07T14:35:00Z"), timeZone: utc, uptime: 92 * minute)
        XCTAssertEqual(later.late, found.late)
        XCTAssertEqual(later.new, [])
        // The next finished run clears it, whatever its outcome, and a later gap is news again.
        var cancelled = since
        cancelled.lastResults["home"] = madeUpResult(outcome: .cancelled, ended: at("2026-01-07T14:40:00Z"))
        XCTAssertEqual(look(cancelled, "2026-01-07T14:40:30Z", awake: 97), [])
        XCTAssertEqual(look(cancelled, "2026-01-07T15:41:00Z", awake: 158), [])
        XCTAssertEqual(watch.look(cancelled, now: at("2026-01-07T17:11:00Z"), timeZone: utc, uptime: 248 * minute).new.map { $0.set }, ["home"])
    }

    /// Backups that come as they should, looked at every half minute through a whole day: never a word.
    func testANormalDay() {
        var time = at("2026-01-07T00:00:30Z")
        let end = at("2026-01-08T00:00:00Z")
        var awake: TimeInterval = 0
        var state = inputs(home: "2026-01-06T23:04:00Z", containers: "2026-01-06T12:36:00Z")
        while time < end {
            let parts = utcCalendar.dateComponents([.hour, .minute], from: time)
            if parts.minute == 4 { state.lastResults["home"] = madeUpResult(outcome: .ok, ended: time) }
            if parts.hour == 12, parts.minute == 36 { state.lastResults["containers"] = madeUpResult(set: "containers", outcome: .ok, ended: time) }
            let found = watch.look(state, now: time, timeZone: utc, uptime: awake)
            XCTAssertEqual(found.late.filter { $0.overdue }, [], "\(time)")
            time.addTimeInterval(30)
            awake += 30
        }
    }

    /// Awake for five minutes in every hour of the night: the clock alone would say hours, the time awake doesn't.
    func testANightWithShortWakes() {
        let state = inputs(home: "2026-01-07T23:04:00Z", containers: "2026-01-07T12:36:00Z")
        var awake = 0.0
        for hour in 0..<8 {
            for step in 0..<10 {
                let time = at("2026-01-08T0\(hour):20:00Z").addingTimeInterval(Double(step) * 30)
                let found = watch.look(state, now: time, timeZone: utc, uptime: awake * minute)
                XCTAssertEqual(found.late.filter { $0.overdue }, [], "\(time)")
                awake += 0.5
            }
        }
    }

    /// Asleep over 12:30. launchd makes the start up at the wake; and if it doesn't, 90 minutes awake are what it takes.
    func testWakingAt1245() {
        let state = inputs(home: "2026-01-08T12:04:00Z", containers: "2026-01-07T12:36:00Z")
        XCTAssertEqual(look(state, "2026-01-08T12:45:00Z", awake: 100), [])
        var running = state
        running.liveRuns = [run("containers")]
        running.lastResults["home"] = madeUpResult(outcome: .ok, ended: at("2026-01-08T13:04:00Z"))
        XCTAssertEqual(look(running, "2026-01-08T13:10:00Z", awake: 125), [])
        // Nothing started it.
        watch = OverdueWatch()
        var never = running
        never.liveRuns = []
        XCTAssertEqual(look(never, "2026-01-08T12:45:00Z", awake: 100), [])
        XCTAssertEqual(look(never, "2026-01-08T14:03:00Z", awake: 189), [])
        XCTAssertEqual(look(never, "2026-01-08T14:03:30Z", awake: 190.5), ["containers"])
    }

    /// A run that waits six hours for the repository's lock is a run, and its failure is its own line.
    func testASixHourWaitForALock() {
        var state = inputs(home: "2026-01-07T12:04:00Z", containers: "2026-01-07T12:36:00Z")
        state.liveRuns = [run("home")]
        for hour in 13..<19 {
            XCTAssertEqual(look(state, "2026-01-07T\(hour):30:00Z", awake: Double(hour) * 60), [])
        }
        state.liveRuns = []
        state.lastResults["home"] = madeUpResult(outcome: .locked, ended: at("2026-01-07T19:00:30Z"))
        XCTAssertEqual(look(state, "2026-01-07T19:01:00Z", awake: 1141), [])
        XCTAssertEqual(look(state, "2026-01-07T19:59:00Z", awake: 1199), [])
    }

    /// Containers waits for its turn while Home runs for hours.
    func testOneSetBehindTheOther() {
        var state = inputs(home: "2026-01-08T11:04:00Z", containers: "2026-01-07T12:36:00Z")
        state.liveRuns = [run("home"), run("containers", .waiting)]
        XCTAssertEqual(look(state, "2026-01-08T12:40:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-08T16:40:00Z", awake: 240), [])
    }

    /// A pause of days is no gap, and after its end the count begins anew.
    func testAPauseAndItsEnd() {
        var state = inputs(home: "2026-01-04T12:04:00Z", containers: "2026-01-04T12:36:00Z")
        state.pause = PauseState(started: at("2026-01-04T12:40:00Z"), ends: at("2026-01-07T12:40:00Z"))
        XCTAssertEqual(look(state, "2026-01-05T12:40:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T12:39:00Z", awake: 4000), [])
        state.pause?.ended = at("2026-01-07T12:40:00Z")
        XCTAssertEqual(look(state, "2026-01-07T12:41:00Z", awake: 4001), [])
        XCTAssertEqual(look(state, "2026-01-07T14:10:00Z", awake: 4090), [])
        XCTAssertEqual(look(state, "2026-01-07T14:11:00Z", awake: 4091), ["home", "containers"])
    }

    /// "Back Up Now" a while before 12:30, and one that is still going at 12:30, which launchd may count as that day's start.
    func testBackUpNowShortlyBeforeTheStart() {
        let before = inputs(home: "2026-01-07T12:11:00Z", containers: "2026-01-07T12:11:00Z")
        XCTAssertEqual(Overdue.due(schedule: daily, after: at("2026-01-07T12:11:00Z"), timeZone: utc)?.due, at("2026-01-08T12:11:00Z"))
        for quarter in 0..<94 {
            var state = before
            let time = at("2026-01-07T12:35:00Z").addingTimeInterval(Double(quarter) * 15 * minute)
            state.lastResults["home"] = madeUpResult(outcome: .ok, ended: time)
            XCTAssertEqual(watch.look(state, now: time, timeZone: utc, uptime: Double(quarter) * 15 * minute).late.filter { $0.overdue }, [], "\(time)")
        }
        // Begun at 12:29:50, ended at 12:30:40: the next one is tomorrow's.
        let over = Overdue.due(schedule: daily, after: at("2026-01-07T12:30:40Z"), timeZone: utc)
        XCTAssertEqual(over?.scheduled, at("2026-01-08T12:30:00Z"))
        XCTAssertEqual(over?.due, at("2026-01-08T12:30:40Z"))
        // The same for the hour: begun at 12:59:50 and ended at 13:00:40.
        XCTAssertEqual(Overdue.due(schedule: hourly, after: at("2026-01-07T13:00:40Z"), timeZone: utc)?.due, at("2026-01-07T14:00:40Z"))
    }

    /// The Mac was restarted during a run: its record is left over, nobody works on it, and the last result is the one before.
    func testARunThatWasKilled() {
        let state = inputs(home: "2026-01-07T11:04:00Z", containers: "2026-01-07T12:36:00Z")
        XCTAssertEqual(look(state, "2026-01-07T12:50:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T14:20:00Z", awake: 90), ["home"])
    }

    /// Every hourly run is cut off after four minutes, as by a helper that crashes. The next start records the one before
    /// as interrupted, just now: that is no end of a backup. It is said, and once, not at every new run.
    func testARunThatIsCutOffEveryTime() {
        var state = inputs(home: "2026-01-07T11:04:00Z", containers: "2026-01-07T12:36:00Z")
        var said: [String] = []
        for minutes in 0..<(8 * 60) {
            let time = at("2026-01-07T12:00:00Z").addingTimeInterval(Double(minutes) * minute)
            if minutes % 60 == 0 {
                state.liveRuns = [run("home")]
                if minutes > 0 {
                    state.lastResults["home"] = madeUpResult(outcome: .interrupted, ended: time, lastOk: at("2026-01-07T11:04:00Z"))
                }
            }
            if minutes % 60 == 4 { state.liveRuns = [] }
            let found = watch.look(state, now: time, timeZone: utc, uptime: Double(minutes) * minute)
            said += found.new.map { "\($0.set) \(minutes)" }
            // While a run is live it isn't said.
            if minutes % 60 < 4 { XCTAssertEqual(found.late.filter { $0.overdue }, [], "\(minutes)") }
        }
        // Due at 12:04, and 90 minutes on.
        XCTAssertEqual(said, ["home 94"])
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T19:59:00Z"), timeZone: utc, uptime: 479 * minute).late.first?.lastEnded, at("2026-01-07T11:04:00Z"))
        // A run that ends clears it, and the next gap is news again.
        state.lastResults["home"] = madeUpResult(outcome: .ok, ended: at("2026-01-07T20:04:00Z"))
        XCTAssertEqual(look(state, "2026-01-07T20:05:00Z", awake: 485), [])
        XCTAssertEqual(look(state, "2026-01-07T21:05:00Z", awake: 545), [])
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T22:35:00Z"), timeZone: utc, uptime: 635 * minute).new.map { $0.set }, ["home"])
    }

    /// The first backup ever, cut off each time: it counts from the day its job was written.
    func testAFirstBackupThatIsCutOff() {
        var state = inputs(home: "2026-01-07T12:01:00Z", containers: "2026-01-07T12:36:00Z")
        state.jobs[0].written = at("2026-01-07T10:20:00Z")
        state.lastResults["home"] = madeUpResult(outcome: .interrupted, ended: at("2026-01-07T12:01:00Z"))
        XCTAssertEqual(look(state, "2026-01-07T12:05:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T13:35:00Z", awake: 90), ["home"])
        XCTAssertNil(watch.look(state, now: at("2026-01-07T13:36:00Z"), timeZone: utc, uptime: 91 * minute).late.first?.lastEnded)
    }

    /// A schedule that is new or was changed: what came before it was no start of it.
    func testAScheduleCountsFromWhenItsJobWasWritten() {
        // Containers was weekly until Friday 14:00, and is daily at 12:30 since.
        var state = inputs(home: "2026-01-09T15:04:00Z", containers: "2026-01-04T12:36:00Z")
        state.jobs[1].written = at("2026-01-09T14:00:00Z")
        XCTAssertEqual(watch.look(state, now: at("2026-01-09T14:01:00Z"), timeZone: utc, uptime: 0).late, [])
        XCTAssertEqual(look(state, "2026-01-09T15:32:00Z", awake: 91), [])
        // Its first start is Saturday 12:30, and a day after the change is waited for.
        XCTAssertEqual(watch.look(state, now: at("2026-01-10T13:59:00Z"), timeZone: utc, uptime: 1000 * minute).late.filter { $0.set == "containers" }, [])
        let late = watch.look(state, now: at("2026-01-10T14:01:00Z"), timeZone: utc, uptime: 1002 * minute).late.filter { $0.set == "containers" }
        XCTAssertEqual(late, [LateBackup(set: "containers", lastEnded: at("2026-01-04T12:36:00Z"), lastOutcome: .ok, scheduled: at("2026-01-10T12:30:00Z"), overdue: false)])
        // A job that was written before the last run changes nothing.
        state.jobs[1].written = at("2026-01-01T00:00:00Z")
        XCTAssertEqual(watch.look(state, now: at("2026-01-10T14:02:00Z"), timeZone: utc, uptime: 1003 * minute).late.last?.scheduled, at("2026-01-05T12:30:00Z"))
    }

    /// Late is known at once, also where it isn't said: just after the app was opened, during a pause, while a run is live.
    func testABackupThatIsLateAndNotYetSaid() {
        var state = inputs(home: "2026-01-07T14:04:00Z", containers: "2026-01-02T12:36:00Z")
        let containers = LateBackup(set: "containers", lastEnded: at("2026-01-02T12:36:00Z"), lastOutcome: .ok, scheduled: at("2026-01-03T12:30:00Z"), overdue: false)
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T14:10:00Z"), timeZone: utc, uptime: 0).late, [containers])
        state.pause = PauseState(started: at("2026-01-03T12:00:00Z"), ends: at("2026-01-09T12:00:00Z"))
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T16:00:00Z"), timeZone: utc, uptime: 110 * minute).late, [containers,
            LateBackup(set: "home", lastEnded: at("2026-01-07T14:04:00Z"), lastOutcome: .ok, scheduled: at("2026-01-07T15:00:00Z"), overdue: false)].reversed())
        state.pause = nil
        state.liveRuns = [run("containers")]
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T16:01:00Z"), timeZone: utc, uptime: 111 * minute).late.last, containers)
    }

    /// The count begins when the app does, however long ago the backup was due.
    func testTheAppWasJustOpened() {
        let state = inputs(home: "2026-01-02T11:04:00Z", containers: "2026-01-02T12:36:00Z")
        XCTAssertEqual(look(state, "2026-01-07T12:00:00Z", awake: 9000), [])
        XCTAssertEqual(look(state, "2026-01-07T13:29:00Z", awake: 9089), [])
        XCTAssertEqual(look(state, "2026-01-07T13:30:00Z", awake: 9090), ["home", "containers"])
    }

    /// On 8 March 2026 Chicago's clocks go from 2:00 to 3:00, on 1 November from 2:00 back to 1:00.
    func testBothChangesOfDaylightSavingTime() {
        func due(_ schedule: [Entry], _ ended: String) -> (scheduled: Date, due: Date)? {
            Overdue.due(schedule: schedule, after: at(ended), timeZone: chicago)
        }
        // Daily at 12:30. In spring the next start is 23 hours on, and the day's gap is waited for.
        XCTAssertEqual(due(daily, "2026-03-07T18:31:00Z")?.scheduled, at("2026-03-08T17:30:00Z"))
        XCTAssertEqual(due(daily, "2026-03-07T18:31:00Z")?.due, at("2026-03-08T18:31:00Z"))
        // In autumn it is 25 hours on, and that is what counts.
        XCTAssertEqual(due(daily, "2026-10-31T17:31:00Z")?.scheduled, at("2026-11-01T18:30:00Z"))
        XCTAssertEqual(due(daily, "2026-10-31T17:31:00Z")?.due, at("2026-11-01T18:30:00Z"))
        // Every hour: 1:04 before the change in spring is followed by 3:00, and in autumn by 1:00 once more.
        XCTAssertEqual(due(hourly, "2026-03-08T07:04:00Z")?.scheduled, at("2026-03-08T08:00:00Z"))
        XCTAssertEqual(due(hourly, "2026-11-01T06:04:00Z")?.scheduled, at("2026-11-01T07:00:00Z"))
        // A start at 2:30 doesn't exist on the day in spring, and 1:30 comes twice in autumn.
        XCTAssertEqual(due([Entry(minute: 30, hour: 2)], "2026-03-07T08:31:00Z")?.scheduled, at("2026-03-09T07:30:00Z"))
        XCTAssertEqual(due([Entry(minute: 30, hour: 1)], "2026-11-01T06:31:00Z")?.due, at("2026-11-02T06:31:00Z"))
    }

    /// Overdue by a clock that was wrong: set back, the due time is ahead again, and the count is dropped.
    func testAClockThatWasSetBack() {
        let state = inputs(home: "2026-01-07T12:04:00Z", containers: "2026-01-07T12:36:00Z")
        XCTAssertEqual(look(state, "2026-01-07T20:00:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T21:30:00Z", awake: 90), ["home"])
        XCTAssertEqual(look(state, "2026-01-07T12:10:00Z", awake: 91), [])
        XCTAssertEqual(look(state, "2026-01-07T13:05:00Z", awake: 146), [])
        XCTAssertEqual(look(state, "2026-01-07T14:34:00Z", awake: 235), [])
        XCTAssertEqual(look(state, "2026-01-07T14:35:00Z", awake: 236), ["home"])
    }

    /// Two hours west. launchd may go on by the old zone, or by the new one: neither is late.
    func testAFlightTwoHoursWest() {
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        // Ended at 12:36 in Chicago, which is 10:36 in Los Angeles. By the new zone 12:30 is still ahead that day.
        let due = Overdue.due(schedule: daily, after: at("2026-01-07T18:36:00Z"), timeZone: losAngeles)
        XCTAssertEqual(due?.scheduled, at("2026-01-07T20:30:00Z"))
        XCTAssertEqual(due?.due, at("2026-01-08T18:36:00Z"))
        // By the old zone launchd starts it at 10:30 the next day, inside the 90 minutes and before.
        let state = inputs(containers: "2026-01-07T18:36:00Z")
        var home = state
        for quarter in 0..<96 {
            let time = at("2026-01-07T18:40:00Z").addingTimeInterval(Double(quarter) * 15 * minute)
            home.lastResults["home"] = madeUpResult(outcome: .ok, ended: time)
            XCTAssertEqual(watch.look(home, now: time, timeZone: losAngeles, uptime: Double(quarter) * 15 * minute).late.filter { $0.overdue }, [], "\(time)")
        }
    }

    /// Further west than the 90 minutes reach. launchd follows the new zone, so the backup comes at 12:30 there, hours after
    /// a day has passed. The app was open during the flight, and the Mac is awake from 6:00 on the next day.
    func testAFlightAcrossMoreZones() {
        for (from, to) in [("America/Chicago", "America/Los_Angeles"), ("America/New_York", "America/Los_Angeles"), ("Europe/London", "America/Chicago")] {
            watch = OverdueWatch()
            let old = TimeZone(identifier: from)!, new = TimeZone(identifier: to)!
            func local(_ day: Int, _ hour: Double, _ zone: TimeZone) -> Date {
                at("2026-01-0\(day)T00:00:00Z").addingTimeInterval(hour * 3600 - Double(zone.secondsFromGMT(for: at("2026-01-07T12:00:00Z"))))
            }
            var state = inputs()
            state.lastResults["containers"] = madeUpResult(set: "containers", outcome: .ok, ended: local(7, 12.6, old))
            func look(_ time: Date, _ zone: TimeZone, _ awake: Double) -> [LateBackup] {
                state.lastResults["home"] = madeUpResult(outcome: .ok, ended: time)
                return watch.look(state, now: time, timeZone: zone, uptime: awake * 3600).late.filter { $0.overdue }
            }
            XCTAssertEqual(look(local(7, 13, old), old, 0), [])
            for step in 0...26 { XCTAssertEqual(look(local(8, 6 + Double(step) / 4, new), new, 1 + Double(step) / 4), [], "\(from) \(to) \(step)") }
            // It didn't come at 12:30: that is said, 90 minutes later.
            XCTAssertEqual(look(local(8, 14.25, new), new, 9.25).map { $0.set }, ["containers"], "\(from) \(to)")
        }
    }

    /// Wrong settings at 12:30, and right ones at 14:00: that day's backup is still missing.
    func testARunThatFoundWrongSettingsIsNoEndOfABackup() {
        var state = inputs(home: "2026-01-07T14:04:00Z")
        state.lastResults["containers"] = madeUpResult(set: "containers", outcome: .badSettings, ended: at("2026-01-07T12:30:01Z"), lastOk: at("2026-01-06T12:36:00Z"))
        XCTAssertEqual(look(state, "2026-01-07T14:05:00Z", awake: 0), [])
        state.lastResults["home"] = madeUpResult(outcome: .ok, ended: at("2026-01-07T15:04:00Z"))
        XCTAssertEqual(look(state, "2026-01-07T15:35:00Z", awake: 90), ["containers"])
    }

    // MARK: - what isn't counted

    func testWhereTheMenuAlreadySaysWhyNothingStarts() {
        let late = inputs(home: "2026-01-07T06:04:00Z", containers: "2026-01-07T12:36:00Z")
        let changes: [(String, (inout StatusInputs) -> Void)] = [
            ("not loaded", { $0.jobs[0].loaded = false }), ("no file", { $0.jobs[0].fileExists = false }),
            ("switched off", { $0.jobs[0].background = .requiresApproval }), ("no job on record", { $0.jobs = [] }),
            ("wrong settings", { $0.settings = .wrong(["x"]) }),
        ]
        for (name, change) in changes {
            watch = OverdueWatch()
            XCTAssertEqual(look(late, "2026-01-07T12:40:00Z", awake: 0), [], name)
            XCTAssertEqual(look(late, "2026-01-07T14:10:00Z", awake: 90), ["home"], name)
            var other = late
            change(&other)
            XCTAssertEqual(look(other, "2026-01-07T14:11:00Z", awake: 91), [], name)
            // Put right again: the count begins anew.
            XCTAssertEqual(look(late, "2026-01-07T14:12:00Z", awake: 92), [], name)
            XCTAssertEqual(look(late, "2026-01-07T15:41:00Z", awake: 181), [], name)
            XCTAssertEqual(look(late, "2026-01-07T15:42:00Z", awake: 182), ["home"], name)
        }
    }

    /// What was worked out for a set is worked out again when its schedule or the Mac's time zone changes.
    func testAnotherScheduleAndAnotherZoneCountAtOnce() {
        let ended = "2026-01-07T12:36:00Z"
        var state = inputs(home: "2026-01-07T14:04:00Z", containers: ended)
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T14:10:00Z"), timeZone: utc, uptime: 0).late, [])
        guard case .ok(var settings) = state.settings else { return XCTFail("the settings are right") }
        settings.sets[1].schedule = hourly
        state.settings = .ok(settings)
        state.lastResults["home"] = madeUpResult(outcome: .ok, ended: at("2026-01-07T15:40:00Z"))
        XCTAssertEqual(look(state, "2026-01-07T14:10:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T15:41:00Z", awake: 91), ["containers"])
        // 12:30 in Tokyo is 03:30 UTC: the next start by the new zone.
        settings.sets[1].schedule = daily
        state.settings = .ok(settings)
        state.lastResults["containers"] = madeUpResult(set: "containers", outcome: .ok, ended: at("2026-01-05T12:36:00Z"))
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T15:42:00Z"), timeZone: utc, uptime: 92 * minute).late.first?.scheduled,
                       at("2026-01-06T12:30:00Z"))
        XCTAssertEqual(watch.look(state, now: at("2026-01-07T15:43:00Z"), timeZone: tokyo, uptime: 190 * minute).late.first?.scheduled,
                       at("2026-01-06T03:30:00Z"))
    }

    func testASetWithoutAScheduleIsNeverDue() {
        var state = inputs(home: "2026-01-01T06:04:00Z", containers: "2026-01-07T12:36:00Z")
        guard case .ok(var settings) = state.settings else { return XCTFail("the settings are right") }
        settings.sets[0].schedule = []
        state.settings = .ok(settings)
        XCTAssertEqual(look(state, "2026-01-07T12:40:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T16:40:00Z", awake: 240), [])
    }

    /// A set that has never run counts from the day its job was written.
    func testASetThatHasNeverRun() {
        var state = inputs(containers: "2026-01-07T12:36:00Z")
        state.jobs[0].written = at("2026-01-07T11:20:00Z")
        XCTAssertEqual(look(state, "2026-01-07T12:19:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T12:21:00Z", awake: 2), [])
        let found = watch.look(state, now: at("2026-01-07T13:51:00Z"), timeZone: utc, uptime: 92 * minute).late
        XCTAssertEqual(found, [LateBackup(set: "home", lastEnded: nil, scheduled: at("2026-01-07T12:00:00Z"), overdue: true)])
        // Without the file's date nothing is known.
        watch = OverdueWatch()
        state.jobs[0].written = nil
        XCTAssertEqual(look(state, "2026-01-07T12:21:00Z", awake: 0), [])
        XCTAssertEqual(look(state, "2026-01-07T16:21:00Z", awake: 240), [])
    }
}
