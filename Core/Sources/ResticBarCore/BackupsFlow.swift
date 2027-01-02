import Foundation

/// What the window with the backups shows and what it asks of the helper next. The menu bar item starts the helper and
/// draws; which backup is shown when, what "Try Again" asks, and when the list is read again is decided here.
///
/// The list of the backups and the folders are asked for apart from each other: reading the list never stops a click on a
/// folder, and a click never stops the list. A search runs beside both, for minutes when it goes through every backup: it goes
/// on while a folder is looked at, and its results are one more place that Back and Forward know.
public struct BackupsFlow {
    /// How long an asking goes on before a line with a Stop button shows.
    public static let patience: TimeInterval = 3
    /// How long a selection rests before the helper is started for it, to fetch a file for a Quick Look that is open or to search the
    /// backup: the arrow keys go past many.
    public static let restBeforeAStart: TimeInterval = 0.25
    /// How many helpers the window runs at once: a search, a restore, and the reading of a folder. The folders have to open
    /// while one of the others runs for minutes.
    public static let helpersAtOnce = 3

    /// What follows a click, or an answer.
    public enum Step: Equatable {
        case nothing
        /// What was asked for is on screen: it had been read before.
        case shown
        /// One call of the helper's `list`.
        case ask(FolderBrowser.Request)
    }

    public enum TryAgain: Equatable {
        case list
        case step(Step)
    }

    public enum Escape: Equatable { case stopFetch, stopSearch, leaveResults, stop, closeReport, nothing }

    public private(set) var sidebar = BackupSidebar()
    /// The backup whose folders are shown.
    public private(set) var picked: BackupSidebar.Backup?
    /// A line above the table: the picked backup is gone, and which one stands in its place.
    public private(set) var pickNote: String?
    public var browser = FolderBrowser()
    /// The list of the backups has been read once.
    public private(set) var hasListed = false
    /// The report of the last restore stands in the table's place.
    public var showsReport = false
    /// The days of the sidebar that are open, and the sections that are closed.
    public var openDays: Set<String>
    public var closedSections: Set<String>
    public private(set) var isOpen = false
    /// A restore ended while the window wasn't in front, and it hasn't been since: until then the menu says how it ended.
    public private(set) var hasUnseenEnd = false

    private var settings: Settings?
    private var reload = BackupsReload()
    /// The section that was shown last, for when the window opens again.
    private var lastSection: String?
    private var wasOpened = false
    /// The window was opened again: once the list is read, the newest backup of the section shown last is picked.
    private var wantsNewest = false
    /// The last reading of the list failed or was stopped: "Try Again" reads it again.
    public private(set) var listIsMissing = false

    /// What stands in the search field.
    public private(set) var searchText = ""
    /// The search that stands: it runs, or its results are there to go back to. nil while the field is empty.
    public private(set) var search: BackupSearch?
    /// Return was pressed before the list of the backups was there: `searchNow` is due once it is.
    public private(set) var searchWaitsForTheList = false
    /// Counts the searches of all backups that the owner asked for. Which backups have results is in the sidebar: one that is hidden
    /// shows itself then.
    public private(set) var searchesOfAll = 0
    /// The searches before the one that stands, the later one first: for the same text typed again, for a click on the other choice, and
    /// for one on a backup that was searched before.
    private var kept: [BackupSearch] = []
    /// How many of one backup are kept. The one of all is kept too: it took minutes, and those took seconds.
    private static let mostKept = 12
    /// Where the way out of the results leads, when it isn't the backup beneath them: the one that was picked last. It was clicked right
    /// before they came, or beside those of one backup, or "This Backup" came to mean it. Or it stands in for the one that is gone. Every
    /// time the results come it is set anew.
    private var due: String?
    /// The backup that was clicked in a search of one backup, until `searchThePicked`, which the window calls right after the click.
    private var toSearch: String?
    /// What was selected in the backup before that click, and has to be found in this one first: it is selected as soon as it is.
    private var awaited: Set<String> = []
    /// The results of the backup whose results show, in the list's order.
    public private(set) var results: [FolderItem] = []
    public private(set) var resultSort = FolderBrowser.Sort()
    public private(set) var resultSelection: Set<String> = []
    /// The results that are selected, in the list's order.
    private var selected: [FolderItem] = []
    /// The file that is fetched for Quick Look, or that couldn't be.
    public private(set) var fetch: QuickLookFetch?

    public init(openDays: Set<String> = [], closedSections: Set<String> = [], sort: FolderBrowser.Sort = FolderBrowser.Sort()) {
        self.openDays = openDays
        self.closedSections = closedSections
        browser.sort = sort
    }

    // MARK: - the window comes and goes

    public mutating func restoreEnded(windowInFront: Bool) { hasUnseenEnd = !windowInFront }

    /// Whoever looks at the window has the restore there: in its sidebar, or behind the toolbar's button while that is hidden.
    public mutating func cameToFront() { hasUnseenEnd = false }

    /// The window opens: the list is read, always. Opened again, it shows the newest backup of the set it showed last,
    /// which is known only once the list is there.
    public mutating func windowOpened() {
        isOpen = true
        wantsNewest = wasOpened
        wasOpened = true
    }

    /// The window closes. What was read is dropped; what was shown and opened stays for the next opening.
    public mutating func windowClosed() {
        isOpen = false
        showsReport = false
        browser.giveUp()
        browser.forget()
        browser.dropResults()
        searchText = ""
        search = nil
        kept = []
        searchWaitsForTheList = false
        setResults([])
        fetch = nil
    }

