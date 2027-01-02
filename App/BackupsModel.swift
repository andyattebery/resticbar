import AppKit
import Foundation
import QuickLookUI
import ResticBarCore

/// The window "Backups", and the one restore that can run. `StatusModel` owns it, so a restore goes on when the window is
/// closed. It starts the helper and hands what comes back to the core's `BackupsFlow`, `BackupSearch`, `RestoreOffer` and
/// `RestoreActivity`, which decide; nothing here does. Everything published is touched on the main thread alone.
final class BackupsModel: ObservableObject {
    @Published private(set) var flow: BackupsFlow {
        didSet {
            tellTheMenu()
            // The restore's page was left, whichever way: nobody waits for the look at its folder.
            if oldValue.showsReport, !flow.showsReport { stopLooking() }
            // Not from in here: it changes the flow again.
            if flow.lookTarget != oldValue.lookTarget { DispatchQueue.main.async { self.goWithTheSelection() } }
        }
    }
    /// Counts up whenever the table has to draw anew.
    @Published private(set) var tableVersion = 0
    /// The same for the list of a search's results.
    @Published private(set) var resultsVersion = 0
    /// Counts up whenever the search field is to have the keyboard, and whenever the list is.
    @Published private(set) var finds = 0
    @Published private(set) var listCalls = 0
    private var listCall: KeyboardCall?
    /// The list of the backups couldn't be read, and a folder couldn't: each has its own line's worth, so that one asking's
    /// good answer doesn't take the other's failure away. What was read stays on screen.
    @Published private(set) var listProblem: HelperAnswer.Problem?
    @Published private(set) var folderProblem: HelperAnswer.Problem?
    /// The list of the backups, or a folder, is being read.
    @Published private(set) var isAsking = false
    /// The asking has gone on for a while: a line with a Stop button shows.
    @Published private(set) var asksForLong = false
    /// The window "Backups" is the key window: its menu commands apply. Without it they are grey.
    @Published private(set) var isFront = false { didSet { tellTheMenu() } }

    /// From the window's own view. Only a change is published: the view can say it while SwiftUI builds the window.
    func setFront(_ front: Bool) {
        // How a restore ended is seen now, so the menu has no line for it any more.
        if front, flow.hasUnseenEnd {
            flow.cameToFront()
            onRestoreChanged()
        }
        if front != isFront { isFront = front }
    }
    /// Called on the main thread when the window's menu commands may have changed.
    var onMenuChanged: (BackupsFlow.Menu) -> Void = { _ in }

    private func tellTheMenu() {
        let screen = self.screen(now: Date())
        onMenuChanged(flow.menu(isFront: isFront, isLooking: isLooking, isOpen: quickLookURL != nil, restore: screen.title, actions: screen.toolbar,
                                blocked: screen.blocksRestore != nil))
    }

    /// The copy that macOS's Quick Look window shows. SwiftUI makes it nil when that window is closed.
    @Published var quickLookURL: URL? {
        didSet {
            if quickLookURL == nil, oldValue != nil {
                // Quick Look was closed, whichever way: a file that is still on its way isn't wanted any more.
                if flow.isFetching { stopFetching() }
                closings += 1
                let mine = closings
                // Only for the last closing: one that comes in the meantime fades out just then, and would be brought back.
                for wait in [0.6, 2] { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { if self.closings == mine { self.takeAwayWhatIsLeftOfQuickLook() } } }
            }
            if (quickLookURL == nil) != (oldValue == nil) { tellTheMenu() }
        }
    }
    private var quickLookFile: QuickLookFile?
    /// Counts how often Quick Look was closed.
    private var closings = 0
    /// Counts the files that were selected: only the last one is fetched for an open Quick Look.
    private var goings = 0
    /// Quick Look's window has the keyboard: its command in the menu can be chosen then too.
    private var isLooking = false { didSet { if isLooking != oldValue { tellTheMenu() } } }
    /// The fetch for Quick Look has gone on for a while: a line with a bar and a Stop button shows.
    @Published private(set) var fetchesForLong = false
    private let copies = QuickLookCopies(folder: Surroundings.quickLookFolder)
    private var fetching = 0
    private var fetchStop: Stopper?
    private var searching = 0
    private var searchStop: Stopper?
    /// What the search that runs has found.
    private var feed: SearchFeed?
    /// Sorts what a search has found, off the main thread and one telling at a time.
    private let sorting = DispatchQueue(label: "results")
    /// The sheet, while it is open.
    @Published var offer: RestoreOffer?
    /// The restore that runs, or the last one until the next.
    @Published private(set) var activity: RestoreActivity? { didSet { onRestoreChanged(); tellTheMenu() } }
    /// A restore into a new folder that didn't finish.
    @Published private(set) var unfinished: RestoreRecord?
    /// The record's file, when it can't be read.
    @Published private(set) var unreadableRecord: String?
    /// Why "Resume Restore" was refused.
    @Published private(set) var finishRefused: String? { didSet { tellTheMenu() } }
    /// The question before a restore that writes is cancelled.
    @Published var asksToCancel = false
    /// The question before a restore that could still be finished is dismissed.
    @Published var dismissQuestion: RestoreActivity.Question?
    /// A restore couldn't start, or ended with an error: said in an alert, once.
    @Published var restoreAlert: HelperAnswer.Problem?

