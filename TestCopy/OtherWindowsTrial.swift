import AppKit
@testable import ResticBarCore

/// The windows besides Settings, each opened by the click that a person makes, closed, and opened again after something has changed
/// meanwhile.
extension Trial {
    func otherWindows() async {
        await theWindowBackups()
        await theWindowDetails()
        await theWindowPause()
    }

    private func open(_ name: String, _ click: () -> Void) async -> NSWindow? {
        func window() -> NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == name && $0.isVisible } }
        click()
        guard await until(10, "the window \(name)", { window() != nil }) else { return nil }
        giveTheKeyboard(to: window())
        await pause(0.5)
        return window()
    }

    private func close(_ window: NSWindow?) async {
        window?.performClose(nil)
        await until(10, "the end of a window") { window?.isVisible != true }
        await pause(0.3)
    }

    private func theWindowBackups() async {
        let model = status.backups
        func click() { choose("Browse Backups", in: iconMenu) }
        func toolbar(_ window: NSWindow?) -> [String] { window?.toolbar?.items.map(\.label).filter { !$0.isEmpty } ?? [] }

        var window = await open("backups", click)
        // SwiftUI hands the window its title a moment after the rows are there.
        await until(20, "its first folder") { model.flow.picked != nil && !model.isAsking && !model.flow.browser.rows.isEmpty && window?.title == model.title }
        let first = toolbar(window), rows = model.flow.browser.rows.map(\.item.name), title = window?.title
        check(first.contains("Restore…") && rows.contains("Documents"), "Backups opens with \(rows.count) rows and \(first)")
        await close(window)
        check(!model.flow.isOpen, "the closed window counts as closed")

        window = await open("backups", click)
        await until(20, "the folder again") { !model.isAsking && !model.flow.browser.rows.isEmpty && window?.title == model.title }
        check(toolbar(window) == first && window?.title == title && model.flow.browser.rows.map(\.item.name) == rows, "opened again it is the same: \(window?.title ?? "no title"), \(toolbar(window)), \(model.flow.browser.rows.map(\.item.name)) after \(title ?? "no title"), \(first), \(rows)")
        await close(window)

        // The repository goes away and comes back while it is closed.
        await begin(state("Repository Unreachable"))
        window = await open("backups", click)
        await until(20, "the line about it") { model.problem != nil }
        check(toolbar(window) == first, "with a repository that can't be reached: \(model.problem?.title ?? "no line"), \(toolbar(window))")
        await close(window)
        await begin(.normal)
        window = await open("backups", click)
        await until(20, "the folder without the line") { model.problem == nil && !model.isAsking && !model.flow.browser.rows.isEmpty }
        check(toolbar(window) == first && model.flow.browser.rows.map(\.item.name) == rows, "and after it came back: \(toolbar(window))")

        // A restore that didn't finish turns up while it is closed: its panel, and its page with a toolbar of its own.
        await close(window)
        await begin(state("Unfinished Restore"))
        window = await open("backups") { choose("Unfinished restore…", in: iconMenu) }
        await until(20, "the restore's page") { model.showsReport && model.unfinished != nil }
        check(toolbar(window).contains("Resume Restore") && !toolbar(window).contains("Restore…"), "at an unfinished restore: \(toolbar(window))")
        model.escape()
        await until(10, "the folders") { !model.showsReport }
        await pause(0.5)
        check(toolbar(window) == first, "and back at the folders: \(toolbar(window))")
        await close(window)
        await begin(.normal)
    }

    private func theWindowDetails() async {
        for title in ["Repository Locked", "3 Unreadable Files", "Backup Overdue", "Settings Error"] {
            await begin(state(title))
            guard let problem = status.menu.problems.first else { check(false, "no problem in \(title)"); continue }
            let window = await open("details") { choose(problem.text + "…", in: iconMenu) }
            check(window?.title == status.menu.windowTitle(for: problem.id, read: true) && status.detailID == problem.id, "Details of \(title): “\(window?.title ?? "no title")”, \(Int(window?.frame.width ?? 0)) × \(Int(window?.frame.height ?? 0))")
            if title == "Backup Overdue" {
                // It is over while the window is open: the title stays, and the text says so.
                let before = window?.title
                await begin(.normal)
                await pause(0.5)
                check(window?.title == before, "a problem that is over leaves the title “\(window?.title ?? "no title")”")
            }
            await close(window)
        }
        await begin(.normal)
    }

    private func theWindowPause() async {
        func click() { choose("Other…", in: iconMenu?.items.first { $0.title == "Pause For" }?.submenu) }
        var window = await open("pause", click)
        let size = window?.frame.size
        check(window?.title == "Pause Backups" && (size?.height ?? 0) > 100, "Pause Backups, \(Int(size?.width ?? 0)) × \(Int(size?.height ?? 0))")
        await close(window)
        // A pause begins and ends while it is closed.
        status.startPause(days: 1)
        await until(10, "the pause") { self.status.menu.pauseRow == .end }
        status.endPause()
        await until(20, "the backups after it") { self.status.menu.icon == .backingUp }
        status.cancelBackup()
        await until(30, "their end") { self.status.menu.icon == .idle && self.status.menu.headline == nil }
        window = await open("pause", click)
        check(window?.frame.size == size, "opened again after a pause it is as big as before")
        await close(window)
    }
}