    /// The state folder changed. True when the list has to be read again: the window is open, has its list, isn't reading it
    /// now, and `repository.json` names a newest backup that the list doesn't have. Once for each such backup.
    public mutating func isListDue(repository: RepositoryState?, isListing: Bool) -> Bool {
        guard isOpen, hasListed, !isListing else { return false }
        return reload.isDue(repository: repository, listed: sidebar.backups.map { $0.id })
    }

    /// A reading of the list failed. The opening that asked for the newest backup is over with it: a later reading, as for
    /// the next hour's backup, doesn't move the window by itself.
    public mutating func listFailed() {
        wantsNewest = false
        listIsMissing = true
    }

    /// A reading of the list was stopped, by Stop or Esc. Like one that failed, it isn't started again by itself for the same
    /// backup: Reload does that. Before the first list there is nothing on screen, so a line says what is missing.
    public mutating func listStopped() -> HelperAnswer.Problem? {
        wantsNewest = false
        listIsMissing = true
        return hasListed ? nil : HelperAnswer.Problem(title: "The backups couldn’t be loaded.", words: "", canTryAgain: true)
    }

    /// What Stop, Esc and Command-Period end: the reading of folders when one runs, and the reading of the list only when
    /// nothing else is being read. So a folder that takes long doesn't cost the list that is read beside it.
    public struct Stops: Equatable {
        public var folders: Bool
        public var list: Bool

        public init(folders: Bool, list: Bool) {
            self.folders = folders
            self.list = list
        }
    }

    public static func stops(isListing: Bool, isBrowsing: Bool) -> Stops {
        Stops(folders: isBrowsing, list: isListing && !isBrowsing)
    }

    /// After a restore the list is read again, while the window is open.
    public var isListDueAfterARestore: Bool { isOpen }

    // MARK: - the list of the backups

    /// The list was read. A backup that is picked stays picked, whatever is new; one that is gone gives way to the nearest
    /// in time. The first time the newest backup of the first set is picked, and after the window was opened again the newest
    /// of the set that was shown last. A click that is still being answered isn't taken back.
    public mutating func listed(_ snapshots: [SnapshotInfo], settings: Settings, now: Date, calendar: Calendar, locale: Locale) -> Step {
        // A backup that was clicked and isn't on screen yet, as the list had it before.
        let clicked = browser.pendingBackup.flatMap { sidebar.backup($0) }
        sidebar = BackupSidebar.make(snapshots: snapshots, settings: settings, now: now, calendar: calendar, locale: locale)
        // Backups that are gone take their results with them. A search that was kept loses them when it comes back.
        if let search { found(search) }
        self.settings = settings
        hasListed = true
        listIsMissing = false
        // A day that is gone, as after a cleanup, isn't kept as open for good.
        let days = Set(sidebar.sections.flatMap { $0.days.map { $0.id } })
        if !openDays.isSubset(of: days) { openDays.formIntersection(days) }
        let again = wantsNewest
        wantsNewest = false
        // A click that is on its way to the screen isn't taken back, whatever the list would have picked.
        if let pending = browser.pendingBackup, sidebar.backup(pending) != nil {
            // A picked backup that is gone isn't picked any more, though its folders are on screen until the click is answered.
            picked = picked.flatMap { sidebar.backup($0.id) }
            pickNote = nil
            return .shown
        }
        // A click on a backup that is gone by now, as after a cleanup: the nearest in time takes its place, with the line.
        if let clicked {
            // The one that is shown can be gone too, and the next one not to be read.
            picked = picked.flatMap { sidebar.backup($0.id) }
            // Beneath the results, when Return was pressed after the click.
            let keepsResults = browser.showsResults && !browser.isLeavingResults
            browser.giveUp()
            let pick = sidebar.after(picked: clicked, calendar: calendar, locale: locale)
            pickNote = pick.note
            guard let backup = pick.backup else {
                picked = nil
                return .shown
            }
            if picked == nil { standIn(backup) }
            return show(backup, keepsPage: true, keepsResults: keepsResults)
        }
        // Whatever is picked from here on nobody clicked, so the results of a search stay on screen.
        let pick = picked == nil ? sidebar.first : again ? sidebar.again(lastSection: lastSection) : sidebar.after(picked: picked, calendar: calendar, locale: locale)
        pickNote = pick.note
        // One that is gone isn't picked any more, also while the one in its place is still being read.
        if let before = picked, sidebar.backup(before.id) == nil { picked = nil }
        guard let backup = pick.backup else {
            picked = nil
            return .shown
        }
        // The same one as before, with what the new list says of it. What is on its way to the screen stays on its way.
        if backup.id == picked?.id {
            picked = backup
            return .shown
        }
        standIn(backup)
        return show(backup, keepsPage: true, keepsResults: true)
    }

    /// The backup beneath the results is gone. The way out leads to the nearest one then, but not in the place of one that the owner picked.
    private mutating func standIn(_ backup: BackupSidebar.Backup) {
        guard browser.showsResults else { return }
        if due.flatMap({ sidebar.backup($0) }) == nil { due = backup.id } else { pickNote = nil }
    }

    // MARK: - what is shown

    /// Shows a backup: the same folder as before, where it has it.
    public mutating func show(_ backup: BackupSidebar.Backup, keepsPage: Bool = false, keepsResults: Bool = false) -> Step {
        // The owner's click leaves a restore's page. A list that arrives doesn't.
        if !keepsPage { showsReport = false }
        openTheDay(of: backup)
        return step(browser.pick(target(of: backup), keepsResults: keepsResults))
    }

    /// An hour's row shows only while its day is open.
    private mutating func openTheDay(of backup: BackupSidebar.Backup) {
        if let day = sidebar.day(of: backup.id), day.newest.id != backup.id { openDays.insert(day.id) }
    }

