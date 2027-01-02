import AppKit
import Foundation
import ResticBarCore

/// What the menu shows, kept up to date. It reads; the helper writes.
final class StatusModel: ObservableObject {
    @Published private(set) var menu = MenuState.starting
    /// Whether everything has been read once. Before that nothing is known.
    @Published private(set) var hasRead = false
    /// What was clicked, and is to be opened: a line of the menu, a notification, or the app itself while it runs. The icon's view does it.
    @Published var wants: MenuState.Click?
    /// The owner switched the app off in System Settings' list of what opens at login.
    @Published private(set) var loginSwitchedOff = false
    let settings = SettingsModel()
    /// The window with the backups, and the one restore that can run. It is here so that a restore goes on when the window is closed.
    let backups = BackupsModel()
    /// The window with the files that couldn't be read.
    let files = FilesModel()
    /// Which of that window's menu commands can be chosen. It is here because the app's scenes, and the menus with them, are
    /// drawn anew only when this model changes.
    @Published private(set) var backupsMenu = BackupsFlow.Menu()
    /// The same for the window with the files that couldn't be read.
    @Published private(set) var filesMenu = FilesModel.Can()

    private let locations = Surroundings.locations
    private let launchctl = Surroundings.launchctl
    private let reader: StatusReader
    private let notifier = Notifier()
    private let loginItem = LoginItem()

    /// Everything that starts a program or asks macOS runs here, one thing at a time, off the main thread.
    private let work = DispatchQueue(label: "status")
    /// The pause script's calls, one after the other, so that nothing on `work` waits for one.
    private let pauseScript = DispatchQueue(label: "pause-script")
    /// What was read last. Only touched on `work`.
    private var inputs = StatusInputs(settings: .wrong([]))
    private var loginNote: String?
    private var folderSource: DispatchSourceFileSystemObject?
    /// The state files are read once more in a second. Only touched on `work`.
    private var looksAgain = false

    /// How long after the sets were started the menu bar item looks whether anything started.
    private static let startCheckDelay: TimeInterval = 5
    /// A click that did nothing, until it is over. Only touched on the main thread.
    private var actionNote: ActionNote?
    private var lastLogged = ""
    /// The sets whose schedule launchd doesn't have.
    private var behind: [String] = []
    private var timer: Timer?
    /// Which sets are overdue, by the time the Mac has been awake.
    private var overdueWatch = OverdueWatch()
    private var scheduleWatch = ScheduleWatch()
    /// A notification was clicked before everything had been read.
    private var waitingClick: Notifier.Click?
    /// A full read is waiting for its turn on `work`: the timer adds no second one behind it.
    private var readQueued = false

