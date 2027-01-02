import XCTest
@testable import ResticBarCore

/// The search and Quick Look in the window: SPEC's tables of what shows in each state, what can be done with a result, and what
/// each key does.
final class BackupsFlowSearchTests: XCTestCase {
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

    /// Answers a step as the helper would: every asked folder is there, but for those that the backup lacks, with a folder and two files in it.
    @discardableResult
    private func answer(_ flow: inout BackupsFlow, _ step: BackupsFlow.Step, lacks: Set<String> = []) -> BackupsFlow.Step {
        guard case .ask(let request) = step else { return step }
        let lines = request.paths.filter { !lacks.contains($0) }
            .flatMap { [WindowTest.item($0, .folder), WindowTest.item($0 + "/sub", .folder), WindowTest.item($0 + "/a.txt"), WindowTest.item($0 + "/budget.txt", size: 9)] }.filter { !lacks.contains($0.path ?? "") }
        return flow.took(FolderListing.read(lines, backup: request.backup, asked: request.paths, disk: FakeDisk()))
    }

    private func opened() -> BackupsFlow {
        var flow = BackupsFlow()
        flow.windowOpened()
        answer(&flow, listed(&flow))
        return flow
    }

    private func hit(_ path: String, _ backups: [String], _ kind: ItemKind = .file, size: Int = 4) -> [HelperLine] {
        backups.map {
            var line = WindowTest.item(home + path, kind, size: size)
            line.type = .hit
            line.backup = $0
            return line
        }
    }

    private func searched(_ backup: String, more: Bool = false) -> HelperLine {
        var line = HelperLine(.searched)
        line.backup = backup
        line.more = more
        return line
    }

    /// What the window does with the helper's lines: a copy of the search takes them, and is handed back.
    private func found(_ flow: inout BackupsFlow, _ lines: [HelperLine], ended answer: HelperAnswer? = nil) {
        guard var search = flow.search else { return XCTFail("no search") }
        for line in lines { search.take(line, disk: FakeDisk()) }
        if let answer { search.ended(answer) }
        flow.found(search)
    }

    /// A search of all backups: two have one version of a file, the oldest has another one, all have a folder, and one has a link.
    private func withResults(_ scope: BackupSearch.Scope = .all) -> BackupsFlow {
        var flow = opened()
        XCTAssertNil(flow.typed("budget"))
        _ = flow.searchNow(home: home)
        if scope == .all { _ = flow.choose(.all, home: home) }
        found(&flow, hit("/sub/budget.txt", [new, mid], size: 9) + hit("/sub/budget.txt", [old], size: 7) + hit("/budgets", [new, mid, old], .folder) + hit("/budget link", [mid], .link)
              + [searched(new), searched(mid), searched(old)], ended: .done)
        return flow
    }

    private func searchAll(_ flow: inout BackupsFlow, _ text: String = "budget") {
        _ = flow.typed(text)
        _ = flow.searchNow(home: home)
        _ = flow.choose(.all, home: home)
    }

    /// What the window does with a click on a backup: what it asks for the folders, and for the search.
    private func click(_ flow: inout BackupsFlow, _ backup: String) -> (folders: BackupsFlow.Step, search: BackupsFlow.SearchStep) {
        (flow.pick(row: row(flow, backup)), flow.searchThePicked(home: home))
    }

    /// The ways out of the results that lead back to the folder from before the search.
    private enum WayOut: CaseIterable { case emptyField, esc, back }

    private func leave(_ flow: inout BackupsFlow, by way: WayOut) -> BackupsFlow.Step {
        switch way {
        case .emptyField: return flow.typed("") ?? .nothing
        case .esc: return flow.leaveResults()
        case .back: return flow.goBack()
        }
    }

    /// The backups that the sidebar has, by its rows.
    private func listedInTheSidebar(_ flow: BackupsFlow) -> [String] { flow.shownSidebar.backups.map { $0.id } }
    private func row(_ flow: BackupsFlow, _ backup: String) -> String? { flow.shownSidebar.row(of: backup, openDays: flow.openDays) }

    private func subtitle(_ flow: BackupsFlow) -> String { flow.subtitle(calendar: WindowTest.calendar, locale: WindowTest.locale) }
    private func title(_ flow: BackupsFlow) -> String { flow.title(fallback: "Backups") }
    private func time(_ backup: String) -> String { TimeText.full(snapshots.first { $0.id == backup }!.time, calendar: WindowTest.calendar, locale: WindowTest.locale) }

    // MARK: - every state of a search

    func testNothingInTheField() {
        let flow = opened()
        XCTAssertNil(flow.scopeBar)
        XCTAssertFalse(flow.showsResults)
        XCTAssertFalse(flow.searchesUnseen)
        XCTAssertEqual(title(flow), "Home")
        XCTAssertTrue(flow.showsFacts(reportOf: nil))
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        XCTAssertEqual(flow.pickedRow, row(flow, new))
    }

    /// As in Finder: where to look is a choice only once something was searched for.
    func testSomethingIsTypedAndReturnIsNotPressed() {
        var flow = opened()
        XCTAssertNil(flow.typed("budget"))
        XCTAssertNil(flow.scopeBar)
        XCTAssertNil(flow.search)
        XCTAssertFalse(flow.showsResults)
        XCTAssertTrue(flow.showsFacts(reportOf: nil))
        XCTAssertEqual(title(flow), "Home")
        XCTAssertEqual(flow.choose(.all, home: home), .nothing, "it isn't on screen")
    }

