import AppKit
import SwiftUI
@testable import ResticBarCore

/// The copy tries itself, without showing anything on a screen: `scripts/test-copy.sh try` starts each part as a process of
/// its own, over a made-up home of its own. "ok" and "!!" are in the run's notes, and the exit code says whether all was right.
@MainActor
final class Trial {
    nonisolated static let shared = MainActor.assumeIsolated { Trial() }

    private(set) var status: StatusModel!
    var mac: MadeUpMac { .shared }
    private var checks = 0, wrong = 0
    /// The icon's menu in "Normal", right before the state that is on.
    private var usual: [String] = []

    /// No part takes longer than this, whatever hangs.
    private nonisolated static let patience: TimeInterval = 150

    nonisolated func start(_ part: String, with model: StatusModel) {
        MainActor.assumeIsolated {
            guard status == nil else { return }
            status = model
            guard OffScreen.begin() else {
                Run.note("!! its windows can't be kept off the screen")
                exit(1)
            }
            let end = Timer(timeInterval: Trial.patience, repeats: false) { _ in
                Run.note("!! not done after \(Int(Trial.patience)) seconds")
                exit(1)
            }
            RunLoop.main.add(end, forMode: .common)
            Task { await self.go(part) }
        }
    }

    private func go(_ part: String) async {
        await until(20, "the first read") { self.status.hasRead }
        MadeUpState.normal.begin(on: mac, status: status)
        await until(20, "Normal at the start") { MadeUpState.normal.shows(self.status.menu) }
        switch part {
        case "states": await states()
        case "backups": await backups()
        case "restores": await restores()
        case "settings": await settings()
        case "settings-window": await settingsWindow()
        case "other-windows": await otherWindows()
        case "alerts": await alerts()
        case "alert-clicks": await alertClicks()
        case "files-window": await filesWindow()
        case "pictures-backups": await picturesOfBackups()
        case "pictures-others": await picturesOfTheOthers()
        default: check(false, "there is no part “\(part)”")
        }
        check(OffScreen.seen.isEmpty, "nothing of it was on a screen\(OffScreen.seen.isEmpty ? "" : ": \(OffScreen.seen)")")
        // The stand-ins note what they can't do with the same sign.
        let notes = (try? String(contentsOfFile: Run.path("notes.txt"), encoding: .utf8)) ?? ""
        wrong = max(wrong, notes.components(separatedBy: "\n").filter { $0.hasPrefix("!!") }.count)
        Run.note("== \(checks) checks, \(wrong) wrong")
        // Not `terminate`: the restore that a part may have left would ask its question.
        exit(wrong == 0 ? 0 : 1)
    }

    // MARK: - its tools

    func check(_ right: Bool, _ what: String) {
        checks += 1
        if !right { wrong += 1 }
        Run.note((right ? "ok  " : "!!  ") + what)
    }

    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// Waits for it, and counts as wrong if it never comes.
    @discardableResult func until(_ most: Double, _ what: String, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(most)
        while !done() {
            if Date() > end {
                check(false, "never came: \(what)")
                return false
            }
            await pause(0.05)
        }
        return true
    }

    /// By way of "Normal", so that what shows can't be left from the state before.
    func begin(_ state: MadeUpState) async {
        if state.title != MadeUpState.normal.title {
            MadeUpState.normal.begin(on: mac, status: status)
            await until(12, "Normal before \(state.title)") { MadeUpState.normal.shows(self.status.menu) }
            usual = iconMenu?.allLines ?? []
        }
        state.begin(on: mac, status: status)
        let came = await until(12, state.title) { state.shows(self.status.menu) }
        if came { check(true, "\(state.title): \(says(status.menu))") } else { Run.note("    it says \(says(status.menu))") }
    }

    /// By a click in the menu, once it can be clicked: not while a backup before it is still finishing.
    private func backUpNow() async {
        await until(20, "“Back Up Now” in the menu") { self.status.menu.action == .backUpNow(enabled: true) }
        choose("Back Up Now", in: iconMenu)
    }