    init() {
        reader = StatusReader(locations: locations, launchctl: launchctl, backgroundItems: Surroundings.backgroundItems)
        AppLog.note("started, version \(ResticBarVersion.current)")
        notifier.onClick = { [weak self] click in self?.clicked(click) }
        notifier.start { [weak self] in self?.refreshAll() }
        settings.onSaved = { [weak self] in self?.refreshAll() }
        AppDelegate.backups = backups
        AppDelegate.openBackups = { [weak self] in self?.wants = .backups }
        backups.onMenuChanged = { [weak self] menu in
            if self?.backupsMenu != menu { self?.backupsMenu = menu }
        }
        files.onMenuChanged = { [weak self] can in
            if self?.filesMenu != can { self?.filesMenu = can }
        }
        // The menu has a restore's line, which changes with every line of the helper.
        backups.onRestoreChanged = { [weak self] in
            guard let self else { return }
            self.work.async { self.publish() }
        }
        // No file changes when a restore's helper ends without removing its record: the state is read again.
        backups.readState = { [weak self] in
            guard let self else { return }
            self.work.async { self.refreshState() }
        }
        refreshAll()
        // What changes with time alone: "today" turning into "yesterday", a job that was loaded or switched off,
        // a pause that runs out, a backup that is overdue. In the common modes, so that it also goes on while a
        // menu is open.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.refreshAll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // SwiftUI doesn't say when the icon's menu opens. This is any menu of the app.
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] _ in self?.refreshAll() }
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.settings.quits()
            AppLog.note("quit")
        }
        Surroundings.started(self)
    }

    private var store: StateStore { StateStore(folder: locations.stateFolder) }

    // MARK: - reading

    /// Reads everything: the settings, the jobs, the state files. Called on the main thread.
    func refreshAll() {
        notifier.readPermission { [weak self] in self?.refreshAll() }
        // Foundation keeps the time zone it read first. After a flight every time and every due backup would go by the old one.
        NSTimeZone.resetSystemTimeZone()
        guard !readQueued else { return }
        readQueued = true
        work.async {
            // From here on a new request for a read counts again: it may come from something this read misses.
            DispatchQueue.main.async { self.readQueued = false }
            var read = self.reader.read()
            if case .ok(let settings) = read.settings {
                self.loginNote = self.loginItem.apply(openAtLogin: settings.openAtLogin)
                let switchedOff = self.loginItem.isSwitchedOff
                DispatchQueue.main.async { if self.loginSwitchedOff != switchedOff { self.loginSwitchedOff = switchedOff } }
                // A pause that has run out: whoever notices first starts the sets. With wrong settings nobody does.
                if Pause.finishIfOver(store: self.store, now: Date()) {
                    self.startAll(read, saying: "the pause is over: every set is started", thenRefresh: false)
                    self.runThePauseScript(.resumed)
                    read = self.reader.readState(into: read)
                }
            }
            self.inputs = read
            self.watchStateFolder()
            self.publish(everythingRead: true, isFresh: true)
        }
    }

    /// Reads only the state files again. This is what changes while a backup runs. Called on `work`.
    private func refreshState() {
        inputs = reader.readState(into: inputs)
        publish(isFresh: true)
        // A helper that has written its last file lets go of its set a moment later, and no file tells of that.
        guard !inputs.finishing.isEmpty, !looksAgain else { return }
        looksAgain = true
        work.asyncAfter(deadline: .now() + 1) {
            self.looksAgain = false
            self.refreshState()
        }
    }

    /// Hands what was read to the main thread. Called on `work`.
    private func publish(everythingRead: Bool = false, isFresh: Bool = false) {
        let read = inputs
        let loginNote = self.loginNote
        DispatchQueue.main.async {
            var shown = read
            let now = Date()
            shown.restore = self.backups.status(now: now)
            let actionText = self.actionNote?.text(shown, now: now)
            if self.actionNote?.isOver(shown, now: now) == true { self.actionNote = nil }
            shown.notes = [self.notifier.allowed == false ? MenuState.notificationsOffText : nil, loginNote, actionText].compactMap { $0 }
            // Only what was read just now is news for the window: an older read can have a record that is gone, or lack one.
            if isFresh { self.backups.stateChanged(repository: read.repository, unfinished: read.unfinishedRestore, unreadable: read.unreadableRestoreRecord) }
            // Only a full read looks at the jobs. Between two of them what was found stands.
            shown.behind = everythingRead ? self.scheduleWatch.look(shown, uptime: Surroundings.uptime()) : self.behind
            self.behind = shown.behind
            let found = self.overdueWatch.look(shown, now: now, timeZone: .current, uptime: Surroundings.uptime())
            shown.late = found.late
            // Before the menu, whose line can be clicked as soon as it is there.
            self.files.take(shown, everythingRead: everythingRead)
            let menu = MenuState.make(shown, now: now, calendar: .current, locale: .autoupdatingCurrent)
            if menu != self.menu {
                self.menu = menu
            }
            if menu.logLine != self.lastLogged {
                self.lastLogged = menu.logLine
                AppLog.note(menu.logLine)
            }
            // The settings window goes by the same state: an installer can have saved others.
            if everythingRead, self.settings.state != nil { self.settings.read() }
            if everythingRead, !self.hasRead {
                self.hasRead = true
                if let click = self.waitingClick { self.clicked(click) }
                self.waitingClick = nil
            }
            self.notifier.showNew(store: self.store)
            for backup in found.new {
                let title = shown.sets.first { $0.name == backup.set }?.title ?? backup.set
                self.notifier.showOverdue(set: backup.set, title: ProblemText.overdueTitle(title), text: ProblemText.overdueMessage(
                    backup, calendar: .current, locale: .autoupdatingCurrent))
            }
        }
    }

    /// A notification was clicked: what it was about opens, as things are now. One of an older version carries no set; its message
    /// says it. Without either there is nothing to show. Main thread only.
    private func clicked(_ click: Notifier.Click) {
        guard hasRead else { return waitingClick = click }
        if let problem = click.problem {
            wants = menu.click(problem: problem)
        } else if let set = click.set ?? OwnerMessages(store: store).message(ofNotification: click.identifier)?.set {
            wants = menu.click(set: set, overdue: click.overdue)
        }
    }

    /// Watches the state folder: the helper renames each new file into it. The folder may not be there
    /// yet, and may go away; every full read tries again. Called on `work`.
    private func watchStateFolder() {
        guard folderSource == nil else { return }
        let descriptor = open(locations.stateFolder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: work)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if !source.data.intersection([.delete, .rename]).isEmpty {
                source.cancel()
                self.folderSource = nil
            }
            self.refreshState()
        }
        source.setCancelHandler { close(descriptor) }
        folderSource = source
        source.resume()
    }

    // MARK: - the menu's actions

    func backUpNow() {
        work.async {
            self.startAll(self.inputs, saying: "Back Up Now")
        }
    }

    /// Asks launchd to start every set, and looks a few seconds later whether each shows a sign of it.
    /// "Back Up Now" and the end of a pause both do this. Called on `work`.
    private func startAll(_ inputs: StatusInputs, saying what: String, thenRefresh: Bool = true) {
        let clicked = Date(), since = clicked.addingTimeInterval(-1)
        let notStarted = Actions.startAll(inputs, launchctl: launchctl)
        let started = Actions.started(inputs, notStarted: notStarted)
        AppLog.note(what + (notStarted.isEmpty ? "" : ", couldn't start: " + notStarted.joined(separator: ", ")))
        DispatchQueue.main.async {
            self.actionNote = nil
            if !notStarted.isEmpty {
                self.didNothing(.notTaken(sets: inputs.sets.filter { notStarted.contains($0.title) }.map { $0.name }, since: since),
                                "Backup not started", ActionNote.notTakenText(notStarted))
            }
            if thenRefresh { self.refreshAll() }
        }
        // launchd can take a start and still not launch the helper. A few seconds on, say so.
        work.asyncAfter(deadline: .now() + StatusModel.startCheckDelay) {
            let now = self.reader.read()
            let silent = Actions.silent(started: started, since: since, inputs: now)
            guard !silent.isEmpty else { return }
            AppLog.note("no sign of a start for " + silent.joined(separator: ", "))
            DispatchQueue.main.async {
                self.didNothing(.silent(sets: now.sets.filter { silent.contains($0.title) }.map { $0.name }, since: since),
                                "Backup not started", ActionNote.silentText(silent))
                self.refreshAll()
            }
        }
    }

    /// A click did nothing. It has closed the menu, so a line there isn't enough. Main thread only.
    private func didNothing(_ note: ActionNote, _ title: String, _ text: String) {
        actionNote = note
        notifier.showNothingDone(title: title, text: text)
    }

    func cancelBackup() {
        work.async {
            AppLog.note("Cancel Backup: " + self.inputs.liveRuns.map { $0.set }.joined(separator: ", "))
            Actions.cancel(self.inputs, launchctl: self.launchctl)
            DispatchQueue.main.async {
                self.actionNote = nil
                self.refreshAll()
            }
        }
    }

    /// Starts a pause of that many days, and has the pause script run.
    func startPause(days: Int) {
        work.async {
            let pause = Pause.start(days: days, store: self.store, now: Date())
            if let pause { self.runThePauseScript(.paused(until: pause.ends)) }
            AppLog.note("Pause for \(MenuState.daysText(days))" + (pause != nil ? "" : ": not started, a pause is on or its file couldn't be written"))
            DispatchQueue.main.async {
                self.actionNote = nil
                if pause == nil { self.didNothing(.pauseNotStarted, ActionNote.pauseNotStartedText, "") }
                self.refreshAll()
            }
        }
    }

    /// Ends the pause, backs up every set right away, and has the pause script run.
    func endPause() {
        work.async {
            let ended = Pause.end(store: self.store, now: Date())
            let read = self.reader.read()
            if ended, case .ok = read.settings {
                self.startAll(read, saying: "End Pause: every set is started")
            } else {
                AppLog.note("End Pause: " + (ended ? "the settings are wrong, so no set is started" : "no pause was on, or its file couldn't be written"))
                let stillOn = read.pause?.isOn(Date()) ?? false
                DispatchQueue.main.async {
                    self.actionNote = nil
                    if stillOn { self.didNothing(.pauseNotEnded, ActionNote.pauseNotEndedText, "") }
                    self.refreshAll()
                }
            }
            if ended { self.runThePauseScript(.resumed) }
        }
    }

    /// Has the helper run the pause script, if there is one: it starts it without the app's Full Disk Access, and notes how it went.
    /// The menu follows the helper's file. The click has closed it, so a failure is also a notification. Called on `work`.
    private func runThePauseScript(_ event: PauseScript.Event) {
        guard SettingsReader.pauseScript(locations: locations) != nil else { return }
        pauseScript.async {
            let answer = HelperProgram.run(["pause-script"] + event.arguments)
            guard answer.end != .exit(0) else { return }
            let why = answer.lines.last { !$0.isEmpty } ?? answer.words
            AppLog.note("the pause script failed: \(why)")
            DispatchQueue.main.async { self.notifier.showPauseScriptFailed(text: why) }
        }
    }
}