    /// A folder of the backup whose results show.
    private mutating func show(_ folder: String, of backup: BackupSidebar.Backup, selecting: Set<String> = []) -> Step {
        openTheDay(of: backup)
        return step(browser.show(target(of: backup), folder: folder, selecting: selecting))
    }

    private func target(of backup: BackupSidebar.Backup) -> FolderBrowser.Target {
        FolderBrowser.Target(backup: backup, set: settings?.sets.first { $0.name == backup.set })
    }

    /// What the sidebar has: every backup, or while it is about a search of all, only those with results.
    public var shownSidebar: BackupSidebar { showsResultsOfAll ? withResults : sidebar }

    /// The sidebar is about the results of a search of all backups: they are on screen, or beneath a restore's page. Beside that page it has
    /// every backup until one has results: a click on one is the way back to them.
    public var showsResultsOfAll: Bool { browser.showsResults && search?.scope == .all && !(showsReport && search?.shown == nil) }

    /// The set that was searched, with those of its backups that have results.
    private var withResults: BackupSidebar { sidebar.only(Set(search?.withResults ?? []), in: search?.section ?? "") }

    /// A row of the sidebar was clicked. The row that is shown, or on its way, asks nothing.
    public mutating func pick(row: String?) -> Step {
        guard let row, let backup = shownSidebar.backup(ofRow: row) else { return .nothing }
        if browser.showsResults { return pickInTheSearch(backup, isLit: row == pickedRow) }
        // A click on a backup leaves the restore's page, also when it is the backup that was shown before.
        if showsReport, backup.id == (browser.pendingBackup ?? browser.target?.backup) {
            showsReport = false
            return .shown
        }
        // The backup that is shown already. A click on the row that doesn't show as picked, as a day's while its newest
        // hour does, draws anew, so that the highlight goes back to where it belongs.
        guard backup.id != (browser.pendingBackup ?? browser.target?.backup) else { return row == pickedRow ? .nothing : .shown }
        pickNote = nil
        return show(backup)
    }

    /// With the results of a search on screen, or beneath a restore's page, a click on a backup stays with the search. Of all backups it
    /// shows that one's results. A search of one backup goes over to that one: `searchThePicked` is due then. The folder from before the
    /// search stays as it is: `wayOut`.
    private mutating func pickInTheSearch(_ backup: BackupSidebar.Backup, isLit: Bool) -> Step {
        showsReport = false
        // A folder that is on its way from the results is forgotten.
        browser.forgetWhatLeadsAway()
        if search?.scope == .all {
            // Beside the page it can be one without results.
            if search?.withResults.contains(backup.id) == true { search?.picked = backup.id }
            showTheResults()
            return .shown
        }
        if backup.id != search?.shown { toSearch = backup.id }
        return isLit ? .nothing : .shown
    }

    /// A double-click on a folder, or a click on a part of the path below the list. Below the results that is the path of the
    /// selected one, in its backup.
    public mutating func go(to folder: String) -> Step {
        guard showsResults else { return moved(browser.go(to: folder)) }
        return resultsBackup.map { show(folder, of: $0) } ?? .nothing
    }
    public mutating func goForward() -> Step { showsReport ? .nothing : wayOut { $0.goForward() } }
    public mutating func goUp() -> Step { showsReport ? .nothing : moved(browser.goUp()) }

    /// Back, Forward and Enclosing Folder go through a backup's folders. The restore's page has none: a click on a backup
    /// leaves it, or Esc.
    public mutating func goBack() -> Step { showsReport ? .nothing : wayOut { $0.goBack() } }

    /// Whether the toolbar has Back and Forward: not on the restore's page.
    public var showsNavigation: Bool { !showsReport }

    public var canGoBack: Bool { !showsReport && browser.canGoBack }
    public var canGoForward: Bool { !showsReport && browser.canGoForward }
    public var canGoUp: Bool { !showsReport && browser.canGoUp }

    /// A move from folder to folder. nil from the browser is either "read before, shown now" or "nowhere to go".
    private mutating func moved(_ request: FolderBrowser.Request?) -> Step {
        if let request { return .ask(request) }
        if browser.isWaiting { return .nothing }
        // It can have been made in a backup that was clicked right before it.
        notePicked()
        return .shown
    }

    /// Without anything to ask, the backup is on screen at once: it had been read before.
    private mutating func step(_ request: FolderBrowser.Request?) -> Step {
        if let request { return .ask(request) }
        notePicked()
        return .shown
    }

    /// What is on screen is the truth about which backup is picked.
    private mutating func notePicked() {
        guard let target = browser.target else { return }
        // A backup that the list no longer has, as after a cleanup during the call: it is on screen, and nothing is picked.
        picked = sidebar.backup(target.backup)
        if let picked { lastSection = picked.section }
    }

    /// A triangle was opened. While another call runs, the folder is read right after it.
    public mutating func opened(_ folder: String, isAsking: Bool) -> Step {
        let request = browser.open(folder)
        return isAsking ? .nothing : (request.map { .ask($0) } ?? .nothing)
    }

    /// A call of `list` was answered. What was asked for is shown now, and opened folders that this backup wasn't asked
    /// about are read next.
    public mutating func took(_ listing: FolderListing) -> Step {
        browser.take(listing)
        return settled()
    }

    /// After an answer: which backup is picked now, and what is still unread.
    public mutating func settled() -> Step {
        notePicked()
        return browser.unread.map { .ask($0) } ?? .shown
    }

    /// A call failed or was stopped: what is shown stays.
    public mutating func failed() {
        browser.giveUp()
    }

