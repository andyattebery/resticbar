import XCTest
@testable import ResticBarCore

final class BackupsFlowTests: XCTestCase {
    private let old = "aaaaaaaa11", mid = "bbbbbbbb22", new = "cccccccc33", newest = "dddddddd44", containers = "eeeeeeee55"
    private let home = WindowTest.home
    private let now = at("2026-12-28T12:00:00Z")

    private var snapshots: [SnapshotInfo] {
        [WindowTest.snapshot(old, "2026-12-26T14:00:00Z"), WindowTest.snapshot(mid, "2026-12-27T14:00:00Z"), WindowTest.snapshot(new, "2026-12-28T10:00:00Z"),
         WindowTest.snapshot(containers, "2026-12-27T12:30:00Z", paths: [home + "/Library/Containers"])]
    }

    private func listed(_ flow: inout BackupsFlow, _ snapshots: [SnapshotInfo]? = nil) -> BackupsFlow.Step {
        flow.listed(snapshots ?? self.snapshots, settings: WindowTest.settings, now: now, calendar: WindowTest.calendar, locale: WindowTest.locale)
    }

    /// Answers a step as the helper would: every asked folder is there, with one file in it.
    @discardableResult
    private func answer(_ flow: inout BackupsFlow, _ step: BackupsFlow.Step, absent: Set<String> = [], file: StaticString = #filePath, line: UInt = #line) -> BackupsFlow.Step {
        guard case .ask(let request) = step else { return step }
        let lines = request.paths.flatMap { path -> [HelperLine] in
            absent.contains(path) ? [HelperLine(.absent, path: path)] : [WindowTest.item(path, .folder), WindowTest.item(path + "/sub", .folder), WindowTest.item(path + "/a.txt")]
        }
        return flow.took(FolderListing.read(lines, backup: request.backup, asked: request.paths, disk: FakeDisk()))
    }

    private func opened() -> BackupsFlow {
        var flow = BackupsFlow()
        flow.windowOpened()
        answer(&flow, listed(&flow))
        return flow
    }

    /// The menu says how a restore ended until somebody has looked at the window since. Who looks at it when the restore ends
    /// sees it there.
    func testTheEndOfARestoreThatNobodyHasSeen() {
        var flow = opened()
        XCTAssertFalse(flow.hasUnseenEnd)
        flow.restoreEnded(windowInFront: true)
        XCTAssertFalse(flow.hasUnseenEnd)
        // The window is open behind others, or closed: opening it alone isn't looking at it, coming to the front is.
        flow.restoreEnded(windowInFront: false)
        XCTAssertTrue(flow.hasUnseenEnd)
        flow.windowClosed()
        flow.windowOpened()
        XCTAssertTrue(flow.hasUnseenEnd)
        flow.cameToFront()
        XCTAssertFalse(flow.hasUnseenEnd)
        // The next one's end that is seen takes the place of one that wasn't.
        flow.restoreEnded(windowInFront: false)
        flow.restoreEnded(windowInFront: true)
        XCTAssertFalse(flow.hasUnseenEnd)
    }

    /// Another backup was clicked, and before the folder is there a move leads to one that was read of it already: it is picked at once.
    func testAMoveToWhatTheClickedBackupHasAlready() {
        for isBack in [true, false] {
            var flow = opened()
            answer(&flow, flow.pick(row: flow.sidebar.row(of: mid)))
            answer(&flow, flow.pick(row: flow.sidebar.row(of: new)))
            answer(&flow, flow.go(to: home + "/sub"))
            XCTAssertNotEqual(flow.pick(row: flow.sidebar.row(of: mid)), .shown)
            XCTAssertEqual(isBack ? flow.goBack() : flow.goUp(), .shown)
            XCTAssertEqual(flow.browser.shown, home)
            XCTAssertEqual(flow.picked?.id, mid)
            XCTAssertEqual(flow.pickedRow, flow.sidebar.row(of: mid))
            XCTAssertTrue(flow.canOfferRestore)
        }
    }

