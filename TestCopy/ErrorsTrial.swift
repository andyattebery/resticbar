import AppKit
import SwiftUI
@testable import ResticBarCore

/// What each problem opens, by the clicks that a person makes: macOS's real alerts, and the window with the files that couldn't be read.
extension Trial {
    // MARK: - its tools

    /// The alert that is open, from its own views.
    private struct OpenAlert {
        let window: NSWindow
        let fields: [NSTextField]
        let buttons: [NSButton]
        var texts: [String] { fields.map(\.stringValue) }
        var titles: [String] { buttons.map(\.title) }
        /// The one that Return clicks.
        var first: String? { buttons.first { $0.keyEquivalent == "\r" }?.title }
    }

    private var openAlert: OpenAlert? {
        guard let window = NSApp.modalWindow, window.isVisible, let content = window.contentView else { return nil }
        let views = all(content)
        return OpenAlert(window: window, fields: views.compactMap { $0 as? NSTextField }.filter { !$0.stringValue.isEmpty }, buttons: views.compactMap { $0 as? NSButton }.filter { !$0.isHidden && !$0.title.isEmpty })
    }

    private func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    /// The alert with this title, once it is there and drawn.
    private func untilAlert(_ title: String) async -> OpenAlert? {
        guard await until(10, "the alert “\(title)”", { self.openAlert?.texts.contains(title) == true }), let alert = openAlert else { return nil }
        OffScreen.front = alert.window
        // As macOS says it to the window of the app in front. Only then the first button answers Return.
        alert.window.becomeKey()
        await pause(0.3)
        return openAlert
    }

    private func untilNoAlert() async {
        await until(10, "the end of the alert") { NSApp.modalWindow == nil }
        OffScreen.front = nil
        await pause(0.3)
    }