    /// A window that has just opened gets the keyboard, as far as it knows.
    func giveTheKeyboard(to window: NSWindow?) {
        OffScreen.front = window
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    /// Settings reads nothing before it has heard that it opened. On a busy Mac it is on the way for a while and not listening yet.
    func untilSettingsIsOpen() async {
        await until(15, "Settings, open") {
            guard let window = self.settingsScene else { return false }
            self.giveTheKeyboard(to: window)
            return self.status.settings.hasAskedForValues
        }
    }

    func state(_ title: String) -> MadeUpState { MadeUpState.all.first { $0.title == title }! }

    private func says(_ menu: MenuState) -> String {
        var said: [String?] = [menu.icon.rawValue] + menu.problems.map { "⚠ \($0.text) (\(opens($0.click)))" }
        said += [wrongSettings, menu.headline] + menu.setLines.map(\.text)
        said += [menu.restoreLine?.title] + menu.notes + menu.applesOwnLines.map(\.text)
        said += menu.failedPings.sorted { $0.key < $1.key }.map(\.value)
        return said.compactMap { $0 }.joined(separator: " | ")
    }

    private func opens(_ click: MenuState.Click) -> String {
        switch click {
        case .alert(let alert): return "\(alert.title) \(alert.text) [\(alert.step?.title ?? "OK")]"
        case .files(let set): return "the files of \(set), \(mac.store.read(AlertsState.self, from: mac.store.alertsFile)?.sets[set]?.result.unreadable.count ?? 0)"
        case .settings(let place): return "Settings at \(place)"
        case .systemSettings(let page): return "System Settings at \(page)"
        case .backups: return "the window Backups"
        }
    }

    /// What the settings window says in the place of its panes.
    private var wrongSettings: String? {
        guard case .wrong(let wrong) = SettingsEditor(locations: mac.locations).state() else { return nil }
        return ([wrong.title] + wrong.rows + [wrong.advice ?? ""]).joined(separator: " / ")
    }

    func hasEnded(_ set: String, since: Date) -> Bool { last(set).map { $0.started > since.addingTimeInterval(-1) } ?? false }
    func last(_ set: String = "home") -> LastResult? { mac.store.read(LastResult.self, from: mac.store.lastFile(set: set)) }

    // MARK: - the parts

    private func states() async {
        var said: [String: String] = [:]
        for state in MadeUpState.all {
            await begin(state)
            // What a person can see, not only what the app knows.
            if state.title != MadeUpState.normal.title, state.showsInSettings.isEmpty {
                let lines = iconMenu?.allLines ?? []
                check(lines != usual, "\(state.title) can be seen in the menu: \(lines.filter { !usual.contains($0) })")
            }
            // What a window lists can be shown in Finder, and has a size when it is excluded.
            if let named = last().map({ $0.unreadable.items + $0.applesOwn.items }), !named.isEmpty {
                let gone = named.map(\.item).filter { !FileManager.default.fileExists(atPath: $0) }
                check(gone.isEmpty, "\(state.title): the \(named.count) files that it names are there\(gone.isEmpty ? "" : ", but for \(gone.count), such as \(gone[0])")")
            }
            // Two states that look alike: one of them doesn't do its work.
            let menu = says(status.menu)
            if let other = said[menu] { check(false, "\(state.title) looks like \(other)") }
            said[menu] = state.title
            // The state isn't only painted on: a backup that is started in it ends so.
            guard let outcome = state.backupEnds else { continue }
            await backUpNow()
            let clicked = Date()
            await until(20, "the end of a backup") { self.hasEnded("home", since: clicked) && self.status.menu.icon != .backingUp }
            check(last()?.outcome == outcome, "\(state.title): a backup ends with \(last()?.outcome.rawValue ?? "nothing")")
        }
        await begin(.normal)

        // The menu that a person has for them.
        let menu = StatesMenu.shared.menu(for: status), locked = menu.indexOfItem(withTitle: "Repository Locked")
        check(menu.items.filter { !$0.isSeparatorItem }.count == MadeUpState.all.count && menu.item(at: 0)?.state == .on, "the menu has \(MadeUpState.all.count) states, and Normal is on")
        menu.performActionForItem(at: locked)
        await until(12, "the state that was clicked") { self.state("Repository Locked").shows(self.status.menu) }
        check(menu.items.filter { $0.state == .on }.map(\.title) == ["Repository Locked"], "a click puts the checkmark there")
        for state in MadeUpState.all where !state.showsInSettings.isEmpty {
            menu.performActionForItem(at: menu.indexOfItem(withTitle: state.title))
            await untilSettingsIsOpen()
            await until(12, "the state \(state.title)") { state.shows(self.status.menu) }
            func areRead(_ words: [String]) -> Bool { state.showsInSettings.allSatisfy { OffScreen.finds($0, in: words) } }
            var words: [String] = []
            await until(10, "the words of \(state.title) in Settings") {
                words = self.settingsScene.map { OffScreen.words(in: $0) } ?? []
                return areRead(words)
            }
            check(areRead(words), "\(state.title) can be seen in Settings: \(words)")
            OffScreen.front = settingsScene
            await picture("settings-" + state.title.lowercased().replacingOccurrences(of: " ", with: "-"))
            settingsScene?.performClose(nil)
        }
    }

    private func backups() async {
        let before = mac.store.read(RepositoryState.self, from: mac.store.repositoryFile)?.sets["home"]?.snapshotId
        await backUpNow()
        let clicked = Date()
        await until(10, "a backup's start") { self.status.menu.icon == .backingUp && self.status.menu.action == .cancel }
        var lines: Set<String> = []
        await until(60, "the backup's end") {
            if let line = self.status.menu.headline { lines.insert(line) }
            return self.hasEnded("home", since: clicked) && self.hasEnded("containers", since: clicked) && self.status.menu.icon == .idle && self.status.menu.headline == nil
        }
        check(last()?.outcome == .ok && last("containers")?.outcome == .ok, "both backups ended well: \(lines.count) first lines, such as \(lines.sorted().prefix(3))")
        check(mac.store.read(RepositoryState.self, from: mac.store.repositoryFile)?.sets["home"]?.snapshotId != before, "the repository lists a newer one")

        await backUpNow()
        await until(10, "the second backup's start") { self.status.menu.headline?.contains("%") == true }
        status.cancelBackup()
        await until(30, "the cancelled backup's end") { self.status.menu.icon == .idle && self.status.menu.headline == nil }
        check(last()?.outcome == .cancelled, "Cancel Backup: it ends with \(last()?.outcome.rawValue ?? "nothing")")
        check(status.menu.problems.isEmpty, "a cancelled backup is no problem")

        status.startPause(days: 3)
        await until(10, "the pause") { self.status.menu.icon == .paused && self.status.menu.pauseRow == .end }
        check(status.menu.action == nil, "a pause: \(status.menu.headline ?? "no first line"), and nothing can be started")
        status.endPause()
        await until(10, "the backups after the pause") { self.status.menu.icon == .backingUp }
        status.cancelBackup()
        await until(30, "their end") { self.status.menu.icon == .idle && self.status.menu.headline == nil }
        check(status.menu.pauseRow == .offer([1, 3, 7]), "the pause is over")
    }

    private func restores() async {
        await openBackups()
        let model = status.backups, home = mac.home
        func same(_ file: String, in place: String) -> Bool {
            FileManager.default.contentsEqual(atPath: home + "/" + file, andPath: place + "/" + (file as NSString).lastPathComponent)
        }
        func restore(_ path: String) async {
            model.go(to: (path as NSString).deletingLastPathComponent)
            await idle()
            model.select([path])
            model.offerRestore()
            await until(20, "the sheet's count") { model.canRestore }
            model.restore()
        }

        await restore(home + "/Documents/budget.xlsx")
        await until(30, "the restore's end") { model.activity?.isRunning == false }
        check(same("Documents/budget.xlsx", in: model.activity?.place ?? ""), "a restored file is the original: \(model.screen(now: Date()).line)")
        check(model.unfinished == nil, "it left no record")
        model.act(.dismiss)
        await until(5, "Dismiss") { model.screen(now: Date()).title == nil }

        await restore(home + "/Movies/holiday.mov")
        await untilTheFilmIsBeingWritten()
        let place = model.activity?.place ?? ""
        model.stopTheRestore()
        await until(20, "the unfinished restore") { model.unfinished != nil && !model.isRestoring }
        await until(10, "the menu's line") { self.status.menu.restoreLine == .unfinished }
        check(!model.flow.canStartRestore(blocked: model.screen(now: Date()).blocksRestore != nil), "no other restore can start")
        model.act(.finish)
        await until(60, "the resumed restore's end") { model.unfinished == nil && !model.isRestoring }
        check(same("Movies/holiday.mov", in: place), "a resumed restore is the original: \(model.screen(now: Date()).line)")
        model.act(.dismiss)
        await until(5, "Dismiss") { model.screen(now: Date()).title == nil }

        await begin(state("Unfinished Restore"))
        await until(10, "its record in the window") { model.unfinished != nil }
        model.dismissTheRestore()
        await until(10, "the menu without the line") { self.status.menu.restoreLine == nil }
        check(FileManager.default.fileExists(atPath: home + "/Restored/stopped"), "a dismissed restore's folder stays")
    }

    /// Stopped before that, nothing is there that could be finished.
    func untilTheFilmIsBeingWritten() async {
        let model = status.backups
        await until(30, "a file being written") {
            model.activity?.cancelAsksFirst == true && FileManager.default.fileExists(atPath: (model.activity?.place ?? "") + "/holiday.mov")
        }
    }

    private func settings() async {
        refusals()
        let settings = status.settings
        settings.opened()
        await until(10, "the settings") { settings.values != nil && settings.repository != nil }
        func change(_ change: SettingsChange, at item: SettingsValues.Item) async -> String? {
            await withCheckedContinuation { done in settings.change(change, at: item) { done.resume(returning: $0) } }
        }
        func sets() -> [SavedSettings.BackupSet] { settings.values?.settings.sets ?? [] }

        check(await change(.title(set: "home", title: "My Home"), at: .title("home")) == nil && sets().first?.title == "My Home", "a new name is saved")
        await until(10, "the new name in the menu") { self.status.menu.setLines.first?.title == "My Home" }
        check(await change(.pauseChoices([2, 14]), at: .pauseChoices) == nil, "other durations of a pause are saved")
        await until(10, "the new durations in the menu") { self.status.menu.pauseRow == .offer([2, 14]) }
        let daily = [SavedSettings.ScheduleEntry(minute: 15, hour: 9)]
        check(await change(.schedule(set: "home", entries: daily), at: .schedule("home")) == nil && sets().first?.schedule == daily, "another schedule is saved")
        check(await change(.add(title: "Pictures", folders: [mac.home + "/Pictures"], entries: daily), at: .schedule("home")) == nil, "a backup is added")
        await until(10, "its line in the menu") { self.status.menu.setLines.map(\.title) == ["My Home", "Containers", "Pictures"] }
        check(await change(.remove(set: "pictures"), at: .removed("pictures")) == nil && sets().map(\.name) == ["home", "containers"], "and removed")

        let before = sets()
        let real = await change(.folders(set: "home", folders: [NSHomeDirectory() + "/Documents"]), at: .schedule("home"))
        check(real?.contains(mac.home) == true && sets() == before, "a folder of the real home isn't taken: \(real ?? "it was")")

        func save(_ what: String, _ change: (inout RepositoryDraft) -> Void) async {
            settings.revertTheRepository()
            await until(5, "the repository's fields") { settings.repository != nil }
            if var draft = settings.repository { change(&draft); settings.repository = draft }
            settings.saveTheRepository()
            await until(30, what) { !settings.isTryingTheRepository }
            await pause(0.2)
        }
        await save("the try of another password") { $0.password = "another password" }
        check(settings.repositoryProblem != nil, "a wrong password isn't saved: \(settings.repositoryProblem ?? "it was")")
        await save("the try of another name") { $0.host = "another-mac" }
        check(settings.repositoryIsEmpty, "a name without backups is said")
        for address in ["rest:https://backup.example.com/alex/", "sftp:backup.example.com:/backups", NSHomeDirectory() + "/backups"] {
            await save("the refusal of \(address)") { $0.address = RepositoryAddress(address) }
            check(settings.repositoryProblem?.contains(Run.folder) == true, "another address isn't tried: \(settings.repositoryProblem ?? "it was")")
        }
        check(mac.keychain.values[.repository] == Run.path("repo"), "the saved address is the made-up one")
        settings.closed()
    }

    private func refusals() {
        let copy = Bundle.main.bundleIdentifier, home = Run.path("home"), repo = Run.path("repo")
        check(Refusal.why(identifier: copy, home: home, repository: repo) == nil, "it starts with its own")
        check(Refusal.why(identifier: Locations.bundleIdentifier, home: home, repository: repo) != nil, "not under the installed app's identifier")
        check(Refusal.why(identifier: nil, home: home, repository: repo) != nil, "nor without one")
        check(Refusal.why(identifier: copy, home: NSHomeDirectory(), repository: repo) != nil, "not with the real home folder")
        check(Refusal.why(identifier: copy, home: home + "/../../../../..", repository: repo) != nil, "nor with a way out of its own")
        // A link that leads out counts as what it leads to.
        let link = Run.path("a link")
        unlink(link)
        symlink(NSHomeDirectory(), link)
        check(Refusal.why(identifier: copy, home: link, repository: repo) != nil, "nor through a link")
        unlink(link)
        for address in ["rest:https://backup.example.com/", "/Volumes/Backups", "backups", ""] {
            check(Refusal.why(identifier: copy, home: home, repository: address) != nil, "not with the repository “\(address)”")
        }
        check(Locations.bundleIdentifier != copy && mac.locations.home.path == home && type(of: mac.locations.preferences) == MadeUpPreferences.self, "its settings are made up")
    }
}
