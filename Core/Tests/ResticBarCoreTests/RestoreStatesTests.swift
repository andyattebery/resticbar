import XCTest
@testable import ResticBarCore

/// The one restore of the window: which of its states it is in (`RestoreState.of`), and everything the window shows in each
/// (`RestoreState.screen`), against SPEC's table "What the window shows in each state". A screen is always compared whole,
/// with a value that is written out here: so nothing of it can change without a test that says so.
final class RestoreStatesTests: XCTestCase {
    private let place = "/data/alex/Restored/2026-12-26 14-00 Home"
    private let start = at("2026-12-28T08:31:00Z")
    private let calendar = WindowTest.calendar, locale = WindowTest.locale
    private let running = "A restore is running", unfinishedFirst = "A restore didn't finish: finish or leave it first"

    // MARK: - what a restore is made of

    private func activity() -> RestoreActivity { RestoreActivity(name: "notes", place: place, home: WindowTest.home) }

    private func line(_ type: HelperLine.Kind, _ change: (inout HelperLine) -> Void = { _ in }) -> HelperLine {
        var line = HelperLine(type)
        change(&line)
        return line
    }

    private func result(_ result: HelperLine.Result, _ name: String) -> HelperLine {
        var line = HelperLine(.result, path: place + "/notes/" + name, why: result == .failed ? "no space left" : nil)
        line.result = result
        return line
    }

    private func end(restored: Int = 0, failed: Int = 0, unfinished: Int = 0, leftAlone: Int = 0) -> HelperLine {
        line(.end) { $0.restored = restored; $0.failed = failed; $0.unfinished = unfinished; $0.leftAlone = leftAlone; $0.replaced = 0 }
    }

    /// A restore that is over, from the helper's lines and how the helper ended.
    private func over(_ lines: [HelperLine], _ answer: HelperAnswer) -> RestoreActivity {
        var one = activity()
        lines.forEach { one.take($0, now: start) }
        one.ended(answer)
        return one
    }

    private func phase(_ phase: HelperLine.Phase) -> HelperLine { line(.phase) { $0.phase = phase } }

    private var record: RestoreRecord {
        RestoreRecord(backup: "0123abcd", items: [WindowTest.home + "/Projects/notes"], place: place, started: start, files: 214, bytes: 38_000_000, device: 1, inode: 2)
    }

    private var good: RestoreActivity { over([result(.restored, "a.txt"), end(restored: 214)], .done) }
    private var alone: RestoreActivity { over([result(.leftAlone, "a.txt"), end(restored: 2, leftAlone: 1)], .done) }
    /// Stopped while files were written.
    private var half: RestoreActivity { over([phase(.restoring), result(.unfinished, "a.txt"), end(unfinished: 214)], .stopped) }
    private var failed: RestoreActivity { over([result(.failed, "a.txt"), end(restored: 213, failed: 1)], .failed("Fatal: There were 1 errors")) }
    /// An error that names no file.
    private var errored: RestoreActivity { over([result(.restored, "a.txt"), end(restored: 214)], .failed("Fatal: There were 1 errors")) }
    /// The background program ended while it wrote.
    private var killed: RestoreActivity { over([phase(.restoring)], .failed("resticbar-helper was ended by signal 9")) }
    private let whyNot = "already exists"
    private var refused: RestoreActivity { over([], .refused(whyNot)) }

    private func state(_ activity: RestoreActivity?, record: RestoreRecord? = nil, refused: String? = nil) -> RestoreState {
        RestoreState.of(activity: activity, record: record, refused: refused)
    }

    private func screen(_ state: RestoreState, at time: Date? = nil) -> RestoreScreen {
        state.screen(home: WindowTest.home, from: "Home, Dec 26", now: time ?? start, calendar: calendar, locale: locale)
    }

    // MARK: - what the window shows, written out

    private func fact(_ label: String, _ value: String) -> BackupSidebar.Fact { BackupSidebar.Fact(label: label, value: value) }

    /// The page's values of a restore that this start of the app ran.
    private func ranFacts(_ status: String, _ more: BackupSidebar.Fact...) -> [BackupSidebar.Fact] {
        [fact("Status", status), fact("To", "~/Restored/2026-12-26 14-00 Home"), fact("From", "Home, Dec 26")] + more
    }

