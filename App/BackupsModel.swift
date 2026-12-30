import AppKit
import Foundation
import ResticBarCore

/// The window "Backups", and the one restore that can run. `StatusModel` owns it, so a restore goes on when the window is
/// closed. It starts the helper and hands what comes back to the core's `BackupsFlow`, `RestoreOffer` and
/// `RestoreActivity`, which decide; nothing here does. Everything published is touched on the main thread alone.
final class BackupsModel: ObservableObject {
    @Published private(set) var flow: BackupsFlow { didSet { tellTheMenu() } }
    /// Counts up whenever the table has to draw anew.
    @Published private(set) var tableVersion = 0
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
        if front != isFront { isFront = front }
    }
    /// Called on the main thread when the window's menu commands may have changed.
    var onMenuChanged: (BackupsFlow.Menu) -> Void = { _ in }

    private func tellTheMenu() {
        let screen = self.screen(now: Date())
        onMenuChanged(flow.menu(isFront: isFront, restore: screen.title, blocked: screen.blocksRestore != nil))
    }
    /// The sheet, while it is open.
    @Published var offer: RestoreOffer?
    /// The restore that runs, or the last one until the next.
    @Published private(set) var activity: RestoreActivity? { didSet { onRestoreChanged(); tellTheMenu() } }
    /// A restore into a new folder that didn't finish.
    @Published private(set) var unfinished: RestoreRecord?
    /// The record's file, when it can't be read.
    @Published private(set) var unreadableRecord: String?
    /// Why "Finish Restore" was refused.
    @Published private(set) var finishRefused: String?
    /// The question before a restore that writes is cancelled.
    @Published var asksToCancel = false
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
        let request = RestoreRequest(backup: record.backup, items: record.items, place: record.place, new: true, finish: true)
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
        return activity.isRunning ? RestoreStatus(running: line, cancelAsksFirst: activity.cancelAsksFirst) : RestoreStatus(last: line)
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
        flow.windowClosed()
    }

    /// The state folder was read just now: a backup may have ended, or a restore's record come or gone. Main thread only.
    func stateChanged(repository: RepositoryState?, unfinished record: RestoreRecord?, unreadable: String?) {
        if record != unfinished {
            unfinished = record
            if looked?.of != record { looked = nil }
            tellTheMenu()
            lookAtTheFolder()
        }
        // The page of a restore that is gone, as after "Leave Unfinished" with nothing else to show, gives way to the folders.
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
                        self.listProblem = ended == .done ? HelperAnswer.failed("restic's list couldn't be read").problem : ended.problem
                    }
                    return
                }
                self.listProblem = nil
                self.take(self.flow.listed(snapshots, settings: settings, now: Date(), calendar: .current, locale: .autoupdatingCurrent))
                self.savePreferences()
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
            // The look at the Mac's disk and the texts are made here, off the main thread.
            let listing = answer == .done ? FolderListing.read(lines, backup: request.backup, asked: request.paths,
                                                               texts: FolderTexts(calendar: .current, locale: .autoupdatingCurrent), disk: SystemDisk()) : nil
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
        // The same backup as before, as when the restore's page is left: a line about its folders is still true.
        if step == .shown, flow.browser.target?.backup == before { take(step) } else { move(step) }
    }
    func show(_ backup: BackupSidebar.Backup) { move(flow.show(backup)) }
    func go(to folder: String) { move(flow.go(to: folder)) }
    func goBack() { move(flow.goBack()) }
    func goForward() { move(flow.goForward()) }
    func goUp() { move(flow.goUp()) }

    /// A move of the owner's. When it shows something that was read before, the line about a folder that couldn't be read is
    /// about something else by now.
    private func move(_ step: BackupsFlow.Step) {
        if step == .shown, folderProblem != nil { folderProblem = nil }
        take(step)
    }
    func opened(_ folder: String) { take(flow.opened(folder, isAsking: isBrowsing)) }
    func closed(_ folder: String) { flow.browser.close(folder) }

    func select(_ paths: Set<String>) {
        if flow.browser.selection != paths { flow.browser.selection = paths }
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
            stopLooking()
        case .nothing: break
        }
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

    /// "Finish Restore": the same restore again, over the folder that the record names.
    func finishRestore() {
        guard let record = unfinished, !isRestoring else { return }
        run(RestoreRequest(backup: record.backup, items: record.items, place: record.place, new: true, finish: true), name: RestoreNotice.name(record), isFinish: true)
    }

    /// "Leave Unfinished": the record goes, and nothing else.
    func leaveUnfinished() {
        stopLooking()
        calls.async {
            RestoreRecord.leave(store: self.store)
            DispatchQueue.main.async { self.readState() }
        }
    }

    /// "Put Aside": the record that can't be read is renamed, and kept.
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
        // A page that shows stays: "Finish Restore" can be clicked on it. A new restore starts from a backup's folders.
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
                      self.activity = ended.keeping(earlier)
                      // A quit that began to wait between the helper's end and this line.
                      self.tellWhoWaitsToQuit()
                      if isFinish, case .refused(let why) = answer { self.finishRefused = RestoreOffer.words(why: why) }
                      if self.screen(now: Date()).opensPage { self.flow.showsReport = true }
                      self.restoreAlert = ended.alert
                      self.readState()
                      // A finish that left no report: the folder says what it holds now.
                      self.lookAtTheFolder()
                      if ended.showsInFinder(windowInFront: self.flow.isOpen && NSApp.isActive && self.isFront) { self.showInFinder() }
                      if self.flow.isListDueAfterARestore { self.readList() }
                  }
              })
    }

    /// The line of a restore that is over, and its report, are sent away. A restore that didn't finish keeps its record, and with it its panel.
    func dismissRestore() {
        guard let activity, !activity.isRunning else { return }
        flow.showsReport = false
        restoreAlert = nil
        self.activity = nil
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