    func testTheFirstTimeTheNewestBackupOfTheFirstSetIsShownAtItsTop() {
        var flow = BackupsFlow()
        flow.windowOpened()
        XCTAssertFalse(flow.hasListed)
        XCTAssertFalse(flow.canOfferRestore)
        let step = listed(&flow)
        XCTAssertEqual(step, .ask(FolderBrowser.Request(backup: new, paths: [home])))
        XCTAssertEqual(flow.pickedRow, flow.sidebar.row(of: new))
        XCTAssertEqual(flow.title(fallback: "Backups"), "Backups")
        XCTAssertEqual(answer(&flow, step), .shown)
        // The window's title is the folder that is shown: the set's title at its top, a folder's name below it.
        XCTAssertEqual(flow.title(fallback: "Backups"), "Home")
        var below = flow
        answer(&below, below.go(to: home + "/sub"))
        XCTAssertEqual(below.title(fallback: "Backups"), "sub")
        // A restore's page says which backup it is from.
        XCTAssertEqual(below.source(ofRestoreFrom: new, calendar: WindowTest.calendar, locale: WindowTest.locale),
                       "Home, " + TimeText.full(at("2026-12-28T10:00:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale))
        XCTAssertNil(below.source(ofRestoreFrom: "ffffffff99", calendar: WindowTest.calendar, locale: WindowTest.locale))
        // While a restore's report shows, the window is about the restore.
        XCTAssertTrue(below.showsFacts(reportOf: "notes"))
        below.showsReport = true
        XCTAssertEqual(below.title(fallback: "Backups", reportOf: "notes", titled: "Current Restore"), "Current Restore")
        XCTAssertEqual(below.title(fallback: "Backups", reportOf: "notes"), "Last Restore")
        // No backup's row shows as picked then, and a click on the backup that was shown comes back to its folders.
        XCTAssertNil(below.pickedRow)
        var back = below
        XCTAssertEqual(back.pick(row: back.sidebar.row(of: new)), .shown)
        XCTAssertFalse(back.showsReport)
        XCTAssertEqual(back.pickedRow, back.sidebar.row(of: new))
        XCTAssertEqual(back.browser.shown, home + "/sub")
        XCTAssertEqual(below.subtitle(calendar: WindowTest.calendar, locale: WindowTest.locale, reportOf: "notes"), "“notes”")
        XCTAssertFalse(below.showsFacts(reportOf: "notes"))
        // Without a report to show, as after it was sent away, it is about the backup again.
        XCTAssertEqual(below.title(fallback: "Backups", reportOf: nil), "sub")
        XCTAssertTrue(below.showsFacts(reportOf: nil))
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertEqual(flow.browser.shown, home)
        XCTAssertTrue(flow.canOfferRestore)
        XCTAssertEqual(flow.subtitle(calendar: WindowTest.calendar, locale: WindowTest.locale),
                       "Home, " + TimeText.full(at("2026-12-28T10:00:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale))
    }

    func testANewBackupInTheListDoesNotChangeWhichOneIsPicked() {
        var flow = opened()
        answer(&flow, flow.pick(row: flow.sidebar.row(of: mid)))
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]), .shown)
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(flow.sidebar.backups.count, 5)
        XCTAssertNil(flow.pickNote)
    }

    func testOpenedAgainItShowsTheNewestBackupOfTheSetShownLastAsTheNewListHasIt() {
        var flow = opened()
        answer(&flow, flow.pick(row: flow.sidebar.row(of: old)))
        answer(&flow, flow.go(to: home + "/sub"))
        flow.windowClosed()
        flow.windowOpened()
        // A newer backup was made while the window was closed.
        let step = listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")])
        guard case .ask(let request) = step else { return XCTFail("\(step)") }
        XCTAssertEqual(request.backup, newest)
        // The folder it showed last.
        XCTAssertTrue(request.paths.contains(home + "/sub"))
        XCTAssertEqual(flow.pickedRow, flow.sidebar.row(of: newest))
        answer(&flow, step)
        XCTAssertEqual(flow.picked?.id, newest)
        XCTAssertEqual(flow.browser.shown, home + "/sub")
        // Opened a third time with the same list: the newest is shown already.
        flow.windowClosed()
        flow.windowOpened()
        let again = listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")])
        answer(&flow, again)
        XCTAssertEqual(flow.picked?.id, newest)
        // The Containers set was shown last: its newest.
        answer(&flow, flow.pick(row: flow.sidebar.row(of: containers)))
        flow.windowClosed()
        flow.windowOpened()
        answer(&flow, listed(&flow))
        XCTAssertEqual(flow.picked?.id, containers)
    }

    func testAPickedBackupThatIsGoneGivesWayToTheNearestWithALine() {
        var flow = opened()
        answer(&flow, flow.pick(row: flow.sidebar.row(of: mid)))
        // The nearest one was read before, so it is on screen at once.
        XCTAssertEqual(listed(&flow, snapshots.filter { $0.id != mid }), .shown)
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertEqual(flow.pickNote, "The backup of " + TimeText.full(at("2026-12-27T14:00:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale)
            + " is no longer in the repository. This is the one nearest in time.")
        // A click on another backup takes the line away.
        answer(&flow, flow.pick(row: flow.sidebar.row(of: old)))
        XCTAssertNil(flow.pickNote)
    }

    func testAClickThatIsStillBeingAnsweredIsNotTakenBackByTheList() {
        var flow = opened()
        let click = flow.pick(row: flow.sidebar.row(of: old))
        guard case .ask = click else { return XCTFail("\(click)") }
        // The list arrives before the click's answer.
        XCTAssertEqual(listed(&flow), .shown)
        XCTAssertEqual(flow.pickedRow, flow.sidebar.row(of: old))
        XCTAssertEqual(flow.browser.pendingBackup, old)
        answer(&flow, click)
        XCTAssertEqual(flow.picked?.id, old)
        // The row that is shown asks nothing; another one does.
        XCTAssertEqual(flow.pick(row: flow.sidebar.row(of: old)), .nothing)
        XCTAssertEqual(flow.pick(row: nil), .nothing)
    }

    func testTryAgain() {
        // No list yet.
        var none = BackupsFlow()
        none.windowOpened()
        XCTAssertEqual(none.tryAgain(foldersFailed: false), .list)
        // A flip whose call failed: the same call again.
        var flow = opened()
        let click = flow.pick(row: flow.sidebar.row(of: old))
        flow.failed()
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertEqual(flow.pickedRow, flow.sidebar.row(of: new))
        XCTAssertEqual(flow.tryAgain(foldersFailed: true), .step(click))
        answer(&flow, click)
        XCTAssertEqual(flow.picked?.id, old)
        // A double-click whose call failed.
        let folder = flow.go(to: home + "/sub")
        flow.failed()
        XCTAssertEqual(flow.tryAgain(foldersFailed: true), .step(folder))
        // Nothing failed, and the list is there: nothing is asked.
        answer(&flow, folder)
        XCTAssertFalse(flow.listIsMissing)
        XCTAssertEqual(flow.tryAgain(foldersFailed: false), .step(.shown))
    }

    func testTheListIsReadAgainForANewestBackupItDoesNotHaveWhileTheWindowIsOpen() {
        var flow = BackupsFlow()
        let repository = RepositoryState(asked: now, sets: ["home": RepositoryState.SetState(time: now, snapshotId: newest)])
        // Closed, or without a list, or while the list is being read: no.
        XCTAssertFalse(flow.isListDue(repository: repository, isListing: false))
        flow.windowOpened()
        XCTAssertFalse(flow.isListDue(repository: repository, isListing: false))
        answer(&flow, listed(&flow))
        XCTAssertFalse(flow.isListDue(repository: repository, isListing: true))
        XCTAssertTrue(flow.isListDue(repository: repository, isListing: false))
        // Once for each such backup.
        XCTAssertFalse(flow.isListDue(repository: repository, isListing: false))
        XCTAssertTrue(flow.isListDueAfterARestore)
        flow.showsReport = true
        flow.windowClosed()
        XCTAssertFalse(flow.isListDueAfterARestore)
        XCTAssertFalse(flow.showsReport)
        // Closed, it reads nothing, whatever is new.
        let later = RepositoryState(asked: now, sets: ["home": RepositoryState.SetState(time: now, snapshotId: "ffffffff66")])
        XCTAssertFalse(flow.isListDue(repository: later, isListing: false))
    }

    /// Esc closes the page at once, also while something is being read: the same key does one thing.
    func testTheRestoresPageHasNoBackAndEscClosesIt() {
        var flow = opened()
        answer(&flow, flow.go(to: home + "/sub"))
        XCTAssertTrue(flow.canGoBack)
        XCTAssertTrue(flow.canGoUp)
        // Back to the top and forward again, so that there is somewhere to go forward to.
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertTrue(flow.canGoForward)
        flow.showsReport = true
        XCTAssertFalse(flow.canOfferRestore)
        XCTAssertFalse(flow.canGoForward)
        // The restore's page has no Back and Forward: they are a backup's folders'.
        XCTAssertTrue(BackupsFlow().showsNavigation)
        XCTAssertFalse(flow.showsNavigation)
        XCTAssertFalse(flow.canGoBack)
        XCTAssertEqual(flow.goBack(), .nothing)
        XCTAssertTrue(flow.showsReport)
        flow.showsReport = false
        XCTAssertEqual(flow.goForward(), .shown)
        XCTAssertEqual(flow.browser.shown, home + "/sub")
        flow.showsReport = true
        XCTAssertFalse(flow.canGoUp)
        XCTAssertEqual(flow.goUp(), .nothing)
        XCTAssertEqual(flow.escape(isAsking: true), .closeReport)
        XCTAssertEqual(flow.escape(isAsking: false), .closeReport)
        XCTAssertFalse(flow.canGoBack)
        flow.showsReport = false
        XCTAssertTrue(flow.canGoBack)
        XCTAssertEqual(flow.browser.shown, home + "/sub")
        XCTAssertEqual(flow.escape(isAsking: false), .nothing)
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.browser.shown, home)
        XCTAssertFalse(flow.canGoBack)
        XCTAssertTrue(flow.canGoForward)
    }

    func testATriangleOpenedDuringACallIsReadRightAfterIt() {
        var flow = opened()
        let call = flow.go(to: home + "/sub")
        XCTAssertEqual(flow.opened(home + "/sub/sub", isAsking: true), .nothing)
        // The call's answer names what is still unread.
        XCTAssertEqual(answer(&flow, call), .ask(FolderBrowser.Request(backup: new, paths: [home + "/sub/sub"])))
        // Without a call running, it is asked at once; read before, nothing is asked.
        XCTAssertEqual(flow.opened(home + "/a-folder", isAsking: false), .ask(FolderBrowser.Request(backup: new, paths: [home + "/a-folder"])))
        XCTAssertEqual(flow.opened(home + "/sub", isAsking: false), .nothing)
    }

    func testTheWordsOfAnEmptyTable() {
        var flow = BackupsFlow()
        flow.windowOpened()
        XCTAssertNil(flow.emptyWords(isAsking: true))
        XCTAssertEqual(listed(&flow, []), .shown)
        XCTAssertEqual(flow.emptyWords(isAsking: false), "No backups yet")
        XCTAssertNil(flow.picked)
        var full = opened()
        XCTAssertNil(full.emptyWords(isAsking: false))
        let step = full.go(to: home + "/empty")
        guard case .ask(let request) = step else { return XCTFail("\(step)") }
        _ = full.took(FolderListing.read([WindowTest.item(home + "/empty", .folder)], backup: request.backup, asked: request.paths, disk: FakeDisk()))
        XCTAssertEqual(full.emptyWords(isAsking: false), "This folder is empty")
        XCTAssertNil(full.emptyWords(isAsking: true))
    }

    func testDaysThatAreGoneAreNotKeptAsOpenAndAnOlderHourOpensItsDay() {
        var flow = BackupsFlow(openDays: ["day:set:home:1", "day:gone"], closedSections: ["set:containers"])
        flow.windowOpened()
        let two = snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]
        answer(&flow, listed(&flow, two))
        XCTAssertEqual(flow.openDays, [])
        XCTAssertEqual(flow.closedSections, ["set:containers"])
        // The day's older backup: its row is an hour's, which shows only while the day is open.
        let day = flow.sidebar.day(of: new)
        answer(&flow, flow.show(flow.sidebar.backup(new)!))
        XCTAssertEqual(flow.openDays, [day?.id ?? ""])
    }

    func testTheSheetIsForTheSelectionOrTheFolderThatIsShown() {
        var flow = opened()
        XCTAssertEqual(flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false })?.title, "Restore “Home”")
        flow.browser.selection = [home + "/a.txt"]
        let offer = flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false })
        XCTAssertEqual(offer?.request, RestoreRequest(backup: new, items: [home + "/a.txt"], place: home + "/Restored/2026-12-28 10-00 Home"))
        flow.showsReport = true
        XCTAssertNil(flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false }))
    }

    // MARK: - what the second read found

    func testAnOpeningWhoseListFailsDoesNotMoveTheWindowAtALaterReading() {
        var flow = opened()
        answer(&flow, flow.pick(row: flow.sidebar.row(of: old)))
        flow.windowClosed()
        flow.windowOpened()
        // The repository can't be reached. The owner reads on, in the backup that was shown.
        flow.listFailed()
        XCTAssertTrue(flow.listIsMissing)
        XCTAssertEqual(flow.picked?.id, old)
        // The next hour's backup brings a reading that works: nothing moves.
        XCTAssertEqual(listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]), .shown)
        XCTAssertFalse(flow.listIsMissing)
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertEqual(flow.browser.target?.backup, old)
        // The same after a reading that was stopped.
        flow.windowClosed()
        flow.windowOpened()
        XCTAssertNil(flow.listStopped())
        XCTAssertEqual(listed(&flow), .shown)
        XCTAssertEqual(flow.picked?.id, old)
    }

    func testTryAgainReadsTheListWhenItsReadingFailed() {
        var flow = opened()
        flow.listFailed()
        XCTAssertEqual(flow.tryAgain(foldersFailed: false), .list)
        // Once it is read, Try Again is about folders again.
        XCTAssertEqual(listed(&flow), .shown)
        XCTAssertEqual(flow.tryAgain(foldersFailed: false), .step(.shown))
    }

    func testTryAgainUnderAFoldersLineAsksForTheFolderAlsoWhileTheListIsMissing() {
        // A reading of the list was stopped, which leaves no line. Then a double-click fails.
        var flow = opened()
        XCTAssertNil(flow.listStopped())
        let folder = flow.go(to: home + "/sub")
        flow.failed()
        XCTAssertEqual(flow.tryAgain(foldersFailed: true), .step(folder))
        // The same with a list that failed behind the folder's line. Without a folder's line the button is the list's.
        flow.failed()
        flow.listFailed()
        XCTAssertEqual(flow.tryAgain(foldersFailed: true), .step(folder))
        flow.failed()
        XCTAssertEqual(flow.tryAgain(foldersFailed: false), .list)
    }

    func testStopEndsTheFoldersAndTheListOnlyWhenNothingElseIsRead() {
        XCTAssertEqual(BackupsFlow.stops(isListing: true, isBrowsing: true), BackupsFlow.Stops(folders: true, list: false))
        XCTAssertEqual(BackupsFlow.stops(isListing: false, isBrowsing: true), BackupsFlow.Stops(folders: true, list: false))
        XCTAssertEqual(BackupsFlow.stops(isListing: true, isBrowsing: false), BackupsFlow.Stops(folders: false, list: true))
        XCTAssertEqual(BackupsFlow.stops(isListing: false, isBrowsing: false), BackupsFlow.Stops(folders: false, list: false))
    }

    func testAStoppedFirstReadingSaysWhatIsMissingAndAStoppedOneIsNotStartedAgainByItself() {
        var flow = BackupsFlow()
        flow.windowOpened()
        XCTAssertEqual(flow.listStopped(), HelperAnswer.Problem(title: "The backups weren't read.", words: "", canTryAgain: true))
        XCTAssertEqual(flow.tryAgain(foldersFailed: false), .list)
        answer(&flow, listed(&flow))
        // The reading for the next hour's backup is stopped: it isn't started again at every look at the state.
        let repository = RepositoryState(asked: now, sets: ["home": RepositoryState.SetState(time: now, snapshotId: newest)])
        XCTAssertTrue(flow.isListDue(repository: repository, isListing: false))
        XCTAssertNil(flow.listStopped())
        XCTAssertFalse(flow.isListDue(repository: repository, isListing: false))
        // Nor after one that failed: a repository that can't be reached isn't asked at every change.
        flow.listFailed()
        XCTAssertFalse(flow.isListDue(repository: repository, isListing: false))
    }

    func testTheListNeverTakesAClickBack() {
        // Right after the window was opened again.
        var flow = opened()
        flow.windowClosed()
        flow.windowOpened()
        let click = flow.pick(row: flow.sidebar.row(of: old))
        XCTAssertEqual(listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]), .shown)
        XCTAssertEqual(flow.browser.pendingBackup, old)
        answer(&flow, click)
        XCTAssertEqual(flow.picked?.id, old)
        // Before the first folder is shown.
        var first = BackupsFlow()
        first.windowOpened()
        _ = listed(&first)
        let early = first.pick(row: first.sidebar.row(of: mid))
        XCTAssertEqual(listed(&first), .shown)
        XCTAssertEqual(first.browser.pendingBackup, mid)
        answer(&first, early)
        XCTAssertEqual(first.picked?.id, mid)
        // When the picked backup is gone, and another one was clicked meanwhile.
        var gone = opened()
        answer(&gone, gone.pick(row: gone.sidebar.row(of: mid)))
        let other = gone.pick(row: gone.sidebar.row(of: old))
        XCTAssertEqual(listed(&gone, snapshots.filter { $0.id != mid }), .shown)
        XCTAssertNil(gone.pickNote)
        answer(&gone, other)
        XCTAssertEqual(gone.picked?.id, old)
        // A click on a backup that the new list doesn't have: the nearest in time takes its place, with the line.
        var lost = opened()
        answer(&lost, lost.pick(row: lost.sidebar.row(of: old)))
        _ = lost.pick(row: lost.sidebar.row(of: mid))
        XCTAssertEqual(listed(&lost, snapshots.filter { $0.id != mid }), .shown)
        XCTAssertNil(lost.browser.pendingBackup)
        XCTAssertEqual(lost.picked?.id, new)
        XCTAssertEqual(lost.browser.target?.backup, new)
        XCTAssertEqual(lost.pickNote?.hasSuffix("is no longer in the repository. This is the one nearest in time."), true)
    }

    /// The backup that is shown and the one that was clicked are both gone by the next list, and the one in their place can't be read:
    /// the folder stays on screen, but nothing is picked, and nothing is restored from a backup that isn't there.
    func testTheShownAndTheClickedBackupAreGone() {
        var flow = opened()
        _ = flow.pick(row: flow.sidebar.row(of: mid))
        let step = listed(&flow, snapshots.filter { $0.id != new && $0.id != mid })
        guard case .ask(let request) = step else { return XCTFail("\(step)") }
        XCTAssertEqual(request.backup, old)
        flow.failed()
        XCTAssertNil(flow.picked)
        XCTAssertFalse(flow.canOfferRestore)
    }

    func testABackupThatIsGoneFromTheListIsNotPickedAndNotRestoredFrom() {
        // The picked backup is gone from a new list while a click on another one is still being answered: its folders are
        // on screen, and it isn't picked any more.
        var flow = opened()
        answer(&flow, flow.pick(row: flow.sidebar.row(of: mid)))
        XCTAssertTrue(flow.canOfferRestore)
        let click = flow.pick(row: flow.sidebar.row(of: old))
        XCTAssertEqual(listed(&flow, snapshots.filter { $0.id != mid }), .shown)
        XCTAssertEqual(flow.browser.target?.backup, mid)
        XCTAssertNil(flow.picked)
        XCTAssertFalse(flow.canOfferRestore)
        XCTAssertNil(flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false }))
        // The click's call fails: it stays so.
        flow.failed()
        XCTAssertNil(flow.picked)
        XCTAssertFalse(flow.canOfferRestore)
        XCTAssertEqual(flow.tryAgain(foldersFailed: true), .step(click))
        answer(&flow, click)
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertTrue(flow.canOfferRestore)
        // Without a click: the nearest in time is asked for, and until it is shown nothing is picked.
        var gone = opened()
        answer(&gone, gone.pick(row: gone.sidebar.row(of: old)))
        let nearest = listed(&gone, snapshots.filter { $0.id != old })
        guard case .ask = nearest else { return XCTFail("the nearest backup wasn't asked for") }
        XCTAssertNil(gone.picked)
        XCTAssertFalse(gone.canOfferRestore)
        answer(&gone, nearest)
        XCTAssertNotNil(gone.picked)
        XCTAssertEqual(gone.picked?.id, gone.browser.target?.backup)
    }

    func testTheRestoresPageAndItsCommand() {
        var flow = opened()
        // "Restore…" isn't to be chosen while a restore runs or one is unfinished: none could start.
        XCTAssertTrue(flow.canStartRestore(blocked: false))
        XCTAssertFalse(flow.canStartRestore(blocked: true))
        XCTAssertTrue(flow.menu(isFront: true).restore)
        XCTAssertFalse(flow.menu(isFront: true, blocked: true).restore)
        XCTAssertFalse(flow.showsPage(hasRestore: true))
        // The command that shows the page is there while there is a restore, the window is in front, and the page isn't shown.
        XCTAssertNil(flow.menu(isFront: true).restorePage)
        XCTAssertEqual(flow.menu(isFront: true, restore: "Current Restore").restorePage, "Show Current Restore")
        XCTAssertNil(flow.menu(isFront: false, restore: "Current Restore").restorePage)
        flow.showsReport = true
        XCTAssertTrue(flow.showsPage(hasRestore: true))
        XCTAssertFalse(flow.showsPage(hasRestore: false))
        XCTAssertNil(flow.menu(isFront: true, restore: "Current Restore").restorePage)
        // A list that arrives while the page shows doesn't take it away, also when it brings another backup to show.
        _ = listed(&flow, snapshots.filter { $0.id != new })
        XCTAssertTrue(flow.showsReport)
    }

    /// What can be done with the restore is in the menu too, with the window in front and whether its page shows or not.
    func testTheRestoresCommandsAreThoseOfItsPage() {
        var flow = opened()
        XCTAssertEqual(flow.menu(isFront: true).restoreActions, [])
        for actions: [BackupsFlow.PageAction] in [[.cancel], [.finish, .dismiss], [.showInFinder, .dismiss], [.dismiss]] {
            XCTAssertEqual(flow.menu(isFront: true, actions: actions).restoreActions, actions)
            XCTAssertEqual(flow.menu(isFront: false, actions: actions).restoreActions, [], "another window is in front")
            flow.showsReport = true
            XCTAssertEqual(flow.menu(isFront: true, actions: actions).restoreActions, actions)
            flow.showsReport = false
        }
    }

    /// "Open" does what a double-click on the one selected row does.
    func testWhatOpenTakes() {
        var flow = opened()
        XCTAssertNil(flow.openTarget, "nothing is selected")
        XCTAssertFalse(flow.menu(isFront: true).open)
        flow.select([home + "/sub"])
        XCTAssertEqual(flow.openTarget, .folder(home + "/sub"))
        XCTAssertTrue(flow.menu(isFront: true).open)
        XCTAssertFalse(flow.menu(isFront: false).open)
        XCTAssertFalse(flow.menu(isFront: false, isLooking: true, isOpen: true).open)
        flow.select([home + "/a.txt"])
        XCTAssertEqual(flow.openTarget, .file)
        flow.select([home + "/a.txt", home + "/sub"])
        XCTAssertNil(flow.openTarget, "two rows")
        flow.select([home + "/sub"])
        flow.showsReport = true
        XCTAssertNil(flow.openTarget, "a restore's page")
        XCTAssertFalse(flow.menu(isFront: true).open)
    }

    func testTheRowThatShowsAsPickedFollowsItsDay() {
        // Two backups on one day: the newest and an older one.
        let early = "ffffffff66"
        var flow = BackupsFlow()
        flow.windowOpened()
        answer(&flow, listed(&flow, snapshots + [WindowTest.snapshot(early, "2026-12-28T08:00:00Z")]))
        guard let day = flow.sidebar.day(of: new) else { return XCTFail("no day") }
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertEqual(flow.pickedRow, day.id)
        flow.openDays.insert(day.id)
        XCTAssertEqual(flow.pickedRow, new)
        // A click on the day's row while its newest hour shows as picked asks nothing and draws anew.
        XCTAssertEqual(flow.pick(row: day.id), .shown)
        XCTAssertEqual(flow.pick(row: new), .nothing)
        // An older hour is shown and its day closed: no row of the day shows as picked, and a click on the day gets its newest.
        answer(&flow, flow.pick(row: early))
        flow.openDays.remove(day.id)
        XCTAssertEqual(flow.pickedRow, early)
        answer(&flow, flow.pick(row: day.id))
        XCTAssertEqual(flow.picked?.id, new)
    }

    func testTheMenuCommandsAreGreyBehindAnotherWindowAndFollowTheWindowOtherwise() {
        var flow = opened()
        XCTAssertEqual(flow.menu(isFront: false), BackupsFlow.Menu())
        var top = BackupsFlow.Menu()
        top.find = true
        top.reload = true
        top.restore = true
        XCTAssertEqual(flow.menu(isFront: true), top)
        answer(&flow, flow.go(to: home + "/sub"))
        var inside = top
        inside.back = true
        inside.up = true
        XCTAssertEqual(flow.menu(isFront: true), inside)
        XCTAssertEqual(flow.goBack(), .shown)
        var back = top
        back.forward = true
        // The folder that was left is selected, and opens again.
        back.open = true
        XCTAssertEqual(flow.menu(isFront: true), back)
        // Before a list there is only Reload.
        var none = BackupsFlow.Menu()
        none.reload = true
        XCTAssertEqual(BackupsFlow().menu(isFront: true), none)
    }
}