    private func recordFacts(_ status: String, counts: String? = nil, _ more: BackupSidebar.Fact...) -> [BackupSidebar.Fact] {
        [fact("Status", status), fact("Files", counts ?? "214"), fact("Size", TimeText.size(38_000_000)), fact("To", "~/Restored/2026-12-26 14-00 Home"),
         fact("From", "Home, Dec 26"), fact("Started", TimeText.full(start, calendar: calendar, locale: locale))] + more
    }

    private func row(_ id: Int, _ name: String, reason: String = "Restored") -> RestoreReport.Row {
        RestoreReport.Row(id: id, name: name, folder: "~/Restored/2026-12-26 14-00 Home/notes", reason: reason, path: place + "/notes/" + name)
    }

    private func report(_ groups: RestoreReport.Group...) -> RestoreScreen.Body { .report(RestoreReport(groups: groups)) }

    private var selected: RestoreScreen.Body {
        .selected([RestoreNotice.Selected(id: WindowTest.home + "/Projects/notes", name: "notes", folder: "~/Projects")])
    }

    // MARK: - which state it is, one test for each rule

    func testRunningWhileFilesAreWrittenCheckedOrMovedIsWriting() {
        for next in [HelperLine.Phase.restoring, .checking, .moving] {
            var one = activity()
            one.take(phase(next), now: start)
            XCTAssertEqual(state(one), .writing(one, recordStands: false))
        }
    }

    func testRunningBeforeThatIsStarting() {
        XCTAssertEqual(state(activity()), .starting(activity(), recordStands: false))
        for next in [HelperLine.Phase.preparing, .waiting] {
            var one = activity()
            one.take(phase(next), now: start)
            XCTAssertEqual(state(one), .starting(one, recordStands: false))
        }
    }

    func testARunningFinishIsARunningRestoreThoughARecordStands() {
        var one = activity()
        XCTAssertEqual(state(one, record: record), .starting(one, recordStands: true))
        one.take(phase(.restoring), now: start)
        XCTAssertEqual(state(one, record: record), .writing(one, recordStands: true))
        // A refusal of an earlier finish doesn't count while one runs.
        XCTAssertEqual(state(one, record: record, refused: whyNot), .writing(one, recordStands: true))
    }

    func testARecordAndARefusedFinishCannotBeFinished() {
        XCTAssertEqual(state(refused, record: record, refused: whyNot), .cannotBeFinished(record, why: whyNot, ranHere: refused))
        XCTAssertEqual(state(nil, record: record, refused: whyNot), .cannotBeFinished(record, why: whyNot, ranHere: nil))
    }

    func testARecordIsUnfinishedWhateverThisStartOfTheAppRan() {
        for one in [half, failed, errored, killed] { XCTAssertEqual(state(one, record: record), .unfinished(record, ranHere: one)) }
        XCTAssertEqual(state(nil, record: record), .unfinished(record, ranHere: nil))
    }

    func testNothingRunAndNoRecordIsNone() {
        XCTAssertEqual(state(nil), .none)
        // A refusal without a record is about nothing.
        XCTAssertEqual(state(nil, refused: whyNot), .none)
    }

    func testAGoodEndIsRestored() {
        XCTAssertEqual(state(good), .restored(good))
        // Also with nothing to list, as of an empty folder: that isn't one that never started.
        let empty = over([end()], .done)
        XCTAssertNil(empty.report)
        XCTAssertEqual(state(empty), .restored(empty))
    }

    func testStoppedWithoutAnEndLineIsStoppedEarly() {
        // Also after restic had begun: the helper takes the empty folder and the record away, and says nothing of files.
        for lines in [[], [phase(.restoring)], [HelperLine(.leftover, path: "/data/alex/old")]] {
            let one = over(lines, .stopped)
            XCTAssertEqual(state(one), .stoppedEarly(one))
        }
    }

    func testAnEndWithNothingToListDidNotStart() {
        for answer in [HelperAnswer.locked, .noRepository, .wrongPassword, .badSettings, .keychain("the keychain is locked"), .refused(whyNot)] {
            let one = over([], answer)
            XCTAssertEqual(state(one), .didNotStart(one), "\(answer)")
        }
    }

    func testAnEndWithoutAFailureIsLeftAlone() {
        XCTAssertEqual(state(alone), .leftAlone(alone))
        // Something of an earlier restore was kept, or is left: nothing of this one failed.
        for line in [HelperLine(.keptAside, path: "/data/alex/a.txt"), HelperLine(.leftover, path: "/data/alex/old")] {
            let one = over([result(.restored, "a.txt"), line, end(restored: 1)], .done)
            XCTAssertEqual(state(one), .leftAlone(one))
        }
    }