    /// "Try Again". Under a line about folders: what the last call asked for. Else the list, when its reading failed, when
    /// there is none, or when no backup is shown.
    public mutating func tryAgain(foldersFailed: Bool) -> TryAgain {
        if !foldersFailed {
            guard hasListed, !listIsMissing, picked != nil || browser.target != nil || browser.isWaiting else { return .list }
        }
        if let request = browser.retry() { return .step(.ask(request)) }
        return .step(.shown)
    }

    /// Esc and Command-Period, by what has the keyboard. A file on its way to Quick Look is stopped before anything else. With
    /// results on screen a folder that was asked for from them comes next, then the search, and then the folder comes back.
    public func escape(isAsking: Bool) -> Escape {
        if isFetching { return .stopFetch }
        if showsReport { return .closeReport }
        guard browser.showsResults else { return isAsking ? .stop : .nothing }
        if isAsking, browser.isLeavingResults { return .stop }
        return search?.isRunning == true ? .stopSearch : .leaveResults
    }

    /// Whether Esc is the window's own, whatever has the keyboard: while a file is on its way to Quick Look, and on a restore's
    /// page, where often nothing has it. Else it is the list's. In the search field it always is the field's.
    public func takesEscape(isTyping: Bool) -> Bool { !isTyping && (isFetching || showsReport) }

    // MARK: - the search

    /// What the window has to do about its search.
    public enum SearchStep: Equatable {
        case nothing
        /// What is on screen changed, and nothing has to be asked.
        case shown
        /// One call of the helper's `search`. One that ran before is over.
        case search(text: String, backups: [String])
        /// The one that ran is over.
        case stop
    }

    /// The results stand in the folders' place, and no restore's page over them.
    public var showsResults: Bool { browser.showsResults && !showsReport }

    /// The field's text changed. Nothing is searched until Return. An empty field ends the search, and its helper with it: the step is the
    /// way out of the results, as Esc's. nil: there is nothing to do.
    public mutating func typed(_ text: String) -> Step? {
        guard text != searchText else { return nil }
        searchText = text
        searchWaitsForTheList = false
        guard text.isEmpty, search != nil else { return nil }
        let step = browser.showsResults ? leaveResults() : .nothing
        putAside()
        showTheResults()
        browser.dropResults()
        return step
    }

    /// The search that stands is over, and what it found is kept. One of one backup that has read nothing yet isn't, as those that the arrow
    /// keys go past: it would only push out another.
    private mutating func putAside() {
        guard let old = search else { return }
        search = nil
        guard old.scope == .all || old.hasBegun else { return }
        kept.removeAll { $0.isSame(as: old) || ($0.scope == .all && old.scope == .all) }
        kept.insert(old, at: 0)
        let ofOne = kept.indices.filter { kept[$0].scope == .thisBackup }
        if ofOne.count > BackupsFlow.mostKept, let last = ofOne.last { kept.remove(at: last) }
    }

    /// One of the two choices: it searches there at once.
    public mutating func choose(_ scope: BackupSearch.Scope, home: String) -> SearchStep {
        guard showsResults, scope != search?.scope else { return .nothing }
        let step = search(in: scope, home: home)
        // Every backup is in the sidebar again, and the one that is searched has its row there.
        if scope == .thisBackup, let backup = search.flatMap({ sidebar.backup($0.origin) }) {
            pickBeside(backup)
            openTheDay(of: backup)
        }
        return step
    }

    private mutating func pickBeside(_ backup: BackupSidebar.Backup) {
        due = backup.id
        pickNote = nil
    }

    /// After a click on another backup in a search of one backup: that one is searched for what stands in the field, or what was found
    /// in it before shows again.
    public mutating func searchThePicked(home: String) -> SearchStep {
        guard let backup = toSearch.flatMap({ sidebar.backup($0) }) else { return .nothing }
        toSearch = nil
        pickBeside(backup)
        return search(in: .thisBackup, of: backup, home: home)
    }

    /// Return in the field.
    public mutating func searchNow(home: String) -> SearchStep {
        searchWaitsForTheList = !hasListed && !searchText.isEmpty
        return search(in: nextScope(home: home), home: home)
    }

    /// While the two choices are on screen, the picked one. Else it is one backup, since all of them take minutes. But where the last
    /// search was of all of them, and for the same text, what it found shows again.
    private func nextScope(home: String) -> BackupSearch.Scope {
        if showsResults, let search { return search.scope }
        guard let last = search ?? kept.first, let all = asked(in: .all, home: home) else { return .thisBackup }
        return last.isSame(as: all) ? .all : .thisBackup
    }

    /// The backup that "This Backup" means. With results on screen it is the one that they are from, and when that is gone the newest
    /// of its set: Return stays with the set that the title names. Else, and once the owner has gone on from the results, it is the one
    /// that is shown or on its way. Where none could be read it is the newest of the set that was shown last, or of the first one.
    private var searchBase: BackupSidebar.Backup? {
        if browser.showsResults, !browser.isLeavingResults, let search, let base = sidebar.backup(search.shown ?? search.origin) ?? section(search.section)?.backups.first { return base }
        return (browser.pendingBackup ?? picked?.id).flatMap { sidebar.backup($0) } ?? section(lastSection)?.backups.first ?? sidebar.first.backup
    }

    private func section(_ id: String?) -> BackupSidebar.Section? { sidebar.sections.first { $0.id == id } }

