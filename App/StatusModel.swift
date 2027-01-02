import AppKit
import Foundation
import ResticBarCore

/// What the menu shows, kept up to date. It reads; the helper writes.
final class StatusModel: ObservableObject {
    @Published private(set) var menu = MenuState.starting
    /// The line of the menu that the window "Details" is about, by its identifier.
    @Published var detailID: String?
    /// Whether everything has been read once. Before that nothing is known.
    @Published private(set) var hasRead = false
    /// The window "Details" is to be opened: a notification was clicked. The icon's view does it.
    @Published var wantsDetails = false
    /// The window "Backups" is to be opened: the app was opened while it runs. The icon's view does it.
    @Published var wantsBackups = false
    /// The owner switched the app off in System Settings' list of what opens at login.
    @Published private(set) var loginSwitchedOff = false
    /// Why Healthchecks gives no answer, for the settings window.
    @Published private(set) var serverTrouble: String?
    /// Healthchecks is being asked.
    @Published private(set) var askingServer = false
    let settings = SettingsModel()
    /// The window with the backups, and the one restore that can run. It is here so that a restore goes on when the window is closed.
    let backups = BackupsModel()
    /// Which of that window's menu commands can be chosen. It is here because the app's scenes, and the menus with them, are
    /// drawn anew only when this model changes.
    @Published private(set) var backupsMenu = BackupsFlow.Menu()

    private let locations = Surroundings.locations
    private let launchctl = Surroundings.launchctl
    private let reader: StatusReader
    private let notifier = Notifier()
    private let loginItem = LoginItem()

    /// Everything that starts a program or asks macOS runs here, one thing at a time, off the main thread.
    private let work = DispatchQueue(label: "status")
    /// Whatever has the helper talk to a service runs here, so that nothing on `work` waits for a network.
    private let web = DispatchQueue(label: "web")
    /// What was read last. Only touched on `work`.
    private var inputs = StatusInputs(settings: .wrong([]))
    private var loginNote: String?
    private var folderSource: DispatchSourceFileSystemObject?
    /// A round of work on the pause's silence is on its way. Only touched on `work`.
    private var tending = false

    /// The state files are read once more in a second. Only touched on `work`.
    private var looksAgain = false

    /// How long after the sets were started the menu bar item looks whether anything started.
    private static let startCheckDelay: TimeInterval = 5
    /// A click that did nothing, until it is over. Only touched on the main thread.
    private var actionNote: ActionNote?
    /// The helper couldn't do a round of work on the pause's silence.
    private var silenceNote: String?
    private var lastLogged = ""
    /// The sets whose schedule launchd doesn't have.
    private var behind: [String] = []
    private var timer: Timer?
    /// What Healthchecks last said, the settings it was asked with, and when it was last asked.
    private var server: ServerResults?
    private var serverSettings: Settings.Healthchecks?
    private var serverTried: Date?
    /// The key or the address was changed while Healthchecks was being asked: that answer counts for nothing.
    private var askAnew = false
    private var menuOpened = false
    /// Which sets are overdue, by the time the Mac has been awake.
    private var overdueWatch = OverdueWatch()
    private var scheduleWatch = ScheduleWatch()
    /// A notification was clicked before everything had been read: a set, and whether it was about an overdue backup.
    private var waitingClick: (set: String, overdue: Bool)?
    /// A full read is waiting for its turn on `work`: the timer adds no second one behind it.
    private var readQueued = false

