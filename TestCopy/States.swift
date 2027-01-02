import AppKit
@testable import ResticBarCore

/// A state that doesn't come up by itself. It goes through the files, the settings and the stand-ins that the app reads, so
/// what shows is the app's own.
struct MadeUpState {
    let title: String
    /// Whether the menu shows what it has to, by the identifiers of its lines: the words can change.
    let shows: (MenuState) -> Bool
    /// What "Back Up Now" has to end with in this state, where the state is about that.
    var backupEnds: Outcome?
    /// The app's menu stays as it is: only Settings shows it, with these words, where the backup Home is. A click on such a
    /// state opens that.
    var showsInSettings: [String] = []
    let make: (MadeUpMac) -> Void

    /// One problem, and no other.
    static func problem(_ title: String, _ id: String, backupEnds: Outcome? = nil, make: @escaping (MadeUpMac) -> Void) -> MadeUpState {
        MadeUpState(title: title, shows: { $0.problems.map(\.id) == [id] && $0.icon == .problem }, backupEnds: backupEnds, make: make)
    }

    static let normal = MadeUpState(title: "Normal", shows: { menu in
        menu.problems.isEmpty && menu.notes.isEmpty && menu.restoreLine == nil && menu.applesOwnLines.isEmpty && menu.failedPings.isEmpty && menu.setLines.count == 2 && hasBackups(menu)
            && menu.icon == .idle && menu.headline == nil && menu.action == .backUpNow(enabled: true)
    }, make: { _ in })

    /// In the menu's order. A separator stands between two groups.
    static let groups: [[MadeUpState]] = [
        [normal],
        [
            problem("3 Unreadable Files", "failure-home") {
                $0.writeTheList()
                $0.failed(.unreadable, unreadable: ["Documents/budget.xlsx", "Documents/Budget 2025/budget.xlsx", "Projects/notes/plan.md"], code: 3)
            },
            problem("600 Unreadable Files", "failure-home") { $0.writeTheList(); $0.failedOnMany() },
            problem("Repository Locked", "failure-home", backupEnds: .locked) { $0.flag("locked"); $0.failed(.locked, code: 11) },
            problem("Repository Unreachable", "failure-home", backupEnds: .failed) {
                $0.flag("gone")
                // As restic has printed it, recorded in `Fixtures/backup-unreachable.stderr`.
                $0.failed(.failed, "Fatal: unable to open config file: Head \"http://192.0.2.10:8000/config\": dial tcp 192.0.2.10:8000: connect: connection refused\nrest:http://192.0.2.10:8000/", code: 1)
            },
            problem("Incorrect Repository Password", "failure-home", backupEnds: .wrongPassword) {
                $0.remember()
                $0.keychain.values[.password] = "another password"
                $0.failed(.wrongPassword, code: 12)
            },
            problem("Keychain Locked", "failure-home", backupEnds: .keychainRefused) {
                $0.keychain.isLocked = true
                $0.failed(.keychainRefused, refusal: SecretsMissing(secret: .repository, why: .locked))
            },
            problem("Password Not in Keychain", "failure-home", backupEnds: .keychainRefused) {
                $0.remember()
                $0.keychain.values[.password] = nil
                $0.failed(.keychainRefused, refusal: SecretsMissing(secret: .password, why: .missing))
            },
            problem("No Full Disk Access", "failure-home", backupEnds: .noFullDiskAccess) { $0.letFoldersBeRead(false); $0.failed(.noFullDiskAccess) },
            problem("Folder Missing", "failure-home") { $0.failed(.noFiles, ProblemText.missingFolder("~/Projects")) },
        ],
        [
            problem("Backup Overdue", "overdue-home") { $0.beOverdue() },
            problem("Not Scheduled", "not-scheduled-home") { _ = $0.launchd.bootout(label: Locations.label(forSet: "home")) },
            problem("Background App Activity Turned Off", "switched-off") { $0.backgroundItems.switchedOff = [$0.locations.jobFile(forSet: "home").lastPathComponent] },
            problem("Settings Error", "settings") { $0.changeSettingsFromOutside() },
            problem("restic Missing", "settings") { $0.remember(); $0.preferences.values["restic"] = "/opt/homebrew/bin/no-such-restic" },
            problem("No Settings", "settings") { $0.neverHadResticBar() },
            problem("Pause Script Failed", MenuState.pauseScriptID) { $0.pauseEndedWithoutTheScript() },
            MadeUpState(title: "Notifications Turned Off", shows: { $0.problems.isEmpty && $0.notes == [MenuState.notificationsOffText] }) { $0.notificationsAreOn = false },
        ],
        [
            MadeUpState(title: "Protected macOS Files Skipped", shows: { $0.problems.isEmpty && $0.applesOwnLines.map(\.set) == ["home"] }, showsInSettings: ["Skipped", "2 protected macOS files"]) { $0.skippedProtectedFiles() },
            MadeUpState(title: "Ping Failed", shows: { $0.problems.isEmpty && $0.failedPings.keys.sorted() == ["home"] },
                        showsInSettings: ["Ping URL", "Last ping failed: server returned 404"]) { $0.pingFailed() },
            MadeUpState(title: "Unfinished Restore", shows: { $0.problems.isEmpty && $0.restoreLine == .unfinished }) { $0.stoppedARestore() },
            MadeUpState(title: "Repository Without Backups", shows: { $0.problems.isEmpty && !$0.setLines.isEmpty && !hasBackups($0) }) { $0.openAnEmptyRepository() },
        ],
    ]
    static let all = groups.flatMap { $0 }

