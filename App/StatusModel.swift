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

    /// Everything that starts a program or asks macOS runs here, one thing at a time, off the main thread.
    private let work = DispatchQueue(label: "status")
    /// What was read last. Only touched on `work`.
    private var inputs = StatusInputs(settings: .wrong([]))
    private var loginNote: String?
    private var folderSource: DispatchSourceFileSystemObject?

    /// How long after "Back Up Now" the menu bar item looks whether anything started.
    private static let startCheckDelay: TimeInterval = 5

    /// Only touched on the main thread.
    private var actionNote: String?
    private var lastLogged = ""
    private var timer: Timer?

    init() {
        reader = StatusReader(locations: locations, launchctl: launchctl, backgroundItems: SystemBackgroundItems())
        AppLog.note("started, version \(ResticBarVersion.current)")
        notifier.start { [weak self] in self?.refreshAll() }
        refreshAll()
        // What changes with time alone: "today" turning into "yesterday", a job that was loaded or switched off.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshAll() }
    }

    // MARK: - reading

    /// Reads everything: the settings, the jobs, the state files.
    func refreshAll() {
        notifier.readPermission { [weak self] in self?.refreshAll() }
        work.async {
            let read = self.reader.read()
            if case .ok(let settings) = read.settings {
                self.loginNote = self.loginItem.apply(openAtLogin: settings.openAtLogin)
            }
            self.inputs = read
            self.watchStateFolder()
            self.publish()
        }
    }

    /// Reads only the state files again. This is what changes while a backup runs.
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
            shown.notes = [self.notifier.allowed == false ? Notifier.notAllowedNote : nil, loginNote, self.actionNote].compactMap { $0 }
            let menu = MenuState.make(shown, now: Date(), calendar: .current)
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

    // MARK: - the menu's actions

    func backUpNow() {
        work.async {
            let clicked = Date()
            let asked = Actions.startable(self.inputs)
            let notStarted = Actions.backUpNow(self.inputs, launchctl: self.launchctl)
            AppLog.note("Back Up Now" + (notStarted.isEmpty ? "" : ", couldn't start: " + notStarted.joined(separator: ", ")))
            DispatchQueue.main.async {
                self.actionNote = notStarted.isEmpty ? nil : notStarted.joined(separator: " and ") + " couldn't be started"
                self.refreshAll()
            }
            // launchd can take a start and still not launch the helper. A few seconds on, say so.
            self.work.asyncAfter(deadline: .now() + StatusModel.startCheckDelay) {
                let now = self.reader.read()
                let silent = Actions.silent(started: asked, since: clicked.addingTimeInterval(-1), inputs: now)
                guard !silent.isEmpty else { return }
                AppLog.note("Back Up Now: no sign of a start for " + silent.joined(separator: ", "))
                DispatchQueue.main.async {
                    self.actionNote = silent.joined(separator: " and ") + " didn't start. Click \"Back Up Now\" again."
                    self.refreshAll()
                }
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

    /// Opens System Settings at the page with the Background App Activity list.
    func openBackgroundActivitySettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func quit() {
        AppLog.note("quit")
        NSApplication.shared.terminate(nil)
    }
}