    func testAnyOtherEndIsABadOne() {
        for one in [half, failed, errored] { XCTAssertEqual(state(one), .endedBadly(one)) }
    }

    // MARK: - what shows, one test for each state

    func testTheScreenWithoutARestore() {
        XCTAssertEqual(screen(.none), RestoreScreen(title: nil, line: "", asksForAChoice: false, showsBar: false, share: nil, name: "", facts: [], body: .nothing,
                                                    toolbar: [], cancelAsksFirst: false, blocksRestore: nil, opensPage: false))
    }

    func testTheScreenBeforeResticHasBegun() {
        var one = activity()
        var expected = RestoreScreen(title: "Current Restore", line: "Starting the restore", asksForAChoice: false, showsBar: true, share: nil, name: "notes",
                                     facts: ranFacts("Starting the restore"), body: .nothing, toolbar: [.cancel], cancelAsksFirst: false,
                                     blocksRestore: running, opensPage: false)
        XCTAssertEqual(screen(state(one)), expected)
        one.take(phase(.preparing), now: start)
        XCTAssertEqual(screen(state(one)), expected)
        // A locked repository: said after ten seconds.
        one.take(phase(.waiting), now: start)
        XCTAssertEqual(screen(state(one), at: start.addingTimeInterval(5)), expected)
        let waiting = "Waiting since " + TimeText.clock(start, calendar: calendar, locale: locale)
        expected.line = waiting
        expected.facts = ranFacts(waiting)
        XCTAssertEqual(screen(state(one), at: start.addingTimeInterval(11)), expected)
        // A finish: as any restore that runs, but for the tooltip while the record is known.
        expected.blocksRestore = unfinishedFirst
        XCTAssertEqual(screen(state(one, record: record), at: start.addingTimeInterval(11)), expected)
        XCTAssertFalse(one.cancelAsksFirst)
    }

    func testTheScreenWhileFilesAreWrittenOrChecked() {
        var one = activity()
        one.take(phase(.restoring), now: start)
        one.take(line(.progress) { $0.files = 120; $0.totalFiles = 240 }, now: start)
        var expected = RestoreScreen(title: "Current Restore", line: "Restoring 120 of 240 files", asksForAChoice: false, showsBar: true, share: 0.5, name: "notes",
                                     facts: ranFacts("Restoring 120 of 240 files"), body: .nothing, toolbar: [.cancel], cancelAsksFirst: true,
                                     blocksRestore: running, opensPage: false)
        XCTAssertEqual(screen(state(one)), expected)
        XCTAssertTrue(one.cancelAsksFirst)
        one.take(phase(.checking), now: start)
        expected.line = "Checking the restored files"
        expected.facts = ranFacts("Checking the restored files")
        XCTAssertEqual(screen(state(one)), expected)
        XCTAssertTrue(one.cancelAsksFirst)
        // A finish: as any restore that runs, but for the tooltip while the record is known.
        expected.blocksRestore = unfinishedFirst
        XCTAssertEqual(screen(state(one, record: record)), expected)
    }

    func testTheScreenAfterAGoodEnd() {
        let rows = report(RestoreReport.Group(kind: .restored, count: 214, rows: [row(0, "a.txt")]))
        XCTAssertEqual(screen(state(good)),
                       RestoreScreen(title: "Last Restore", line: "Restored 214 files", asksForAChoice: false, showsBar: false, share: nil, name: "notes",
                                     facts: ranFacts("Restored 214 files", fact("Files", "214 restored")), body: rows, toolbar: [.showInFinder, .dismiss], cancelAsksFirst: false,
                                     blocksRestore: nil, opensPage: false))
        XCTAssertTrue(good.showsInFinder(windowInFront: true))
        XCTAssertEqual(good.report?.opensByItself, false)
    }

    func testTheScreenAfterSomethingWasLeftAlone() {
        let rows = report(RestoreReport.Group(kind: .leftAlone, count: 1, rows: [row(0, "a.txt", reason: "Skipped")]),
                          RestoreReport.Group(kind: .restored, count: 2, rows: []))
        XCTAssertEqual(screen(state(alone)),
                       RestoreScreen(title: "Last Restore", line: "Some items were skipped", asksForAChoice: false, showsBar: false, share: nil, name: "notes",
                                     facts: ranFacts("Some items were skipped", fact("Files", "1 skipped, 2 restored")), body: rows, toolbar: [.dismiss], cancelAsksFirst: false,
                                     blocksRestore: nil, opensPage: true))
        XCTAssertEqual(alone.report?.opensByItself, true)
        XCTAssertFalse(alone.showsInFinder(windowInFront: true))
    }