    init() {
        reader = StatusReader(locations: locations, launchctl: launchctl, backgroundItems: Surroundings.backgroundItems)
        AppLog.note("started, version \(ResticBarVersion.current)")
        notifier.onClick = { [weak self] click in self?.clicked(click) }
        notifier.start { [weak self] in self?.refreshAll() }
        settings.onSaved = { [weak self] in self?.refreshAll() }
        AppDelegate.backups = backups
        AppDelegate.openBackups = { [weak self] in self?.wantsBackups = true }
        backups.onMenuChanged = { [weak self] menu in
            if self?.backupsMenu != menu { self?.backupsMenu = menu }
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
        settings.onServerKeyPutBack = { [weak self] in self?.askTheServerAnew() }
        refreshAll()
        // What changes with time alone: "today" turning into "yesterday", a job that was loaded or switched off,
        // a pause that runs out, a backup that is overdue. In the common modes, so that it also goes on while a
        // menu is open.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.refreshAll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // SwiftUI doesn't say when the icon's menu opens. This is any menu of the app.
        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] _ in self?.opened() }
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            self?.settings.quits()
            AppLog.note("quit")
        }
        Surroundings.started(self)
    }

    private var store: StateStore { StateStore(folder: locations.stateFolder) }

    // MARK: - reading

    /// A menu was opened: read everything, and ask Healthchecks if its answer isn't fresh.
    private func opened() {
        menuOpened = true
        refreshAll()
    }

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
            var healthchecks: Settings.Healthchecks?
            var settingsRight = false
            if case .ok(let settings) = read.settings {
                settingsRight = true
                self.loginNote = self.loginItem.apply(openAtLogin: settings.openAtLogin)
                let switchedOff = self.loginItem.isSwitchedOff
                DispatchQueue.main.async { if self.loginSwitchedOff != switchedOff { self.loginSwitchedOff = switchedOff } }
                healthchecks = settings.healthchecks
                // A pause that has run out: whoever notices first starts the sets. With wrong settings nobody does.
                if Pause.finishIfOver(store: self.store, now: Date()) {
                    self.startAll(read, saying: "the pause is over: every set is started", thenRefresh: false)
                    read = self.reader.readState(into: read)
                }
            }
            self.inputs = read
            self.watchStateFolder()
            self.publish(everythingRead: true, isFresh: true)
            self.tendTheSilence()
            DispatchQueue.main.async { self.askTheServer(healthchecks, settingsRight: settingsRight) }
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
            shown.server = self.server
            let now = Date()
            shown.restore = self.backups.status(now: now)
            let actionText = self.actionNote?.text(shown, now: now)
            if self.actionNote?.isOver(shown, now: now) == true { self.actionNote = nil }
            shown.notes = [self.notifier.allowed == false ? MenuState.notificationsOffText : nil, loginNote, actionText, self.silenceNote].compactMap { $0 }
            // Only what was read just now is news for the window: an older read can have a record that is gone, or lack one.
            if isFresh { self.backups.stateChanged(repository: read.repository, unfinished: read.unfinishedRestore, unreadable: read.unreadableRestoreRecord) }
            // Only a full read looks at the jobs. Between two of them what was found stands.
            shown.behind = everythingRead ? self.scheduleWatch.look(shown, uptime: Surroundings.uptime()) : self.behind
            self.behind = shown.behind
            let found = self.overdueWatch.look(shown, now: now, timeZone: .current, uptime: Surroundings.uptime())
            shown.late = found.late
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
                if let click = self.waitingClick { self.detailID = menu.detailID(set: click.set, overdue: click.overdue) }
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

    /// A notification was clicked: the window "Details" shows what it was about, as things are now. One of an older
    /// version carries no set; its message says it. Without either there is nothing to show. Main thread only.
    private func clicked(_ click: Notifier.Click) {
        guard let set = click.set ?? OwnerMessages(store: store).message(ofNotification: click.identifier)?.set else { return }
        if hasRead {
            detailID = menu.detailID(set: set, overdue: click.overdue)
        } else {
            waitingClick = (set, click.overdue)
        }
        wantsDetails = true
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

    // MARK: - the services

    /// Has the helper do one round of work on the pause's silence, if the settings are right and there is something to do.
    /// Called on `work`; the round itself runs on `web`.
    private func tendTheSilence() {
        guard !tending, case .ok(let settings) = inputs.settings else { return }
        guard let tended = inputs.pause, Pause.needsTending(tended, grafana: settings.grafana, now: Date()) else {
            setSilenceNote(nil)
            return
        }
        tending = true
        web.async {
            // What Grafana refuses is in pause.json. This is about a helper that didn't get that far.
            let answer = HelperProgram.run(["silence"])
            self.setSilenceNote(answer.end == .exit(0) ? nil : answer.words)
            self.work.async {
                self.tending = false
                self.refreshState()
                // A click during the round, on a length of a pause or on "End Pause", is tended now, not at the next full read.
                if let now = self.inputs.pause, now.started != tended.started || now.ended != tended.ended {
                    self.tendTheSilence()
                }
            }
        }
    }

    /// The menu's line about a round that couldn't be done, with the reason in the log, or none.
    private func setSilenceNote(_ why: String?) {
        DispatchQueue.main.async {
            if let why, self.silenceNote == nil { AppLog.note("the pause's silence couldn't be looked after: \(why)") }
            self.silenceNote = why == nil ? nil : MenuState.silenceNotTendedNote
        }
    }

    /// Has the helper ask Healthchecks if its answer isn't fresh, or if its part of the settings has changed.
    /// Called on the main thread; the asking itself runs on `web`.
    private func askTheServer(_ healthchecks: Settings.Healthchecks?, settingsRight: Bool) {
        let opened = menuOpened
        menuOpened = false
        // With wrong settings nothing is known about the services: what was read before stays as it is.
        guard settingsRight else { return }
        guard let healthchecks else {
            if server != nil || serverSettings != nil {
                server = nil
                serverSettings = nil
                serverTried = nil
                serverTrouble = nil
                work.async { self.publish() }
            }
            return
        }
        guard !askingServer, HealthchecksClient.isDue(settings: healthchecks, lastSettings: serverSettings, lastTried: serverTried,
                                                      now: Date(), opened: opened) else { return }
        askingServer = true
        let before = serverSettings == healthchecks ? server : nil
        web.async {
            let answer = HelperProgram.run(["checks"])
            let read = answer.end == .exit(0) ? ServerResults(json: answer.output) : nil
            let results = (read ?? .failed(answer.words, now: Date())).following(before)
            DispatchQueue.main.async {
                if results.askFailed != nil, before?.askFailed == nil {
                    AppLog.note("the server's checks couldn't be read: \(results.failedText ?? "no answer")")
                }
                self.server = results
                self.serverSettings = healthchecks
                self.serverTried = Date()
                self.serverTrouble = results.askFailed == nil ? nil : results.failedText ?? "no answer"
                self.askingServer = false
                self.work.async { self.publish() }
                if self.askAnew { self.askTheServerAnew() }
            }
        }
    }

    /// The address or the key of Healthchecks was changed: whatever it said before counts for nothing. Main thread only.
    func askTheServerAnew() {
        askAnew = askingServer
        serverTried = nil
        refreshAll()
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

    /// Starts a pause of that many days. The silence follows at the full read that comes right after.
    func startPause(days: Int) {
        work.async {
            let started = Pause.start(days: days, store: self.store, now: Date())
            AppLog.note("Pause for \(MenuState.daysText(days))" + (started ? "" : ": not started, a pause is on or its file couldn't be written"))
            DispatchQueue.main.async {
                self.actionNote = nil
                if !started { self.didNothing(.pauseNotStarted, ActionNote.pauseNotStartedText, "") }
                self.refreshAll()
            }
        }
    }

    /// Ends the pause, and backs up every set right away. The silence is shortened at the full read that follows.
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
        }
    }
}