    func testOneBackupIsSearched() {
        var flow = opened()
        _ = flow.typed("budget")
        XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [new]))
        XCTAssertEqual(flow.scopeBar, BackupsFlow.ScopeBar(scope: .thisBackup, allTitle: "All Home Backups", isRunning: true, share: nil, words: nil, button: .stop))
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(title(flow), "Searching “Home”")
        XCTAssertEqual(subtitle(flow), "Home, " + time(new))
        XCTAssertFalse(flow.showsFacts(reportOf: nil))
        XCTAssertNil(flow.emptyWords(isAsking: false))
        // The sidebar has every backup, and the one that is searched shows as picked.
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old, containers])
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        found(&flow, hit("/sub/budget.txt", [new]))
        XCTAssertEqual(flow.results.map { $0.name }, ["budget.txt"])
        found(&flow, [searched(new)], ended: .done)
        XCTAssertEqual(flow.scopeBar, BackupsFlow.ScopeBar(scope: .thisBackup, allTitle: "All Home Backups", isRunning: false, share: nil, words: nil, button: nil))
    }

    func testAllBackupsAreSearched() {
        var flow = opened()
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        XCTAssertEqual(flow.choose(.all, home: home), .search(text: "budget", backups: [new, mid, old]))
        XCTAssertEqual(title(flow), "Searching “Home”")
        XCTAssertEqual(subtitle(flow), "All Home Backups")
        found(&flow, [searched(new)])
        XCTAssertEqual(flow.scopeBar?.words, "1 of 3 backups")
        XCTAssertEqual(flow.scopeBar?.share ?? 0, 1.0 / 3, accuracy: 0.001)
        XCTAssertEqual(flow.scopeBar?.button, .stop)
        XCTAssertNil(flow.emptyWords(isAsking: false))
        found(&flow, [searched(mid), searched(old)], ended: .done)
        XCTAssertEqual(flow.scopeBar, BackupsFlow.ScopeBar(scope: .all, allTitle: "All Home Backups", isRunning: false, share: nil, words: nil, button: nil))
        XCTAssertEqual(flow.emptyWords(isAsking: false), "No results for “budget”")
        XCTAssertEqual(subtitle(flow), "All Home Backups")
        XCTAssertEqual(listedInTheSidebar(flow), [])
    }

    func testAStoppedSearchGoesOn() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [new, mid]) + [searched(new)])
        flow.stopSearch()
        XCTAssertEqual(flow.scopeBar, BackupsFlow.ScopeBar(scope: .all, allTitle: "All Home Backups", isRunning: false, share: nil, words: "Stopped at 1 of 3 backups", button: .goOn))
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid])
        // Continue is about the search that stands, whatever is in the field by now.
        _ = flow.typed("budget 2")
        XCTAssertEqual(flow.goOnSearching(), .search(text: "budget", backups: [mid, old]))
        XCTAssertEqual(flow.scopeBar?.words, "1 of 3 backups")
        found(&flow, hit("/budget.txt", [mid, old]) + [searched(mid), searched(old)], ended: .done)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        var one = opened()
        _ = one.typed("budget")
        _ = one.searchNow(home: home)
        one.stopSearch()
        XCTAssertEqual(one.scopeBar?.words, "Stopped")
        XCTAssertEqual(one.scopeBar?.button, .goOn)
        XCTAssertEqual(one.goOnSearching(), .search(text: "budget", backups: [new]))
    }

    func testABackupThatCouldNotBeRead() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, [searched(new)], ended: .failed("host is down"))
        XCTAssertEqual(flow.scopeBar, BackupsFlow.ScopeBar(scope: .all, allTitle: "All Home Backups", isRunning: false, share: nil, words: "Stopped at 1 of 3 backups", button: nil))
        XCTAssertEqual(flow.searchProblem?.words, "host is down")
        // The line is above the results alone.
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertNil(flow.searchProblem)
        XCTAssertEqual(flow.goForward(), .shown)
        // "Try Again" goes on with the backups that are left.
        XCTAssertEqual(flow.goOnSearching(), .search(text: "budget", backups: [mid, old]))
        XCTAssertNil(flow.searchProblem)
    }

    func testTheLinesAboutWhatIsMissingAreAboveTheResultsAlone() {
        var flow = opened()
        _ = flow.typed("a")
        _ = flow.searchNow(home: home)
        found(&flow, [searched(new, more: true)], ended: .done)
        XCTAssertEqual(flow.missingLines, ["Showing the first 5,000 results of each backup."])
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.missingLines, [])
    }

    func testTheTextIsChangedAndReturnIsNotPressed() {
        var flow = withResults()
        XCTAssertNil(flow.typed("budge"))
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.results.count, 2)
        XCTAssertEqual(flow.search?.text, "budget")
        XCTAssertEqual(title(flow), "Searching “Home”")
        XCTAssertEqual(flow.scopeBar?.scope, .all)
        // A click on the other choice searches there at once, for what is in the field.
        XCTAssertEqual(flow.choose(.thisBackup, home: home), .search(text: "budge", backups: [new]))
        XCTAssertEqual(flow.results, [])
        XCTAssertEqual(flow.choose(.thisBackup, home: home), .nothing)
    }

    /// The search goes on while a folder is looked at, and Back brings its results back.
    func testAFolderIsLookedAtMeanwhile() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/sub/budget.txt", [new, mid]) + [searched(new)])
        _ = flow.pick(row: row(flow, mid))
        flow.selectResults([home + "/sub/budget.txt"])
        answer(&flow, flow.showEnclosing())
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(title(flow), "sub")
        XCTAssertTrue(flow.showsFacts(reportOf: nil))
        // The sidebar has every backup again, and the line with the choices is the results' own. That the search goes on is told by
        // the small spinner alone.
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        XCTAssertNil(flow.scopeBar)
        XCTAssertTrue(flow.searchesUnseen)
        found(&flow, hit("/sub/budget.txt", [old]) + [searched(mid)])
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertTrue(flow.showsResults)
        XCTAssertFalse(flow.searchesUnseen)
        XCTAssertEqual(flow.scopeBar?.words, "2 of 3 backups")
        XCTAssertEqual(flow.scopeBar?.button, .stop)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        XCTAssertEqual(flow.resultSelection, [home + "/sub/budget.txt"])
        // The same from the results of one backup. In a folder a click on a backup is as without a search, and Back leads to the results.
        var one = withResults(.thisBackup)
        answer(&one, one.openResult(home + "/budgets"))
        XCTAssertFalse(one.showsResults)
        XCTAssertFalse(one.searchesUnseen, "it is over")
        let other = click(&one, mid)
        XCTAssertEqual(other.search, .nothing)
        answer(&one, other.folders)
        XCTAssertFalse(one.showsResults)
        XCTAssertEqual(one.picked?.id, mid)
        XCTAssertEqual(one.goForward(), .shown)
        XCTAssertFalse(one.showsResults, "nothing was ahead")
        XCTAssertEqual(one.goBack(), .shown)
        XCTAssertTrue(one.showsResults)
        XCTAssertEqual(one.pickedRow, row(one, new))
    }

    func testARestoresPageIsLookedAtMeanwhile() {
        var flow = opened()
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        flow.showsReport = true
        XCTAssertNil(flow.scopeBar)
        XCTAssertFalse(flow.searchesUnseen, "the page has no path and no spinner beside it")
        XCTAssertFalse(flow.showsResults)
        XCTAssertNil(flow.pickedRow, "the page isn't about a backup")
        XCTAssertTrue(flow.search?.isRunning ?? false)
        XCTAssertNil(flow.emptyWords(isAsking: false))
        XCTAssertEqual(flow.escape(isAsking: true), .closeReport)
        // Return in the field brings the results back too, and asks nothing while the same search runs.
        XCTAssertEqual(flow.searchNow(home: home), .shown)
        XCTAssertFalse(flow.showsReport)
        XCTAssertTrue(flow.showsResults)
        // A click on the backup that is searched leaves the page, and the search goes on.
        flow.showsReport = true
        let back = click(&flow, new)
        XCTAssertEqual(back.folders, .shown)
        XCTAssertEqual(back.search, .nothing)
        XCTAssertFalse(flow.showsReport)
        XCTAssertTrue(flow.showsResults)
        XCTAssertTrue(flow.search?.isRunning ?? false)
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        // One on another backup searches that one, as without the page.
        flow.showsReport = true
        XCTAssertEqual(click(&flow, mid).search, .search(text: "budget", backups: [mid]))
        XCTAssertFalse(flow.showsReport)
        XCTAssertTrue(flow.showsResults)
    }

    /// The total stays as it was. Return on the same text searches the new one too, and nothing else again.
    func testANewBackupArrives() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [new, mid, old]) + [searched(new), searched(mid)])
        let more = snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]
        XCTAssertEqual(listed(&flow, more), .shown)
        XCTAssertEqual(flow.scopeBar?.words, "2 of 3 backups")
        // While it runs, Return only shows it.
        XCTAssertEqual(flow.searchNow(home: home), .shown)
        found(&flow, [searched(old)], ended: .done)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [newest]))
        XCTAssertEqual(flow.scopeBar?.words, "3 of 4 backups")
        found(&flow, hit("/budget.txt", [newest]) + [searched(newest)], ended: .done)
        XCTAssertEqual(listedInTheSidebar(flow), [newest, new, mid, old])
        XCTAssertEqual(flow.searchNow(home: home), .shown)
    }

    /// Backups that a cleanup removed leave the sidebar with their results, also when the search still runs and hands them back.
    func testBackupsThatAreGone() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [new, old]) + hit("/old budget.txt", [old]))
        var running = flow.search!
        _ = listed(&flow, snapshots.filter { $0.id != old })
        XCTAssertEqual(listedInTheSidebar(flow), [new])
        running.take(searched(new), disk: FakeDisk())
        flow.found(running)
        XCTAssertEqual(listedInTheSidebar(flow), [new])
        XCTAssertEqual(flow.scopeBar?.words, "1 of 2 backups")
        // What was kept for the same text loses them too, and the one that was picked there.
        var kept = withResults()
        _ = kept.pick(row: row(kept, old))
        _ = kept.typed("")
        _ = listed(&kept, snapshots.filter { $0.id != old })
        _ = kept.typed("budget")
        XCTAssertEqual(kept.searchNow(home: home), .stop)
        XCTAssertEqual(listedInTheSidebar(kept), [new, mid])
        XCTAssertEqual(subtitle(kept), "Home, " + time(new))
        XCTAssertEqual(kept.results.count, 2)
        // The one backup that was searched is gone: nothing of it is left on screen.
        var one = withResults(.thisBackup)
        _ = listed(&one, snapshots.filter { $0.id != new })
        XCTAssertEqual(one.results, [])
        XCTAssertEqual(one.emptyWords(isAsking: false), "This backup is no longer available")
        // The same when the search had been stopped.
        var stopped = opened()
        _ = stopped.typed("budget")
        _ = stopped.searchNow(home: home)
        stopped.stopSearch()
        XCTAssertNil(stopped.emptyWords(isAsking: false))
        _ = listed(&stopped, snapshots.filter { $0.id != new })
        XCTAssertEqual(stopped.emptyWords(isAsking: false), "This backup is no longer available")
    }

    /// The app puts the results in order off the main thread. By the time it hands them over the owner can have picked another backup
    /// or another order, and a cleanup can have removed the backup.
    func testResultsThatWerePutInOrderBefore() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/budget old.txt", [old]))
        var running = flow.search!
        for line in hit("/budget.txt", [new]) + hit("/budget.big", [new], size: 90) + hit("/budget.old", [old]) { running.take(line, disk: FakeDisk()) }
        XCTAssertEqual(flow.shown(in: running), new)
        // Upside down, to tell them from an order of the flow's own.
        let sorted = Array(FolderBrowser.sorted(running.rows(in: new), by: flow.resultSort).reversed())
        var asItIs = flow
        XCTAssertTrue(asItIs.found(running, sorted: sorted, of: new, by: flow.resultSort))
        XCTAssertEqual(asItIs.results, sorted)
        var order = flow
        order.sortResults(by: FolderBrowser.Sort(column: .size, ascending: false))
        XCTAssertTrue(order.found(running, sorted: sorted, of: new, by: flow.resultSort))
        XCTAssertEqual(order.results.map { $0.name }, ["budget.big", "budget.txt"])
        var picked = flow
        _ = picked.pick(row: row(picked, old))
        XCTAssertEqual(picked.shown(in: running), old)
        XCTAssertTrue(picked.found(running, sorted: sorted, of: new, by: flow.resultSort))
        XCTAssertEqual(picked.results.map { $0.name }, ["budget old.txt", "budget.old"])
        var gone = flow
        _ = listed(&gone, snapshots.filter { $0.id != new })
        XCTAssertTrue(gone.found(running, sorted: sorted, of: new, by: flow.resultSort))
        XCTAssertEqual(gone.results.map { $0.name }, ["budget old.txt", "budget.old"])
    }

    /// Most of what comes is about other backups than the one that shows: the list stays as it is then, and isn't drawn anew.
    func testTheListIsDrawnAnewOnlyWhenItChanged() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [new]))
        var running = flow.search!
        for line in hit("/budget.txt", [mid, old]) + [searched(new)] { running.take(line, disk: FakeDisk()) }
        XCTAssertFalse(flow.found(running))
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        XCTAssertEqual(flow.scopeBar?.words, "1 of 3 backups")
        for line in hit("/budgets", [new], .folder) { running.take(line, disk: FakeDisk()) }
        XCTAssertTrue(flow.found(running))
        XCTAssertEqual(flow.results.map { $0.name }, ["budget.txt", "budgets"])
    }

    /// The backup beneath the results is gone: the nearest takes its place there, and the results stay on screen.
    func testTheBackupBeneathTheResultsIsGone() {
        var flow = withResults()
        answer(&flow, listed(&flow, snapshots.filter { $0.id != new }))
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(flow.folderNotes, [])
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.folderNotes.count, 1)
        XCTAssertEqual(flow.folderNotes.first?.hasSuffix("Showing the closest one."), true)
    }

    /// A folder was double-clicked, and its backup is gone by the next list: the nearest one's folder shows, and Back leads to the results.
    func testTheBackupOfAFolderOnItsWayIsGone() {
        var flow = withResults()
        XCTAssertNotEqual(flow.openResult(home + "/budgets"), .shown)
        answer(&flow, listed(&flow, snapshots.filter { $0.id != new }))
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(flow.folderNotes.count, 1)
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertTrue(flow.showsResults)
    }

    // MARK: - the field

    /// An empty field ends the search, and what was found is kept for the same text, with the choice that it was found with.
    func testTheFieldIsEmptied() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, old))
        XCTAssertEqual(flow.typed(""), .shown)
        XCTAssertNil(flow.scopeBar)
        XCTAssertFalse(flow.showsResults)
        XCTAssertFalse(flow.canGoBack)
        XCTAssertFalse(flow.canGoForward)
        XCTAssertEqual(title(flow), "Home")
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        _ = flow.typed("x")
        _ = flow.typed("budget")
        XCTAssertEqual(flow.searchNow(home: home), .stop)
        XCTAssertEqual(flow.scopeBar?.scope, .all)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        XCTAssertEqual(subtitle(flow), "Home, " + time(old))
        XCTAssertEqual(flow.results.map { $0.size }, [7, nil])
        // Stopped by the empty field, it goes on where it was.
        var running = opened()
        searchAll(&running)
        found(&running, [searched(new)])
        XCTAssertEqual(running.typed(""), .shown)
        _ = running.typed("budget")
        XCTAssertEqual(running.searchNow(home: home), .search(text: "budget", backups: [mid, old]))
    }

    /// Where to look can't be seen before the results, and all backups take minutes: a search begins with one backup then. While the
    /// choice is on screen it stands for the next text too.
    func testWhereANewSearchLooks() {
        var over = withResults()
        _ = over.typed("plan")
        XCTAssertEqual(over.searchNow(home: home), .search(text: "plan", backups: [new, mid, old]))
        // A folder is on screen, a restore's page, or nothing of a search any more.
        var folder = withResults()
        _ = folder.pick(row: row(folder, old))
        answer(&folder, folder.openResult(home + "/budgets"))
        XCTAssertFalse(folder.showsResults)
        _ = folder.typed("plan")
        XCTAssertEqual(folder.searchNow(home: home), .search(text: "plan", backups: [old]))
        XCTAssertEqual(folder.scopeBar?.scope, .thisBackup)
        var page = withResults()
        page.showsReport = true
        _ = page.typed("plan")
        XCTAssertEqual(page.searchNow(home: home), .search(text: "plan", backups: [new]))
        var emptied = withResults()
        _ = emptied.typed("")
        _ = emptied.typed("plan")
        XCTAssertEqual(emptied.searchNow(home: home), .search(text: "plan", backups: [new]))
        // Return on the text that was searched for last shows what was found, from the folder and from the page too.
        var again = withResults()
        answer(&again, again.openResult(home + "/budgets"))
        XCTAssertEqual(again.searchNow(home: home), .shown)
        XCTAssertEqual(again.scopeBar?.scope, .all)
        again.showsReport = true
        XCTAssertEqual(again.searchNow(home: home), .shown)
        XCTAssertEqual(again.scopeBar?.scope, .all)
        // One backup was searched last: another one is on screen now, and that one is searched. What was found in all doesn't come in
        // its place.
        var last = withResults()
        _ = last.choose(.thisBackup, home: home)
        answer(&last, last.leaveResults())
        answer(&last, last.pick(row: row(last, mid)))
        XCTAssertEqual(last.searchNow(home: home), .search(text: "budget", backups: [mid]))
    }

    func testReturnWithoutATextOrABackup() {
        var flow = opened()
        XCTAssertEqual(flow.searchNow(home: home), .nothing)
        XCTAssertFalse(flow.showsResults)
        var empty = BackupsFlow()
        empty.windowOpened()
        _ = listed(&empty, [])
        _ = empty.typed("a")
        XCTAssertEqual(empty.searchNow(home: home), .nothing)
        XCTAssertFalse(empty.showsResults)
        XCTAssertNil(empty.scopeBar, "there is nothing to choose between")
        // No name has a "/". A search that ran before is over all the same.
        for scope in BackupSearch.Scope.allCases {
            var slash = withResults(scope)
            _ = slash.typed("sub/budget")
            XCTAssertEqual(slash.searchNow(home: home), .stop)
            XCTAssertEqual(slash.emptyWords(isAsking: false), "No results for “sub/budget”")
            XCTAssertEqual(slash.searchNow(home: home), .shown, "and nothing to go on with")
            XCTAssertEqual(subtitle(slash), scope == .all ? "All Home Backups" : "Home, " + time(new))
        }
    }

    /// The same text in another backup is another search.
    func testTheSameTextInAnotherBackup() {
        var flow = withResults(.thisBackup)
        answer(&flow, flow.leaveResults())
        answer(&flow, flow.pick(row: row(flow, mid)))
        XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [mid]))
        XCTAssertEqual(flow.results, [])
        XCTAssertEqual(subtitle(flow), "Home, " + time(mid))
    }

    /// Another set's backup: its own set is searched, and the results of the first one stand until Return.
    func testAnotherSetsBackup() {
        var flow = withResults()
        answer(&flow, flow.leaveResults())
        answer(&flow, flow.pick(row: row(flow, containers)))
        XCTAssertNil(flow.scopeBar)
        XCTAssertEqual(flow.goForward(), .shown)
        XCTAssertEqual(flow.scopeBar?.allTitle, "All Home Backups")
        XCTAssertEqual(title(flow), "Searching “Home”")
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [containers]))
        XCTAssertEqual(title(flow), "Searching “Containers”")
        XCTAssertEqual(flow.scopeBar?.allTitle, "All Containers Backups")
    }

    /// The title says which set was searched, and Return and the other choice stay with that one, whatever is beneath the results: also
    /// when the backup that the search was asked from is gone.
    func testReturnStaysWithTheSetOfTheResults() {
        for scope in BackupSearch.Scope.allCases {
            var flow = withResults(scope)
            answer(&flow, flow.leaveResults())
            answer(&flow, flow.pick(row: row(flow, containers)))
            XCTAssertEqual(flow.goForward(), .shown)
            _ = listed(&flow, snapshots.filter { $0.id != new })
            XCTAssertEqual(flow.picked?.id, containers)
            XCTAssertEqual(title(flow), "Searching “Home”")
            XCTAssertEqual(flow.scopeBar?.allTitle, "All Home Backups")
            if scope == .all {
                XCTAssertEqual(flow.searchNow(home: home), .shown)
                XCTAssertEqual(title(flow), "Searching “Home”")
                XCTAssertEqual(flow.choose(.thisBackup, home: home), .search(text: "budget", backups: [mid]))
            } else {
                // "This Backup" is the newest one of that set then.
                XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [mid]))
            }
        }
    }

    /// Return is the last word: a backup that was clicked, and isn't there yet, is the one that is searched, and its folder comes
    /// beneath the new results.
    func testReturnWhileAClickedBackupIsOnItsWay() {
        // Over results the click has searched it already.
        var flow = withResults(.thisBackup)
        _ = click(&flow, mid)
        XCTAssertEqual(flow.searchNow(home: home), .shown)
        XCTAssertEqual(subtitle(flow), "Home, " + time(mid))
        found(&flow, hit("/budget.txt", [mid]) + [searched(mid)], ended: .done)
        XCTAssertEqual(flow.results.count, 1)
        // From a folder: Esc leads to the backup that was clicked.
        var folder = opened()
        let other = folder.pick(row: folder.sidebar.row(of: old))
        _ = folder.typed("budget")
        XCTAssertEqual(folder.searchNow(home: home), .search(text: "budget", backups: [old]))
        answer(&folder, other)
        XCTAssertTrue(folder.showsResults)
        answer(&folder, folder.leaveResults())
        XCTAssertFalse(folder.showsResults)
        XCTAssertEqual(folder.picked?.id, old)
        // The one that was clicked is gone by the next list: the one from before it stays.
        var gone = opened()
        _ = gone.pick(row: gone.sidebar.row(of: old))
        _ = gone.typed("budget")
        _ = gone.searchNow(home: home)
        answer(&gone, listed(&gone, snapshots.filter { $0.id != old }))
        XCTAssertTrue(gone.showsResults)
        XCTAssertEqual(gone.leaveResults(), .shown)
        XCTAssertEqual(gone.picked?.id, new)
        // A folder that was double-clicked is on its way, and all backups are searched: it takes nothing off the screen either.
        var all = withResults()
        let opening = all.openResult(home + "/budgets")
        XCTAssertNotEqual(opening, .shown)
        XCTAssertEqual(all.searchNow(home: home), .shown)
        answer(&all, opening)
        XCTAssertTrue(all.showsResults)
        XCTAssertFalse(all.canGoForward)
        answer(&all, all.goBack())
        XCTAssertFalse(all.showsResults, "nor is it a place that was gone to")
    }

    /// Return before the list of the backups is read: the search begins once it is, for the text that Return was pressed with.
    func testReturnBeforeTheListIsRead() {
        var flow = BackupsFlow()
        flow.windowOpened()
        _ = flow.typed("budget")
        XCTAssertEqual(flow.searchNow(home: home), .nothing)
        XCTAssertTrue(flow.searchWaitsForTheList)
        _ = listed(&flow)
        XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [new]))
        XCTAssertFalse(flow.searchWaitsForTheList)
        // Another text, or none, wants its own Return.
        for text in ["budge", ""] {
            var changed = BackupsFlow()
            changed.windowOpened()
            _ = changed.typed("budget")
            _ = changed.searchNow(home: home)
            _ = changed.typed(text)
            XCTAssertFalse(changed.searchWaitsForTheList)
        }
        var empty = BackupsFlow()
        empty.windowOpened()
        _ = empty.searchNow(home: home)
        XCTAssertFalse(empty.searchWaitsForTheList)
        var closed = BackupsFlow()
        closed.windowOpened()
        _ = closed.typed("budget")
        _ = closed.searchNow(home: home)
        closed.windowClosed()
        XCTAssertFalse(closed.searchWaitsForTheList)
    }

    /// The set was taken out of the settings while its results show: the title names none.
    func testTheTitleOfASetThatIsGone() {
        var flow = withResults()
        _ = listed(&flow, [])
        XCTAssertEqual(title(flow), "Backups")
    }

    /// Beneath the title of a search of one backup is that backup, not the one beneath the results. Once it is gone nothing is.
    func testTheBackupBeneathTheTitleIsTheOneThatWasSearched() {
        var flow = withResults(.thisBackup)
        answer(&flow, flow.leaveResults())
        answer(&flow, flow.pick(row: row(flow, mid)))
        XCTAssertEqual(flow.goForward(), .shown)
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(subtitle(flow), "Home, " + time(new))
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        _ = listed(&flow, snapshots.filter { $0.id != new })
        XCTAssertEqual(subtitle(flow), "")
    }

    /// Return before the first folder is read, and after it couldn't be: the search is of the backup that was clicked, or of the
    /// newest one, and the folder comes beneath the results.
    func testReturnBeforeTheFirstFolderIsThere() {
        var flow = BackupsFlow()
        flow.windowOpened()
        _ = listed(&flow)
        let click = flow.pick(row: flow.sidebar.row(of: mid))
        _ = flow.typed("budget")
        XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [mid]))
        XCTAssertTrue(flow.showsResults)
        XCTAssertFalse(flow.canGoBack)
        XCTAssertTrue(flow.browser.isWaiting, "the first folder of all is read on beneath them")
        answer(&flow, click)
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.picked?.id, mid)
        found(&flow, [searched(mid)], ended: .done)
        XCTAssertEqual(flow.escape(isAsking: false), .leaveResults)
        XCTAssertEqual(flow.leaveResults(), .shown)
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(title(flow), "Home")
        XCTAssertFalse(flow.canGoBack)
        // Esc before the folder is there leaves the results too.
        var early = BackupsFlow()
        early.windowOpened()
        let first = listed(&early)
        _ = early.typed("budget")
        _ = early.searchNow(home: home)
        early.stopSearch()
        XCTAssertEqual(early.escape(isAsking: true), .leaveResults)
        _ = early.leaveResults()
        XCTAssertFalse(early.showsResults)
        // Forward to them and back once more: there still is no folder behind them.
        _ = early.goForward()
        XCTAssertTrue(early.showsResults)
        XCTAssertFalse(early.canGoBack)
        _ = early.leaveResults()
        XCTAssertFalse(early.showsResults)
        answer(&early, first)
        XCTAssertEqual(title(early), "Home")
        XCTAssertFalse(early.showsResults)
        // The first folder couldn't be read.
        var unread = BackupsFlow()
        unread.windowOpened()
        _ = listed(&unread)
        unread.failed()
        _ = unread.typed("budget")
        XCTAssertEqual(unread.searchNow(home: home), .search(text: "budget", backups: [new]))
        XCTAssertEqual(unread.scopeBar?.allTitle, "All Home Backups")
        XCTAssertEqual(title(unread), "Searching “Home”")
        // A click on another backup: nothing lies beneath the results, and the way out asks for that one's folder, the first of all.
        _ = self.click(&unread, mid)
        XCTAssertFalse(unread.canGoBack)
        answer(&unread, unread.leaveResults())
        XCTAssertFalse(unread.showsResults)
        XCTAssertEqual(title(unread), "Home")
        XCTAssertEqual(unread.picked?.id, mid)
        XCTAssertEqual(unread.goForward(), .shown)
        XCTAssertTrue(unread.showsResults)
        // The backup that was shown is gone, and the next one couldn't be read: the search stays with the set that was shown.
        var other = opened()
        answer(&other, other.pick(row: other.sidebar.row(of: containers)))
        let second = WindowTest.snapshot("ffffffff66", "2026-12-26T12:30:00Z", paths: [home + "/Library/Containers"])
        _ = listed(&other, snapshots.filter { $0.id != containers } + [second])
        other.failed()
        XCTAssertNil(other.picked)
        _ = other.typed("budget")
        XCTAssertEqual(other.searchNow(home: home), .search(text: "budget", backups: ["ffffffff66"]))
    }

    /// It is about the folder, which isn't on screen while the results are.
    func testTheLineAboutAnotherSetIsNotAboveTheResults() {
        var flow = opened()
        answer(&flow, flow.go(to: home + "/Library/Containers"))
        XCTAssertNotNil(flow.otherSetLine(calendar: WindowTest.calendar, locale: WindowTest.locale))
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        XCTAssertNil(flow.otherSetLine(calendar: WindowTest.calendar, locale: WindowTest.locale))
    }

    /// Nothing of a search outlasts the window, neither what stood nor what was kept.
    func testTheWindowIsClosed() {
        for isEmptied in [false, true] {
            var flow = withResults()
            if isEmptied { _ = flow.typed("") }
            flow.windowClosed()
            XCTAssertEqual(flow.searchText, "")
            XCTAssertNil(flow.search)
            XCTAssertFalse(flow.showsResults)
            XCTAssertFalse(flow.canGoBack)
            flow.windowOpened()
            _ = listed(&flow)
            _ = flow.typed("budget")
            XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [new]))
            XCTAssertEqual(flow.choose(.all, home: home), .search(text: "budget", backups: [new, mid, old]))
        }
    }

    // MARK: - the sidebar after a search of all backups

    /// It has the backups with results as they are found, and no other set's. The newest is picked, until the owner picks one.
    func testTheSidebarHasTheBackupsWithResults() {
        var flow = opened()
        searchAll(&flow)
        XCTAssertEqual(listedInTheSidebar(flow), [])
        XCTAssertEqual(flow.shownSidebar.sections.map { $0.title }, ["Home"])
        XCTAssertNil(flow.pickedRow)
        found(&flow, hit("/budget.txt", [old]))
        XCTAssertEqual(listedInTheSidebar(flow), [old])
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        XCTAssertEqual(flow.results.map { $0.size }, [4])
        found(&flow, hit("/budget.txt", [new], size: 9) + hit("/budgets", [new], .folder))
        XCTAssertEqual(listedInTheSidebar(flow), [new, old])
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        XCTAssertEqual(subtitle(flow), "Home, " + time(new))
        XCTAssertEqual(flow.results.map { $0.size }, [9, nil])
        XCTAssertEqual(flow.countText, "2 items")
        // The backup whose folder is beneath the results is another matter.
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        XCTAssertEqual(flow.pickedRow, row(flow, new))
    }

    /// The results of the backup that is clicked, with the same rows selected, as far as it has them. The folder beneath them stays
    /// where it was.
    func testAClickOnABackupShowsItsResults() {
        var flow = withResults()
        let file = home + "/sub/budget.txt", folder = home + "/budgets", link = home + "/budget link"
        XCTAssertEqual(flow.results.map { $0.path }, [file, folder])
        flow.selectResults([file, folder])
        XCTAssertEqual(flow.pick(row: row(flow, old)), .shown)
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        XCTAssertEqual(subtitle(flow), "Home, " + time(old))
        XCTAssertEqual(flow.results.map { $0.size }, [7, nil])
        XCTAssertEqual(flow.resultSelection, [file, folder])
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertEqual(flow.pick(row: row(flow, mid)), .shown)
        XCTAssertEqual(flow.results.map { $0.path }, [link, file, folder])
        flow.selectResults([link, file])
        _ = flow.pick(row: row(flow, new))
        XCTAssertEqual(flow.resultSelection, [file], "that backup has no such link")
        // Esc brings back what was there before the search.
        XCTAssertEqual(flow.leaveResults(), .shown)
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        XCTAssertEqual(title(flow), "Home")
    }

    /// Rows under the owner's hands stay: once one is selected, a newer backup with results doesn't take the list's place.
    func testASelectedResultKeepsItsBackup() {
        var flow = opened()
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [mid]))
        flow.selectResults([home + "/budget.txt"])
        found(&flow, hit("/budget.txt", [new], size: 9))
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid])
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        XCTAssertEqual(flow.results.map { $0.size }, [4])
        XCTAssertEqual(flow.lookTarget?.backup, mid)
        // Nothing is selected any more: it still is the one that the owner was at.
        flow.selectResults([])
        found(&flow, [searched(new)])
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        // The copy that takes the helper's lines was made before the owner picked one.
        var clicked = opened()
        searchAll(&clicked)
        found(&clicked, hit("/budget.txt", [new, old]))
        var copy = clicked.search!
        _ = clicked.pick(row: row(clicked, old))
        copy.take(searched(new), disk: FakeDisk())
        clicked.found(copy)
        XCTAssertEqual(clicked.pickedRow, row(clicked, old))
    }

    /// "This Backup" is the one that is picked in the sidebar. Back at all of them nothing is searched twice, and the same one is picked.
    func testTheOtherChoiceAndBack() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, old))
        XCTAssertEqual(flow.choose(.thisBackup, home: home), .search(text: "budget", backups: [old]))
        XCTAssertEqual(subtitle(flow), "Home, " + time(old))
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        found(&flow, hit("/sub/budget.txt", [old], size: 7) + [searched(old)], ended: .done)
        XCTAssertEqual(flow.choose(.all, home: home), .stop)
        XCTAssertEqual(flow.scopeBar?.scope, .all)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        XCTAssertEqual(flow.results.map { $0.size }, [7, nil])
        XCTAssertEqual(flow.choose(.thisBackup, home: home), .stop)
        XCTAssertEqual(flow.results.map { $0.size }, [7])
        // Also after the field was emptied both are there still.
        _ = flow.typed("")
        _ = flow.typed("budget")
        answer(&flow, flow.pick(row: row(flow, old)))
        XCTAssertEqual(flow.searchNow(home: home), .stop)
        XCTAssertEqual(flow.scopeBar?.scope, .thisBackup)
        XCTAssertEqual(flow.choose(.all, home: home), .stop)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        // Without a result anywhere "This Backup" is the one that they were asked from.
        var none = opened()
        answer(&none, none.pick(row: row(none, mid)))
        searchAll(&none)
        found(&none, [searched(new), searched(mid), searched(old)], ended: .done)
        XCTAssertEqual(none.choose(.thisBackup, home: home), .search(text: "budget", backups: [mid]))
        // One that still ran goes on with what was left.
        var running = opened()
        searchAll(&running)
        found(&running, [searched(new)])
        XCTAssertEqual(running.choose(.thisBackup, home: home), .search(text: "budget", backups: [new]))
        XCTAssertEqual(running.choose(.all, home: home), .search(text: "budget", backups: [mid, old]))
        XCTAssertEqual(running.scopeBar?.words, "1 of 3 backups")
        // What was found for another text doesn't come back.
        var other = withResults()
        _ = other.choose(.thisBackup, home: home)
        _ = other.typed("plan")
        XCTAssertEqual(other.choose(.all, home: home), .search(text: "plan", backups: [new, mid, old]))
    }

    /// The picked one is gone, as after a cleanup: the newest with results shows, with nothing selected in it, so that nothing is taken
    /// from another backup than the one that was looked at.
    func testAPickedBackupThatIsGone() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, old))
        flow.selectResults([home + "/sub/budget.txt"])
        // One that isn't picked is gone: nothing else changes.
        var other = flow
        _ = listed(&other, snapshots.filter { $0.id != mid })
        XCTAssertEqual(listedInTheSidebar(other), [new, old])
        XCTAssertEqual(other.pickedRow, row(other, old))
        XCTAssertEqual(other.resultSelection, [home + "/sub/budget.txt"])
        _ = listed(&flow, snapshots.filter { $0.id != old })
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        XCTAssertEqual(flow.results.map { $0.size }, [9, nil])
        XCTAssertEqual(flow.resultSelection, [])
        XCTAssertFalse(flow.canOfferRestore)
    }

    /// A day has only its backups with results. When a newer one of them comes, the picked one is an hour of that day, and the day opens,
    /// or no row would show as picked. A day that the owner closes stays closed.
    func testADayWithSeveralBackups() {
        var flow = opened()
        answer(&flow, listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]))
        let day = flow.sidebar.sections[0].days[0].id
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [new]))
        XCTAssertEqual(flow.shownSidebar.sections[0].days[0].hours, [])
        XCTAssertEqual(flow.pickedRow, day)
        flow.selectResults([home + "/budget.txt"])
        found(&flow, hit("/budget.txt", [newest], size: 9))
        XCTAssertEqual(flow.shownSidebar.sections[0].days[0].hours.map { $0.id }, [newest, new])
        XCTAssertTrue(flow.openDays.contains(day))
        XCTAssertEqual(flow.pickedRow, new)
        flow.openDays.remove(day)
        found(&flow, hit("/budgets", [new], .folder))
        XCTAssertFalse(flow.openDays.contains(day))
        XCTAssertEqual(flow.pick(row: day), .shown)
        XCTAssertEqual(flow.results.map { $0.size }, [9])
        XCTAssertEqual(flow.pickedRow, day)
        // The same when the newer one comes while a folder is looked at.
        var folder = opened()
        answer(&folder, listed(&folder, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]))
        searchAll(&folder)
        found(&folder, hit("/budgets", [new], .folder))
        folder.selectResults([home + "/budgets"])
        answer(&folder, folder.openResult(home + "/budgets"))
        folder.openDays = []
        found(&folder, hit("/budgets", [newest], .folder))
        XCTAssertEqual(folder.goBack(), .shown)
        XCTAssertEqual(folder.pickedRow, new)
        XCTAssertTrue(folder.openDays.contains(day))
    }

    /// A day's row stands for its newest backup with results, not for its newest.
    func testADayWhoseNewestBackupHasNone() {
        var flow = opened()
        answer(&flow, listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-27T15:00:00Z")]))
        let day = flow.sidebar.day(of: mid)!
        XCTAssertEqual(day.newest.id, newest)
        searchAll(&flow)
        found(&flow, hit("/budget.txt", [new]) + hit("/budget.txt", [mid], size: 9))
        XCTAssertEqual(flow.pick(row: day.id), .shown)
        XCTAssertEqual(subtitle(flow), "Home, " + time(mid))
        XCTAssertEqual(flow.results.map { $0.size }, [9])
        XCTAssertEqual(flow.pickedRow, day.id)
    }

    /// A folder was double-clicked and is on its way, and then another backup is clicked: that one's results show, and the folder takes
    /// nothing off the screen.
    func testAClickOnABackupWhileAFolderIsOnItsWay() {
        var flow = withResults()
        let opening = flow.openResult(home + "/budgets")
        XCTAssertNotEqual(opening, .shown)
        XCTAssertEqual(flow.pickedRow, row(flow, new), "the one that the folder is from")
        XCTAssertEqual(flow.pick(row: row(flow, old)), .shown)
        answer(&flow, opening)
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
    }

    /// The same in a search of one backup: the other one is searched.
    func testAClickInASearchOfOneWhileAFolderIsOnItsWay() {
        var flow = withResults(.thisBackup)
        let opening = flow.openResult(home + "/budgets")
        XCTAssertNotEqual(opening, .shown)
        let step = click(&flow, mid)
        XCTAssertEqual(step.search, .search(text: "budget", backups: [mid]))
        XCTAssertFalse(flow.browser.isWaiting)
        answer(&flow, opening)
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
    }

    /// Then Esc: the folder from before the search, in the backup that it was shown in. The one that was double-clicked is forgotten.
    func testEscAfterAFolderThatWasForgotten() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, mid))
        let opening = flow.openResult(home + "/budgets")
        _ = flow.pick(row: row(flow, old))
        answer(&flow, opening)
        answer(&flow, flow.leaveResults())
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertEqual(flow.browser.shown, home)
    }

    /// While a menu is open over a row, the list stays with its backup, whatever is found in a newer one: what is chosen in the menu is
    /// done with that file. If the backup is gone by then, the list says another one, and nothing is done.
    func testTheListStaysWithItsBackupWhileAMenuIsOpen() {
        var flow = opened()
        XCTAssertEqual(flow.listedBackup, new, "a folder's list")
        searchAll(&flow)
        XCTAssertNil(flow.listedBackup)
        found(&flow, hit("/budget.txt", [old]))
        flow.stayWithTheResults()
        found(&flow, hit("/budget.txt", [mid], size: 9))
        XCTAssertEqual(flow.listedBackup, old)
        XCTAssertEqual(flow.results.map { $0.size }, [4])
        XCTAssertEqual(listedInTheSidebar(flow), [mid, old])
        _ = listed(&flow, snapshots.filter { $0.id != old })
        XCTAssertEqual(flow.listedBackup, mid)
        // In a search of one backup it is that one.
        XCTAssertEqual(withResults(.thisBackup).listedBackup, new)
    }

    /// What is selected was selected in the backup that shows. The results of another one come with nothing selected, whichever way they
    /// come but by a click on it.
    func testASelectionIsOfTheBackupItWasMadeIn() {
        let file = home + "/sub/budget.txt"
        // One backup after the other, by Return.
        var one = withResults(.thisBackup)
        answer(&one, one.leaveResults())
        answer(&one, one.pick(row: row(one, mid)))
        _ = one.searchNow(home: home)
        found(&one, hit("/sub/budget.txt", [mid], size: 9) + [searched(mid)], ended: .done)
        one.selectResults([file])
        answer(&one, one.leaveResults())
        answer(&one, one.pick(row: row(one, new)))
        XCTAssertEqual(one.searchNow(home: home), .stop)
        XCTAssertEqual(subtitle(one), "Home, " + time(new))
        XCTAssertEqual(one.results.count, 2)
        XCTAssertEqual(one.resultSelection, [])
        XCTAssertFalse(one.canOfferRestore)
        // By the other choice, where another backup was picked before.
        var all = withResults()
        _ = all.pick(row: row(all, old))
        _ = all.choose(.thisBackup, home: home)
        _ = click(&all, mid)
        found(&all, hit("/sub/budget.txt", [mid], size: 9) + [searched(mid)], ended: .done)
        all.selectResults([file])
        XCTAssertEqual(all.choose(.all, home: home), .stop)
        XCTAssertEqual(all.pickedRow, row(all, old))
        XCTAssertEqual(all.resultSelection, [])
        // The same backup either way: what is selected stays so.
        var same = withResults()
        _ = same.choose(.thisBackup, home: home)
        found(&same, hit("/sub/budget.txt", [new], size: 9) + [searched(new)], ended: .done)
        same.selectResults([file])
        _ = same.choose(.all, home: home)
        XCTAssertEqual(same.resultSelection, [file])
    }

    /// The other choice is about the backup that was clicked last.
    func testAChoiceRightAfterAClick() {
        var flow = withResults(.thisBackup)
        _ = click(&flow, containers)
        XCTAssertEqual(flow.scopeBar?.allTitle, "All Containers Backups")
        XCTAssertEqual(flow.choose(.all, home: home), .search(text: "budget", backups: [containers]))
        XCTAssertEqual(title(flow), "Searching “Containers”")
    }

    /// Before any folder was read, the one on its way is the first: it isn't forgotten, or the window would stay empty after the results.
    func testAChoiceBeforeTheFirstFolderIsThere() {
        var flow = BackupsFlow()
        flow.windowOpened()
        let first = listed(&flow)
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        _ = click(&flow, mid)
        _ = flow.choose(.all, home: home)
        answer(&flow, first)
        XCTAssertTrue(flow.showsResults)
        answer(&flow, flow.typed("") ?? .nothing)
        XCTAssertEqual(title(flow), "Home")
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        // Results came before it, a folder among them was double-clicked, and then a backup was clicked.
        var early = BackupsFlow()
        early.windowOpened()
        _ = listed(&early)
        searchAll(&early)
        found(&early, hit("/budgets", [new, old], .folder))
        let opening = early.openResult(home + "/budgets")
        XCTAssertEqual(early.pick(row: row(early, old)), .shown)
        answer(&early, opening)
        XCTAssertTrue(early.showsResults)
        _ = early.typed("")
        XCTAssertEqual(early.browser.target?.backup, new)
    }

    /// The backup of a folder that a result leads to can be an hour of a day that is closed: it opens, or no row would show as picked.
    func testTheDayOfAFolderThatAResultLeadsTo() {
        let steps: [(inout BackupsFlow) -> BackupsFlow.Step] = [{ $0.showEnclosing() }, { $0.openResult(self.home + "/budgets") }, { $0.go(to: self.home) }]
        for step in steps {
            var flow = opened()
            answer(&flow, listed(&flow, snapshots + [WindowTest.snapshot(newest, "2026-12-28T11:00:00Z")]))
            searchAll(&flow)
            found(&flow, hit("/budget.txt", [new]) + hit("/budgets", [new], .folder))
            flow.selectResults([home + "/budget.txt"])
            answer(&flow, step(&flow))
            XCTAssertFalse(flow.showsResults)
            XCTAssertEqual(flow.pickedRow, new)
            XCTAssertTrue(flow.openDays.contains(flow.sidebar.day(of: new)!.id))
        }
    }

    /// Nothing is selected in a folder of another backup that a result leads to, whatever was selected in the folder before the search.
    func testASelectionFromBeforeTheSearch() {
        var flow = withResults()
        flow.select([home + "/a.txt"])
        _ = flow.pick(row: row(flow, old))
        flow.selectResults([home + "/sub/budget.txt"])
        answer(&flow, flow.go(to: home))
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertEqual(flow.browser.selection, [])
    }

    /// The sidebar stays as it was beside a restore's page, and a click there leads back to the results.
    func testAClickBesideAPageOverTheResultsOfAll() {
        var flow = opened()
        searchAll(&flow)
        // Nothing is found yet: every backup is there, and a click on any leads back to the search.
        flow.showsReport = true
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        XCTAssertNil(flow.pickedRow)
        let early = click(&flow, old)
        XCTAssertEqual(early.folders, .shown)
        XCTAssertEqual(early.search, .nothing)
        XCTAssertTrue(flow.showsResults && !flow.showsReport)
        XCTAssertEqual(listedInTheSidebar(flow), [])
        XCTAssertTrue(flow.search?.isRunning ?? false)
        found(&flow, hit("/budget.txt", [new, old]))
        XCTAssertEqual(flow.pickedRow, row(flow, new), "the click was before there was anything to pick")
        // With some found it has those alone, and gets more while the search goes on.
        flow.showsReport = true
        XCTAssertEqual(listedInTheSidebar(flow), [new, old])
        XCTAssertNil(flow.pickedRow)
        found(&flow, hit("/budget.txt", [mid]))
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old])
        let click = click(&flow, old)
        XCTAssertEqual(click.folders, .shown)
        XCTAssertEqual(click.search, .nothing)
        XCTAssertTrue(flow.showsResults && !flow.showsReport)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        XCTAssertEqual(subtitle(flow), "Home, " + time(old))
        XCTAssertTrue(flow.search?.isRunning ?? false)
        // Over a folder that was opened from the results the page is as without a search.
        answer(&flow, flow.go(to: home))
        flow.selectResults([])
        flow.showsReport = true
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        answer(&flow, self.click(&flow, containers).folders)
        XCTAssertEqual(flow.picked?.id, containers)
        XCTAssertFalse(flow.showsResults)
    }

    /// "This Backup" is the one that is picked in the sidebar.
    func testAClickOnAnotherBackupSearchesThatOne() {
        var flow = withResults(.thisBackup)
        XCTAssertEqual(flow.pickedRow, row(flow, new))
        XCTAssertEqual(flow.pick(row: row(flow, new)), .nothing, "it is that one already")
        XCTAssertEqual(flow.searchThePicked(home: home), .nothing)
        let step = click(&flow, mid)
        XCTAssertEqual(step.search, .search(text: "budget", backups: [mid]))
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.results, [])
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        XCTAssertEqual(subtitle(flow), "Home, " + time(mid))
        XCTAssertEqual(flow.scopeBar?.scope, .thisBackup)
        XCTAssertEqual(flow.scopeBar?.isRunning, true)
        XCTAssertEqual(flow.searchThePicked(home: home), .nothing, "once for a click")
        // What lies beneath the results stays as it was.
        XCTAssertEqual(step.folders, .shown)
        XCTAssertFalse(flow.browser.isWaiting)
        XCTAssertEqual(flow.browser.target?.backup, new)
        found(&flow, hit("/sub/budget.txt", [mid], size: 9) + hit("/budget link", [mid], .link) + [searched(mid)], ended: .done)
        XCTAssertEqual(flow.results.map { $0.name }, ["budget link", "budget.txt"])
        // Back at the first one: what was found there shows at once, with the same rows selected as far as it has them.
        flow.selectResults([home + "/sub/budget.txt", home + "/budget link"])
        XCTAssertEqual(click(&flow, new).search, .stop)
        XCTAssertEqual(flow.results.map { $0.name }, ["budget.txt", "budgets"])
        XCTAssertEqual(flow.resultSelection, [home + "/sub/budget.txt"])
        XCTAssertEqual(flow.lookTarget?.backup, new)
        XCTAssertEqual(click(&flow, mid).search, .stop)
        XCTAssertEqual(flow.results.count, 2)
    }

    /// Return and the other choice stay with the results: a folder that was double-clicked before isn't wanted any more, not beneath them either.
    func testReturnAndAChoiceForgetAFolderOnItsWay() {
        for scope in BackupSearch.Scope.allCases {
            for isChoice in [false, true] {
                var flow = withResults(scope)
                if scope == .all { _ = click(&flow, old) }
                let opening = flow.openResult(home + "/budgets")
                XCTAssertNotEqual(opening, .shown)
                _ = isChoice ? flow.choose(scope == .all ? .thisBackup : .all, home: home) : flow.searchNow(home: home)
                XCTAssertFalse(flow.browser.isWaiting, "\(scope), a choice: \(isChoice)")
                answer(&flow, opening)
                XCTAssertTrue(flow.showsResults)
                XCTAssertEqual(flow.browser.target?.backup, new, "\(scope), a choice: \(isChoice)")
                XCTAssertEqual(flow.browser.shown, home, "\(scope), a choice: \(isChoice)")
            }
        }
    }

    /// One that isn't searched to its end goes on when it is picked again.
    func testAClickWhileOneBackupIsSearched() {
        var flow = opened()
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        found(&flow, hit("/budget.txt", [new]))
        XCTAssertEqual(click(&flow, old).search, .search(text: "budget", backups: [old]))
        XCTAssertEqual(click(&flow, new).search, .search(text: "budget", backups: [new]))
        XCTAssertEqual(flow.results.count, 1)
        // The text in the field was changed: the click asks for the new one, as a click on the other choice does.
        _ = flow.typed("plan")
        XCTAssertEqual(click(&flow, mid).search, .search(text: "plan", backups: [mid]))
        XCTAssertEqual(flow.search?.text, "plan")
    }

    /// The way out leads to the folder from before the search. It shows at once as it was, and then as the backup has it that was searched
    /// last: as after a click on that one there.
    func testLeavingASearchOfOneBackupAfterAClick() {
        for way in WayOut.allCases {
            var flow = opened()
            answer(&flow, flow.go(to: home + "/sub"))
            _ = flow.typed("budget")
            _ = flow.searchNow(home: home)
            found(&flow, hit("/budget.txt", [new]) + [searched(new)], ended: .done)
            _ = click(&flow, mid)
            var failing = flow
            let step = leave(&flow, by: way)
            XCTAssertEqual(step, .ask(FolderBrowser.Request(backup: mid, paths: [home + "/sub", home])), "\(way)")
            XCTAssertFalse(flow.showsResults, "\(way)")
            XCTAssertEqual(title(flow), "sub", "\(way)")
            XCTAssertEqual(flow.browser.target?.backup, new, "\(way)")
            XCTAssertEqual(flow.pickedRow, row(flow, mid), "\(way): it stays lit")
            answer(&flow, step)
            XCTAssertEqual(flow.picked?.id, mid, "\(way)")
            XCTAssertEqual(flow.browser.shown, home + "/sub", "\(way)")
            // What was read of it once shows at once.
            XCTAssertEqual(flow.canGoForward, way != .emptyField)
            if way != .emptyField {
                XCTAssertEqual(flow.goForward(), .shown)
                XCTAssertEqual(flow.pickedRow, row(flow, mid))
                XCTAssertEqual(leave(&flow, by: way), .shown, "\(way)")
                XCTAssertEqual(flow.picked?.id, mid, "\(way)")
            }
            // It can't be read: as after any click, the one before is lit again, and Try Again asks for the other.
            let again = leave(&failing, by: way)
            failing.failed()
            XCTAssertEqual(failing.pickedRow, row(failing, new), "\(way)")
            XCTAssertEqual(failing.tryAgain(foldersFailed: true), .step(again), "\(way)")
        }
        // After a search of all it is what was shown before, in its own backup.
        for way in WayOut.allCases {
            var all = withResults()
            _ = click(&all, old)
            XCTAssertEqual(leave(&all, by: way), .shown, "\(way)")
            XCTAssertEqual(all.picked?.id, new, "\(way)")
            XCTAssertEqual(all.pickedRow, row(all, new), "\(way)")
        }
    }

    /// Back once more, before that backup's folder is there: one folder further back, and in that backup too.
    func testBackTwiceOutOfTheResults() {
        var flow = opened()
        answer(&flow, flow.go(to: home + "/sub"))
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        _ = click(&flow, mid)
        let once = flow.goBack(), twice = flow.goBack()
        XCTAssertEqual(once, .ask(FolderBrowser.Request(backup: mid, paths: [home + "/sub", home])))
        XCTAssertEqual(twice, .ask(FolderBrowser.Request(backup: mid, paths: [home])))
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        answer(&flow, twice)
        XCTAssertEqual(flow.browser.shown, home)
        XCTAssertEqual(flow.picked?.id, mid)
        answer(&flow, flow.goForward())
        XCTAssertEqual(flow.browser.shown, home + "/sub")
        XCTAssertEqual(flow.picked?.id, mid)
        XCTAssertEqual(flow.goForward(), .shown)
        XCTAssertTrue(flow.showsResults)
    }

    /// Whichever backups were clicked in between, and whatever those don't have.
    func testTheFolderFromBeforeTheSearch() {
        for way in WayOut.allCases {
            for between in [old, containers] {
                var flow = opened()
                answer(&flow, flow.go(to: home + "/sub"))
                _ = flow.typed("budget")
                _ = flow.searchNow(home: home)
                _ = click(&flow, between)
                XCTAssertTrue(flow.canGoBack)
                _ = click(&flow, new)
                XCTAssertEqual(leave(&flow, by: way), .shown, "\(way), by way of \(between)")
                XCTAssertEqual(flow.browser.shown, home + "/sub", "\(way), by way of \(between)")
                XCTAssertEqual(flow.folderNotes, [], "\(way), by way of \(between)")
                XCTAssertTrue(flow.canGoBack)
            }
            // The last one doesn't have it: the nearest folder above, with the line, and no way back to that same one.
            var flow = opened()
            answer(&flow, flow.go(to: home + "/sub"))
            _ = flow.typed("budget")
            _ = flow.searchNow(home: home)
            _ = click(&flow, old)
            answer(&flow, leave(&flow, by: way), lacks: [home + "/sub"])
            XCTAssertEqual(flow.picked?.id, old, "\(way)")
            XCTAssertEqual(flow.browser.shown, home, "\(way)")
            XCTAssertEqual(flow.folderNotes.count, 1, "\(way)")
            XCTAssertFalse(flow.canGoBack, "\(way)")
        }
    }

    /// A folder was opened from the results, and Back led to them: the way out is the same as without it.
    func testLeavingAfterAFolderOfTheResults() {
        for way in WayOut.allCases {
            var flow = withResults(.thisBackup)
            answer(&flow, flow.openResult(home + "/budgets"))
            XCTAssertEqual(flow.goBack(), .shown)
            answer(&flow, leave(&flow, by: way))
            XCTAssertFalse(flow.showsResults, "\(way)")
            XCTAssertEqual(flow.browser.shown, home, "\(way)")
            // Forward from the results leads to that folder, in the backup that was searched last.
            var ahead = withResults(.thisBackup)
            answer(&ahead, ahead.openResult(home + "/budgets"))
            _ = ahead.goBack()
            _ = click(&ahead, mid)
            answer(&ahead, ahead.goForward())
            XCTAssertEqual(ahead.browser.shown, home + "/budgets")
            XCTAssertEqual(ahead.picked?.id, mid)
        }
    }

    /// Back and Forward undo each other: whoever clicked a backup in the folders is in that one again after a look at the results of another.
    func testBackAndForwardUndoEachOther() {
        for way in WayOut.allCases {
            var flow = withResults(.thisBackup)
            answer(&flow, flow.leaveResults())
            answer(&flow, flow.pick(row: row(flow, mid)))
            XCTAssertEqual(flow.goForward(), .shown)
            XCTAssertEqual(flow.pickedRow, row(flow, new), "their own")
            XCTAssertEqual(leave(&flow, by: way), .shown, "\(way)")
            XCTAssertEqual(flow.picked?.id, mid, "\(way)")
            XCTAssertEqual(flow.pickedRow, row(flow, mid), "\(way)")
        }
        for scope in BackupSearch.Scope.allCases {
            var flow = withResults(scope)
            answer(&flow, flow.openResult(home + "/budgets"))
            answer(&flow, flow.pick(row: row(flow, mid)))
            XCTAssertEqual(flow.goBack(), .shown)
            XCTAssertEqual(flow.goForward(), .shown)
            XCTAssertEqual(flow.browser.shown, home + "/budgets", "\(scope)")
            XCTAssertEqual(flow.picked?.id, mid, "\(scope)")
            // One that was clicked beside the results counts only until they are left: after it another one was clicked in the folders.
            _ = flow.goBack()
            _ = flow.choose(.thisBackup, home: home)
            _ = click(&flow, old)
            found(&flow, hit("/budgets", [old], .folder) + [searched(old)], ended: .done)
            answer(&flow, flow.openResult(home + "/budgets"))
            answer(&flow, flow.pick(row: row(flow, new)))
            XCTAssertEqual(flow.goBack(), .shown)
            XCTAssertEqual(flow.pickedRow, row(flow, old), "\(scope)")
            answer(&flow, flow.leaveResults())
            XCTAssertEqual(flow.picked?.id, new, "\(scope)")
        }
    }

    /// It counts as long as it is there, also when all are searched after it: a click among the results of all shows those, and picks no other.
    func testHowLongAClickBesideTheResultsCounts() {
        for way in WayOut.allCases {
            var all = withResults(.thisBackup)
            _ = click(&all, mid)
            _ = all.choose(.all, home: home)
            found(&all, hit("/budget.txt", [new, old]) + [searched(new), searched(mid), searched(old)], ended: .done)
            _ = click(&all, old)
            answer(&all, leave(&all, by: way))
            XCTAssertEqual(all.picked?.id, mid, "\(way)")
            var gone = withResults(.thisBackup)
            _ = click(&gone, mid)
            _ = listed(&gone, snapshots.filter { $0.id != mid })
            XCTAssertEqual(gone.emptyWords(isAsking: false), "This backup is no longer available")
            XCTAssertEqual(leave(&gone, by: way), .shown, "\(way)")
            XCTAssertEqual(gone.picked?.id, new, "\(way)")
            // The one from before the search is gone: the click counts all the same, and the line about the nearest isn't for it.
            var other = withResults(.thisBackup)
            _ = click(&other, old)
            answer(&other, listed(&other, snapshots.filter { $0.id != new }))
            answer(&other, leave(&other, by: way))
            XCTAssertEqual(other.picked?.id, old, "\(way)")
            XCTAssertEqual(other.folderNotes, [], "\(way)")
        }
    }

    /// Another backup is still on its way when the results come, or beneath them: one that was clicked, or the nearest after a cleanup. The
    /// way out leads to that one, whether it is there by then or not.
    func testLeavingWhileABackupIsOnItsWayBeneathTheResults() {
        for way in WayOut.allCases {
            for isThere in [false, true] {
                // Clicked in the folders, and at once Forward to the results.
                var clicked = withResults(.thisBackup)
                answer(&clicked, clicked.leaveResults())
                var step = clicked.pick(row: row(clicked, mid))
                XCTAssertEqual(clicked.goForward(), .shown)
                XCTAssertTrue(clicked.showsResults)
                if isThere { answer(&clicked, step) }
                XCTAssertTrue(clicked.showsResults)
                answer(&clicked, leave(&clicked, by: way))
                XCTAssertEqual(clicked.picked?.id, mid, "\(way) \(isThere)")
                XCTAssertEqual(clicked.pickedRow, row(clicked, mid), "\(way) \(isThere)")
                // The one beneath the results is gone, and the nearest takes its place, with its line.
                for scope in BackupSearch.Scope.allCases {
                    var gone = withResults(scope)
                    step = listed(&gone, snapshots.filter { $0.id != new })
                    if isThere { answer(&gone, step) }
                    answer(&gone, leave(&gone, by: way))
                    XCTAssertEqual(gone.picked?.id, mid, "\(way) \(isThere) \(scope)")
                    XCTAssertEqual(gone.pickedRow, row(gone, mid), "\(way) \(isThere) \(scope)")
                    XCTAssertEqual(gone.folderNotes.count, 1, "\(way) \(isThere) \(scope)")
                }
            }
        }
    }

    /// Whatever comes between that click and the way out: a folder of the results that is double-clicked, or that the backup couldn't be read.
    func testAClickRightBeforeTheResultsIsNotForgotten() {
        for way in WayOut.allCases {
            for happens in ["nothing", "a double-click", "it can't be read", "all are searched"] {
                var flow = opened()
                let step = flow.pick(row: row(flow, mid))
                _ = flow.typed("budget")
                XCTAssertEqual(flow.searchNow(home: home), .search(text: "budget", backups: [mid]))
                found(&flow, hit("/budgets", [mid], .folder) + [searched(mid)], ended: .done)
                switch happens {
                case "a double-click": XCTAssertNotEqual(flow.openResult(home + "/budgets"), .shown)
                case "it can't be read": flow.failed()
                case "all are searched": _ = flow.choose(.all, home: home)
                default: break
                }
                let out = leave(&flow, by: way)
                XCTAssertEqual(out, step, "\(way), \(happens)")
                XCTAssertFalse(flow.showsResults, "\(way), \(happens)")
                XCTAssertEqual(flow.pickedRow, row(flow, mid), "\(way), \(happens)")
                answer(&flow, out)
                XCTAssertEqual(flow.picked?.id, mid, "\(way), \(happens)")
            }
            // Another set's: Back stays there over the results.
            var set = opened()
            let step = set.pick(row: row(set, containers))
            _ = set.typed("budget")
            _ = set.searchNow(home: home)
            XCTAssertTrue(set.canGoBack)
            answer(&set, step)
            XCTAssertTrue(set.canGoBack)
            answer(&set, leave(&set, by: way))
            XCTAssertEqual(set.picked?.id, containers, "\(way)")
            // A folder was double-clicked, and its backup is gone by the next list: on the way out the nearest counts too.
            var gone = withResults()
            XCTAssertNotEqual(gone.openResult(home + "/budgets"), .shown)
            _ = listed(&gone, snapshots.filter { $0.id != new })
            answer(&gone, leave(&gone, by: way))
            XCTAssertEqual(gone.picked?.id, mid, "\(way)")
            XCTAssertEqual(gone.folderNotes.count, 1, "\(way)")
        }
    }

    /// A folder that was double-clicked in the results isn't beneath them: Back forgets it, and its backup.
    func testBackForgetsAFolderOnItsWay() {
        var flow = withResults()
        _ = click(&flow, old)
        XCTAssertNotEqual(flow.openResult(home + "/budgets"), .shown)
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.picked?.id, new)
        XCTAssertFalse(flow.browser.isWaiting)
    }

    /// The backup from before the search is gone meanwhile, and the line about it is for the one in its place alone.
    func testLeavingForAnotherThanTheOneInItsPlace() {
        for way in WayOut.allCases {
            var flow = withResults(.thisBackup)
            answer(&flow, listed(&flow, snapshots.filter { $0.id != new }))
            XCTAssertEqual(flow.browser.target?.backup, mid)
            _ = click(&flow, old)
            answer(&flow, leave(&flow, by: way))
            XCTAssertEqual(flow.picked?.id, old, "\(way)")
            XCTAssertEqual(flow.folderNotes, [], "\(way)")
        }
    }

    /// The field is emptied on a restore's page that lies over the results: the page stays, and beneath it is the folder.
    func testTheFieldIsEmptiedOnAPageOverTheResults() {
        var flow = withResults(.thisBackup)
        _ = click(&flow, mid)
        flow.showsReport = true
        let step = flow.typed("")
        XCTAssertEqual(step, .ask(FolderBrowser.Request(backup: mid, paths: [home])))
        XCTAssertTrue(flow.showsReport)
        XCTAssertNil(flow.pickedRow)
        answer(&flow, step ?? .nothing)
        flow.showsReport = false
        XCTAssertEqual(title(flow), "Home")
        XCTAssertEqual(flow.pickedRow, row(flow, mid))
        // Without a search there is nothing to end.
        var none = opened()
        _ = none.typed("budget")
        XCTAssertNil(none.typed(""))
        // Its results aren't on screen: the folder that is stays.
        var folder = withResults(.thisBackup)
        answer(&folder, folder.openResult(home + "/budgets"))
        XCTAssertEqual(folder.typed(""), .nothing)
        XCTAssertEqual(folder.browser.shown, home + "/budgets")
        XCTAssertFalse(folder.canGoForward)
    }

    /// The first click on a backup finds its results one after the other: what was selected before is selected as soon as it is there, so that
    /// Quick Look and "Restore…" go along. Until the owner selects something else.
    func testTheSelectionGoesAlong() {
        let file = home + "/sub/budget.txt", link = home + "/budget link"
        var flow = withResults(.thisBackup)
        flow.selectResults([file])
        _ = click(&flow, mid)
        XCTAssertEqual(flow.resultSelection, [])
        found(&flow, hit("/budget link", [mid], .link))
        XCTAssertEqual(flow.resultSelection, [])
        // Past that one to the next, before it has shown up.
        _ = click(&flow, old)
        found(&flow, hit("/sub/budget.txt", [old], size: 7))
        XCTAssertEqual(flow.resultSelection, [file])
        XCTAssertEqual(flow.lookTarget?.backup, old)
        // It isn't in this one, and the search is over: nothing waits for it any more.
        _ = click(&flow, mid)
        found(&flow, [searched(mid)], ended: .done)
        XCTAssertEqual(flow.resultSelection, [])
        _ = click(&flow, old)
        XCTAssertEqual(flow.resultSelection, [])
        // The owner has selected another one meanwhile.
        var other = withResults(.thisBackup)
        other.selectResults([file])
        _ = click(&other, mid)
        found(&other, hit("/budget link", [mid], .link))
        other.selectResults([link])
        found(&other, hit("/sub/budget.txt", [mid], size: 9))
        XCTAssertEqual(other.resultSelection, [link])
        // Another text is another matter.
        var text = withResults(.thisBackup)
        text.selectResults([file])
        _ = click(&text, mid)
        _ = text.typed("plan")
        _ = text.searchNow(home: home)
        found(&text, hit("/sub/budget.txt", [mid], size: 9))
        XCTAssertEqual(text.resultSelection, [])
    }

    /// From the results of all to "This Backup": the one that is picked there, and it stays picked on the way out.
    func testThisBackupAfterAllIsThePickedOne() {
        var flow = withResults()
        _ = click(&flow, old)
        XCTAssertEqual(flow.choose(.thisBackup, home: home), .search(text: "budget", backups: [old]))
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        let step = flow.leaveResults()
        XCTAssertEqual(step, .ask(FolderBrowser.Request(backup: old, paths: [home])))
        answer(&flow, step)
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
    }

    /// Among the backups with results a closed day stands for the one that has any, which can be one of its older hours. "This Backup" shows
    /// every backup, and the day opens, so that the searched one is lit. For its newest it stays closed: that one has the day's own row.
    func testThisBackupOpensItsDay() {
        let earlier = "99999999aa"
        for (backup, opens) in [(earlier, true), (old, false)] {
            var flow = BackupsFlow()
            flow.windowOpened()
            answer(&flow, listed(&flow, snapshots + [WindowTest.snapshot(earlier, "2026-12-26T08:30:00Z")]))
            let day = flow.sidebar.day(of: earlier)!
            XCTAssertEqual(day.newest.id, old)
            searchAll(&flow)
            found(&flow, hit("/budget.txt", [backup]) + [searched(backup)], ended: .done)
            XCTAssertEqual(flow.pickedRow, day.id)
            XCTAssertEqual(flow.openDays, [])
            _ = flow.choose(.thisBackup, home: home)
            XCTAssertEqual(flow.openDays, opens ? [day.id] : [])
            XCTAssertEqual(flow.pickedRow, opens ? earlier : day.id)
        }
    }

    /// Another set's backup has other folders and other backups beside it.
    func testAClickOnAnotherSetsBackupInASearchOfOne() {
        let top = home + "/Library/Containers"
        for way in WayOut.allCases {
            var flow = withResults(.thisBackup)
            XCTAssertEqual(click(&flow, containers).search, .search(text: "budget", backups: [containers]))
            XCTAssertEqual(flow.scopeBar?.allTitle, "All Containers Backups")
            XCTAssertEqual(title(flow), "Searching “Containers”")
            XCTAssertTrue(flow.canGoBack)
            answer(&flow, leave(&flow, by: way))
            XCTAssertEqual(flow.picked?.id, containers, "\(way)")
            XCTAssertEqual(flow.browser.shown, top, "\(way)")
            // And from there to one of the first set, which doesn't have that folder: its top, without a line about it.
            _ = flow.typed("plan")
            _ = flow.searchNow(home: home)
            _ = click(&flow, mid)
            answer(&flow, leave(&flow, by: way), lacks: [top])
            XCTAssertEqual(flow.picked?.id, mid, "\(way)")
            XCTAssertEqual(flow.browser.shown, home, "\(way)")
            XCTAssertEqual(flow.folderNotes, [], "\(way)")
        }
    }

    /// What was found in one backup after the other is kept, but not without end. The one of all took minutes: it stays.
    func testHowMuchIsKept() {
        let many = (0..<15).map { String(format: "%02dabcdef99", $0) }
        let snapshots = many.enumerated().map { WindowTest.snapshot($1, String(format: "2026-12-%02dT14:00:00Z", 10 + $0)) }
        var flow = BackupsFlow()
        flow.windowOpened()
        answer(&flow, listed(&flow, snapshots))
        searchAll(&flow)
        found(&flow, many.flatMap { hit("/budget.txt", [$0]) + [searched($0)] }, ended: .done)
        _ = flow.choose(.thisBackup, home: home)
        for backup in many.reversed() {
            _ = click(&flow, backup)
            found(&flow, hit("/budget.txt", [backup]) + [searched(backup)], ended: .done)
        }
        // The last twelve are there again at once, and an older one is searched again.
        XCTAssertEqual(click(&flow, many[11]).search, .stop)
        XCTAssertEqual(click(&flow, many[14]).search, .search(text: "budget", backups: [many[14]]))
        XCTAssertEqual(flow.choose(.all, home: home), .stop)
        XCTAssertEqual(listedInTheSidebar(flow).count, 15)
        // The arrow keys go past thirteen, too fast for their searches to begin: those push nothing out.
        var past = BackupsFlow()
        past.windowOpened()
        answer(&past, listed(&past, snapshots))
        _ = past.typed("budget")
        _ = past.searchNow(home: home)
        found(&past, hit("/budget.txt", [many[14]]) + [searched(many[14])], ended: .done)
        for backup in many.reversed().dropFirst().prefix(13) { _ = click(&past, backup) }
        XCTAssertEqual(click(&past, many[14]).search, .stop)
        // One that was read to its end without a result is kept, and so is a search of all from its first moment: it stands for the choice.
        _ = click(&past, many[3])
        found(&past, [searched(many[3])], ended: .done)
        _ = click(&past, many[14])
        XCTAssertEqual(click(&past, many[3]).search, .stop)
        _ = past.choose(.all, home: home)
        _ = past.typed("")
        _ = past.typed("budget")
        _ = past.searchNow(home: home)
        XCTAssertEqual(past.scopeBar?.scope, .all)
    }

    /// Which backups have results is in the sidebar: a search of all opens its section, and counts, so that a sidebar that is hidden shows
    /// itself.
    func testASearchOfAllIsSeen() {
        var flow = opened()
        flow.closedSections = ["set:home", "set:containers"]
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        XCTAssertEqual(flow.searchesOfAll, 0)
        XCTAssertEqual(flow.closedSections, ["set:home", "set:containers"])
        _ = flow.choose(.all, home: home)
        XCTAssertEqual(flow.searchesOfAll, 1)
        XCTAssertEqual(flow.closedSections, ["set:containers"])
        // Another text, and the same one again. Going back and forth isn't a search.
        _ = flow.typed("plan")
        _ = flow.searchNow(home: home)
        XCTAssertEqual(flow.searchesOfAll, 2)
        _ = flow.goBack()
        _ = flow.goForward()
        XCTAssertEqual(flow.searchesOfAll, 2)
    }

    // MARK: - what can be done with a result

    func testNothingSelected() {
        var flow = withResults()
        XCTAssertFalse(flow.canOfferRestore)
        XCTAssertEqual(flow.restoreTip(blocked: nil), "Select items to restore")
        XCTAssertEqual(flow.restoreTip(blocked: "Another restore is in progress"), "Another restore is in progress")
        XCTAssertNil(flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false }), "never the folder beneath the results")
        XCTAssertNil(flow.lookTarget)
        XCTAssertNil(flow.openTarget)
        XCTAssertFalse(flow.canShowEnclosing)
        XCTAssertEqual(flow.showEnclosing(), .nothing)
        XCTAssertEqual(flow.pathParts, [])
        XCTAssertEqual(flow.countText, "2 items")
    }

    func testOneResult() {
        var flow = withResults()
        let file = home + "/sub/budget.txt"
        flow.selectResults([file])
        XCTAssertTrue(flow.canOfferRestore)
        XCTAssertEqual(flow.restoreTip(blocked: nil), "Restore the selected items")
        let offer = flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false })
        XCTAssertEqual(offer?.request.backup, new)
        XCTAssertEqual(offer?.request.items, [file])
        XCTAssertEqual(offer?.request.place, home + "/Restored/2026-12-28 10-00 Home")
        XCTAssertEqual(flow.lookTarget, QuickLookFile(backup: new, path: file, size: 9))
        XCTAssertEqual(flow.openTarget, .file)
        XCTAssertTrue(flow.canShowEnclosing)
        XCTAssertEqual(flow.pathParts.map { $0.title }, ["Home", "sub", "budget.txt"])
        XCTAssertEqual(flow.countText, "1 of 2 selected")
        // Another backup is picked: everything is taken from that one.
        _ = flow.pick(row: row(flow, old))
        XCTAssertEqual(flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false })?.request.backup, old)
        XCTAssertEqual(flow.lookTarget, QuickLookFile(backup: old, path: file, size: 7))
        // A folder and a link can be restored and shown, and not looked into.
        _ = flow.pick(row: row(flow, mid))
        for name in ["/budgets", "/budget link"] {
            flow.selectResults([home + name])
            XCTAssertTrue(flow.canOfferRestore, name)
            XCTAssertNil(flow.lookTarget, name)
            XCTAssertTrue(flow.canShowEnclosing, name)
        }
        // A folder opens, and a link doesn't.
        flow.selectResults([home + "/budgets"])
        XCTAssertEqual(flow.openTarget, .folder(home + "/budgets"))
        flow.selectResults([home + "/budget link"])
        XCTAssertNil(flow.openTarget)
    }

    func testSeveralResults() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, mid))
        flow.selectResults([home + "/sub/budget.txt", home + "/budget link"])
        let offer = flow.offer(home: home, zone: TimeZone(identifier: "UTC")!, exists: { _ in false })
        XCTAssertEqual(offer?.request.backup, mid)
        XCTAssertEqual(offer?.request.items.count, 2)
        XCTAssertNil(flow.lookTarget)
        XCTAssertNil(flow.openTarget)
        XCTAssertFalse(flow.canShowEnclosing)
        XCTAssertEqual(flow.pathParts, [])
        XCTAssertEqual(flow.countText, "2 of 3 selected")
    }

    /// The path below the list leads on to the one row that is selected, as in Finder. The window's title stays the folder's.
    func testThePathLeadsOnToWhatIsSelected() {
        var flow = opened()
        func path() -> [String] { flow.pathParts.map { "\($0.title), \($0.kind.rawValue)" } }
        XCTAssertEqual(path(), ["Home, folder"])
        flow.select([home + "/a.txt"])
        XCTAssertEqual(path(), ["Home, folder", "a.txt, file"])
        flow.select([home + "/sub"])
        XCTAssertEqual(path(), ["Home, folder", "sub, folder"])
        XCTAssertEqual(flow.pathParts.last?.path, home + "/sub")
        flow.select([home + "/sub", home + "/a.txt"])
        XCTAssertEqual(path(), ["Home, folder"])
        // In a folder that is opened in place: through that one.
        answer(&flow, flow.opened(home + "/sub", isAsking: false))
        flow.select([home + "/sub/a.txt"])
        XCTAssertEqual(path(), ["Home, folder", "sub, folder", "a.txt, file"])
        XCTAssertEqual(title(flow), "Home")
        flow = withResults()
        _ = flow.pick(row: row(flow, mid))
        flow.selectResults([home + "/budget link"])
        XCTAssertEqual(path(), ["Home, folder", "budget link, link"])
        flow.selectResults([home + "/budgets"])
        XCTAssertEqual(path(), ["Home, folder", "budgets, folder"])
    }

    /// Its folder, in the backup whose results show, with the result selected.
    func testShowInEnclosingFolder() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, old))
        flow.selectResults([home + "/sub/budget.txt"])
        let step = flow.showEnclosing()
        XCTAssertEqual(step, .ask(FolderBrowser.Request(backup: old, paths: [home + "/sub", home])))
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(listedInTheSidebar(flow), [new, mid, old], "until the folder is there")
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        answer(&flow, step)
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.shownSidebar, flow.sidebar)
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        XCTAssertEqual(title(flow), "sub")
        XCTAssertEqual(flow.browser.selection, [home + "/sub/budget.txt"])
        XCTAssertEqual(flow.browser.revealed, 1)
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertTrue(flow.showsResults)
        XCTAssertEqual(flow.pickedRow, row(flow, old))
        XCTAssertEqual(flow.resultSelection, [home + "/sub/budget.txt"])
    }

    /// A click on a part of the path below a result, and a double-click on a folder among the results.
    func testAFolderOfAResult() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, old))
        flow.selectResults([home + "/sub/budget.txt"])
        answer(&flow, flow.go(to: home))
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertEqual(flow.browser.shown, home)
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.goBack(), .shown)
        answer(&flow, flow.openResult(home + "/budgets"))
        XCTAssertEqual(flow.picked?.id, old)
        XCTAssertEqual(flow.browser.shown, home + "/budgets")
        XCTAssertEqual(flow.goBack(), .shown)
        XCTAssertEqual(flow.openResult(home + "/sub/budget.txt"), .nothing, "a file is for Quick Look")
    }

    func testTheOrderOfTheResultsIsTheirOwn() {
        var flow = withResults()
        _ = flow.pick(row: row(flow, mid))
        XCTAssertEqual(flow.results.map { $0.name }, ["budget link", "budget.txt", "budgets"])
        flow.sortResults(by: FolderBrowser.Sort(column: .size, ascending: false))
        XCTAssertEqual(flow.results.map { $0.size }, [9, nil, nil])
        XCTAssertEqual(flow.browser.sort, FolderBrowser.Sort())
        // The other backups' results come in that order too, and so does what is found later.
        found(&flow, hit("/budget.big", [new], size: 90))
        _ = flow.pick(row: row(flow, new))
        XCTAssertEqual(flow.results.map { $0.size }, [90, 9, nil])
    }

    // MARK: - Quick Look in a folder

    func testTheFileThatQuickLookShows() {
        var flow = opened()
        XCTAssertNil(flow.lookTarget)
        flow.browser.selection = [home + "/budget.txt"]
        XCTAssertEqual(flow.lookTarget, QuickLookFile(backup: new, path: home + "/budget.txt", size: 9))
        XCTAssertEqual(flow.lookTarget?.name, "budget.txt")
        flow.browser.selection = [home + "/sub"]
        XCTAssertNil(flow.lookTarget, "a folder")
        flow.browser.selection = [home + "/budget.txt", home + "/a.txt"]
        XCTAssertNil(flow.lookTarget, "two files")
        flow.browser.selection = [home + "/budget.txt"]
        flow.showsReport = true
        XCTAssertNil(flow.lookTarget)
        flow.showsReport = false
        // Its backup is gone from the list: nothing can be fetched from it.
        _ = listed(&flow, snapshots.filter { $0.id != new })
        XCTAssertNil(flow.lookTarget)
    }

    /// The space bar, the eye and Command-Y.
    func testALook() {
        var flow = opened()
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in true }), .nothing)
        flow.browser.selection = [home + "/budget.txt"]
        let file = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9), other = QuickLookFile(backup: new, path: home + "/a.txt", size: 4)
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in false }), .fetch(file))
        XCTAssertTrue(flow.isFetching)
        // The same file again while it is on its way: nothing. Another one is fetched instead.
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in false }), .nothing)
        flow.fetched(5, of: file)
        XCTAssertEqual(flow.fetch?.bytes, 5)
        flow.select([home + "/a.txt"])
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in false }), .fetch(other))
        flow.fetched(7, of: file)
        XCTAssertEqual(flow.fetch?.bytes, 0, "a late word about the file before")
        flow.fetchEnded(.done, of: file)
        XCTAssertTrue(flow.isFetching)
        flow.fetchEnded(.done, of: other)
        XCTAssertFalse(flow.isFetching)
        XCTAssertNil(flow.fetch)
        // It is there: it opens at once.
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { $0 == other }), .open(other))
        XCTAssertNil(flow.fetch)
    }

    /// As in Finder, whatever is selected by then.
    func testTheSpaceBarClosesAnOpenQuickLook() {
        let flow = opened()
        let one = QuickLookFile(backup: new, path: home + "/a.txt", size: 4)
        for selection in [["/a.txt"], ["/budget.txt"], ["/sub"], ["/a.txt", "/budget.txt"], []] {
            var flow = flow
            flow.select(Set(selection.map { home + $0 }))
            XCTAssertEqual(flow.look(shown: one, hasCopy: { _ in true }), .close, "\(selection)")
            XCTAssertNil(flow.fetch)
        }
        // The line about a file that couldn't be fetched stays above the list while that one is selected.
        var failed = flow
        let other = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        failed.select([other.path])
        XCTAssertEqual(failed.follow(shown: one, hasCopy: { _ in false }), .fetch(other))
        failed.fetchEnded(.failed("host is down"), of: other)
        XCTAssertEqual(failed.look(shown: one, hasCopy: { _ in true }), .close)
        XCTAssertNotNil(failed.fetchProblem)
    }

    /// Quick Look is open: it goes over to each file that is selected, as in Finder.
    func testQuickLookGoesWithTheSelection() {
        var flow = opened()
        let one = QuickLookFile(backup: new, path: home + "/a.txt", size: 4), other = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        // It isn't open, and nothing is on its way to it.
        flow.select([other.path])
        XCTAssertEqual(flow.follow(shown: nil, hasCopy: { _ in true }), .nothing)
        XCTAssertEqual(flow.follow(shown: one, hasCopy: { _ in false }), .fetch(other))
        XCTAssertEqual(flow.follow(shown: one, hasCopy: { _ in false }), .nothing, "it is on its way")
        XCTAssertEqual(flow.fetchEnded(.done, of: other), .open(other))
        XCTAssertEqual(flow.follow(shown: other, hasCopy: { _ in true }), .nothing, "it shows")
        flow.select([one.path])
        XCTAssertEqual(flow.follow(shown: other, hasCopy: { $0 == one }), .open(one), "its copy is there")
        // Nothing that it could show: it keeps what it has, and what is on its way comes.
        flow.select([other.path])
        XCTAssertEqual(flow.follow(shown: one, hasCopy: { _ in false }), .fetch(other))
        for selection in [["/sub"], ["/a.txt", "/budget.txt"], []] {
            flow.select(Set(selection.map { home + $0 }))
            XCTAssertEqual(flow.follow(shown: one, hasCopy: { _ in true }), .nothing, "\(selection)")
            XCTAssertEqual(flow.fetch?.file, other)
        }
        // Back at the file that it shows: the other one doesn't come any more.
        flow.select([one.path])
        XCTAssertEqual(flow.follow(shown: one, hasCopy: { _ in false }), .open(one))
        XCTAssertFalse(flow.isFetching)
        XCTAssertEqual(flow.fetchEnded(.done, of: other), .nothing)
    }

    /// The space bar's file is still on its way when another one is selected: that one comes in its place.
    func testQuickLookGoesWithTheSelectionBeforeItIsOpen() {
        var flow = opened()
        let one = QuickLookFile(backup: new, path: home + "/a.txt", size: 4), other = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        flow.select([one.path])
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in false }), .fetch(one))
        flow.select([other.path])
        XCTAssertEqual(flow.follow(shown: nil, hasCopy: { _ in false }), .fetch(other))
        XCTAssertEqual(flow.fetchEnded(.done, of: one), .nothing)
        // One that couldn't be fetched, or that was stopped, ends it: nothing opens by itself after that.
        flow.fetchEnded(.failed("host is down"), of: other)
        flow.select([one.path])
        XCTAssertEqual(flow.follow(shown: nil, hasCopy: { _ in true }), .nothing)
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        flow.stopFetching()
        flow.select([other.path])
        XCTAssertEqual(flow.follow(shown: nil, hasCopy: { _ in true }), .nothing)
    }

    /// The first file ends, well or badly, in the quarter second before the next one is fetched: it doesn't open any more, and Quick
    /// Look is still wanted.
    func testAFileThatWasLeftGivesWayToTheSelectedOne() {
        var flow = opened()
        let one = QuickLookFile(backup: new, path: home + "/a.txt", size: 4), other = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        for answer in [HelperAnswer.done, .failed("host is down")] {
            flow.select([one.path])
            XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in false }), .fetch(one))
            flow.select([other.path])
            XCTAssertEqual(flow.fetchEnded(answer, of: one), .fetch(other))
            XCTAssertEqual(flow.fetchEnded(.done, of: other), .open(other))
        }
        // Nothing that it could show is selected: what was asked for comes.
        flow.select([one.path])
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        flow.select([home + "/sub"])
        XCTAssertEqual(flow.fetchEnded(.done, of: one), .open(one))
    }

    /// The same file in one backup after the other, among results and in a folder.
    func testQuickLookGoesWithTheBackup() {
        var flow = withResults()
        let file = home + "/sub/budget.txt"
        flow.selectResults([file])
        let shown = QuickLookFile(backup: new, path: file, size: 9)
        _ = flow.pick(row: row(flow, old))
        XCTAssertEqual(flow.follow(shown: shown, hasCopy: { _ in false }), .fetch(QuickLookFile(backup: old, path: file, size: 7)))
        flow = opened()
        flow.select([home + "/a.txt"])
        let step = flow.pick(row: flow.sidebar.row(of: mid, openDays: flow.openDays))
        XCTAssertEqual(flow.follow(shown: QuickLookFile(backup: new, path: home + "/a.txt", size: 4), hasCopy: { _ in false }), .nothing, "until the folder is there")
        answer(&flow, step)
        XCTAssertEqual(flow.follow(shown: QuickLookFile(backup: new, path: home + "/a.txt", size: 4), hasCopy: { _ in false }), .fetch(QuickLookFile(backup: mid, path: home + "/a.txt", size: 4)))
    }

    /// Its first click selects the file, and Quick Look may have it by the second one. It never closes it.
    func testADoubleClickIsForItsFile() {
        var flow = opened()
        let one = QuickLookFile(backup: new, path: home + "/a.txt", size: 4), other = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        flow.select([one.path])
        XCTAssertEqual(flow.lookAt(shown: nil, hasCopy: { _ in false }), .fetch(one))
        XCTAssertEqual(flow.lookAt(shown: nil, hasCopy: { _ in false }), .nothing)
        flow.fetchEnded(.done, of: one)
        XCTAssertEqual(flow.lookAt(shown: one, hasCopy: { _ in true }), .nothing)
        XCTAssertEqual(flow.lookAt(shown: other, hasCopy: { _ in true }), .open(one))
        XCTAssertEqual(flow.lookAt(shown: other, hasCopy: { _ in false }), .fetch(one))
        // One that couldn't be fetched is asked for again.
        flow.fetchEnded(.failed("host is down"), of: one)
        XCTAssertEqual(flow.lookAt(shown: other, hasCopy: { _ in false }), .fetch(one))
        XCTAssertNil(flow.fetchProblem)
    }

    func testAFetchThatFailsOrIsStopped() {
        var flow = opened()
        flow.select([home + "/budget.txt"])
        let file = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        flow.fetchEnded(.failed("host is down"), of: file)
        XCTAssertFalse(flow.isFetching)
        XCTAssertEqual(flow.fetchProblem, HelperAnswer.Problem(title: "“budget.txt” couldn’t be read.", words: "host is down", canTryAgain: true))
        XCTAssertEqual(flow.fetchAgain(), .fetch(file))
        XCTAssertNil(flow.fetchProblem)
        // Where there are no words of restic's the plain reason stands there.
        flow.fetchEnded(.locked, of: file)
        XCTAssertEqual(flow.fetchProblem?.words, "The repository is locked. Try again later.")
        // Another row is selected: the line is about something else by now.
        flow.select([home + "/a.txt"])
        XCTAssertNil(flow.fetchProblem)
        flow.select([home + "/budget.txt"])
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        flow.stopFetching()
        XCTAssertNil(flow.fetch)
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        flow.windowClosed()
        XCTAssertNil(flow.fetch)
    }

    /// Quick Look shows one file while another is on its way, and is closed. The last word counts: the other one doesn't open by
    /// itself once it is there.
    func testClosingQuickLookWhileAnotherFileIsOnItsWay() {
        var flow = opened()
        let one = QuickLookFile(backup: new, path: home + "/a.txt", size: 4), other = QuickLookFile(backup: new, path: home + "/budget.txt", size: 9)
        flow.select([other.path])
        XCTAssertEqual(flow.follow(shown: one, hasCopy: { $0 == one }), .fetch(other))
        XCTAssertEqual(flow.look(shown: one, hasCopy: { $0 == one }), .close)
        XCTAssertFalse(flow.isFetching)
        XCTAssertEqual(flow.fetchEnded(.done, of: other), .nothing)
        // Only the file that is waited for opens, and only when it is there.
        XCTAssertEqual(flow.look(shown: nil, hasCopy: { _ in false }), .fetch(other))
        XCTAssertEqual(flow.fetchEnded(.done, of: one), .nothing)
        XCTAssertEqual(flow.fetchEnded(.done, of: other), .open(other))
        XCTAssertEqual(flow.fetchEnded(.done, of: other), .nothing)
        for answer in [HelperAnswer.stopped, .locked] {
            _ = flow.look(shown: nil, hasCopy: { _ in false })
            XCTAssertEqual(flow.fetchEnded(answer, of: other), .nothing)
        }
    }

    /// The line is above the list only while the file it is about is the one that is selected there.
    func testTheLineAboutAFailedFetchStaysWithItsFile() {
        var flow = withResults()
        flow.selectResults([home + "/sub/budget.txt"])
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        flow.fetchEnded(.failed("host is down"), of: QuickLookFile(backup: new, path: home + "/sub/budget.txt", size: 9))
        XCTAssertNotNil(flow.fetchProblem)
        // The folder that shows again has nothing selected.
        XCTAssertEqual(flow.leaveResults(), .shown)
        XCTAssertNil(flow.fetchProblem)
        XCTAssertEqual(flow.goForward(), .shown)
        XCTAssertNotNil(flow.fetchProblem)
        // Another result is selected, and the first one again: the line is gone.
        var other = flow
        other.selectResults([home + "/budgets"])
        other.selectResults([home + "/sub/budget.txt"])
        XCTAssertNil(other.fetchProblem)
        // The same file in another backup is another file.
        var backup = flow
        _ = backup.pick(row: row(backup, old))
        XCTAssertNil(backup.fetchProblem)
        // In its own folder it is the same file still. A restore's page is about something else.
        answer(&flow, flow.showEnclosing())
        XCTAssertFalse(flow.showsResults)
        XCTAssertNotNil(flow.fetchProblem)
        flow.showsReport = true
        XCTAssertNil(flow.fetchProblem)
    }

    func testTheWordsOfAFetch() {
        var fetch = QuickLookFetch(file: QuickLookFile(backup: new, path: "/a/movie.mov", size: 461_000_000))
        XCTAssertEqual(fetch.title, "Loading “movie.mov”…")
        XCTAssertEqual(fetch.words, "Zero KB of 461 MB".replacingOccurrences(of: "Zero KB", with: TimeText.size(0)).replacingOccurrences(of: "461 MB", with: TimeText.size(461_000_000)))
        fetch.bytes = 120_000_000
        XCTAssertEqual(fetch.words, "\(TimeText.size(120_000_000)) of \(TimeText.size(461_000_000))")
        XCTAssertEqual(fetch.share, 120.0 / 461, accuracy: 0.001)
        XCTAssertEqual(QuickLookFetch(file: QuickLookFile(backup: new, path: "/a/empty", size: 0)).share, 0)
    }

    // MARK: - the keys

    /// Esc and Command-Period, place by place.
    func testEsc() {
        var flow = opened()
        // A folder shows: a reading is stopped, and the search isn't touched.
        XCTAssertEqual(flow.escape(isAsking: false), .nothing)
        XCTAssertEqual(flow.escape(isAsking: true), .stop)
        _ = flow.typed("budget")
        _ = flow.searchNow(home: home)
        // The results show: a search that runs is stopped, and after that the folder comes back.
        XCTAssertEqual(flow.escape(isAsking: false), .stopSearch)
        XCTAssertEqual(flow.escape(isAsking: true), .stopSearch, "the list of the backups is read beside it")
        flow.stopSearch()
        XCTAssertEqual(flow.escape(isAsking: false), .leaveResults)
        XCTAssertEqual(flow.leaveResults(), .shown)
        XCTAssertFalse(flow.showsResults)
        XCTAssertEqual(flow.searchText, "budget")
        XCTAssertTrue(flow.canGoForward)
        _ = flow.goOnSearching()
        XCTAssertEqual(flow.escape(isAsking: false), .nothing)
        XCTAssertEqual(flow.goForward(), .shown)
        // A folder is on its way from the results: that is what was asked for last.
        found(&flow, hit("/budgets", [new], .folder))
        XCTAssertNotEqual(flow.openResult(home + "/budgets"), .nothing)
        XCTAssertEqual(flow.escape(isAsking: true), .stop)
        flow.failed()
        XCTAssertEqual(flow.escape(isAsking: false), .stopSearch)
        // A restore's page is closed at once, whatever is being read or searched.
        flow.showsReport = true
        XCTAssertEqual(flow.escape(isAsking: true), .closeReport)
        // Before all of it: a file that is being fetched for Quick Look.
        flow.showsReport = false
        flow.selectResults([])
        found(&flow, hit("/budget.txt", [new], size: 9))
        flow.selectResults([home + "/budget.txt"])
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        XCTAssertEqual(flow.escape(isAsking: true), .stopFetch)
        flow.showsReport = true
        XCTAssertEqual(flow.escape(isAsking: false), .stopFetch)
    }

    /// Whether the window hears Esc before the list does, or when nothing has the keyboard. In the search field Esc is the
    /// field's, whatever else goes on.
    func testWhenEscIsTheWindowsOwn() {
        var flow = withResults()
        for isTyping in [false, true] { XCTAssertFalse(flow.takesEscape(isTyping: isTyping)) }
        flow.selectResults([home + "/sub/budget.txt"])
        _ = flow.look(shown: nil, hasCopy: { _ in false })
        XCTAssertTrue(flow.takesEscape(isTyping: false))
        XCTAssertFalse(flow.takesEscape(isTyping: true))
        flow.stopFetching()
        for isTyping in [false, true] { XCTAssertFalse(flow.takesEscape(isTyping: isTyping)) }
        flow.showsReport = true
        XCTAssertTrue(flow.takesEscape(isTyping: false))
        XCTAssertFalse(flow.takesEscape(isTyping: true))
    }

    func testTheMenusCommands() {
        var flow = opened()
        XCTAssertTrue(flow.menu(isFront: true).find)
        XCTAssertFalse(flow.menu(isFront: true).quickLook)
        XCTAssertFalse(flow.menu(isFront: true).enclosing)
        XCTAssertFalse(flow.menu(isFront: false).find)
        flow.browser.selection = [home + "/budget.txt"]
        XCTAssertTrue(flow.menu(isFront: true).quickLook)
        XCTAssertFalse(flow.menu(isFront: false).quickLook)
        XCTAssertEqual(flow.menu(isFront: true).quickLookTitle, "Quick Look")
        // While Quick Look is open its command closes it, whatever is selected, and is called so. While its window has the keyboard,
        // the others are grey.
        var looking = BackupsFlow.Menu()
        looking.quickLook = true
        looking.quickLookTitle = "Close Quick Look"
        XCTAssertEqual(flow.menu(isFront: false, isLooking: true, isOpen: true), looking)
        flow.browser.selection = []
        XCTAssertTrue(flow.menu(isFront: true, isOpen: true).quickLook)
        XCTAssertEqual(flow.menu(isFront: true, isOpen: true).quickLookTitle, "Close Quick Look")
        XCTAssertFalse(flow.menu(isFront: false, isOpen: true).quickLook, "another window is in front")
        flow = withResults()
        XCTAssertFalse(flow.menu(isFront: true).restore)
        flow.selectResults([home + "/sub/budget.txt"])
        let all = flow.menu(isFront: true)
        XCTAssertTrue(all.restore && all.quickLook && all.enclosing && all.find && all.back)
        XCTAssertFalse(all.up || all.forward)
        flow.showsReport = true
        let page = flow.menu(isFront: true)
        XCTAssertTrue(page.find)
        XCTAssertFalse(page.quickLook || page.enclosing || page.restore)
        // Before a list there is nothing to find.
        XCTAssertFalse(BackupsFlow().menu(isFront: true).find)
    }

    /// A search, a restore, and the reading of a folder.
    func testHowManyHelpersRunAtOnce() { XCTAssertEqual(BackupsFlow.helpersAtOnce, 3) }
}