    func testTheScreenAfterAStopBeforeAFileWasWritten() {
        // Nothing to finish, and the page says why, as a value.
        let none = fact("Files", "None restored")
        var expected = RestoreScreen(title: "Last Restore", line: "Stopped", asksForAChoice: false, showsBar: false, share: nil, name: "notes",
                                     facts: ranFacts("Stopped", none), body: .nothing, toolbar: [.dismiss], cancelAsksFirst: false, blocksRestore: nil, opensPage: false)
        for lines in [[], [phase(.restoring)]] {
            let one = over(lines, .stopped)
            XCTAssertEqual(screen(state(one)), expected)
            XCTAssertNil(one.report)
            XCTAssertNil(one.alert)
        }
        // A finish that was stopped at its start, and then left: its folder holds what the restore before it wrote, so
        // nothing says that no file was restored.
        var finish = RestoreActivity(name: "notes", place: place, home: WindowTest.home, isFinish: true)
        finish.ended(.stopped)
        XCTAssertEqual(state(finish), .didNotStart(finish))
        XCTAssertEqual(screen(state(finish)).facts, ranFacts("Stopped"))
        // The helper says what an earlier restore left behind before it ends, also without an `end` line: the page lists it.
        var aside = HelperLine(.keptAside, path: "/data/alex/Projects/plan.md")
        aside.now = "/data/alex/Projects/kept/plan.md"
        let one = over([aside, HelperLine(.leftover, path: "/data/alex/old")], .stopped)
        expected.body = report(
            RestoreReport.Group(kind: .keptAside, count: 1, rows: [RestoreReport.Row(id: 0, name: "plan.md", folder: "~/Projects", reason: "Kept aside: now at ~/Projects/kept/plan.md",
                                                                                     path: "/data/alex/Projects/plan.md")]),
            RestoreReport.Group(kind: .leftover, count: 1, rows: [RestoreReport.Row(id: 1, name: "old", folder: "~", reason: "Left over: a folder of an earlier restore that couldn't be cleared up",
                                                                                    path: "/data/alex/old")]))
        expected.opensPage = true
        XCTAssertEqual(screen(state(one)), expected)
    }

    func testTheScreenWhenItCouldNotStart() {
        func expected(_ more: BackupSidebar.Fact...) -> RestoreScreen {
            RestoreScreen(title: "Last Restore", line: "Didn't start", asksForAChoice: false, showsBar: false, share: nil, name: "notes",
                          facts: ranFacts("Didn't start") + more, body: .nothing, toolbar: [.dismiss], cancelAsksFirst: false, blocksRestore: nil, opensPage: false)
        }
        // Without words of restic's, the plain reason is the error.
        for answer in [HelperAnswer.locked, .noRepository, .wrongPassword, .badSettings] {
            let one = over([], answer)
            XCTAssertEqual(screen(state(one)), expected(fact("Error", answer.problem?.title ?? "")), "\(answer)")
            XCTAssertNotNil(one.alert, "\(answer)")
            XCTAssertFalse(one.leavesNothing)
        }
        // With words of its own, the page has them.
        XCTAssertEqual(screen(state(over([], .keychain("the keychain is locked")))), expected(fact("Error", "the keychain is locked")))
        XCTAssertEqual(screen(state(refused)), expected(fact("Error", whyNot)))
        XCTAssertNotNil(refused.alert)
    }