    private static let daysKey = "backupsWindow.openDays"
    private static let sectionsKey = "backupsWindow.closedSections"
    private static let sortColumnKey = "backupsWindow.sortColumn"
    private static let sortAscendingKey = "backupsWindow.sortAscending"

    /// Called whenever a restore begins, moves on or ends: the menu has its line.
    var onRestoreChanged: () -> Void = {}
    /// Called when the state folder has to be read anew: a restore has ended, or its record was left.
    var readState: () -> Void = {}

    private let locations = Surroundings.locations
    private let slots = DispatchSemaphore(value: BackupsFlow.helpersAtOnce)
    private let calls = DispatchQueue(label: "backups", attributes: .concurrent)
    /// The call for folders that counts, and the reading of the list: apart from each other. An answer to an older one is dropped.
    private var browsing = 0
    private var browsingStop: Stopper?
    private var listing = 0
    private var listingStop: Stopper?
    private var isListing = false
    private var isBrowsing = false
    private var checking = 0
    private var checkingStop: Stopper?
    private var restoreStop: Stopper?
    private let quitLock = NSLock()
    private var whenHelperEnds: [() -> Void] = []

    /// Ends one helper early. A stop that comes before the helper has started reaches it at its start.
    private final class Stopper {
        private let lock = NSLock()
        private var stop: (() -> Void)?
        private var wanted = false

        func started(_ stop: @escaping () -> Void) {
            lock.lock()
            self.stop = stop
            let now = wanted
            lock.unlock()
            if now { stop() }
        }

        func stopNow() {
            lock.lock()
            wanted = true
            let stop = self.stop
            lock.unlock()
            stop?()
        }
    }

    init() {
        let defaults = UserDefaults.standard
        var sort = FolderBrowser.Sort()
        if let column = defaults.string(forKey: BackupsModel.sortColumnKey).flatMap(FolderBrowser.Column.init) {
            sort = FolderBrowser.Sort(column: column, ascending: defaults.object(forKey: BackupsModel.sortAscendingKey) as? Bool ?? true)
        }
        flow = BackupsFlow(openDays: Set(defaults.stringArray(forKey: BackupsModel.daysKey) ?? []),
                           closedSections: Set(defaults.stringArray(forKey: BackupsModel.sectionsKey) ?? []), sort: sort)
        // What a crash left.
        copies.removeAll()
        // SwiftUI doesn't say whether Quick Look's window has the keyboard.
        for (name, isKey) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.object is QLPreviewPanel { self?.isLooking = isKey }
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { BackupsModel.goesToTheListBehind($0) ? nil : $0 }
        NotificationCenter.default.addObserver(forName: NSOutlineView.selectionDidChangeNotification, object: nil, queue: .main) { BackupsSidebar.takeTheOldLightOff($0) }
    }

    private var store: StateStore { StateStore(folder: locations.stateFolder) }
    private var home: String { locations.home.path }

    // MARK: - what the window says

    var browser: FolderBrowser { flow.browser }
    var problem: HelperAnswer.Problem? { folderProblem ?? listProblem }
    /// Which backup the restore is from, for its page. Noted at its start: the backup can be gone from the list later.
    @Published private(set) var restoreSource: String?
    /// What the folder of the unfinished restore holds, by the helper's look: for one that this start of the app has no
    /// report of. `of` is the record it was asked for.
    @Published private(set) var looked: (of: RestoreRecord, report: RestoreReport)?
    private var looking = 0
    private var lookingStop: Stopper?

    /// Asks the helper what is in the unfinished restore's folder, when the page has nothing better: once for a record,
    /// and again whenever the page is shown, since the folder can have changed. A look that fails leaves what was selected.
    private func lookAtTheFolder() {
        guard flow.showsReport, !isRestoring, let record = unfinished, restoreState.wantsLook else { return }
        looking += 1
        let mine = looking
        lookingStop?.stopNow()
        let stopper = Stopper()
        lookingStop = stopper
        let request = RestoreRequest(backup: record.backup, items: record.items, place: record.place, finish: true)
        start(HelperAnswer.restoreLook, input: HelperAnswer.input(request), stopper: stopper) { answer, lines in
            let report = answer == .done ? RestoreNotice.looked(lines, home: self.home) : nil
            DispatchQueue.main.async {
                guard self.looking == mine else { return }
                self.lookingStop = nil
                if let report, self.unfinished == record { self.looked = (record, report) }
            }
        }
    }

    /// A look that still runs is ended: nobody wants its answer any more, and it holds a helper's place.
    private func stopLooking() {
        looking += 1
        lookingStop?.stopNow()
        lookingStop = nil
    }

