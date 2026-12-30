import Foundation

/// What the window with the backups shows and what it asks of the helper next. The menu bar item starts the helper and
/// draws; which backup is shown when, what "Try Again" asks, and when the list is read again is decided here.
///
/// The list of the backups and the folders are asked for apart from each other: reading the list never stops a click on a
/// folder, and a click never stops the list.
public struct BackupsFlow {
    /// How long an asking goes on before a line with a Stop button shows.
    public static let patience: TimeInterval = 3
    /// How many helpers the window runs at once, a restore among them: each restic takes some hundred MB.
    public static let helpersAtOnce = 2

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

    public enum Escape: Equatable { case stop, closeReport, nothing }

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

    private var settings: Settings?
    private var reload = BackupsReload()
    /// The section that was shown last, for when the window opens again.
    private var lastSection: String?
    private var wasOpened = false
    /// The window was opened again: once the list is read, the newest backup of the section shown last is picked.
    private var wantsNewest = false
    /// The last reading of the list failed or was stopped: "Try Again" reads it again.
    public private(set) var listIsMissing = false

    public init(openDays: Set<String> = [], closedSections: Set<String> = [], sort: FolderBrowser.Sort = FolderBrowser.Sort()) {
        self.openDays = openDays
        self.closedSections = closedSections
        browser.sort = sort
    }