    /// The search for what stands in the field. nil without a text or a backup.
    private func asked(in scope: BackupSearch.Scope, of clicked: BackupSidebar.Backup? = nil, home: String) -> BackupSearch? {
        guard !searchText.isEmpty, let base = clicked ?? searchBase, let section = section(base.section) else { return nil }
        return BackupSearch(text: searchText, scope: scope, origin: base.id, section: section.id, root: target(of: base).root, home: home, backups: section.backups.map { $0.id })
    }

    /// For a search that stands, or that was kept, it shows the results that are there, and asks only for the backups that weren't
    /// read yet, new ones among them.
    private mutating func search(in scope: BackupSearch.Scope, of clicked: BackupSidebar.Backup? = nil, home: String) -> SearchStep {
        guard let next = asked(in: scope, of: clicked, home: home) else { return .nothing }
        showsReport = false
        let last = browser.showsResults ? due : browser.pendingBackup
        browser.showResults()
        due = last
        if scope == .all {
            searchesOfAll += 1
            closedSections.remove(next.section)
        }
        let before = search?.shown, stands = search?.isSame(as: next) == true
        if stands, search?.isRunning == true { return .shown }
        var same = stands ? search : kept.first { $0.isSame(as: next) }
        if !stands { putAside() }
        same?.takeIn(section(next.section)?.backups.map { $0.id } ?? [])
        search = same ?? next
        // What was selected was selected in the results of the backup before. After a click on a backup it is selected there too, as far
        // as that one has it.
        awaited = clicked == nil ? [] : awaited.union(resultSelection)
        if search?.shown != before { resultSelection = [] }
        showTheResults()
        let step = goOnSearching()
        guard step == .shown else { return step }
        awaited = []
        // The one that ran before is over, also when nothing is left to ask.
        return stands ? .shown : .stop
    }

    /// "Continue" after a stop, and "Try Again" after a backup that couldn't be read: the search that stands, whatever is in the
    /// field by now.
    public mutating func goOnSearching() -> SearchStep {
        guard let text = search?.text, let rest = search?.goOn() else { return .nothing }
        return rest.isEmpty ? .shown : .search(text: text, backups: rest)
    }

    /// The backup whose results show once `found` has what the helper has found up to now.
    public func shown(in next: BackupSearch) -> String? {
        var next = next
        next.picked = search?.picked
        return next.shown
    }

    /// What the helper has found up to now. `sorted` are the results of `backup` in the order of `sort`, made off the main thread. True
    /// when the list changed: most of what comes is about other backups than the one that shows.
    @discardableResult
    public mutating func found(_ next: BackupSearch, sorted: [FolderItem]? = nil, of backup: String? = nil, by sort: FolderBrowser.Sort? = nil) -> Bool {
        guard let before = search else { return false }
        defer { if !next.isRunning { awaited = [] } }
        let day = before.shown.flatMap { withResults.day(of: $0) }
        var next = next
        // The copy that takes the lines doesn't know what the owner picked, or that a cleanup has removed backups since.
        next.picked = before.picked
        next.keepOnly(Set(sidebar.backups.map { $0.id }))
        search = next
        // Its day's row stood for the backup that shows. Now a newer one of that day has results: the day opens, or no row would show
        // as picked.
        if let day, day.newest.id == next.shown, withResults.day(of: day.newest.id)?.newest.id != day.newest.id { openDays.insert(day.id) }
        // A backup only ever gets more results.
        guard next.shown != before.shown || next.count(in: next.shown) != results.count else { return false }
        // Nobody asked for another backup's results: nothing is selected in them.
        if next.shown != before.shown { resultSelection = [] }
        if let sorted, backup == next.shown, sort == resultSort { setResults(sorted, isSorted: true) } else { showTheResults() }
        return true
    }

    public mutating func stopSearch() { search?.stop() }

    /// The list is made anew from what the search has. The selected rows stay so, as far as they are there.
    private mutating func showTheResults() { setResults(search.map { $0.rows(in: $0.shown) } ?? []) }

    private mutating func setResults(_ rows: [FolderItem], isSorted: Bool = false) {
        results = isSorted ? rows : FolderBrowser.sorted(rows, by: resultSort)
        selectThere(resultSelection.union(awaited))
    }

    public mutating func sortResults(by sort: FolderBrowser.Sort) {
        resultSort = sort
        setResults(results)
    }

    /// The rows that are selected among the results, by their paths. One that isn't there isn't selected.
    public mutating func selectResults(_ paths: Set<String>) {
        awaited = []
        selectThere(paths)
    }

    private mutating func selectThere(_ paths: Set<String>) {
        selected = paths.isEmpty ? [] : results.filter { paths.contains($0.path) }
        resultSelection = Set(selected.map { $0.path })
        if !selected.isEmpty { stayWithTheResults() }
        forgetAnotherFilesFailure()
    }

    /// Something is about to be done with a row, as after a right-click: from now on the list stays with its backup, whatever is found in a
    /// newer one.
    public mutating func stayWithTheResults() {
        if let shown = search?.shown { search?.picked = shown }
    }

    /// The backup that the rows of the list are from, folders or results.
    public var listedBackup: String? { showsResults ? search?.shown : browser.target?.backup }

    /// The rows that are selected in a folder's list.
    public mutating func select(_ paths: Set<String>) {
        browser.selection = paths
        forgetAnotherFilesFailure()
    }

    /// Esc on the results: the folder comes back, and the text stays in the field.
    public mutating func leaveResults() -> Step { wayOut { $0.leaveResults() } }

