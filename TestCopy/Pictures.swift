import AppKit
import SwiftUI
@testable import ResticBarCore

/// Every window in files, light and dark, and the menus as text, in the run's folder `pictures`.
extension Trial {
    // MARK: - the window with the backups

    /// Opens it as a click in the menu does, and waits until it has read the newest backup, or that there is none.
    func openBackups(expecting backups: Bool = true) async {
        AppDelegate.openBackups()
        func window() -> NSWindow? { NSApp.windows.first { $0.frameAutosaveName == BackupsWindow.frameName && $0.isVisible } }
        guard await until(15, "the window “Backups”", { window() != nil }), let window = window() else { return }
        window.setFrame(NSRect(x: window.frame.minX, y: 200, width: 1040, height: 640), display: true)
        OffScreen.front = window
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
        let model = status.backups
        await until(20, "its first folder") { (backups ? model.flow.picked != nil : model.emptyWords != nil) && !model.isAsking }
        check(!NSApp.isActive, "it opened without becoming the app in front")
    }

    /// Until nothing is asked of the helper any more.
    func idle() async {
        await pause(0.2)
        await until(20, "the end of a reading") { !self.status.backups.isAsking }
        await pause(0.1)
    }

    func picturesOfBackups() async {
        // First without a backup: a window that has shown some keeps them on screen.
        await begin(state("Repository Without Backups"))
        await openBackups(expecting: false)
        let model = status.backups, home = mac.home
        await picture("backups-none")
        await begin(.normal)
        model.readList()
        await until(20, "the newest backup") { model.flow.picked != nil && !model.isAsking }
        func searched() async { await until(60, "the search's end") { model.flow.search?.isRunning == false }; await pause(0.3) }
        model.go(to: home + "/Projects/notes")
        await idle()
        await picture("backups-folder")
        model.select([home + "/Projects/notes/plan.md"])
        await picture("backups-selected")
        model.offerRestore()
        await until(20, "the sheet's count") { model.canRestore }
        await pause(0.6)
        await picture("backups-restore-sheet")
        model.closeOffer()
        await pause(0.4)

        model.typed("budget")
        model.searchNow()
        await searched()
        await picture("search-this-backup")
        model.choose(.all)
        await searched()
        await picture("search-all-backups")
        model.typed("no such name")
        model.searchNow()
        await searched()
        await picture("search-nothing")
        model.typed("")
        await pause(0.3)

        model.go(to: home + "/Movies")
        await idle()
        model.select([home + "/Movies/holiday.mov"])
        model.offerRestore()
        await until(20, "the sheet's count") { model.canRestore }
        model.restore()
        model.showReport()
        await untilTheFilmIsBeingWritten()
        await picture("restore-runs")
        model.stopTheRestore()
        await until(20, "the unfinished restore") { model.unfinished != nil && !model.isRestoring }
        await pause(0.5)
        await picture("restore-unfinished")
        model.act(.finish)
        await until(60, "the resumed restore's end") { model.unfinished == nil && !model.isRestoring }
        await pause(0.5)
        await picture("restore-ended")
        model.act(.dismiss)
        await pause(0.5)

        await begin(state("Repository Unreachable"))
        model.readList()
        await until(20, "the line about the repository") { model.problem != nil }
        await picture("backups-unreachable")
    }

    // MARK: - Details, the sheets of Settings, the pause, and the menus

