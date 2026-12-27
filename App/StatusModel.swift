import AppKit
import Foundation
import ResticBarCore
import ServiceManagement

/// What the menu shows, kept up to date. It reads; the helper writes.
final class StatusModel: ObservableObject {
    @Published private(set) var menu = MenuState.starting
    /// The problem whose whole text the details window shows.
    @Published var detail: MenuState.Detail?

    private let locations = Locations()
    private let launchctl = SystemLaunchctl()
    private let reader: StatusReader
    private let notifier = Notifier()
    private let loginItem = LoginItem()
    private let transport = SystemWebTransport()

    /// Everything that starts a program or asks macOS runs here, one thing at a time, off the main thread.
    private let work = DispatchQueue(label: "status")
    /// Everything that talks to a service runs here, so that nothing on `work` waits for a network.
    private let web = DispatchQueue(label: "web")
    /// What was read last. Only touched on `work`.
    private var inputs = StatusInputs(settings: .wrong([]))
    private var loginNote: String?
    private var folderSource: DispatchSourceFileSystemObject?
    /// A round of work on the pause's silence is on its way. Only touched on `work`.
    private var tending = false

    /// How long after the sets were started the menu bar item looks whether anything started.
    private static let startCheckDelay: TimeInterval = 5
    /// Only touched on the main thread.
    private var actionNote: String?
    private var lastLogged = ""
    private var timer: Timer?
    /// What Healthchecks last said, the settings it was asked with, and when it was last asked.
    private var server: ServerResults?
    private var serverSettings: Settings.Healthchecks?
    private var serverTried: Date?
    private var askingServer = false
    private var menuOpened = false
    /// A full read is waiting for its turn on `work`: the timer adds no second one behind it.
    private var readQueued = false

    init() {
        reader = StatusReader(locations: locations, launchctl: launchctl, backgroundItems: SystemBackgroundItems())
        AppLog.note("started, version \(ResticBarVersion.current)")
        notifier.start { [weak self] in self?.refreshAll() }
        refreshAll()
        // What changes with time alone: "today" turning into "yesterday", a job that was loaded or switched off,
        // a pause that runs out.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshAll() }
    }

    private var store: StateStore { StateStore(folder: locations.stateFolder) }

    // MARK: - reading

    /// The menu was opened: read everything, and ask Healthchecks if its answer isn't fresh.
    func opened() {
        menuOpened = true
        refreshAll()
    }

    /// Reads everything: the settings, the jobs, the state files. Called on the main thread.
    func refreshAll() {
        notifier.readPermission { [weak self] in self?.refreshAll() }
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
                healthchecks = settings.healthchecks
                // A pause that has run out: whoever notices first starts the sets. With wrong settings nobody does.
                if Pause.finishIfOver(store: self.store, now: Date()) {
                    self.startAll(read, saying: "the pause is over: every set is started", thenRefresh: false)
                    read = self.reader.readState(into: read)
                }
            }
            self.inputs = read
            self.watchStateFolder()
            self.publish()
            self.tendTheSilence()
            DispatchQueue.main.async { self.askTheServer(healthchecks, settingsRight: settingsRight) }
        }
    }

    /// Reads only the state files again. This is what changes while a backup runs. Called on `work`.
    private func refreshState() {
        inputs = reader.readState(into: inputs)
        publish()
    }

    /// Hands what was read to the main thread. Called on `work`.
    private func publish() {
        let read = inputs
        let loginNote = self.loginNote
        DispatchQueue.main.async {
            var shown = read
            shown.server = self.server
            shown.notes = [self.notifier.allowed == false ? Notifier.notAllowedNote : nil, loginNote, self.actionNote].compactMap { $0 }
            let menu = MenuState.make(shown, now: Date(), calendar: .current, locale: .autoupdatingCurrent)
            if menu != self.menu {
                self.menu = menu
            }
            if menu.logLine != self.lastLogged {
                self.lastLogged = menu.logLine
                AppLog.note(menu.logLine)
            }
            self.notifier.showNew(store: StateStore(folder: self.locations.stateFolder))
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

    // MARK: - the services

    /// One round of work on the pause's silence, if there is a pause file and the settings are right.
    /// Called on `work`; the round itself runs on `web`.
    private func tendTheSilence() {
        guard !tending, inputs.pause != nil, case .ok(let settings) = inputs.settings else { return }
        tending = true
        let store = self.store
        let tended = inputs.pause
        web.async {
            Pause.tend(grafana: settings.grafana, host: settings.repository.host, store: store, transport: self.transport,
                       now: Date(), say: { AppLog.note($0) })
            self.work.async {
                self.tending = false
                self.refreshState()
                // A click during the round, "Pause for…" or "End Pause", is tended now, not at the next full read.
                if let now = self.inputs.pause, now.started != tended?.started || now.ended != tended?.ended {
                    self.tendTheSilence()
                }
            }
        }
    }

    /// Asks Healthchecks if its answer isn't fresh, or if its part of the settings has changed.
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
                work.async { self.publish() }
            }
            return
        }
        guard !askingServer, HealthchecksClient.isDue(settings: healthchecks, lastSettings: serverSettings, lastTried: serverTried,
                                                      now: Date(), opened: opened) else { return }
        askingServer = true
        let before = serverSettings == healthchecks ? server : nil
        web.async {
            let results = HealthchecksClient(settings: healthchecks, transport: self.transport).ask(now: Date(), before: before)
            DispatchQueue.main.async {
                if results.askFailed != nil, before?.askFailed == nil {
                    AppLog.note("the server's checks couldn't be read: \(results.failedText ?? "no answer")")
                }
                self.server = results
                self.serverSettings = healthchecks
                self.serverTried = Date()
                self.askingServer = false
                self.work.async { self.publish() }
            }
        }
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
        let clicked = Date()
        let asked = Actions.startable(inputs)
        let notStarted = Actions.startAll(inputs, launchctl: launchctl)
        AppLog.note(what + (notStarted.isEmpty ? "" : ", couldn't start: " + notStarted.joined(separator: ", ")))
        DispatchQueue.main.async {
            self.actionNote = notStarted.isEmpty ? nil : notStarted.joined(separator: " and ") + " couldn't be started"
            if thenRefresh { self.refreshAll() }
        }
        // launchd can take a start and still not launch the helper. A few seconds on, say so.
        work.asyncAfter(deadline: .now() + StatusModel.startCheckDelay) {
            let now = self.reader.read()
            let silent = Actions.silent(started: asked, since: clicked.addingTimeInterval(-1), inputs: now)
            guard !silent.isEmpty else { return }
            AppLog.note("no sign of a start for " + silent.joined(separator: ", "))
            DispatchQueue.main.async {
                self.actionNote = silent.joined(separator: " and ") + " didn't start. Click \"Back Up Now\" again."
                self.refreshAll()
            }
        }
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
                self.actionNote = started ? nil : "The pause couldn't be started"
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
                DispatchQueue.main.async { self.refreshAll() }
            }
        }
    }

    /// Opens System Settings at the page with the Background App Activity list.
    func openBackgroundActivitySettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func quit() {
        AppLog.note("quit")
        NSApplication.shared.terminate(nil)
    }
}