    /// Which state the one restore is in. What the window shows of it is `screen` alone.
    var restoreState: RestoreState { RestoreState.of(activity: activity, record: unfinished, refused: finishRefused) }
    /// What every part of the window shows of the restore now.
    func screen(now: Date) -> RestoreScreen {
        // One that waits for a choice can be from before this start of the app: its record says which backup it is from.
        var source = restoreSource
        if let record = unfinished, !isRestoring { source = flow.source(ofRestoreFrom: record.backup, calendar: .current, locale: .autoupdatingCurrent) }
        let looked = self.looked.flatMap { $0.of == unfinished ? $0.report : nil }
        return restoreState.screen(home: home, from: source, looked: looked, now: now, calendar: .current, locale: .autoupdatingCurrent)
    }
    /// The name of the restore whose page can show. nil without one.
    private func nameOnThePage(_ screen: RestoreScreen) -> String? { screen.title == nil ? nil : screen.name }
    var title: String {
        let screen = self.screen(now: Date())
        return flow.title(fallback: BackupsWindow.title, reportOf: nameOnThePage(screen), titled: screen.title ?? "")
    }
    var subtitle: String { flow.subtitle(calendar: .current, locale: .autoupdatingCurrent, reportOf: nameOnThePage(screen(now: Date()))) }
    var showsFacts: Bool { flow.showsFacts(reportOf: nameOnThePage(screen(now: Date()))) && !facts.isEmpty }
    var facts: [BackupSidebar.Fact] { flow.facts(locale: .autoupdatingCurrent) }
    var otherSetLine: FolderBrowser.OtherSetLine? { flow.otherSetLine(calendar: .current, locale: .autoupdatingCurrent) }
    var emptyWords: String? { flow.emptyWords(isAsking: isAsking) }
    var isRestoring: Bool { activity?.isRunning ?? false }
    /// The restore's own page stands in the place of a backup's folders.
    var showsReport: Bool { flow.showsPage(hasRestore: restoreState != .none) }

    /// What the menu says of a restore.
    func status(now: Date) -> RestoreStatus {
        guard let activity else { return RestoreStatus() }
        let line = activity.line(now: now, calendar: .current, locale: .autoupdatingCurrent)
        return activity.isRunning ? RestoreStatus(running: line, cancelAsksFirst: activity.cancelAsksFirst) : RestoreStatus(last: flow.hasUnseenEnd ? line : nil)
    }

    func setOpen(day: String, _ open: Bool) {
        if open { flow.openDays.insert(day) } else { flow.openDays.remove(day) }
        savePreferences()
    }

    func setOpen(section: String, _ open: Bool) {
        if open { flow.closedSections.remove(section) } else { flow.closedSections.insert(section) }
        savePreferences()
    }

    private func savePreferences() {
        UserDefaults.standard.set(flow.openDays.sorted(), forKey: BackupsModel.daysKey)
        UserDefaults.standard.set(flow.closedSections.sorted(), forKey: BackupsModel.sectionsKey)
    }

    // MARK: - the window comes and goes

    func windowOpened() {
        guard !flow.isOpen else { return }
        flow.windowOpened()
        readState()
        readList()
    }

    func windowClosed() {
        stop(BackupsFlow.Stops(folders: isBrowsing, list: isListing))
        // A line is about what the window was asked: it doesn't wait for the next opening.
        listProblem = nil
        folderProblem = nil
        closeOffer()
        stopLooking()
        endTheSearch()
        // SwiftUI takes Quick Look's window away only while the one it belongs to is there. One that is closing already is left alone.
        let isOpen = quickLookURL != nil
        closeQuickLook()
        if isOpen, QLPreviewPanel.sharedPreviewPanelExists() { QLPreviewPanel.shared().orderOut(nil) }
        endTheFetch()
        copies.removeAll()
        flow.windowClosed()
        resultsVersion += 1
    }

    /// The state folder was read just now: a backup may have ended, or a restore's record come or gone. Main thread only.
    func stateChanged(repository: RepositoryState?, unfinished record: RestoreRecord?, unreadable: String?) {
        if record != unfinished {
            unfinished = record
            if looked?.of != record { looked = nil }
            tellTheMenu()
            lookAtTheFolder()
        }
        // The page of a restore that is gone gives way to the folders.
        if restoreState == .none, flow.showsReport { flow.showsReport = false }
        if unreadable != unreadableRecord { unreadableRecord = unreadable }
        if record == nil, finishRefused != nil { finishRefused = nil }
        if flow.isListDue(repository: repository, isListing: isListing) { readList() }
    }

    // MARK: - asking the helper