    /// Each set's line says when its last backup was, and a time has digits.
    private static func hasBackups(_ menu: MenuState) -> Bool { menu.setLines.contains { $0.lastBackup.contains(where: \.isNumber) } }

    /// Mends the made-up Mac and puts it into this state. The app reads it with `status`, and once more for what is said only
    /// after it has lasted a while.
    func begin(on mac: MadeUpMac, status: StatusModel) {
        Run.note("state: \(title)")
        mac.beNormal()
        make(mac)
        for after in [0, 1.5, 3] { DispatchQueue.main.asyncAfter(deadline: .now() + after) { status.refreshAll() } }
    }
}

extension MadeUpMac {
    func beNormal() {
        mend()
        for file in [store.alertsFile, store.restoreFile, store.pauseScriptFile, store.pingFile(set: "home")] { try? FileManager.default.removeItem(at: file) }
        for set in ["home", "containers"] {
            try? store.write(result(.ok, of: set, code: 0), to: store.lastFile(set: set))
            // A schedule counts from its job file's date too: nothing is due.
            touch(set, Date())
        }
        askTheRepository(unlessKnown: true)
    }

    /// What the repository's newest backups are, as after a run. One asking waits for the one before: of two at the same time
    /// the core keeps the first answer, and that can be about the repository of the state before.
    func askTheRepository(unlessKnown: Bool = false) {
        asking.async {
            if unlessKnown, self.store.read(RepositoryState.self, from: self.store.repositoryFile)?.sets.isEmpty == false { return }
            try? FileManager.default.removeItem(at: self.store.repositoryFile)
            _ = HelperProgram.run(["snapshots"])
        }
    }