    func testTheScreenOfAnUnfinishedRestore() {
        var expected = RestoreScreen(title: "Unfinished Restore", line: "“notes” didn't finish", asksForAChoice: true, showsBar: false, share: nil, name: "notes",
                                     facts: recordFacts("Unfinished"), body: selected, toolbar: [.finish, .leave], cancelAsksFirst: false,
                                     blocksRestore: unfinishedFirst, opensPage: false)
        // Found at a later start of the app: what was selected. So too when the background program ended and named no file.
        XCTAssertEqual(screen(state(nil, record: record)), expected)
        // Once its folder was looked at, what was found there stands in the place of what was selected.
        let found = RestoreReport(groups: [RestoreReport.Group(kind: .unfinished, count: 1, rows: [row(0, "a.txt", reason: "Not restored")])])
        func looked(_ state: RestoreState) -> RestoreScreen {
            state.screen(home: WindowTest.home, from: "Home, Dec 26", looked: found, now: start, calendar: calendar, locale: locale)
        }
        var withALook = expected
        withALook.body = .report(found)
        withALook.facts = recordFacts("Unfinished", counts: "1 not restored")
        XCTAssertEqual(looked(state(nil, record: record)), withALook)
        withALook.facts = recordFacts("Can't be finished", counts: "1 not restored", fact("Error", whyNot))
        withALook.toolbar = [.leave]
        XCTAssertEqual(looked(state(nil, record: record, refused: whyNot)), withALook)
        // The report of the restore that this start of the app ran comes before a look, and a look says nothing without a record.
        XCTAssertEqual(looked(state(half, record: record)).body, screen(state(half, record: record)).body)
        XCTAssertEqual(looked(state(half)), screen(state(half)))
        XCTAssertEqual(looked(.none), screen(.none))
        // What this start of the app ran into another folder isn't this record's restore.
        var elsewhere = RestoreActivity(name: "notes", place: "/data/alex/Restored/other", home: WindowTest.home)
        elsewhere.take(result(.unfinished, "a.txt"), now: start)
        elsewhere.take(end(unfinished: 1), now: start)
        elsewhere.ended(.stopped)
        XCTAssertEqual(state(elsewhere, record: record), .unfinished(record, ranHere: nil))
        XCTAssertEqual(state(elsewhere, record: record, refused: whyNot), .cannotBeFinished(record, why: whyNot, ranHere: nil))
        // The background program ended and named no file: what was selected, and its last words as the error.
        expected.facts = recordFacts("Unfinished", fact("Error", "resticbar-helper was ended by signal 9"))
        XCTAssertEqual(screen(state(killed, record: record)), expected)
        // An error that names no file: the report is there, and an alert says it. The page doesn't open by itself.
        expected.facts = recordFacts("Unfinished", counts: "214 restored", fact("Error", "Fatal: There were 1 errors"))
        expected.body = report(RestoreReport.Group(kind: .restored, count: 214, rows: [row(0, "a.txt")]))
        XCTAssertEqual(screen(state(errored, record: record)), expected)
        // Stopped while files were written, or a file failed: the page opens with the report.
        expected.opensPage = true
        expected.facts = recordFacts("Unfinished", counts: "214 not restored")
        expected.body = report(RestoreReport.Group(kind: .unfinished, count: 214, rows: [row(0, "a.txt", reason: "Not restored")]))
        XCTAssertEqual(screen(state(half, record: record)), expected)
        expected.facts = recordFacts("Unfinished", counts: "1 failed, 213 restored", fact("Error", "Fatal: There were 1 errors"))
        expected.body = report(RestoreReport.Group(kind: .failed, count: 1, rows: [row(0, "a.txt", reason: "Failed: no space left")]),
                               RestoreReport.Group(kind: .restored, count: 213, rows: []))
        XCTAssertEqual(screen(state(failed, record: record)), expected)
        for one in [half, failed, errored, killed] {
            XCTAssertFalse(one.endedWell)
            XCTAssertFalse(one.showsInFinder(windowInFront: true))
        }
        XCTAssertEqual(half.report?.opensByItself, true)
        XCTAssertEqual(failed.report?.opensByItself, true)
        XCTAssertNotNil(errored.alert)
        XCTAssertNotNil(killed.alert)
        // Stopped while files were written, with the background program's word on each file: the page has how many were
        // written, of all that were to be restored, and each row its folder in the backup and its size.
        var written = result(.unfinished, "a.txt"), not = result(.unfinished, "b.txt")
        written.why = "written"
        written.source = WindowTest.home + "/Projects/notes/a.txt"
        written.size = 10_000_000
        not.why = "notWritten"
        not.source = WindowTest.home + "/Projects/notes/b.txt"
        not.size = 20
        let stopped = over([phase(.restoring), written, not, end(unfinished: 214)], .stopped)
        expected.facts = recordFacts("Unfinished", counts: "213 not restored, 1 restored")
        expected.body = report(RestoreReport.Group(kind: .unfinished, count: 214, rows: [
            RestoreReport.Row(id: 0, name: "a.txt", folder: "~/Projects/notes", reason: "Restored: attributes not set", path: place + "/notes/a.txt", size: 10_000_000),
            RestoreReport.Row(id: 1, name: "b.txt", folder: "~/Projects/notes", reason: "Not restored", path: place + "/notes/b.txt", size: 20)]))
        XCTAssertEqual(screen(state(stopped, record: record)), expected)
        // And when the finish of it was refused.
        expected.facts.append(fact("Error", whyNot))
        expected.facts[0] = fact("Status", "Can't be finished")
        expected.toolbar = [.leave]
        XCTAssertEqual(screen(state(stopped, record: record, refused: whyNot)), expected)
        // A finish that ended well has its old record until the state is read again: it is restored all the same, since
        // the background program removes the record exactly then. A record of another folder stands.
        var finished = RestoreActivity(name: "notes", place: place, home: WindowTest.home, isFinish: true)
        [result(.restored, "a.txt"), end(restored: 214)].forEach { finished.take($0, now: start) }
        finished.ended(.done)
        XCTAssertEqual(state(finished, record: record), .restored(finished))
        XCTAssertEqual(state(finished, record: record, refused: whyNot), .restored(finished))
        var other = record
        other.place = "/data/alex/Restored/other"
        XCTAssertEqual(state(finished, record: other), .unfinished(other, ranHere: nil))
        // A first run that ended well has no record. One that stands for its folder is of a later restore, as from a
        // terminal, and it counts.
        XCTAssertEqual(state(good, record: record), .unfinished(record, ranHere: good))
        // Whether the folder is to be looked at: only for a record, and only where the app has no report of its own.
        XCTAssertTrue(state(nil, record: record).wantsLook)
        XCTAssertTrue(state(nil, record: record, refused: whyNot).wantsLook)
        XCTAssertTrue(state(killed, record: record).wantsLook)
        XCTAssertFalse(state(half, record: record).wantsLook)
        XCTAssertFalse(state(half).wantsLook)
        XCTAssertFalse(state(nil).wantsLook)
        XCTAssertFalse(state(activity(), record: record).wantsLook)
    }