    /// Starts the helper on a queue of its own, when one of the places is free. `onLine` and `then` are called off the main
    /// thread. Without `keepsLines` only a refusal's line is kept: a restore prints a line for every file.
    private func start(_ arguments: [String], input: String? = nil, stopper: Stopper, keepsLines: Bool = true,
                       onLine: @escaping (HelperLine) -> Void = { _ in }, then: @escaping (HelperAnswer, [HelperLine]) -> Void) {
        calls.async {
            self.slots.wait()
            defer { self.slots.signal() }
            var lines: [HelperLine] = []
            let answer = HelperProgram.run(arguments, input: input, keepsLines: false, onStart: { stopper.started($0) }, onLine: { text in
                guard let line = HelperLine(json: text) else { return }
                if keepsLines || line.type == .refused { lines.append(line) }
                onLine(line)
            })
            then(HelperAnswer(end: answer.end, lines: lines, said: answer.said), lines)
        }
    }

    /// Whether anything is being read, and the line with Stop once that has gone on for a while.
    private func asking() {
        let now = isListing || isBrowsing
        if now != isAsking { isAsking = now }
        guard now else {
            asksForLong = false
            return
        }
        let list = listing, folders = browsing
        DispatchQueue.main.asyncAfter(deadline: .now() + BackupsFlow.patience) {
            if (self.isListing && self.listing == list) || (self.isBrowsing && self.browsing == folders) { self.asksForLong = true }
        }
    }

    /// Reads the list of the backups: when the window opens, on Reload, after a restore, and when a set has a newer backup.
    func readList() {
        listingStop?.stopNow()
        listing += 1
        let mine = listing
        let stopper = Stopper()
        listingStop = stopper
        isListing = true
        asking()
        calls.async {
            self.slots.wait()
            defer { self.slots.signal() }
            let settings = SettingsReader.read(locations: self.locations)
            var answer = HelperProgram.Answer(end: .exit(Outcome.exitBadSettings))
            if case .ok = settings { answer = HelperProgram.run(["snapshots"], onStart: { stopper.started($0) }) }
            let snapshots = answer.end == .exit(0) ? try? Snapshots.parse(answer.output) : nil
            let ended = HelperAnswer(end: answer.end, said: answer.said)
            DispatchQueue.main.async {
                guard self.listing == mine else { return }
                self.isListing = false
                self.listingStop = nil
                self.asking()
                guard case .ok(let settings) = settings, let snapshots else {
                    if ended == .stopped {
                        self.listProblem = self.flow.listStopped()
                    } else {
                        self.flow.listFailed()
                        self.listProblem = ended == .done ? HelperAnswer.failed("The list of backups couldn’t be read.").problem : ended.problem
                    }
                    return
                }
                self.listProblem = nil
                self.take(self.flow.listed(snapshots, settings: settings, now: Date(), calendar: .current, locale: .autoupdatingCurrent))
                // Backups that are gone have left the results.
                self.resultsVersion += 1
                self.savePreferences()
                if self.flow.searchWaitsForTheList { self.searchNow() }
            }
        }
    }

    /// Does what the core says comes next: draws, or runs one call of `list`.
    private func take(_ step: BackupsFlow.Step) {
        switch step {
        case .nothing:
            break
        case .shown:
            tableVersion += 1
            if !isBrowsing, case .ask(let more) = flow.settled() { ask(more) }
        case .ask(let request):
            tableVersion += 1
            ask(request)
        }
    }

    private func ask(_ request: FolderBrowser.Request) {
        browsingStop?.stopNow()
        browsing += 1
        let mine = browsing
        let stopper = Stopper()
        browsingStop = stopper
        isBrowsing = true
        asking()
        start(HelperAnswer.list(backup: request.backup, paths: request.paths), stopper: stopper) { answer, lines in
            // The look at the Mac's disk is made here, off the main thread.
            let listing = answer == .done ? FolderListing.read(lines, backup: request.backup, asked: request.paths, disk: SystemDisk()) : nil
            DispatchQueue.main.async {
                guard self.browsing == mine else { return }
                self.isBrowsing = false
                self.browsingStop = nil
                self.asking()
                if let listing {
                    self.folderProblem = nil
                    self.take(self.flow.took(listing))
                } else {
                    self.flow.failed()
                    self.folderProblem = answer.problem
                    self.tableVersion += 1
                }
            }
        }
    }

    func pick(row: String?) {
        let before = flow.browser.target?.backup
        let step = flow.pick(row: row)
        // The same backup as before, as when the restore's page is left: a line about its folders is still true. In a search it is
        // another backup's results that show.
        if step == .shown, flow.browser.target?.backup == before, !flow.browser.showsResults { take(step) } else { move(step) }
        resultsVersion += 1
        take(flow.searchThePicked(home: home), after: BackupsFlow.restBeforeAStart)
        stopWhatWasForgotten()
    }

    /// The owner stays with the results of a search, or has gone back to what was read before, and a folder that was on its way isn't
    /// wanted any more: nor is its reading.
    private func stopWhatWasForgotten() {
        if isBrowsing, !flow.browser.isWaiting, flow.showsResults || flow.browser.unread == nil { stop(BackupsFlow.Stops(folders: true, list: false)) }
    }
    func show(_ backup: BackupSidebar.Backup) { move(flow.show(backup)) }
    func go(to folder: String) { move(flow.go(to: folder)) }
    func goBack() { move(flow.goBack()) }
    func goForward() { move(flow.goForward()) }
    func goUp() { move(flow.goUp()) }