    func picturesOfTheOthers() async {
        for state in MadeUpState.all {
            await begin(state)
            writeTheMenu(state.title)
            let menu = status.menu
            guard let id = menu.problems.first?.id ?? menu.applesOwnLines.first?.id ?? (menu.notes.contains(MenuState.notificationsOffText) ? MenuState.notificationsID : nil) else { continue }
            status.detailID = id
            await picture("details-" + file(state.title), title: menu.windowTitle(for: id, read: true), of: DetailsWindow(model: status))
        }
        await begin(.normal)

        let settings = status.settings
        settings.opened()
        guard await until(10, "the settings", { settings.values != nil && settings.repository != nil }), let values = settings.values, let set = values.settings.sets.first else { return }
        await picture("sheet-new-backup", title: "", of: NewBackupSheet(model: settings))
        await picture("sheet-folders", title: "", of: FoldersSheet(model: settings, set: set))
        await picture("sheet-schedule", title: "", of: ScheduleSheet(model: settings, set: set))
        await picture("sheet-excluded", title: "", of: LeftOutSheet(model: settings, set: set, values: values), wait: 1.5)
        settings.closed()
        await picture("pause", title: "Pause Backups", of: PauseWindow(model: status))
        // What tells it from the installed app.
        let icons: [MenuState.Icon] = [.idle, .backingUp, .problem, .paused]
        await picture("icons", title: "", of: HStack(spacing: 24) {
            ForEach(icons, id: \.self) { Image(nsImage: Surroundings.marked(MenuBarPicture.image(for: $0, label: ""))) }
            Image(nsImage: StatesMenu.markedIcon()).resizable().frame(width: 128, height: 128)
        }.padding(24))
    }

    private func file(_ title: String) -> String { title.lowercased().replacingOccurrences(of: " ", with: "-") }

    /// A view in a window of its own, which goes afterwards.
    private func picture<Content: View>(_ name: String, title: String, of view: Content, wait: Double = 0.5) async {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable]
        window.title = title
        window.isReleasedWhenClosed = false
        OffScreen.keepOutOfMissionControl(window)
        window.setFrameOrigin(NSPoint(x: 100, y: 200))
        window.orderFront(nil)
        OffScreen.front = window
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        await pause(wait)
        await picture(name)
        window.orderOut(nil)
    }

    /// The window in front, and its sheet, light and dark.
    func picture(_ name: String) async {
        guard let window = OffScreen.front else { return check(false, "no window for the picture \(name)") }
        let folder = Run.path("pictures")
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for (look, end) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
            NSApp.appearance = NSAppearance(named: look)
            await pause(0.3)
            let drawn = OffScreen.picture(of: window.attachedSheet ?? window)
            let written = (try? drawn?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/" + name + end + ".png"))) != nil
            check(written && (drawn?.pixelsWide ?? 0) > 100, "picture \(name)\(end), \(drawn?.pixelsWide ?? 0) × \(drawn?.pixelsHigh ?? 0)")
        }
        NSApp.appearance = nil
    }

    /// The icon's menu as it would open now, line by line, and once the app's own menu bar.
    private func writeTheMenu(_ state: String) {
        func lines(_ menu: NSMenu, _ depth: Int) -> [String] {
            menu.items.filter { !$0.isHidden }.flatMap { item -> [String] in
                let start = String(repeating: "    ", count: depth)
                if item.isSeparatorItem { return [start + "-----"] }
                return [start + item.title + (item.isEnabled ? "" : "  (grey)")] + (item.submenu.map { lines($0, depth + 1) } ?? [])
            }
        }
        var text = "\(state)\n"
        for window in NSApp.windows where window.responds(to: NSSelectorFromString("statusItem")) {
            guard let menu = (window.value(forKey: "statusItem") as? NSStatusItem)?.menu else { continue }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            text += lines(menu, 1).joined(separator: "\n") + "\n"
        }
        if state == MadeUpState.normal.title, let bar = NSApp.mainMenu {
            bar.items.forEach { $0.submenu?.update() }
            text = "The menu bar, with a window open\n" + lines(bar, 1).joined(separator: "\n") + "\n\n" + text
        }
        check(text.contains("Settings"), "the menu of \(state) as text")
        try? FileManager.default.createDirectory(atPath: Run.path("pictures"), withIntermediateDirectories: true)
        let file = Run.path("pictures/menus.txt"), before = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        try? (before + text + "\n").write(toFile: file, atomically: true, encoding: .utf8)
    }
}