    func testTheScreenAfterARefusedFinish() {
        XCTAssertEqual(screen(state(refused, record: record, refused: whyNot)),
                       RestoreScreen(title: "Unfinished Restore", line: "“notes” didn't finish", asksForAChoice: true, showsBar: false, share: nil, name: "notes",
                                     facts: recordFacts("Can't be finished", fact("Error", whyNot)), body: selected, toolbar: [.leave],
                                     cancelAsksFirst: false, blocksRestore: unfinishedFirst, opensPage: false))
    }

    func testTheScreenAfterLeaveUnfinished() {
        // The app ran that restore itself: it is the last restore now. Else there is none.
        XCTAssertEqual(screen(state(half)),
                       RestoreScreen(title: "Last Restore", line: "Didn't finish", asksForAChoice: false, showsBar: false, share: nil, name: "notes",
                                     facts: ranFacts("Didn't finish", fact("Files", "214 not restored")),
                                     body: report(RestoreReport.Group(kind: .unfinished, count: 214, rows: [row(0, "a.txt", reason: "Not restored")])),
                                     toolbar: [.dismiss], cancelAsksFirst: false, blocksRestore: nil, opensPage: true))
    }

    // MARK: - nothing is forgotten

    private enum Case: CaseIterable { case none, starting, writing, restored, leftAlone, stoppedEarly, didNotStart, unfinished, cannotBeFinished, endedBadly }

    /// This `switch` has no `default` on purpose: a state that is added to `RestoreState` doesn't compile here. Whoever adds
    /// one gives it a case, and writes its two tests above: which rule leads to it, and its whole screen.
    private func kind(_ state: RestoreState) -> Case {
        switch state {
        case .none: return .none
        case .starting: return .starting
        case .writing: return .writing
        case .restored: return .restored
        case .leftAlone: return .leftAlone
        case .stoppedEarly: return .stoppedEarly
        case .didNotStart: return .didNotStart
        case .unfinished: return .unfinished
        case .cannotBeFinished: return .cannotBeFinished
        case .endedBadly: return .endedBadly
        }
    }

    func testEveryStateIsReached() {
        var writes = activity()
        writes.take(phase(.restoring), now: start)
        let states = [state(nil), state(activity()), state(writes), state(good), state(alone), state(over([], .stopped)), state(refused), state(half, record: record),
                      state(refused, record: record, refused: whyNot), state(half)]
        XCTAssertEqual(Set(states.map(kind)), Set(Case.allCases))
    }
}