    /// A move that can lead from the results to a folder, or back to them. The folder shows as it was, in the backup that it was shown in
    /// last. Then the window goes over to the one that was picked last, as after a click on it there.
    private mutating func wayOut(_ move: (inout FolderBrowser) -> FolderBrowser.Request?) -> Step {
        let hadResults = browser.showsResults, last = hadResults ? due : browser.pendingBackup
        let step = moved(move(&browser))
        if !hadResults {
            due = last
            return step
        }
        guard let backup = last.flatMap({ sidebar.backup($0) }), backup.id != (browser.pendingBackup ?? browser.target?.backup) else { return step }
        return show(backup, keepsPage: true)
    }

    /// The line under the toolbar: the two choices, how far the search is, and what stops it or goes on with it.
    public struct ScopeBar: Equatable {
        public enum Button: Equatable { case stop, goOn }
        public var scope: BackupSearch.Scope
        /// `All Home Backups`.
        public var allTitle: String
        public var isRunning: Bool
        /// For a bar. nil while it runs: a spinner.
        public var share: Double?
        public var words: String?
        public var button: Button?
    }

    public static let thisTitle = "This Backup"

    private func allTitle(_ section: BackupSidebar.Section?) -> String { section.flatMap { $0.set == nil ? nil : "All \($0.title) Backups" } ?? "All Backups" }

    /// As in Finder it is there with the results alone: not before something was searched for, nor while a folder is looked at.
    public var scopeBar: ScopeBar? {
        guard showsResults, let search, let section = section(search.section) else { return nil }
        let button: ScopeBar.Button?
        switch search.state {
        case .running: button = .stop
        case .stopped: button = .goOn
        // After a failure "Try Again" stands beside its reason.
        case .done, .failed: button = nil
        }
        return ScopeBar(scope: search.scope, allTitle: allTitle(section), isRunning: search.isRunning, share: search.share, words: search.progressText, button: button)
    }

    /// A search goes on while a folder is looked at: the small spinner beside the path says so.
    public var searchesUnseen: Bool { search?.isRunning == true && !browser.showsResults && !showsReport }

    /// Why the search couldn't go on, above the results.
    public var searchProblem: HelperAnswer.Problem? { showsResults ? search?.problem : nil }
    /// What the results don't have, above them.
    public var missingLines: [String] { showsResults ? search?.missingLines ?? [] : [] }

    // MARK: - what can be done with a result

    /// The backup whose results show. Whatever is done with one is done from this backup.
    private var resultsBackup: BackupSidebar.Backup? { search?.shown.flatMap { sidebar.backup($0) } }

    /// "Show in Enclosing Folder" can be chosen: one result is selected.
    public var canShowEnclosing: Bool { showsResults && selected.count == 1 && resultsBackup != nil }

    /// The selected result's folder in the same backup, with the result selected and in view.
    public mutating func showEnclosing() -> Step {
        guard canShowEnclosing, let one = selected.first, let backup = resultsBackup else { return .nothing }
        return show(PathText.parent(one.path), of: backup, selecting: [one.path])
    }

    /// A double-click on a folder among the results shows it. A file is for Quick Look.
    public mutating func openResult(_ path: String) -> Step {
        guard showsResults, let one = results.first(where: { $0.path == path }), one.isFolder, let backup = resultsBackup else { return .nothing }
        return show(path, of: backup)
    }

    /// The path below the list: of the folder that is shown, and with one row selected as far as that one, as in Finder. Among
    /// results there is no folder.
    public var pathParts: [FolderBrowser.PathPart] {
        if showsResults {
            guard selected.count == 1, let one = selected.first, let backup = resultsBackup else { return [] }
            return FolderBrowser.pathParts(to: one, in: target(of: backup))
        }
        guard browser.selection.count == 1, let one = browser.selection.first.flatMap(browser.item), let target = browser.target else { return browser.pathParts }
        return FolderBrowser.pathParts(to: one, in: target)
    }

    /// The count at the end of the path's line, as Finder has it.
    public var countText: String {
        showsResults ? FolderBrowser.countText(results.count, selected: selected.count) : browser.countText
    }

    // MARK: - Quick Look

    public enum LookStep: Equatable {
        case nothing
        /// Its copy is there. A fetch that ran is over.
        case open(QuickLookFile)
        /// The helper fetches it. One that ran before is over.
        case fetch(QuickLookFile)
        /// Quick Look's window closes. A fetch that ran is over.
        case close
    }

    /// The file that Quick Look is for: the one row that is selected, if it is a file.
    public var lookTarget: QuickLookFile? {
        guard !showsReport else { return nil }
        if browser.showsResults {
            guard selected.count == 1, let one = selected.first, one.kind == .file, let backup = resultsBackup else { return nil }
            return QuickLookFile(backup: backup.id, path: one.path, size: one.size ?? 0)
        }
        guard browser.selection.count == 1, let one = browser.selection.first.flatMap(browser.item), one.kind == .file, let backup = picked, backup.id == browser.target?.backup else { return nil }
        return QuickLookFile(backup: backup.id, path: one.path, size: one.size ?? 0)
    }

    /// What "Open" does, as a double-click on the one row that is selected: it shows a folder, and a file in Quick Look.
    public enum OpenTarget: Equatable { case folder(String), file }

    public var openTarget: OpenTarget? {
        guard !showsReport else { return nil }
        let one = browser.showsResults ? (selected.count == 1 ? selected.first : nil)
            : browser.selection.count == 1 ? browser.selection.first.flatMap(browser.item) : nil
        if let one, one.isFolder { return .folder(one.path) }
        return lookTarget == nil ? nil : .file
    }

    public var isFetching: Bool { fetch.map { $0.problem == nil } ?? false }