    private func touch(_ set: String, _ date: Date) { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: locations.jobFile(forSet: set).path) }

    /// A run that ended just now: after a click on "Back Up Now" the app looks for one.
    private func result(_ outcome: Outcome, _ message: String = "", of set: String = "home", unreadable: [LastResult.UnreadableItem] = [], own: [LastResult.UnreadableItem] = [], code: Int32?, ended: TimeInterval = 0) -> LastResult {
        let ended = Date().addingTimeInterval(ended)
        return LastResult(set: set, started: ended.addingTimeInterval(-40), ended: ended, outcome: outcome, resticExitCode: code, message: message,
                          unreadable: .init(count: unreadable.count, items: unreadable), applesOwn: .init(count: own.count, items: own), stored: nil,
                          lastOk: outcome == .ok ? ended : Date().addingTimeInterval(-4 * 3600))
    }

    /// The last backup of Home failed, and so did those of the three hours before it.
    func failed(_ outcome: Outcome, _ message: String = "", unreadable: [String] = [], refusal: SecretsMissing? = nil, code: Int32? = nil) {
        var one = result(outcome, refusal?.message ?? message, unreadable: unreadable.map { item($0, "permission denied") }, code: code)
        one.keychain = refusal
        fail(one)
    }

    /// An item of a record, and the file too: what a window lists can be looked at and excluded like on a real Mac.
    private func item(_ path: String, _ why: String, _ kind: Int? = nil) -> LastResult.UnreadableItem {
        let file = home + "/" + path
        if !FileManager.default.fileExists(atPath: file) {
            try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file, contents: Data("A made-up file.\n".utf8))
        }
        return .init(item: file, message: "open \(file): \(why)", protectionClass: kind)
    }

    private func fail(_ one: LastResult) {
        var one = one
        // A run that couldn't read some files has stored a backup of the rest: the newest that the repository lists.
        if one.outcome == .unreadable, let stored = store.read(RepositoryState.self, from: store.repositoryFile)?.sets["home"]?.time { one.started = stored.addingTimeInterval(-20) }
        try? store.write(one, to: store.lastFile(set: "home"))
        try? store.write(AlertsState(sets: ["home": .init(since: Date().addingTimeInterval(-3 * 3600), reported: one.outcome == .unreadable ? .unreadable : .nothingStored, result: one)]), to: store.alertsFile)
    }

    /// The first 500 of them are in the record. Long paths, odd names and each kind of reason are among them.
    func failedOnMany() {
        let folders = ["Projects/exports", "Library/Application Support/Example/Logs", "Projects/exports/2026/Summer in the garden and at the lake/Selected", "Library/Application Support/Example/Caches",
                       "Projects/exports/a/very/deep/tree/of/folders/that/goes/down/twelve/levels/and/then/a/few/more"]
        let odd = ["star*.txt", "a [1].txt", "price in $.txt", "café ünï.txt", "back\\slash.txt", "ends in a space ", "Report v1.2 final", ".DS_Store",
                   "a file with a very long name that goes on and on so that the table has to cut it in its middle and show the whole of it in a tooltip.txt"]
        var items = odd.enumerated().map { item(folders[$0 % folders.count] + "/" + $1, "permission denied") }
        items += [item("Library/Other/state.db", "operation not permitted", 1), item("Library/Other/keys", "operation not permitted", 6)]
        items += (items.count..<LastResult.maxUnreadableItems).map { item(folders[$0 % folders.count] + "/store-\($0)." + ["sqlite", "log", "plist"][$0 % 3], $0 % 7 == 0 ? "input/output error" : "permission denied") }
        var one = result(.unreadable, unreadable: items, code: 3)
        one.unreadable.count = 600
        fail(one)
    }

    /// With the `defaults` command, or by an installer of another version.
    func changeSettingsFromOutside() {
        remember()
        preferences.values["repository"] = ["host": "example-mac", "hots": "example-mac", "lockWaitMinutes": -1] as [String: Any]
    }

    func beOverdue() {
        touch("home", Date().addingTimeInterval(-86400))
        try? store.write(result(.ok, code: 0, ended: -5 * 3600), to: store.lastFile(set: "home"))
        // The app has to see that it is late first. Then the Mac has been awake for three hours more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.laterBy = 3 * 3600 }
    }

    /// As on a Mac where nobody has set up ResticBar: no settings, no secrets, no jobs.
    func neverHadResticBar() {
        remember()
        preferences.values = [:]
        keychain.values = [:]
        for set in ["home", "containers"] {
            _ = launchd.bootout(label: Locations.label(forSet: set))
            try? FileManager.default.removeItem(at: locations.jobFile(forSet: set))
        }
    }

    /// At the end of a pause, an hour ago. The next one fails too.
    func pauseEndedWithoutTheScript() {
        scriptFails = "curl: (6) Could not resolve host: grafana.example.com"
        try? store.write(PauseScriptState(event: .resumed, time: Date().addingTimeInterval(-3600), failed: scriptFails!), to: store.pauseScriptFile)
    }

    func pingFailed() {
        pingsFail = true
        try? store.write(PingState(time: Date(), failed: "server returned 404"), to: store.pingFile(set: "home"))
    }

    func skippedProtectedFiles() {
        let own = [item("Library/com.apple.example/state.db", "operation not permitted", 1), item("Library/Group Containers/group.com.apple.example/keys", "operation not permitted", 6)]
        try? store.write(result(.ok, own: own, code: 3), to: store.lastFile(set: "home"))
    }

    func openAnEmptyRepository() {
        remember()
        keychain.values[.repository] = Run.path("repo-empty")
        askTheRepository()
    }

    /// A restore of a film that was stopped half-way: the file is there, and cut short.
    func stoppedARestore() {
        struct One: Decodable { var id: String; var paths: [String]; var time: String }
        let listed = HelperProgram.run(["snapshots"]).lines.joined()
        guard let last = (try? JSONDecoder().decode([One].self, from: Data(listed.utf8)))?.filter({ $0.paths == [home] }).max(by: { $0.time < $1.time }) else { return Run.note("!! no backup for an unfinished restore") }
        let film = home + "/Movies/holiday.mov", size = (try? FileManager.default.attributesOfItem(atPath: film)[.size] as? Int) ?? 0
        let place = home + "/Restored/stopped"
        try? FileManager.default.removeItem(atPath: place)
        try? FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        try? Data(count: size / 3).write(to: URL(fileURLWithPath: place + "/holiday.mov"))
        guard let look = FileLook.at(place).look else { return Run.note("!! no folder for an unfinished restore") }
        let record = RestoreRecord(backup: last.id, items: [film], place: place, started: Date().addingTimeInterval(-1800), files: 1, bytes: size, device: look.device, inode: look.inode)
        if !record.save(store: store) { Run.note("!! the record wasn't saved") }
    }
}