    /// A move of the owner's. When it shows something that was read before, the line about a folder that couldn't be read is
    /// about something else by now.
    private func move(_ step: BackupsFlow.Step) {
        if step == .shown { forgetTheProblem() }
        take(step)
        stopWhatWasForgotten()
    }

    /// The line about a folder that couldn't be read goes. Without a folder on screen it stays: it is what the empty window has to say.
    private func forgetTheProblem() {
        if folderProblem != nil, flow.browser.target != nil { folderProblem = nil }
    }

    func opened(_ folder: String) { take(flow.opened(folder, isAsking: isBrowsing)) }
    func closed(_ folder: String) { flow.browser.close(folder) }

    func select(_ paths: Set<String>) {
        if flow.browser.selection != paths { flow.select(paths) }
    }

    func sort(by column: FolderBrowser.Column, ascending: Bool) {
        guard flow.browser.sort != FolderBrowser.Sort(column: column, ascending: ascending) else { return }
        flow.browser.sort = FolderBrowser.Sort(column: column, ascending: ascending)
        UserDefaults.standard.set(column.rawValue, forKey: BackupsModel.sortColumnKey)
        UserDefaults.standard.set(ascending, forKey: BackupsModel.sortAscendingKey)
        tableVersion += 1
    }

    func showReport() {
        flow.showsReport = true
        lookAtTheFolder()
    }

    /// Stop, Esc and Command-Period: the asking ends, and what is shown stays.
    func stopBrowsing() {
        guard isAsking else { return }
        stop(BackupsFlow.stops(isListing: isListing, isBrowsing: isBrowsing))
    }

    private func stop(_ stops: BackupsFlow.Stops) {
        if stops.list, isListing {
            listingStop?.stopNow()
            listing += 1
            isListing = false
            listProblem = flow.listStopped()
        }
        if stops.folders, isBrowsing {
            browsingStop?.stopNow()
            browsing += 1
            isBrowsing = false
            flow.failed()
        }
        // What is still being read gets its own three seconds before the line with Stop shows again.
        asksForLong = false
        asking()
        tableVersion += 1
    }

    func tryAgain() {
        switch flow.tryAgain(foldersFailed: folderProblem != nil) {
        case .list:
            listProblem = nil
            readList()
        case .step(let step):
            folderProblem = nil
            take(step)
        }
    }

    func escape() {
        switch flow.escape(isAsking: isAsking) {
        case .stop: stopBrowsing()
        case .closeReport:
            flow.showsReport = false
            giveTheListTheKeyboard()
        case .stopFetch: stopFetching()
        case .stopSearch: stopSearch()
        case .leaveResults: move(flow.leaveResults())
        case .nothing: break
        }
    }

    // MARK: - the search

    func typed(_ text: String) {
        guard let step = flow.typed(text) else { return }
        endTheSearch()
        resultsVersion += 1
        move(step)
    }
    func choose(_ scope: BackupSearch.Scope) { take(flow.choose(scope, home: home)) }

    /// Return in the field. From then on the list has the keyboard, so that the arrow keys and the space bar work at once.
    func searchNow() {
        take(flow.searchNow(home: home))
        if flow.showsResults { giveTheListTheKeyboard(.fromTheField) }
    }

    /// "Continue", and "Try Again" beside the line about a backup that couldn't be read.
    func goOnSearching() { take(flow.goOnSearching()) }

    func stopSearch() {
        // What came since the window was told last stays too.
        let last = feed?.stop()
        endTheSearch()
        flow.stopSearch()
        if let last { show(last, of: searching) }
    }

    func find() { finds += 1 }

    /// After Return the list takes the keyboard from the field. Else it does only when nothing has it by then: who goes through
    /// the backups in the sidebar keeps the arrow keys there.
    enum KeyboardCall {
        case fromTheField, ifNothingHasIt

        /// Of two that come together the firmer one counts: Return over the results of all exchanges the sidebar's list too.
        static func firmer(_ one: KeyboardCall?, _ other: KeyboardCall) -> KeyboardCall { one == .fromTheField ? .fromTheField : other }
    }

    func giveTheListTheKeyboard(_ call: KeyboardCall = .ifNothingHasIt) {
        listCall = .firmer(listCall, call)
        listCalls += 1
    }

    /// The call for the list that asks, once, and only for the one that shows: the one that is on its way out asks too.
    func takeTheCall(_ list: FolderTable.List) -> KeyboardCall? {
        guard list == (flow.showsResults ? .results : .folders) else { return nil }
        defer { listCall = nil }
        return listCall
    }

    func selectResults(_ paths: Set<String>) {
        if flow.resultSelection != paths { flow.selectResults(paths) }
    }

    func stayWithTheResults() { flow.stayWithTheResults() }

    func sortResults(by column: FolderBrowser.Column, ascending: Bool) {
        flow.sortResults(by: FolderBrowser.Sort(column: column, ascending: ascending))
        resultsVersion += 1
    }