    /// The space bar, the eye and Command-Y: Quick Look opens for the selected file, and an open one closes, whatever is selected.
    /// `shown` is the file that its window shows now, and nil while it isn't open.
    public mutating func look(shown: QuickLookFile?, hasCopy: (QuickLookFile) -> Bool) -> LookStep {
        guard shown != nil else { return lookAt(shown: nil, hasCopy: hasCopy) }
        if isFetching { fetch = nil }
        return .close
    }

    /// Another file is selected. Quick Look goes over to it, as in Finder, while it is open and while the first file is on its way
    /// to it. With nothing selected that it could show, it keeps what it has.
    public mutating func follow(shown: QuickLookFile?, hasCopy: (QuickLookFile) -> Bool) -> LookStep {
        shown != nil || isFetching ? lookAt(shown: shown, hasCopy: hasCopy) : .nothing
    }

    /// A double-click, and "Quick Look" in a right-click's menu: Quick Look is for the selected file from now on, open or not.
    public mutating func lookAt(shown: QuickLookFile?, hasCopy: (QuickLookFile) -> Bool) -> LookStep {
        guard let file = lookTarget, isFetching ? fetch?.file != file : shown != file else { return .nothing }
        // It can be the one that shows: then the one that was on its way isn't waited for any more.
        fetch = nil
        if shown == file || hasCopy(file) { return .open(file) }
        fetch = QuickLookFetch(file: file)
        return .fetch(file)
    }

    public mutating func fetched(_ bytes: Int, of file: QuickLookFile) {
        if isFetching, fetch?.file == file { fetch?.bytes = bytes }
    }

    /// The helper has ended. The file opens if it is still the one that is waited for, and still selected. A fetch that failed is kept,
    /// for the line that says why.
    @discardableResult
    public mutating func fetchEnded(_ answer: HelperAnswer, of file: QuickLookFile, shown: QuickLookFile? = nil, hasCopy: (QuickLookFile) -> Bool = { _ in false }) -> LookStep {
        guard isFetching, fetch?.file == file else { return .nothing }
        // Another file was selected while this one came: Quick Look is for that one, however this fetch ended.
        if let next = lookTarget, next != file { return lookAt(shown: shown, hasCopy: hasCopy) }
        guard let problem = answer.problem else {
            fetch = nil
            return answer == .done ? .open(file) : .nothing
        }
        fetch?.problem = HelperAnswer.Problem(title: "“\(file.name)” couldn’t be read.", words: problem.words.isEmpty ? problem.title : problem.words, canTryAgain: problem.canTryAgain)
        return .nothing
    }

    /// Only while that file is the one that is selected where the window is now.
    public var fetchProblem: HelperAnswer.Problem? { fetch.flatMap { $0.file == lookTarget ? $0.problem : nil } }

    /// "Try Again" beside that line.
    public mutating func fetchAgain() -> LookStep {
        guard let file = fetch?.file else { return .nothing }
        fetch = QuickLookFetch(file: file)
        return .fetch(file)
    }

    public mutating func stopFetching() { fetch = nil }

    /// Another row is selected: the line about a file that couldn't be read is about something else by now.
    private mutating func forgetAnotherFilesFailure() {
        if let failed = fetch, failed.problem != nil, failed.file != lookTarget { fetch = nil }
    }

    // MARK: - what the window says

    /// The window's title: the folder that is shown, as a Finder window has it, and `fallback` until one is.
    /// While the report of a restore stands in the list's place, the window is about that restore, not about a backup:
    /// `restore` is its name then.
    public func title(fallback: String, reportOf restore: String? = nil, titled: String = "Last Restore") -> String {
        if showsReport, restore != nil { return titled }
        // Finder's words for the results of a search.
        if showsResults { return section(search?.section).map { "Searching “\($0.title)”" } ?? fallback }
        return browser.target == nil ? fallback : browser.pathParts.last?.title ?? fallback
    }

    public func subtitle(calendar: Calendar, locale: Locale, reportOf restore: String? = nil) -> String {
        if showsReport, let restore { return "“\(restore)”" }
        // The backup that the results are from. Of all of them none has any yet, and the one that was searched can be gone since.
        if showsResults, let search {
            return resultsBackup.map { sidebar.subtitle($0, calendar: calendar, locale: locale) } ?? (search.scope == .all ? allTitle(section(search.section)) : "")
        }
        return picked.map { sidebar.subtitle($0, calendar: calendar, locale: locale) } ?? ""
    }

    /// For a restore's page: which backup it is from, as the list has it. nil for a backup that the list doesn't have.
    public func source(ofRestoreFrom backup: String, calendar: Calendar, locale: Locale) -> String? {
        sidebar.backup(backup).map { sidebar.subtitle($0, calendar: calendar, locale: locale) }
    }

    /// Whether the restore's page stands in the folders' place: it is asked for, and there is a restore.
    public func showsPage(hasRestore: Bool) -> Bool { showsReport && hasRestore }

    /// What can be done with a restore, in the toolbar of its page and in the menu "Restore", with one name and one picture for both.
    public enum PageAction: Equatable, CaseIterable {
        case cancel, finish, showInFinder, dismiss

        public var title: String {
            switch self {
            case .cancel: return "Cancel Restore"
            case .finish: return "Resume Restore"
            case .showInFinder: return "Show in Finder"
            case .dismiss: return "Dismiss"
            }
        }

        public var symbol: String {
            switch self {
            case .cancel: return Symbols.stop
            case .finish: return Symbols.finish
            case .showInFinder: return Symbols.folder
            case .dismiss: return Symbols.dismiss
            }
        }
    }

    /// "Restore…" can be chosen: there is something to restore, and no other restore is in the way (`RestoreScreen.blocksRestore`).
    public func canStartRestore(blocked: Bool) -> Bool { canOfferRestore && !blocked }