/// The menu "TEST: States" in the menu bar, beside the app's own icon.
final class StatesMenu: NSObject {
    static let shared = StatesMenu()
    private var item: NSStatusItem?
    private weak var status: StatusModel?

    func start(with status: StatusModel) {
        guard item == nil else { return }
        NSApp.applicationIconImage = StatesMenu.markedIcon()
        let made = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        made.button?.title = "TEST: States"
        made.menu = menu(for: status)
        item = made
        MadeUpState.normal.begin(on: .shared, status: status)
        Run.note("open")
    }

    func menu(for status: StatusModel) -> NSMenu {
        self.status = status
        let menu = NSMenu()
        for group in MadeUpState.groups {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            for state in group {
                let line = NSMenuItem(title: state.title, action: #selector(choose(_:)), keyEquivalent: "")
                line.target = self
                line.representedObject = state
                line.state = state.title == MadeUpState.normal.title ? .on : .off
                menu.addItem(line)
            }
        }
        return menu
    }

    @objc private func choose(_ line: NSMenuItem) {
        guard let status, let state = line.representedObject as? MadeUpState else { return }
        line.menu?.items.forEach { $0.state = $0 === line ? .on : .off }
        state.begin(on: .shared, status: status)
        guard !state.showsInSettings.isEmpty else { return }
        // After this menu has closed.
        DispatchQueue.main.async {
            UserDefaults.standard.set(SettingsPane.backups.rawValue, forKey: SettingsPane.key)
            status.settings.selected = "home"
            NSMenu.ofTheIcon?.click("Settings…")
        }
    }

    /// The app's icon with a band across it, for the Dock. Not the Dock's badge: that is for a count of what is unread.
    static func markedIcon() -> NSImage {
        let icon = NSApp.applicationIconImage ?? NSImage(), size = NSSize(width: 512, height: 512)
        return NSImage(size: size, flipped: false) { all in
            icon.draw(in: all)
            NSGraphicsContext.current?.cgContext.translateBy(x: 256, y: 256)
            NSGraphicsContext.current?.cgContext.rotate(by: .pi / 8)
            NSColor.systemOrange.setFill()
            NSRect(x: -215, y: -60, width: 430, height: 120).fill()
            let text = NSAttributedString(string: "TEST", attributes: [.font: NSFont.systemFont(ofSize: 96, weight: .heavy), .foregroundColor: NSColor.black])
            text.draw(at: NSPoint(x: -text.size().width / 2, y: -text.size().height / 2))
            return true
        }
    }
}

extension NSMenu {
    /// The menu under the app's own icon, as it would open now. The menu of states is one in the menu bar too.
    static var ofTheIcon: NSMenu? {
        NSApp.windows.lazy.filter { $0.responds(to: NSSelectorFromString("statusItem")) }.compactMap { ($0.value(forKey: "statusItem") as? NSStatusItem)?.menu }.first { menu in
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.contains { $0.title == "Quit ResticBar" }
        }
    }

    /// Does what a click on the item of that title does. False when there is none, or it can't be clicked.
    @discardableResult func click(_ title: String) -> Bool {
        update()
        guard let at = items.firstIndex(where: { $0.title == title && $0.isEnabled }) else { return false }
        performActionForItem(at: at)
        return true
    }

    /// Every line that can be read in it, those of its submenus too.
    var allLines: [String] { items.filter { !$0.isHidden }.flatMap { [$0.title + ($0.isEnabled ? "" : " (grey)")] + ($0.submenu?.allLines ?? []) } }
}