    /// A key, as the keyboard sends it to the window in front.
    private func press(_ key: String, in window: NSWindow) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                           characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "\r" ? 36 : 53) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// What can be read in the window, once these texts are among it, or after a while without them.
    private func read(_ window: NSWindow?, until texts: [String]) async -> [String] {
        var words: [String] = []
        let end = Date().addingTimeInterval(8)
        while let window {
            words = OffScreen.words(in: window)
            if texts.allSatisfy({ OffScreen.finds($0, in: words) }) || Date() > end { break }
            await pause(0.3)
        }
        return words
    }

    /// Where this can be read in the window.
    private func clickWithTheMouse(on text: String, in window: NSWindow?) {
        guard let window, let place = OffScreen.place(of: text, in: window) else { return check(false, "no “\(text)” to click: \(window.map { OffScreen.words(in: $0) } ?? [])") }
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// As a click on a notification comes: through the main dispatch queue.
    private func clickNotification(of set: String? = "home", overdue: Bool = false, problem: String? = nil) {
        DispatchQueue.main.async { Notifier.made?.onClick?(Notifier.Click(identifier: "made-up", set: set, overdue: overdue, problem: problem)) }
    }

    /// How often since then the app that somebody was in would have come back to the front. Without that, what is typed goes nowhere.
    private func returns(since before: Int) -> Int { notes.dropFirst(before).filter { $0 == "the app before would come back to the front" }.count }

    private var notes: [String] { ((try? String(contentsOfFile: Run.path("notes.txt"), encoding: .utf8)) ?? "").components(separatedBy: "\n").filter { !$0.isEmpty } }
    private func line(_ id: String) -> String { (status.menu.problems.first { $0.id == id }?.text ?? "no line \(id)") + "…" }

    /// SwiftUI draws the icon's menu a moment after the app knows what is in it, and later on a busy Mac.
    private func untilTheMenuHas(_ title: String) async {
        await until(5, "“\(title)” in the menu") { self.iconMenu?.items.contains { $0.title == title && $0.isEnabled } == true }
    }
    private func click(line id: String) async {
        await untilTheMenuHas(line(id))
        choose(line(id), in: iconMenu)
    }
    private func openFiles(_ id: String) async -> NSWindow? {
        await untilTheMenuHas(line(id))
        return await open("files") { choose(line(id), in: iconMenu) }
    }

    // MARK: - the alerts

    func alerts() async {
        await whatEachAlertSays()
    }

    func alertClicks() async {
        await whatTheirButtonsDo()
        await aQuestionBeforeTheAlert()
        await whatOpensSettings()
        await theSkippedFiles()
        await anotherClick()
        await nothingStandsStill()
    }

    /// Written out here once more: what the owner approved.
    private func whatEachAlertSays() async {
        let home = "“Home” couldn’t be backed up."
        let cases: [(state: String, line: String, title: String, text: String, buttons: [String])] = [
            ("Repository Locked", "failure-home", home, "The repository is locked.", ["Back Up Now", "Cancel"]),
            ("Repository Unreachable", "failure-home", home, "The repository can’t be reached: connection refused.", ["Back Up Now", "Cancel"]),
            ("Incorrect Repository Password", "failure-home", home, "The repository password is incorrect.", ["Open Settings…", "Cancel"]),
            ("Keychain Locked", "failure-home", home, "The keychain is locked. Unlock it in Keychain Access, or log out and back in.", ["Back Up Now", "Cancel"]),
            ("Password Not in Keychain", "failure-home", home, "The repository password can’t be found in the keychain.", ["Open Settings…", "Cancel"]),
            ("No Full Disk Access", "failure-home", home, "ResticBar needs Full Disk Access.", ["Open System Settings…", "Cancel"]),
            ("Folder Missing", "failure-home", home, "The folder “~/Projects” can’t be found.", ["Open Settings…", "Cancel"]),
            ("Backup Overdue", "overdue-home", "The backup of “Home” is overdue.", "It was due ", ["Back Up Now", "Cancel"]),
            ("Background App Activity Turned Off", "switched-off", "Background App Activity is turned off.", "To run backups, turn on every ResticBar and resticbar-helper item.", ["Open System Settings…", "Cancel"]),
            ("Pause Script Failed", MenuState.pauseScriptID, "The pause script failed.", "curl: (6) Could not resolve host: grafana.example.com", ["Open Settings…", "Cancel"]),
        ]
        for (name, id, title, text, buttons) in cases {
            await begin(state(name))
            let before = notes.count
            await click(line: id)
            guard let alert = await untilAlert(title) else { continue }
            check(alert.texts.contains { text.hasSuffix(" ") ? $0.hasPrefix(text) : $0 == text } && alert.texts.count == 2, "\(name): \(alert.texts)")
            check(Set(alert.titles) == Set(buttons) && alert.first == buttons[0], "its buttons: \(alert.titles), and Return is for \(alert.first ?? "none")")
            check(alert.fields.allSatisfy(\.isSelectable), "its texts can be selected")
            check(!OffScreen.isInTheDock, "it doesn't bring the app into the Dock")
            await picture("alert-" + file(name))
            press("\u{1b}", in: alert.window)
            await untilNoAlert()
            check(!notes.dropFirst(before).contains { $0.contains("would open") || $0.contains("log: Back Up Now") } && settingsScene == nil && returns(since: before) == 1, "Esc only ends it, and the app before comes back: \(returns(since: before))")
        }
        // The longest that can come: restic's words, cut, with a path that has no space in it and lines of their own.
        await begin(.normal)
        mac.failed(.failed, "Fatal: unable to save snapshot: " + String(repeating: "a-folder-with-a-long-name/", count: 9) + "\n" + String(repeating: "and then some more words about it, ", count: 30), code: 1)
        status.refreshAll()
        await until(10, "the failure in the menu") { self.status.menu.problems.count == 1 }
        await click(line: "failure-home")
        if let alert = await untilAlert(home) {
            let text = alert.texts.max { $0.count < $1.count } ?? "", height = alert.window.frame.height
            check(text.count == 601 && text.hasSuffix("…") && height < 700, "the longest text has \(text.count) characters, and the alert is \(Int(alert.window.frame.width)) × \(Int(height)) points")
            await picture("alert-longest")
            press("\u{1b}", in: alert.window)
            await untilNoAlert()
        }
        await begin(.normal)
    }

    private func whatTheirButtonsDo() async {
        // By Return, as on the blue button.
        await begin(state("Repository Locked"))
        await click(line: "failure-home")
        var clicked = Date()
        let first = notes.count
        if let alert = await untilAlert("“Home” couldn’t be backed up.") { press("\r", in: alert.window) }
        await until(20, "the backup that the alert starts") { self.hasEnded("home", since: clicked) && self.status.menu.icon != .backingUp }
        check(last()?.outcome == .locked, "Back Up Now in the alert starts a backup: \(last()?.outcome.rawValue ?? "none")")
        await untilNoAlert()
        check(returns(since: first) == 1, "and the app before comes back to the front: \(returns(since: first))")

        for (name, title, pane) in [("Incorrect Repository Password", "“Home” couldn’t be backed up.", SettingsPane.general), ("Folder Missing", "“Home” couldn’t be backed up.", .backups), ("Pause Script Failed", "The pause script failed.", .general)] {
            await begin(state(name))
            // Another pane was shown last, and another backup.
            UserDefaults.standard.set(SettingsPane.notifications.rawValue, forKey: SettingsPane.key)
            status.settings.selected = "containers"
            await click(line: status.menu.problems.first?.id ?? "")
            guard let alert = await untilAlert(title) else { continue }
            let before = notes.count
            alert.buttons.first { $0.title == "Open Settings…" }?.performClick(nil)
            await untilSettingsIsOpen()
            await until(5, "the pane of \(name)") { self.settingsScene?.title == (pane == .general ? "General" : "Backups") }
            check(settingsScene?.title == (pane == .general ? "General" : "Backups") && (pane == .general || status.settings.selected == "home"), "\(name): Settings opens at \(settingsScene?.title ?? "nothing"), \(status.settings.selected ?? "no backup")")
            check(OffScreen.isInTheDock && returns(since: before) == 0, "with the app in the Dock, and it stays in front")
            settingsScene?.performClose(nil)
            await until(10, "the end of Settings") { self.settingsScene == nil }
            await untilNoAlert()
        }
        for (name, title, page) in [("No Full Disk Access", "“Home” couldn’t be backed up.", "Privacy_AllFiles"), ("Background App Activity Turned Off", "Background App Activity is turned off.", "its list of background activity")] {
            await begin(state(name))
            await click(line: status.menu.problems.first?.id ?? "")
            let before = notes.count
            guard let alert = await untilAlert(title) else { continue }
            press("\r", in: alert.window)
            await until(10, "System Settings for \(name)") { self.notes.dropFirst(before).contains { $0.contains(page) } }
            await untilNoAlert()
            check(returns(since: before) == 0, "\(name): System Settings opens at \(page), and no other app comes to the front")
        }
        await begin(state("Notifications Turned Off"))
        let before = notes.count
        await untilTheMenuHas("Turn On Notifications…")
        choose("Turn On Notifications…", in: iconMenu)
        await until(10, "System Settings for notifications") { self.notes.dropFirst(before).contains { $0.contains("Notifications-Settings") } }
        check(NSApp.modalWindow == nil, "Turn On Notifications… opens System Settings without an alert")

        // Where nothing can be started there is "OK" alone: during a backup, and during a pause.
        for (when, start, end) in [("a backup", { self.status.backUpNow() }, { self.status.cancelBackup() }), ("a pause", { self.status.startPause(days: 3) }, { self.status.endPause() })] as [(String, () -> Void, () -> Void)] {
            await begin(state("Folder Missing"))
            mac.failed(.failed, "Fatal: it broke\nin two lines", code: 1)
            status.refreshAll()
            start()
            await until(20, when) { self.status.menu.action != .backUpNow(enabled: true) }
            clicked = Date()
            await click(line: "failure-home")
            guard let alert = await untilAlert("“Home” couldn’t be backed up.") else { continue }
            check(alert.titles == ["OK"] && alert.first == "OK" && alert.texts.contains("Fatal: it broke\nin two lines"), "during \(when): \(alert.titles), \(alert.texts)")
            await picture("alert-during-\(file(when))")
            press("\r", in: alert.window)
            await untilNoAlert()
            end()
            if when == "a pause" {
                await until(20, "the backups after the pause") { self.status.menu.icon == .backingUp }
                status.cancelBackup()
            }
            await until(30, "the end of \(when)") { self.status.menu.icon != .backingUp && self.status.menu.headline == nil }
        }
        await begin(.normal)
    }

    /// The question before a quit can come up in the same moment as a click, before the click's alert. Nothing opens over it.
    private func aQuestionBeforeTheAlert() async {
        let question = NSAlert()
        question.messageText = "A question"
        var seen: [String] = []
        // This step stands still while the question is open. So a timer looks what is in front, and ends it.
        let look = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { seen += self.openAlert?.texts.prefix(1) ?? [] }
            NSApp.abortModal()
        }
        RunLoop.main.add(look, forMode: .common)
        ProblemAlert.show(MenuState.Alert(title: "An alert", text: "after the click", step: nil)) { _ in }
        question.runModal()
        await pause(1.2)
        look.invalidate()
        check(seen == ["A question"], "no alert opens over a question: \(seen)")
    }

    /// Without an alert before it.
    private func whatOpensSettings() async {
        for name in ["Not Scheduled", "Settings Error", "No Settings", "restic Missing"] {
            await begin(state(name))
            UserDefaults.standard.set(SettingsPane.general.rawValue, forKey: SettingsPane.key)
            status.settings.selected = "containers"
            await click(line: status.menu.problems.first?.id ?? "")
            await untilSettingsIsOpen()
            var expected = ["Try Again"]
            if case .wrong(let wrong) = SettingsEditor(locations: mac.locations).state() { expected = [wrong.title] + wrong.rows.prefix(1) }
            let words = await read(settingsScene, until: expected)
            if case .wrong(let wrong) = SettingsEditor(locations: mac.locations).state() {
                check(NSApp.modalWindow == nil && OffScreen.finds(wrong.title, in: words), "\(name): Settings says what is wrong: \(words)")
            } else {
                check(NSApp.modalWindow == nil && settingsScene?.title == "Backups" && status.settings.selected == "home" && OffScreen.finds("Try Again", in: words), "\(name): Settings opens at Home: \(words)")
            }
            await picture("settings-at-" + file(name))
            settingsScene?.performClose(nil)
            await until(10, "the end of Settings") { self.settingsScene == nil }
        }
        await begin(.normal)
    }

    /// The sheet with them, by a click with the mouse on "Details…" in Settings.
    private func theSkippedFiles() async {
        await begin(state("Protected macOS Files Skipped"))
        UserDefaults.standard.set(SettingsPane.backups.rawValue, forKey: SettingsPane.key)
        status.settings.selected = "home"
        choose("Settings…", in: iconMenu)
        await untilSettingsIsOpen()
        _ = await read(settingsScene, until: ["Details"])
        clickWithTheMouse(on: "Details", in: settingsScene)
        guard let settings = settingsScene, let sheet = await untilSheet(of: settings) else { return }
        let list = table(in: sheet), words = await read(sheet, until: ["state.db"])
        check(rows(list) == [["keys", "~/Library/Group Containers/group.com.apple.example", "Only for the app that created it"], ["state.db", "~/Library/com.apple.example", "Unavailable while the Mac is locked"]], "the sheet's rows: \(rows(list))")
        check(OffScreen.finds(status.menu.applesOwnLines.first?.title ?? "no title", in: words), "its title: \(words.prefix(3))")
        fits(list, "the sheet's columns")
        check(rightClick(list, row: 0)?.allLines == ["Show in Finder", " (grey)", "Copy"], "nothing of it can be excluded: \(rightClick(list, row: 0)?.allLines ?? [])")
        await picture("settings-skipped-sheet")
        // A run without such files ends meanwhile: the sheet keeps what it shows.
        mac.beNormal()
        status.refreshAll()
        await until(10, "the end of the line about them") { self.status.menu.applesOwnLines.isEmpty }
        await pause(0.3)
        check(rows(list).count == 2 && settings.attachedSheet === sheet, "it stays while it is open")
        press("\u{1b}", in: sheet)
        await until(10, "the sheet's end") { settings.attachedSheet == nil }
        settings.performClose(nil)
        await until(10, "the end of Settings") { self.settingsScene == nil }
        await begin(.normal)
    }

    /// One at a time: a click on a notification takes the place of the alert that is open.
    private func anotherClick() async {
        await begin(state("Repository Locked"))
        mac.pauseEndedWithoutTheScript()
        status.refreshAll()
        await until(10, "two problems") { self.status.menu.problems.count == 2 }
        await click(line: "failure-home")
        let first = await untilAlert("“Home” couldn’t be backed up.")
        check(iconMenu?.items.contains { $0.isEnabled && $0.submenu == nil } == false, "macOS keeps the menu grey meanwhile: \(iconMenu?.allLines ?? [])")
        // SwiftUI doesn't grey what is in a submenu. Nothing comes of it all the same: no window behind the alert.
        iconMenu?.items.first { $0.title == "Pause For" }?.submenu?.click("Other…")
        await pause(0.5)
        check(openAlert?.window === first?.window && !NSApp.windows.contains { $0.identifier?.rawValue == "pause" && $0.isVisible }, "and lets nothing in a submenu be chosen")
        clickNotification(of: nil, problem: MenuState.pauseScriptID)
        let second = await untilAlert("The pause script failed.")
        check(first?.window.isVisible == false && second?.window.isVisible == true, "a click on a notification takes the alert's place")
        // Two at once: the last one counts.
        clickNotification(of: nil, problem: MenuState.pauseScriptID)
        clickNotification()
        await pause(0.5)
        check(openAlert?.texts.contains("“Home” couldn’t be backed up.") == true, "of two clicks the last one counts: \(openAlert?.texts ?? [])")
        // A window instead of another alert: the files of a later backup.
        mac.failed(.unreadable, unreadable: ["Documents/budget.xlsx"], code: 3)
        await until(10, "the files in the menu") { self.status.menu.problems.first?.click == .files(set: "home") }
        check(openAlert != nil, "the alert stays when its problem is another one by now")
        let window = await open("files") { clickNotification() }
        check(NSApp.modalWindow == nil && window != nil, "a window takes its place too")
        await close(window)

        // It is over by now: the newest backup shows that.
        await begin(.normal)
        for (what, overdue, problem) in [("a failure", false, nil), ("an overdue backup", true, nil), ("the pause script", false, MenuState.pauseScriptID)] as [(String, Bool, String?)] {
            let window = await open("backups") { clickNotification(of: problem == nil ? "home" : nil, overdue: overdue, problem: problem) }
            check(window != nil && NSApp.modalWindow == nil, "a notification about \(what) that is over opens Backups")
            await close(window)
        }
        // One about a click that did nothing opens nothing.
        clickNotification(of: nil)
        await pause(0.5)
        check(NSApp.modalWindow == nil && !NSApp.windows.contains { $0.identifier?.rawValue == "backups" && $0.isVisible }, "one about a click that did nothing opens nothing")
    }

    /// A restore's lines, the menu and what is read come through the main queue. None of it may wait for an answer.
    private func nothingStandsStill() async {
        let model = status.backups, film = mac.home + "/Movies/holiday.mov"
        await openBackups()
        model.go(to: mac.home + "/Movies")
        await idle()
        model.select([film])
        model.offerRestore()
        await until(20, "the sheet's count") { model.canRestore }
        model.restore()
        await untilTheFilmIsBeingWritten()

        mac.failed(.locked, code: 11)
        status.refreshAll()
        await until(10, "the failure's line") { self.status.menu.problems.count == 1 }
        clickNotification()
        let alert = await untilAlert("“Home” couldn’t be backed up.")
        let share = model.activity?.share ?? 0
        var onTheQueue = false
        DispatchQueue.main.async { onTheQueue = true }
        await until(20, "more of the restore while the alert is open") { (model.activity?.share ?? 0) > share || model.activity?.isRunning == false }
        check(openAlert != nil && onTheQueue && (model.activity?.share ?? 1) > share, "a restore goes on while an alert is open: from \(TimeText.percent(share))% to \(TimeText.percent(model.activity?.share ?? 1))%")
        mac.failed(.wrongPassword, code: 12)
        await until(10, "the menu while the alert is open") { self.status.menu.problems.first?.text == "Home: incorrect repository password" }
        check(openAlert != nil, "and the menu follows the files")

        // It holds up no quit, which cancels it. Here the quit comes to a running restore's question, and that doesn't give its place away.
        check(model.isRestoring, "the restore still runs")
        RunLoop.main.perform(inModes: [.common]) {
            // The event that macOS sends, at a restart too. An alert that holds that up refuses it.
            _ = try? NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication), targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                .sendEvent(options: .waitForReply, timeout: 60)
        }
        let question = await untilAlert("Quit and stop the restore?")
        clickNotification()
        await pause(0.7)
        check(question != nil && openAlert?.window === question?.window && question?.window.isVisible == true, "a click on a notification leaves the question before a quit alone")
        if let question { press("\u{1b}", in: question.window) }
        await untilNoAlert()
        check(alert?.window.isVisible == false && last()?.outcome != .ok, "nothing is left of either, and no backup was started")
        model.stopTheRestore()
        await until(30, "the stopped restore") { !model.isRestoring }
        model.dismissTheRestore()
        await begin(.normal)
    }

    // MARK: - the window with the files

    private func table(in window: NSWindow?) -> CopyingOutlineView? { window?.contentView.flatMap { all($0).compactMap { $0 as? CopyingOutlineView }.first } }

    /// A click with the mouse on a heading. It goes to the headings themselves: in an app that isn't in front AppKit takes a first click for
    /// the one that brings the window there.
    private func click(_ heading: String, above table: CopyingOutlineView?) {
        guard let table, let window = table.window, let header = table.headerView, let column = table.tableColumns.firstIndex(where: { $0.title == heading }) else { return check(false, "no heading “\(heading)”") }
        let rect = header.headerRect(ofColumn: column), place = header.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        header.mouseDown(with: down)
    }

    /// The texts of a table's rows, as they are drawn.
    private func rows(_ table: CopyingOutlineView?) -> [[String]] {
        guard let table else { return [] }
        return (0..<table.numberOfRows).map { row in
            (0..<table.numberOfColumns).map { (table.view(atColumn: $0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue ?? "" }
        }
    }

    /// No scroll bar below it, also where there is one at the side.
    private func fits(_ table: CopyingOutlineView?, _ what: String) {
        guard let table, let scroll = table.enclosingScrollView else { return check(false, "no table for \(what)") }
        let needed = Int(table.frame.width), room = Int(scroll.contentView.bounds.width), bar = scroll.hasVerticalScroller && scroll.verticalScroller?.isHidden == false ? 0 : Int(NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
        let give = Int(table.tableColumns[0].width - table.tableColumns[0].minWidth)
        check(needed <= room && bar <= give, "\(what) fit: \(needed) of \(room) points, \(table.tableColumns.map { Int($0.width) }), and \(give) to give for a scroll bar of \(bar)")
    }

    /// The menu "File", as it would open now: SwiftUI fills it when macOS asks.
    private var fileMenu: NSMenu? {
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "File" })?.submenu else { return nil }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu
    }
    private var excludeMenu: NSMenu? { fileMenu?.items.first { $0.title == "Exclude" }?.submenu }
    /// What the File menu has for this window.
    private var commands: [String] {
        let menu = fileMenu
        return [menu?.allLines.first { $0.hasPrefix("Show in Finder") } ?? "no “Show in Finder”"] + (menu?.items.first { $0.title == "Exclude" }?.submenu?.allLines ?? ["no “Exclude”"])
    }
    private static let noCommands = ["Show in Finder (grey)", "Selected Files… (grey)"]

    func filesWindow() async {
        await theThreeFiles()
        await aLaterRun()
        await sixHundredFiles()
        await twoBackups()
        await theSelection()
        await wrongSettingsMeanwhile()
    }

    private func theThreeFiles() async {
        await begin(state("3 Unreadable Files"))
        await untilTheMenuHas("Home: 3 files couldn’t be read…")
        let window = await open("files") { choose("Home: 3 files couldn’t be read…", in: iconMenu) }
        check(window?.title == "Home Backup" && window?.subtitle == "3 files couldn’t be read", "the window: “\(window?.title ?? "")”, “\(window?.subtitle ?? "")”, \(Int(window?.frame.width ?? 0)) × \(Int(window?.frame.height ?? 0))")
        check(toolbar(window) == ["Show in Finder", "Exclude"], "its toolbar: \(toolbar(window))")
        check(OffScreen.isInTheDock, "the app is in the Dock with it")
        let list = table(in: window)
        check(list?.tableColumns.map(\.title) == ["Name", "Folder", "Reason"], "its columns: \(list?.tableColumns.map(\.title) ?? [])")
        check(rows(list) == [["budget.xlsx", "~/Documents", "Permission denied"], ["budget.xlsx", "~/Documents/Budget 2025", "Permission denied"], ["plan.md", "~/Projects/notes", "Permission denied"]], "its rows: \(rows(list))")
        let words = await read(window, until: ["without these files", "Failing Since"])
        check(OffScreen.finds("without these files", in: words) && OffScreen.finds("Failing Since", in: words), "above them: \(words.prefix(8))")
        check(commands == Trial.noCommands, "with nothing selected its commands are grey: \(commands)")
        await picture("files-3")

        // By another heading, by the same one again, and back.
        let folders = ["~/Documents", "~/Documents/Budget 2025", "~/Projects/notes"]
        for (heading, by, order) in [("Folder", "folder", folders), ("Folder", "folder", folders.reversed()), ("Name", "name", folders)] {
            click(heading, above: list)
            check(list?.sortDescriptors.first?.key == by && rows(list).map { $0[1] } == order, "a click on \(heading) sorts by it: \(rows(list).map { $0[1] })")
        }

        list?.selectRowIndexes([0, 1], byExtendingSelection: false)
        await until(5, "the commands for two files") { self.commands != Trial.noCommands }
        check(commands == ["Show in Finder (grey)", "2 Selected Files…", "All “.xlsx” Files…"], "for two files of two folders: \(commands)")
        check(list?.copyText() == mac.home + "/Documents/budget.xlsx\n" + mac.home + "/Documents/Budget 2025/budget.xlsx", "Copy has whole paths")
        await picture("files-3-selected")
        list?.selectRowIndexes([0], byExtendingSelection: false)
        await until(5, "the commands for one file") { self.commands.first == "Show in Finder" }
        check(commands == ["Show in Finder", "“budget.xlsx”…", "Folder “Documents”…", "All “.xlsx” Files in “Documents”…"], "for one file: \(commands)")
        // The first one is there. The second one has another name since the backup, and its folder is there.
        let second = mac.home + "/Documents/Budget 2025/budget.xlsx"
        try? FileManager.default.moveItem(atPath: second, toPath: mac.home + "/Documents/Budget 2025/old budget.xlsx")
        for (row, what) in [(0, "the Finder would show [\"budget.xlsx\"]"), (1, "macOS would open Budget 2025")] {
            list?.selectRowIndexes([row], byExtendingSelection: false)
            await pause(0.3)
            let before = notes.count
            fileMenu?.click("Show in Finder")
            check(notes.dropFirst(before).contains(what), "Show in Finder for row \(row + 1): \(notes.dropFirst(before).last { $0.contains("would") } ?? "nothing")")
        }

        // What is left of its folders is a package, such as a photo library: it would open in its own app.
        mac.failed(.unreadable, unreadable: ["Pictures/Album.photoslibrary/database/Photos.sqlite"], code: 3)
        await until(10, "the file in a package") { self.rows(list).count == 1 }
        try? FileManager.default.moveItem(atPath: mac.home + "/Pictures/Album.photoslibrary/database", toPath: mac.home + "/Pictures/database")
        list?.selectRowIndexes([0], byExtendingSelection: false)
        await pause(0.3)
        let known = notes.count
        fileMenu?.click("Show in Finder")
        check(notes.dropFirst(known).contains("the Finder would show [\"Album.photoslibrary\"]"), "a package is shown, and not opened: \(notes.dropFirst(known).last { $0.contains("would") } ?? "nothing")")
        mac.failed(.unreadable, unreadable: ["Documents/budget.xlsx", "Documents/Budget 2025/budget.xlsx", "Projects/notes/plan.md"], code: 3)
        await until(10, "the three files again") { self.rows(list).count == 3 }

        // A right-click on a row that isn't selected is for that row.
        let menu = rightClick(list, row: 0)
        check(menu?.items.map(\.title) == ["Show in Finder", "Exclude", "", "Copy"] && menu?.items[1].submenu?.allLines == ["“budget.xlsx”…", "Folder “Documents”…", "All “.xlsx” Files in “Documents”…"], "a right-click on a row: \(menu?.allLines ?? [])")
        list?.selectRowIndexes([0, 2], byExtendingSelection: false)
        check(rightClick(list, row: 2)?.allLines == ["Exclude", "2 Selected Files…", " (grey)", "Copy"], "and on two of two folders: \(rightClick(list, row: 2)?.allLines ?? [])")

        // The sheet of Settings, with the new entry in the backup's own list.
        list?.selectRowIndexes([0], byExtendingSelection: false)
        await pause(0.3)
        excludeMenu?.click("All “.xlsx” Files in “Documents”…")
        guard let sheet = await untilSheet(of: window) else { return }
        let shown = await read(sheet, until: ["Excluded from Home", "Documents", "KB"])
        check(OffScreen.finds("Excluded from Home", in: shown) && shown.contains { $0.contains("Documents") && $0.hasSuffix(".xlsx") } && OffScreen.finds("KB", in: shown), "the sheet, with the new entry's size: \(shown)")
        check(commands == Trial.noCommands, "behind the sheet the commands are grey: \(commands)")
        await picture("files-exclude-sheet")
        await save(sheet, of: window)
        await until(10, "the table without the file") { self.rows(self.table(in: window)).count == 2 }
        check(window?.subtitle == "3 files couldn’t be read, 1 now excluded", "after Save: “\(window?.subtitle ?? "")”, \(rows(table(in: window)).map { $0[0...1].joined(separator: " in ") })")
        if case .right(let values) = SettingsEditor(locations: mac.locations).state() {
            check(values.lists(of: "home").flatMap(\.entries).last == mac.home + "/Documents/*.xlsx" && !values.lists(of: "containers").flatMap(\.entries).contains { $0.contains("Documents") }, "it is in Home's list alone: \(values.lists(of: "home").map(\.entries))")
        }
        await picture("files-after-exclude")
        await close(window)
    }

    /// The sheet has the keyboard while it is open, and macOS says that to the window behind it.
    private func untilSheet(of window: NSWindow?) async -> NSWindow? {
        guard await until(10, "the sheet", { window?.attachedSheet != nil }), let window, let sheet = window.attachedSheet else { return nil }
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        sheet.becomeKey()
        await pause(0.5)
        return sheet
    }

    /// By Return, as with the blue button.
    private func save(_ sheet: NSWindow, of window: NSWindow?) async {
        press("\r", in: sheet)
        await until(20, "Save") { window?.attachedSheet == nil }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        await pause(0.3)
    }

    /// A right-click, as the mouse sends it, and the menu that it opens.
    private func rightClick(_ table: CopyingOutlineView?, row: Int) -> NSMenu? {
        guard let table, let window = table.window else { return nil }
        let place = table.convert(NSPoint(x: 20, y: table.rect(ofRow: row).midY), to: nil)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
              let menu = table.menu(for: event) else { return nil }
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu
    }

    /// What the window does while it is open, and after something has changed while it was closed.
    private func aLaterRun() async {
        var window = await open("files") { clickNotification() }
        check(rows(table(in: window)).count == 2 && toolbar(window) == ["Show in Finder", "Exclude"], "opened again, by a notification: \(rows(table(in: window)).count) rows, \(toolbar(window))")
        mac.failed(.locked, code: 11)
        await until(10, "the lock in the menu") { self.status.menu.problems.first?.text == "Home: repository locked" }
        await pause(0.5)
        check(rows(table(in: window)).count == 2 && window?.subtitle == "3 files couldn’t be read, 1 now excluded", "a later lock leaves the files: “\(window?.subtitle ?? "")”")
        await begin(.normal)
        await until(10, "the empty table") { self.rows(self.table(in: window)).isEmpty }
        let words = await read(window, until: ["No Unreadable Files"])
        check(window?.subtitle == "" && OffScreen.finds("No Unreadable Files", in: words) && !OffScreen.finds("Failing Since", in: words), "a good backup empties it: \(words)")
        await picture("files-none")
        await close(window)

        // Closed, and other files since: the title, the toolbar and the table are made anew.
        await begin(state("600 Unreadable Files"))
        window = await openFiles("failure-home")
        check(window?.subtitle.hasPrefix("600 files couldn’t be read") == true && toolbar(window) == ["Show in Finder", "Exclude"], "after a change while it was closed: “\(window?.subtitle ?? "")”, \(toolbar(window))")
        let items = window?.toolbar?.items ?? []
        check(items.filter { !$0.label.isEmpty }.count == 2, "its toolbar has \(items.map(\.label))")
        await close(window)
    }

    private func sixHundredFiles() async {
        let window = await openFiles("failure-home")
        let list = table(in: window), all = rows(list)
        check(all.last == ["and 100 more", "", ""], "the last line: \(all.last ?? [])")
        check(list?.delegate?.outlineView?(list!, shouldSelectItem: list!.item(atRow: list!.numberOfRows - 1)!) == false, "which can't be selected")
        check(all.contains { $0[2] == "Only for the app that created it" } && all.contains { $0[2] == "Unavailable while the Mac is locked" }, "the reasons for files that macOS keeps closed")
        fits(list, "the window's columns")
        for reasons in [["Input/output error", "Unavailable while the Mac is locked"], ["Unavailable while the Mac is locked", "Input/output error"]] {
            click("Reason", above: list)
            let all = rows(list)
            check([all.first?[2], all.dropLast().last?[2]] == reasons && all.last == ["and 100 more", "", ""], "by reason: from “\(all.first?[2] ?? "")” to “\(all.dropLast().last?[2] ?? "")”, and “\(all.last?[0] ?? "")” stays the last")
        }
        click("Name", above: list)
        await picture("files-600")
        window?.setContentSize(NSSize(width: 520, height: 400))
        await pause(0.3)
        await picture("files-600-narrow")
        window?.setContentSize(NSSize(width: 720, height: 400))

        // All that are in the record are excluded, by five folders at once.
        let clock = Date()
        list?.selectAll(nil)
        await until(5, "the commands for all files") { self.excludeMenu?.items.first?.title == "500 Selected Files…" }
        check(Date().timeIntervalSince(clock) < 2, "500 files are selected in \(Int(Date().timeIntervalSince(clock) * 1000)) ms: \(excludeMenu?.allLines ?? [])")
        excludeMenu?.click("500 Selected Files…")
        guard let sheet = await untilSheet(of: window) else { return }
        await pause(2)
        await picture("files-exclude-500")
        await save(sheet, of: window)
        await until(10, "the table with its last line alone") { self.rows(self.table(in: window)).count == 1 }
        check(window?.subtitle == "600 files couldn’t be read, 500 now excluded", "each of the 500 names is excluded: “\(window?.subtitle ?? "")”, \(rows(table(in: window)))")

        // And where the record has every file.
        await begin(state("3 Unreadable Files"))
        await until(10, "three files again") { window?.subtitle.hasPrefix("3 files") == true }
        list?.selectAll(nil)
        await pause(0.3)
        excludeMenu?.click("3 Selected Files…")
        if let sheet = await untilSheet(of: window) { await save(sheet, of: window) }
        await until(10, "the empty table") { self.rows(self.table(in: window)).isEmpty }
        let words = await read(window, until: ["All Files Excluded"])
        check(OffScreen.finds("All Files Excluded", in: words), "every file excluded: \(words)")
        await picture("files-all-excluded")
        await close(window)
    }

    /// There is one window: it shows the backup that was clicked last.
    private func twoBackups() async {
        await begin(state("3 Unreadable Files"))
        containersFailed()
        await until(10, "two problems") { self.status.menu.problems.count == 2 }
        let window = await openFiles("failure-home")
        check(window?.title == "Home Backup", "the first backup: “\(window?.title ?? "")”")
        await click(line: "failure-containers")
        await until(10, "the other backup") { window?.title == "Containers Backup" }
        check(rows(table(in: window)) == [["inbox.db", "~/Library/Containers/com.example.mail/Data", "Permission denied"]] && window?.subtitle == "1 file couldn’t be read", "the other one: \(rows(table(in: window)))")
        check(NSApp.windows.filter { $0.identifier?.rawValue == "files" && $0.isVisible }.count == 1, "in the same window")
        await picture("files-1")
        await close(window)
    }

    /// A failure of Containers, with the one file there that the made-up home has.
    private func containersFailed() {
        guard var alerts = mac.store.read(AlertsState.self, from: mac.store.alertsFile), var other = alerts.sets["home"] else { return check(false, "no failure to copy") }
        other.result.set = "containers"
        other.result.unreadable = .init(count: 1, items: [.init(item: mac.home + "/Library/Containers/com.example.mail/Data/inbox.db", message: "open \(mac.home)/Library/Containers/com.example.mail/Data/inbox.db: permission denied")])
        alerts.sets["containers"] = other
        try? mac.store.write(alerts, to: mac.store.alertsFile)
    }

    /// The highlighted files are the ones that the commands are for, whatever happens to the rows.
    private func theSelection() async {
        await begin(state("3 Unreadable Files"))
        var window = await openFiles("failure-home"), list = table(in: window)
        func agree(_ what: String, _ names: [String], _ first: String) async {
            await pause(0.4)
            let all = rows(list), highlighted = list?.selectedRowIndexes.filter { $0 < all.count }.map { all[$0][0] } ?? []
            check(highlighted == names && commands[1] == first, "\(what): \(highlighted) highlighted, and the commands are \(commands)")
        }
        let none = Trial.noCommands[1]
        list?.selectRowIndexes([0, 2], byExtendingSelection: false)
        await agree("two files", ["budget.xlsx", "plan.md"], "2 Selected Files…")
        mac.failed(.unreadable, unreadable: ["Projects/notes/drafts/intro.md", "Projects/notes/plan.md", "Documents/invoice.pdf", "Documents/budget.xlsx"], code: 3)
        await until(10, "a later run with more files") { self.rows(list).count == 4 }
        await agree("the same two in a later run with others", ["budget.xlsx", "plan.md"], "2 Selected Files…")
        mac.failed(.unreadable, unreadable: ["Projects/notes/drafts/intro.md", "Projects/notes/drafts/outline.md"], code: 3)
        await until(10, "a later run with other files") { self.rows(list).count == 2 }
        await agree("in a later run without them", [], none)
        list?.selectRowIndexes([0], byExtendingSelection: false)
        await agree("the first one of those", ["intro.md"], "“intro.md”…")

        containersFailed()
        await until(10, "two problems") { self.status.menu.problems.count == 2 }
        await click(line: "failure-containers")
        await until(10, "the other backup") { window?.title == "Containers Backup" && self.rows(list).count == 1 }
        await agree("with another backup", [], none)
        list?.selectRowIndexes([0], byExtendingSelection: false)
        await agree("its one file", ["inbox.db"], "“inbox.db”…")

        // Something is typed into its sheet: a click on the other backup's line must not take that away.
        excludeMenu?.click("“inbox.db”…")
        if let window, let sheet = await untilSheet(of: window) {
            await click(line: "failure-home")
            await pause(0.7)
            check(window.attachedSheet === sheet && window.title == "Containers Backup", "a click on another backup's line leaves the open sheet: “\(window.title)”, \(window.attachedSheet == nil ? "no sheet" : "the sheet")")
            if let sheet = window.attachedSheet { press("\u{1b}", in: sheet) }
            await until(10, "the sheet's end") { window.attachedSheet == nil }
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        }

        await close(window)
        window = await openFiles("failure-containers")
        list = table(in: window)
        await pause(0.4)
        check(list?.selectedRowIndexes.isEmpty == (commands == Trial.noCommands), "closed with a selection and opened again: \(list?.selectedRowIndexes.count ?? -1) highlighted, and the commands are \(commands)")
        await close(window)
    }

    /// The window keeps its files and its choices, and the sheet says why nothing can be saved.
    private func wrongSettingsMeanwhile() async {
        await begin(state("3 Unreadable Files"))
        mac.failed(.unreadable, unreadable: (1...15).map { "Projects/notes/page \($0).md" }, code: 3)
        await until(10, "15 files") { self.status.menu.problems.first?.text == "Home: 15 files couldn’t be read" }
        let window = await openFiles("failure-home"), list = table(in: window)
        check(rows(list).map { $0[0] } == (1...15).map { "page \($0).md" }, "names with numbers are in the Finder's order: \(rows(list).map { $0[0] })")
        await picture("files-15")
        mac.changeSettingsFromOutside()
        status.refreshAll()
        await until(10, "the settings error") { self.status.menu.problems.first?.id == "settings" }
        await pause(0.5)
        check(rows(list).count == 15 && window?.subtitle == "15 files couldn’t be read", "wrong settings leave the files")
        list?.selectRowIndexes([0], byExtendingSelection: false)
        await pause(0.3)
        excludeMenu?.click("“page 1.md”…")
        guard let sheet = await untilSheet(of: window) else { return }
        press("\r", in: sheet)
        let said = await read(sheet, until: ["Settings error"])
        check(window?.attachedSheet === sheet && OffScreen.finds("Settings error", in: said), "the sheet doesn't close as if it had saved: \(said)")
        await picture("files-exclude-wrong-settings")
        press("\u{1b}", in: sheet)
        await until(10, "the sheet's end") { window?.attachedSheet == nil }
        await close(window)
        await begin(.normal)
    }
}