    /// What the picked backup stored stands above the list of its folders, and not above a restore's report or the results of a search.
    public func showsFacts(reportOf restore: String?) -> Bool { !(showsReport && restore != nil) && !showsResults }

    /// The lines about the folder that is shown: the picked backup is gone, or the backup doesn't have the folder. Above the
    /// results of a search they would be about something that isn't on screen.
    public var folderNotes: [String] { showsResults ? [] : [pickNote, browser.note].compactMap { $0 } }

    public func facts(locale: Locale) -> [BackupSidebar.Fact] {
        picked.map { BackupSidebar.facts($0, locale: locale) } ?? []
    }

    /// The row of the sidebar that shows as picked: the backup whose results show, or the one that is being read, once one is.
    public var pickedRow: String? {
        // A restore's page isn't about a backup.
        if showsReport { return nil }
        if browser.showsResults { return search?.shown.flatMap { shownSidebar.row(of: $0, openDays: openDays) } }
        return (browser.pendingBackup ?? picked?.id).flatMap { sidebar.row(of: $0, openDays: openDays) }
    }

    public func otherSetLine(calendar: Calendar, locale: Locale) -> FolderBrowser.OtherSetLine? {
        showsResults ? nil : settings.flatMap { browser.otherSetLine(settings: $0, sidebar: sidebar, calendar: calendar, locale: locale) }
    }

    /// Nothing to show has its own words, in the middle of the table.
    public func emptyWords(isAsking: Bool) -> String? {
        if hasListed, sidebar.isEmpty { return "No Backups" }
        if showsResults { return search?.emptyText }
        if !isAsking, !showsReport, browser.items?.isEmpty == true { return "This folder is empty" }
        return nil
    }

    // MARK: - the menu commands

    /// Which of the window's menu commands can be chosen. None while another window is in front.
    public struct Menu: Equatable {
        /// "Open": one row is selected, a folder or a file that Quick Look takes.
        public var open = false
        public var reload = false
        public var restore = false
        public var back = false
        public var forward = false
        public var up = false
        public var find = false
        public var quickLook = false
        /// What that command does: Finder's words.
        public var quickLookTitle = BackupsFlow.lookTitle(closes: false)
        /// "Show in Enclosing Folder".
        public var enclosing = false
        /// The name of the command that shows the restore's page, while there is a restore and its page isn't shown.
        public var restorePage: String?
        /// What can be done with the restore there is: the same as in its page's toolbar, whether that page is shown or not.
        public var restoreActions: [PageAction] = []

        public init() {}
    }

    /// The command for Quick Look, in the menu bar and in a right-click's menu.
    public static func lookTitle(closes: Bool) -> String { closes ? "Close Quick Look" : "Quick Look" }

    /// `isOpen`: Quick Look's window is there, so its command closes it. `isLooking`: that window has the keyboard, so this one isn't
    /// in front.
    public func menu(isFront: Bool, isLooking: Bool = false, isOpen: Bool = false, restore: String? = nil, actions: [PageAction] = [], blocked: Bool = false) -> Menu {
        var menu = Menu()
        menu.quickLook = isLooking
        menu.quickLookTitle = BackupsFlow.lookTitle(closes: isOpen)
        guard isFront else { return menu }
        menu.find = hasListed && !sidebar.isEmpty
        menu.quickLook = isOpen || lookTarget != nil
        menu.enclosing = canShowEnclosing
        menu.open = openTarget != nil
        menu.restorePage = showsReport ? nil : restore.map { "Show " + $0 }
        menu.restoreActions = actions
        menu.reload = true
        menu.restore = canStartRestore(blocked: blocked)
        menu.back = canGoBack
        menu.forward = canGoForward
        menu.up = canGoUp
        return menu
    }

    // MARK: - a restore

    /// Restore… is for the selection, or for the folder that is shown: so a backup has to be shown, and not the report. Of the
    /// results of a search it is for those that are selected.
    public var canOfferRestore: Bool {
        if showsReport { return false }
        return browser.showsResults ? !selected.isEmpty && resultsBackup != nil : picked != nil && picked?.id == browser.target?.backup
    }

    /// The tooltip of "Restore…": what it does, or why it is grey. `blocked` is the reason that another restore gives.
    public func restoreTip(blocked: String?) -> String {
        if let blocked { return blocked }
        guard showsResults else { return "Restore the selected items or the current folder" }
        return selected.isEmpty ? "Select items to restore" : "Restore the selected items"
    }

    /// The sheet for what is selected, or for the folder that is shown. Of the results it is never the folder beneath them.
    public func offer(home: String, zone: TimeZone, exists: (String) -> Bool) -> RestoreOffer? {
        guard canOfferRestore else { return nil }
        func setTitle(_ backup: BackupSidebar.Backup) -> String? { settings?.sets.first { $0.name == backup.set }?.title }
        if browser.showsResults {
            guard let backup = resultsBackup else { return nil }
            return RestoreOffer(backup: backup.id, time: backup.time, setTitle: setTitle(backup), selection: selected.map { $0.path }, shown: "/", shownTitle: "", contents: [],
                                home: home, zone: zone, exists: exists)
        }
        guard let picked, let target = browser.target else { return nil }
        return RestoreOffer(backup: picked.id, time: picked.time, setTitle: setTitle(picked), selection: browser.selection.sorted(), shown: browser.shown,
                            shownTitle: browser.pathParts.last?.title ?? target.rootTitle, contents: (browser.items ?? []).map { $0.path },
                            home: home, zone: zone, exists: exists)
    }
}