    func openResult(_ path: String) { move(flow.openResult(path)) }
    func showEnclosing() { move(flow.showEnclosing()) }

    /// "Open", Command-O and Command-Down: what a double-click on the selected row does.
    func openSelection() {
        switch flow.openTarget {
        case .folder(let path)?: if flow.showsResults { openResult(path) } else { go(to: path) }
        case .file?: lookAt()
        case nil: break
        }
    }

    /// `rest`: how long to wait before the helper is started. The search that ran before is over at once.
    private func take(_ step: BackupsFlow.SearchStep, after rest: TimeInterval = 0) {
        switch step {
        case .nothing: return
        case .shown: break
        case .stop: endTheSearch()
        case .search(let text, let backups):
            endTheSearch()
            let mine = searching
            if rest == 0 { search(for: text, in: backups) } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + rest) { if self.searching == mine { self.search(for: text, in: backups) } }
            }
        }
        resultsVersion += 1
        // The owner has gone on to the results: neither a line about a folder is about them, nor one that is on its way from them wanted.
        if flow.showsResults { forgetTheProblem() }
        stopWhatWasForgotten()
    }

    /// The helper is told to stop, and whatever it still says counts for nothing.
    private func endTheSearch() {
        searching += 1
        searchStop?.stopNow()
        searchStop = nil
        feed = nil
    }

    /// The helper prints a line for everything it finds. They are taken where they come, by a `SearchFeed`, which says when the
    /// window is told.
    private func search(for text: String, in backups: [String]) {
        guard let search = flow.search else { return }
        let mine = searching
        let stopper = Stopper()
        searchStop = stopper
        let feed = SearchFeed(search, disk: SystemDisk())
        self.feed = feed
        start(HelperAnswer.search(text: text, backups: backups), stopper: stopper, keepsLines: false,
              onLine: { line in if feed.take(line) { self.sorting.async { self.tell(of: feed, mine) } } },
              then: { answer, _ in self.sorting.async { if let last = feed.ended(answer) { self.show(last, of: mine) } } })
    }

    /// One telling, and after a pause the next, until nothing came in between. On the queue that sorts, as the end is too: so what
    /// was asked for first is shown first, and the end last.
    private func tell(of feed: SearchFeed, _ number: Int) {
        guard let news = feed.news() else { return }
        show(news, of: number) { self.sorting.asyncAfter(deadline: .now() + feed.pause) { self.tell(of: feed, number) } }
    }

    /// Sorts the results of the backup that shows off the main thread, and shows them, unless the search of that number is over by then.
    private func show(_ search: BackupSearch, of number: Int, then: @escaping () -> Void = {}) {
        DispatchQueue.main.async {
            guard self.searching == number else { return }
            let backup = self.flow.shown(in: search), sort = self.flow.resultSort
            self.sorting.async {
                let sorted = FolderBrowser.sorted(search.rows(in: backup), by: sort)
                DispatchQueue.main.async {
                    guard self.searching == number else { return }
                    if self.flow.found(search, sorted: sorted, of: backup, by: sort) { self.resultsVersion += 1 }
                    then()
                }
            }
        }
    }

    // MARK: - Quick Look

    /// What Quick Look's window shows now. nil while it isn't open.
    var shownInQuickLook: QuickLookFile? { quickLookURL == nil ? nil : quickLookFile }
    var lookTitle: String { BackupsFlow.lookTitle(closes: shownInQuickLook != nil) }

    /// The space bar, the eye and Command-Y: it opens, and closes again.
    func look() { take(flow.look(shown: shownInQuickLook, hasCopy: hasCopy)) }

    /// A double-click, and a right-click on another file than the one that shows.
    func lookAt() { take(flow.lookAt(shown: shownInQuickLook, hasCopy: hasCopy)) }

    private func hasCopy(_ file: QuickLookFile) -> Bool { copies.copy(of: file) != nil }

    /// Another file is selected: an open Quick Look goes over to it, at once if the copy is there. The arrow keys go past many files:
    /// one is fetched once the selection rests on it.
    private func goWithTheSelection() {
        goings += 1
        guard shownInQuickLook != nil || flow.isFetching else { return }
        let mine = goings
        let go = { self.take(self.flow.follow(shown: self.shownInQuickLook, hasCopy: self.hasCopy)) }
        if let file = flow.lookTarget, file == shownInQuickLook || hasCopy(file) { return go() }
        DispatchQueue.main.asyncAfter(deadline: .now() + BackupsFlow.restBeforeAStart) { if self.goings == mine { go() } }
    }

    /// The arrow keys in Quick Look's window go through the list behind it, as in Finder, or through the backups if the sidebar had the
    /// keyboard: the panel does nothing with them for a single file. Not while the restore's sheet stands before that list.
    private static func goesToTheListBehind(_ event: NSEvent) -> Bool {
        guard event.window is QLPreviewPanel, event.specialKey == .upArrow || event.specialKey == .downArrow, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              let behind = NSApp.windows.first(where: { $0.frameAutosaveName == BackupsWindow.frameName }), behind.attachedSheet == nil, let list = behind.firstResponder as? NSTableView else { return false }
        list.keyDown(with: event)
        return true
    }

    func fetchAgain() { take(flow.fetchAgain()) }

    func stopFetching() {
        endTheFetch()
        flow.stopFetching()
    }

    private func take(_ step: BackupsFlow.LookStep) {
        guard step != .nothing else { return }
        // Whatever comes next: one that ran before is over.
        endTheFetch()
        switch step {
        case .nothing: break
        case .close: closeQuickLook()
        case .open(let file): open(file)
        case .fetch(let file): fetch(file)
        }
    }

    private func open(_ file: QuickLookFile) {
        guard let path = copies.copy(of: file) else { return }
        quickLookFile = file
        quickLookURL = URL(fileURLWithPath: path)
    }

    private func closeQuickLook() {
        quickLookURL = nil
        quickLookFile = nil
    }

    /// A panel that is told to go while it comes up can stay, and one that is told so while it fades out comes back: macOS takes the
    /// second word for the opposite. So a while after the last word it is looked whether one is still there.
    private func takeAwayWhatIsLeftOfQuickLook() {
        guard quickLookURL == nil, QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
        panel.orderOut(nil)
    }

    private func endTheFetch() {
        fetching += 1
        fetchStop?.stopNow()
        fetchStop = nil
        fetchesForLong = false
    }

    private func fetch(_ file: QuickLookFile) {
        let mine = fetching
        guard let target = copies.place(for: file) else {
            flow.fetchEnded(.failed("The temporary folder couldn’t be created."), of: file)
            return
        }
        let stopper = Stopper()
        fetchStop = stopper
        DispatchQueue.main.asyncAfter(deadline: .now() + BackupsFlow.patience) { if self.fetching == mine { self.fetchesForLong = true } }
        start(HelperAnswer.fetch(backup: file.backup, file: file.path, size: file.size, target: target), stopper: stopper, keepsLines: false,
              onLine: { line in
                  guard line.type == .progress, let bytes = line.bytes else { return }
                  DispatchQueue.main.async { if self.fetching == mine { self.flow.fetched(bytes, of: file) } }
              },
              then: { answer, _ in
                  DispatchQueue.main.async {
                      guard self.fetching == mine else {
                          // The helper makes the file at its start, which can come after the copies were removed.
                          if self.flow.isOpen { self.copies.discard(target) } else { self.copies.removeAll() }
                          return
                      }
                      if answer == .done { self.copies.keep(file, at: target) } else { self.copies.discard(target) }
                      self.endTheFetch()
                      self.take(self.flow.fetchEnded(answer, of: file, shown: self.shownInQuickLook, hasCopy: self.hasCopy))
                  }
              })
    }

    // MARK: - a restore

    /// Opens the sheet for the selection, or for the folder that is shown, and asks the helper what the restore would do.
    func offerRestore() {
        guard let made = flow.offer(home: home, zone: .current, exists: { FileManager.default.fileExists(atPath: $0) }) else { return }
        closeOffer()
        offer = made
        let mine = checking
        let stopper = Stopper()
        checkingStop = stopper
        start(HelperAnswer.restoreCheck, input: HelperAnswer.input(made.request), stopper: stopper,
              onLine: { line in DispatchQueue.main.async { if self.checking == mine { self.offer?.take(line) } } },
              then: { answer, _ in DispatchQueue.main.async { if self.checking == mine { self.offer?.ended(answer) } } })
    }

    /// Cancel in the sheet. A check that still runs is stopped.
    func closeOffer() {
        checking += 1
        checkingStop?.stopNow()
        checkingStop = nil
        offer = nil
    }

    var canRestore: Bool { offer?.canRestore(unfinished: unfinished != nil, running: isRestoring) ?? false }

    /// Restore in the sheet: the sheet closes, and the restore runs.
    func restore() {
        guard let offer, canRestore else { return }
        closeOffer()
        run(offer.request, name: offer.name)
    }

    /// "Resume Restore": the same restore again, over the folder that the record names.
    func finishRestore() {
        guard let record = unfinished, !isRestoring else { return }
        run(RestoreRequest(backup: record.backup, items: record.items, place: record.place, finish: true), name: RestoreNotice.name(record), isFinish: true)
    }

    /// "Dismiss": the record that can't be read is renamed, and kept.
    func putAsideTheRecord() {
        calls.async {
            let aside = RestoreRecord.putAside(store: self.store)
            AppLog.note("a restore's record that couldn't be read was put aside: \(aside == nil ? "no" : "yes")")
            DispatchQueue.main.async { self.readState() }
        }
    }

    private func run(_ request: RestoreRequest, name: String, isFinish: Bool = false) {
        stopLooking()
        let stopper = Stopper()
        restoreStop = stopper
        // A page that shows stays: "Resume Restore" can be clicked on it. A new restore starts from a backup's folders.
        finishRefused = nil
        // What this start of the app knows of the restore that a finish goes over.
        let earlier = isFinish ? activity : nil
        activity = RestoreActivity(name: name, place: request.place, home: home, isFinish: isFinish)
        restoreSource = flow.source(ofRestoreFrom: request.backup, calendar: .current, locale: .autoupdatingCurrent)
        // The helper prints a line for every file. They are taken where they come, and the window is told a few times a second.
        let lock = NSLock()
        var working = RestoreActivity(name: name, place: request.place, home: home, isFinish: isFinish)
        var told = Date.distantPast
        start(HelperAnswer.restoreWrite, input: HelperAnswer.input(request), stopper: stopper, keepsLines: false,
              onLine: { line in
                  lock.lock()
                  let now = Date()
                  working.take(line, now: now)
                  let tell = now.timeIntervalSince(told) >= 0.25 ? working : nil
                  if tell != nil { told = now }
                  lock.unlock()
                  if let tell { DispatchQueue.main.async { if self.restoreStop === stopper { self.activity = tell } } }
              },
              then: { answer, _ in
                  lock.lock()
                  working.ended(answer)
                  let ended = working
                  lock.unlock()
                  self.tellWhoWaitsToQuit()
                  DispatchQueue.main.async {
                      self.restoreStop = nil
                      let isInFront = self.flow.isOpen && NSApp.isActive && self.isFront
                      self.flow.restoreEnded(windowInFront: isInFront)
                      self.activity = ended.keeping(earlier)
                      // A quit that began to wait between the helper's end and this line.
                      self.tellWhoWaitsToQuit()
                      if isFinish, case .refused(let why) = answer { self.finishRefused = ProblemText.sentence(RestoreOffer.words(why: why)) }
                      if self.screen(now: Date()).opensPage { self.flow.showsReport = true }
                      self.restoreAlert = ended.alert
                      self.readState()
                      // A finish that left no report: the folder says what it holds now.
                      self.lookAtTheFolder()
                      if ended.showsInFinder(windowInFront: isInFront) { self.showInFinder() }
                      if self.flow.isListDueAfterARestore { self.readList() }
                  }
              })
    }

    /// What the restore's page has in its toolbar, and the menu "Restore".
    func act(_ action: BackupsFlow.PageAction) {
        switch action {
        case .cancel: cancelRestore()
        case .finish:
            // Its progress is on its page, wherever the command was chosen.
            flow.showsReport = true
            finishRestore()
        case .showInFinder: showInFinder()
        case .dismiss: dismissRestore()
        }
    }

    /// The restore goes from the window: its panel, its page and the menu's line. What was restored stays. One that could still be
    /// finished is asked about first.
    func dismissRestore() {
        guard !isRestoring else { return }
        dismissQuestion = restoreState.dismissQuestion(home: home)
        if dismissQuestion == nil { dismissTheRestore() }
    }

    /// A restore that didn't finish is gone once its record is. Where that can't be removed, the panel stays.
    func dismissTheRestore() {
        dismissQuestion = nil
        guard !isRestoring else { return }
        guard unfinished != nil else { return forgetTheRestore() }
        stopLooking()
        calls.async {
            let isGone = RestoreRecord.leave(store: self.store)
            DispatchQueue.main.async {
                if isGone, !self.isRestoring {
                    // Known here already: the panel doesn't wait for the next look at the state folder.
                    self.unfinished = nil
                    self.forgetTheRestore()
                }
                self.readState()
            }
        }
    }

    private func forgetTheRestore() {
        flow.showsReport = false
        restoreAlert = nil
        activity = nil
    }

    func showInFinder() {
        guard let place = activity?.place else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: place)])
    }

    /// "Cancel Restore", in the window and in the menu. Once files are being written it asks first, on the window: it
    /// says whether it did, so that whoever called from outside the window opens it.
    @discardableResult func cancelRestore() -> Bool {
        guard isRestoring else { return false }
        if screen(now: Date()).cancelAsksFirst { asksToCancel = true } else { stopTheRestore() }
        return asksToCancel
    }

    func stopTheRestore() {
        asksToCancel = false
        restoreStop?.stopNow()
    }

    /// The app quits: the helper is told to stop, and `done` is called on the main thread when it has ended. The call comes
    /// through the run loop, not the main dispatch queue, which can stand still while the app waits to quit.
    func stopForQuit(_ done: @escaping () -> Void) {
        stopLooking()
        guard isRestoring else { return done() }
        quitLock.lock()
        whenHelperEnds.append(done)
        quitLock.unlock()
        restoreStop?.stopNow()
    }

    func stopAtTheAppsEnd() {
        stopLooking()
        endTheSearch()
        endTheFetch()
        copies.removeAll()
        restoreStop?.stopNow()
    }

    /// Called off the main thread, when the restore's helper has ended.
    private func tellWhoWaitsToQuit() {
        quitLock.lock()
        let waiting = whenHelperEnds
        whenHelperEnds = []
        quitLock.unlock()
        guard !waiting.isEmpty else { return }
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { waiting.forEach { $0() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