    // MARK: - the window comes and goes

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
        return hasListed ? nil : HelperAnswer.Problem(title: "The backups weren't read.", words: "", canTryAgain: true)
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
            browser.giveUp()
            let pick = sidebar.after(picked: clicked, calendar: calendar, locale: locale)
            pickNote = pick.note
            guard let backup = pick.backup else {
                picked = nil
                return .shown
            }
            return show(backup, keepsPage: true)
        }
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
        return show(backup, keepsPage: true)
    }

    // MARK: - what is shown

    /// Shows a backup: the same folder as before, where it has it.
    public mutating func show(_ backup: BackupSidebar.Backup, keepsPage: Bool = false) -> Step {
        // The owner's click leaves a restore's page. A list that arrives doesn't.
        if !keepsPage { showsReport = false }
        // An hour's row shows only while its day is open.
        if let day = sidebar.day(of: backup.id), day.newest.id != backup.id { openDays.insert(day.id) }
        let set = settings?.sets.first { $0.name == backup.set }
        return step(browser.pick(FolderBrowser.Target(backup: backup, set: set)))
    }

    /// A row of the sidebar was clicked. The row that is shown, or on its way, asks nothing.
    public mutating func pick(row: String?) -> Step {
        guard let row, let backup = sidebar.backup(ofRow: row) else { return .nothing }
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

    public mutating func go(to folder: String) -> Step { moved(browser.go(to: folder)) }
    public mutating func goForward() -> Step { showsReport ? .nothing : moved(browser.goForward()) }
    public mutating func goUp() -> Step { showsReport ? .nothing : moved(browser.goUp()) }

    /// Back, Forward and Enclosing Folder go through a backup's folders. The restore's page has none: a click on a backup
    /// leaves it, or Esc.
    public mutating func goBack() -> Step { showsReport ? .nothing : moved(browser.goBack()) }

    /// Whether the toolbar has Back and Forward: not on the restore's page.
    public var showsNavigation: Bool { !showsReport }

    public var canGoBack: Bool { !showsReport && browser.canGoBack }
    public var canGoForward: Bool { !showsReport && browser.canGoForward }
    public var canGoUp: Bool { !showsReport && browser.canGoUp }

    /// A move inside the backup. nil from the browser is either "read before, shown now" or "nowhere to go".
    private mutating func moved(_ request: FolderBrowser.Request?) -> Step {
        if let request { return .ask(request) }
        return browser.isWaiting ? .nothing : .shown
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

    /// Esc and Command-Period: an asking is stopped first, then the report is left.
    public func escape(isAsking: Bool) -> Escape {
        isAsking ? .stop : showsReport ? .closeReport : .nothing
    }

    // MARK: - what the window says

    /// The window's title: the folder that is shown, as a Finder window has it, and `fallback` until one is.
    /// While the report of a restore stands in the list's place, the window is about that restore, not about a backup:
    /// `restore` is its name then.
    public func title(fallback: String, reportOf restore: String? = nil, titled: String = "Last Restore") -> String {
        if showsReport, restore != nil { return titled }
        return browser.target == nil ? fallback : browser.pathParts.last?.title ?? fallback
    }

    public func subtitle(calendar: Calendar, locale: Locale, reportOf restore: String? = nil) -> String {
        if showsReport, let restore { return "“\(restore)”" }
        return picked.map { sidebar.subtitle($0, calendar: calendar, locale: locale) } ?? ""
    }

    /// For a restore's page: which backup it is from, as the list has it. nil for a backup that the list doesn't have.
    public func source(ofRestoreFrom backup: String, calendar: Calendar, locale: Locale) -> String? {
        sidebar.backup(backup).map { sidebar.subtitle($0, calendar: calendar, locale: locale) }
    }

    /// Whether the restore's page stands in the folders' place: it is asked for, and there is a restore.
    public func showsPage(hasRestore: Bool) -> Bool { showsReport && hasRestore }

    /// What the restore's page has in the toolbar, in this order.
    public enum PageAction: Equatable { case cancel, finish, leave, showInFinder, dismiss }

    /// "Restore…" can be chosen: a backup's folders are shown, and no other restore is in the way (`RestoreScreen.blocksRestore`).
    public func canStartRestore(blocked: Bool) -> Bool { canOfferRestore && !blocked }

    /// What the picked backup stored stands above the list of its folders, and not above a restore's report.
    public func showsFacts(reportOf restore: String?) -> Bool { !(showsReport && restore != nil) }

    public func facts(locale: Locale) -> [BackupSidebar.Fact] {
        picked.map { BackupSidebar.facts($0, locale: locale) } ?? []
    }

    /// The row of the sidebar that shows as picked: the backup that is being read, once one is.
    public var pickedRow: String? {
        // While the restore's page shows, no backup is the one that is looked at.
        if showsReport { return nil }
        return (browser.pendingBackup ?? picked?.id).flatMap { sidebar.row(of: $0, openDays: openDays) }
    }

    public func otherSetLine(calendar: Calendar, locale: Locale) -> FolderBrowser.OtherSetLine? {
        settings.flatMap { browser.otherSetLine(settings: $0, sidebar: sidebar, calendar: calendar, locale: locale) }
    }

    /// Nothing to show has its own words, in the middle of the table.
    public func emptyWords(isAsking: Bool) -> String? {
        if hasListed, sidebar.isEmpty { return "No backups yet" }
        if !isAsking, !showsReport, browser.items?.isEmpty == true { return "This folder is empty" }
        return nil
    }

    // MARK: - the menu commands

    /// Which of the window's menu commands can be chosen. None while another window is in front.
    public struct Menu: Equatable {
        public var reload = false
        public var restore = false
        public var back = false
        public var forward = false
        public var up = false
        /// The name of the command that shows the restore's page, while there is a restore and its page isn't shown.
        public var restorePage: String?

        public init() {}
    }

    public func menu(isFront: Bool, restore: String? = nil, blocked: Bool = false) -> Menu {
        var menu = Menu()
        guard isFront else { return menu }
        menu.restorePage = showsReport ? nil : restore.map { "Show " + $0 }
        menu.reload = true
        menu.restore = canStartRestore(blocked: blocked)
        menu.back = canGoBack
        menu.forward = canGoForward
        menu.up = canGoUp
        return menu
    }

    // MARK: - a restore

    /// Restore… is for the selection, or for the folder that is shown: so a backup has to be shown, and not the report.
    public var canOfferRestore: Bool { picked != nil && picked?.id == browser.target?.backup && !showsReport }

    /// The sheet for what is selected, or for the folder that is shown.
    public func offer(home: String, zone: TimeZone, exists: (String) -> Bool) -> RestoreOffer? {
        guard canOfferRestore, let picked, let target = browser.target else { return nil }
        let setTitle = settings?.sets.first { $0.name == picked.set }?.title
        return RestoreOffer(backup: picked.id, time: picked.time, setTitle: setTitle, selection: browser.selection.sorted(), shown: browser.shown,
                            shownTitle: browser.pathParts.last?.title ?? target.rootTitle, contents: (browser.items ?? []).map { $0.path },
                            home: home, zone: zone, exists: exists)
    }
}
