import XCTest
@testable import ResticBarCore

final class FolderBrowserTests: XCTestCase {
    private let one = "aaaaaaaa11", two = "bbbbbbbb22", other = "cccccccc33"
    private let home = "/data/alex"
    private var texts: FolderTexts { FolderTexts(calendar: WindowTest.calendar, locale: WindowTest.locale) }

    private func target(_ backup: String, section: String = "set:home", root: String = "/data/alex", title: String = "Home") -> FolderBrowser.Target {
        FolderBrowser.Target(backup: backup, section: section, root: root, rootTitle: title)
    }

    /// What a backup holds, as the helper would list it: for each asked folder its own line and what is directly in it.
    private func lines(_ tree: [String: [HelperLine]], asked: [String]) -> [HelperLine] {
        asked.flatMap { path -> [HelperLine] in
            guard let inside = tree[path] else { return [HelperLine(.absent, path: path)] }
            return (path == "/" ? [] : [WindowTest.item(path, .folder)]) + inside
        }
    }

    private var tree: [String: [HelperLine]] {
        [home: [WindowTest.item(home + "/Projects", .folder), WindowTest.item(home + "/b.txt", size: 2000), WindowTest.item(home + "/Library", .folder)],
         home + "/Projects": [WindowTest.item(home + "/Projects/notes", .folder), WindowTest.item(home + "/Projects/a.txt")],
         home + "/Projects/notes": [WindowTest.item(home + "/Projects/notes/drafts", .folder), WindowTest.item(home + "/Projects/notes/plan.md", size: 11_000, modified: "2026-12-26T13:40:00Z"),
                                    WindowTest.item(home + "/Projects/notes/old.txt", size: 2000, modified: "2026-12-20T08:00:00Z")],
         home + "/Projects/notes/drafts": [WindowTest.item(home + "/Projects/notes/drafts/intro.md")],
         home + "/Library": [WindowTest.item(home + "/Library/Containers", .folder)],
         home + "/Library/Containers": []]
    }

    /// Answers a request from a tree, as the window would with the helper's lines.
    @discardableResult
    private func answer(_ browser: inout FolderBrowser, _ request: FolderBrowser.Request?, from tree: [String: [HelperLine]], disk: DiskLook = FakeDisk(),
                        file: StaticString = #filePath, line: UInt = #line) -> FolderBrowser.Request? {
        guard let request else { return nil }
        browser.take(FolderListing.read(lines(tree, asked: request.paths), backup: request.backup, asked: request.paths, texts: texts, disk: disk))
        return request
    }

    private func browserAtNotes() -> FolderBrowser {
        var browser = FolderBrowser()
        answer(&browser, browser.pick(target(one)), from: tree)
        answer(&browser, browser.go(to: home + "/Projects/notes"), from: tree)
        return browser
    }

    // MARK: - the root

    func testTheRootIsTheSetsPathOrTheDeepestFolderThatHoldsAllPaths() {
        let sidebar = BackupSidebar.make(snapshots: [WindowTest.snapshot(one, "2026-12-28T10:00:00Z"),
                                                     WindowTest.snapshot(two, "2026-12-28T10:00:00Z", paths: ["/data/a/x", "/data/a/y/"]),
                                                     WindowTest.snapshot(other, "2026-12-28T10:00:00Z", paths: ["/data", "/other"]),
                                                     WindowTest.snapshot("dddddddd44", "2026-12-28T10:00:00Z", paths: ["/data/abc", "/data/ab"])],
                                         settings: WindowTest.settings, now: at("2026-12-28T12:00:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale)
        let ofSet = FolderBrowser.Target(backup: sidebar.backup(one)!, set: WindowTest.settings.sets[0])
        XCTAssertEqual(ofSet, target(one))
        let several = FolderBrowser.Target(backup: sidebar.backup(two)!, set: nil)
        XCTAssertEqual([several.root, several.rootTitle], ["/data/a", "a"])
        let apart = FolderBrowser.Target(backup: sidebar.backup(other)!, set: nil)
        XCTAssertEqual([apart.root, apart.rootTitle], ["/", "Backup"])
        // By whole names, not by letters.
        XCTAssertEqual(FolderBrowser.Target(backup: sidebar.backup("dddddddd44")!, set: nil).root, "/data")
    }

    // MARK: - reading a listing

    func testAListingKeepsWhatIsDirectlyInEachAskedFolderAndNamesWhatIsAbsent() {
        let asked = [home, home + "/Projects", home + "/gone", home + "/b.txt"]
        var all = lines(tree, asked: asked)
        // Something deeper that came along, and a line that is about no item.
        all += [WindowTest.item(home + "/Projects/notes/plan.md"), HelperLine(.phase)]
        let listing = FolderListing.read(all, backup: one, asked: asked, texts: texts, disk: FakeDisk())
        XCTAssertEqual(listing.folders.keys.sorted(), [home, home + "/Projects"])
        XCTAssertEqual(listing.folders[home]?.map { $0.name }, ["Projects", "b.txt", "Library"])
        XCTAssertEqual(listing.absent, [home + "/gone", home + "/b.txt"])
        // The root has no line of its own, and an empty folder none for what is in it.
        let root = FolderListing.read([WindowTest.item("/data", .folder)], backup: one, asked: ["/", "/data"], texts: texts, disk: FakeDisk())
        XCTAssertEqual(root.folders["/"]?.map { $0.path }, ["/data"])
        XCTAssertEqual(root.folders["/data"], [])
        XCTAssertTrue(root.absent.isEmpty)
        // A backup always has its root, also when nothing is in it.
        let bare = FolderListing.read([], backup: one, asked: ["/"], texts: texts, disk: FakeDisk())
        XCTAssertEqual(bare.folders, ["/": []])
        XCTAssertTrue(bare.absent.isEmpty)
    }

    func testAnItemsTextsAreMadeOnceAndItIsComparedWithTheMac() throws {
        let modified = try XCTUnwrap(FileTime("2026-12-26T13:40:00.5Z"))
        var line = WindowTest.item(home + "/plan.md", size: 11_000)
        line.modified = "2026-12-26T13:40:00.5Z"
        let disk = FakeDisk(there: [home + "/plan.md": DiskItem(kind: .file, size: 11_000, modified: modified), home + "/drafts": DiskItem(kind: .folder, size: 0, modified: modified)])
        let item = try XCTUnwrap(texts.item(line, disk: disk))
        XCTAssertEqual(item.name, "plan.md")
        XCTAssertEqual(item.dateText, TimeText.full(modified.date, calendar: WindowTest.calendar, locale: WindowTest.locale))
        XCTAssertEqual(item.sizeText, TimeText.size(11_000))
        XCTAssertNil(item.onThisMac)
        line.size = 11_001
        XCTAssertEqual(texts.item(line, disk: disk)?.onThisMac, .different)
        XCTAssertEqual(texts.item(line, disk: FakeDisk())?.onThisMac, .missing)
        let folder = try XCTUnwrap(texts.item(WindowTest.item(home + "/drafts", .folder), disk: disk))
        XCTAssertEqual([folder.sizeText, folder.onThisMac?.rawValue ?? ""], ["--", ""])
        XCTAssertNil(folder.size)
        XCTAssertNil(texts.item(HelperLine(.absent, path: "/a"), disk: disk))
    }

    // MARK: - opening and going

    func testTheFirstBackupShowsItsRoot() {
        var browser = FolderBrowser()
        XCTAssertNil(browser.items)
        let request = browser.pick(target(one))
        XCTAssertEqual(request, FolderBrowser.Request(backup: one, paths: [home]))
        XCTAssertTrue(browser.isWaiting)
        XCTAssertEqual(browser.pendingBackup, one)
        XCTAssertNil(browser.target)
        answer(&browser, request, from: tree)
        XCTAssertFalse(browser.isWaiting)
        XCTAssertEqual(browser.shown, home)
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["b.txt", "Library", "Projects"])
        XCTAssertEqual(browser.pathParts, [FolderBrowser.PathPart(title: "Home", path: home)])
        XCTAssertEqual(browser.countText, "3 items")
        XCTAssertFalse(browser.canGoUp)
    }

    func testATriangleShowsWhatIsInAFolderBelowIt() {
        var browser = browserAtNotes()
        let drafts = home + "/Projects/notes/drafts"
        let request = browser.open(drafts)
        XCTAssertEqual(request, FolderBrowser.Request(backup: one, paths: [drafts]))
        // Opened, and not read yet.
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["drafts", "old.txt", "plan.md"])
        XCTAssertEqual(browser.rows[0].isOpen, true)
        XCTAssertEqual(browser.unread, request)
        answer(&browser, request, from: tree)
        XCTAssertNil(browser.unread)
        XCTAssertEqual(browser.rows.map { "\($0.depth) \($0.item.name)" }, ["0 drafts", "1 intro.md", "0 old.txt", "0 plan.md"])
        // The count is the list's rows, those of an opened folder too, and says how many of them are selected.
        XCTAssertEqual(browser.countText, "4 items")
        browser.selection = [drafts + "/intro.md", home + "/Projects/notes/plan.md"]
        XCTAssertEqual(browser.countText, "2 of 4 selected")
        browser.close(drafts)
        XCTAssertEqual(browser.countText, "1 of 3 selected")
        XCTAssertEqual(browser.selection, [home + "/Projects/notes/plan.md"])
        browser.selection = []
        XCTAssertEqual(browser.countText, "3 items")
        _ = browser.open(drafts)
        browser.close(drafts)
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["drafts", "old.txt", "plan.md"])
        // Read before: opened again without a call.
        XCTAssertNil(browser.open(drafts))
        XCTAssertEqual(browser.rows.count, 4)
        XCTAssertEqual(browser.children(of: drafts)?.map { $0.name }, ["intro.md"])
        XCTAssertNil(browser.children(of: home + "/never"))
    }

    func testGoingToAFolderAndBackAndForwardAndUp() {
        var browser = browserAtNotes()
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertEqual(browser.pathParts.map { $0.title }, ["Home", "Projects", "notes"])
        XCTAssertEqual(browser.pathParts.map { $0.path }, [home, home + "/Projects", home + "/Projects/notes"])
        XCTAssertTrue(browser.canGoBack)
        XCTAssertFalse(browser.canGoForward)
        // The folder above it was read on the way, so this needs no call.
        XCTAssertNil(browser.goUp())
        XCTAssertEqual(browser.shown, home + "/Projects")
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.canGoBack)
        XCTAssertNil(browser.goBack())
        XCTAssertNil(browser.goForward())
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goForward())
        XCTAssertEqual(browser.shown, home + "/Projects")
        XCTAssertFalse(browser.canGoForward)
        // A new way drops what was ahead.
        XCTAssertNil(browser.goBack())
        XCTAssertNil(browser.go(to: home))
        XCTAssertFalse(browser.canGoForward)
        // "Enclosing Folder" stops at the root, and nothing leads above it.
        XCTAssertFalse(browser.canGoUp)
        XCTAssertNil(browser.goUp())
        XCTAssertNil(browser.go(to: "/Users"))
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.isWaiting)
    }

    func testUntilAFolderIsReadWhatWasReadStaysAndACallThatFailsChangesNothing() {
        var browser = browserAtNotes()
        let request = browser.go(to: home + "/Library")
        XCTAssertEqual(request?.paths, [home + "/Library"])
        XCTAssertTrue(browser.isWaiting)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertEqual(browser.rows.count, 3)
        browser.giveUp()
        XCTAssertFalse(browser.isWaiting)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        answer(&browser, browser.go(to: home + "/Library"), from: tree)
        XCTAssertEqual(browser.shown, home + "/Library")
    }

    // MARK: - another backup

    func testAnotherBackupOfTheSetKeepsTheFolderTheOpenedFoldersAndTheSelection() {
        var browser = browserAtNotes()
        let notes = home + "/Projects/notes", drafts = notes + "/drafts"
        answer(&browser, browser.open(drafts), from: tree)
        browser.selection = [drafts + "/intro.md", notes + "/plan.md", notes + "/old.txt"]
        // The other backup has no old.txt, and another file in drafts.
        var older = tree
        older[notes] = [WindowTest.item(drafts, .folder), WindowTest.item(notes + "/plan.md", size: 9000)]
        older[drafts] = [WindowTest.item(drafts + "/intro.md"), WindowTest.item(drafts + "/outline.md")]
        let request = browser.pick(target(two))
        // One call: the folder, every folder above it up to the root, and every opened folder.
        XCTAssertEqual(request, FolderBrowser.Request(backup: two, paths: [notes, home + "/Projects", home, drafts]))
        XCTAssertEqual(browser.target?.backup, one)
        answer(&browser, request, from: older)
        XCTAssertEqual(browser.target?.backup, two)
        XCTAssertEqual(browser.shown, notes)
        XCTAssertNil(browser.note)
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["drafts", "intro.md", "outline.md", "plan.md"])
        XCTAssertEqual(browser.selection, [drafts + "/intro.md", notes + "/plan.md"])
        XCTAssertEqual(browser.rows.last?.item.sizeText, TimeText.size(9000))
        // And back: everything was read before.
        XCTAssertNil(browser.pick(target(one)))
        XCTAssertEqual(browser.target?.backup, one)
        XCTAssertEqual(browser.rows.count, 4)
        XCTAssertEqual(browser.rows.last?.item.sizeText, TimeText.size(11_000))
        // The history is the folders', not the backups'.
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertEqual(browser.target?.backup, one)
    }

    func testABackupWithoutTheFolderShowsTheNearestAboveItAndSaysSo() {
        var browser = browserAtNotes()
        let notes = home + "/Projects/notes"
        answer(&browser, browser.open(notes + "/drafts"), from: tree)
        browser.selection = [notes + "/plan.md"]
        var older = tree
        older[home + "/Projects"] = [WindowTest.item(home + "/Projects/a.txt")]
        older[notes] = nil
        older[notes + "/drafts"] = nil
        answer(&browser, browser.pick(target(two)), from: older)
        XCTAssertEqual(browser.shown, home + "/Projects")
        XCTAssertEqual(browser.note, "This backup doesn't have “notes”. This is “Projects”, the nearest folder above it that it has.")
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["a.txt"])
        XCTAssertTrue(browser.selection.isEmpty)
        XCTAssertTrue(browser.opened.isEmpty)
        // The next backup is asked for the folder that is shown now, and the line goes.
        XCTAssertNil(browser.pick(target(one)))
        XCTAssertEqual(browser.shown, home + "/Projects")
        XCTAssertNil(browser.note)
        // Nothing of it but the root.
        var bare = FolderBrowser()
        answer(&bare, bare.pick(target(one)), from: tree)
        answer(&bare, bare.go(to: notes), from: tree)
        answer(&bare, bare.pick(target(two)), from: [home: []])
        XCTAssertEqual(bare.shown, home)
        XCTAssertEqual(bare.note, "This backup doesn't have “notes”. This is “Home”, the nearest folder above it that it has.")
        XCTAssertEqual(bare.items, [])
    }

    func testABackupOfAnotherSetShowsTheSameFolderIfItHasItElseItsRoot() {
        let containers = home + "/Library/Containers"
        let its = target(other, section: "set:containers", root: containers, title: "Containers")
        let itsTree = [containers: [WindowTest.item(containers + "/app", .folder)], containers + "/app": [WindowTest.item(containers + "/app/data.db")]]
        // From a folder outside its root: its root, and no line.
        var browser = browserAtNotes()
        let request = browser.pick(its)
        XCTAssertEqual(request?.paths, [containers])
        answer(&browser, request, from: itsTree)
        XCTAssertEqual(browser.shown, containers)
        XCTAssertNil(browser.note)
        XCTAssertEqual(browser.pathParts.map { $0.title }, ["Containers"])
        // Back to a home backup: the folder is inside its root, and it has it.
        answer(&browser, browser.go(to: containers + "/app"), from: itsTree)
        var homeTree = tree
        homeTree[containers] = [WindowTest.item(containers + "/app", .folder)]
        homeTree[containers + "/app"] = []
        answer(&browser, browser.pick(target(one)), from: homeTree)
        XCTAssertEqual(browser.shown, containers + "/app")
        XCTAssertEqual(browser.pathParts.map { $0.title }, ["Home", "Library", "Containers", "app"])
        // And one that doesn't have it shows its root, not the folder above.
        var without = FolderBrowser()
        answer(&without, without.pick(its), from: itsTree)
        answer(&without, without.go(to: containers + "/app"), from: itsTree)
        answer(&without, without.pick(target(one)), from: tree)
        XCTAssertEqual(without.shown, home)
        XCTAssertNil(without.note)
    }

    func testAFolderThatAnotherSetBacksUpSaysSo() {
        let sidebar = BackupSidebar.make(snapshots: [WindowTest.snapshot(one, "2026-12-28T10:00:00Z"),
                                                     WindowTest.snapshot(other, "2026-12-27T12:30:00Z", paths: [home + "/Library/Containers"]),
                                                     WindowTest.snapshot("dddddddd44", "2026-12-20T12:30:00Z", paths: [home + "/Library/Containers"])],
                                         settings: WindowTest.settings, now: at("2026-12-28T12:00:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale)
        var browser = browserAtNotes()
        XCTAssertNil(browser.otherSet(settings: WindowTest.settings))
        XCTAssertNil(browser.otherSetLine(settings: WindowTest.settings, sidebar: sidebar, calendar: WindowTest.calendar, locale: WindowTest.locale))
        answer(&browser, browser.go(to: home + "/Library/Containers"), from: tree)
        XCTAssertEqual(browser.otherSet(settings: WindowTest.settings)?.name, "containers")
        let line = browser.otherSetLine(settings: WindowTest.settings, sidebar: sidebar, calendar: WindowTest.calendar, locale: WindowTest.locale)
        XCTAssertEqual(line?.text, "The set “Containers” backs up this folder.")
        XCTAssertEqual(line?.backup?.id, other)
        XCTAssertEqual(line?.linkTitle, "Show Its Backup of " + TimeText.full(at("2026-12-27T12:30:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale))
        let none = browser.otherSetLine(settings: WindowTest.settings, sidebar: BackupSidebar(), calendar: WindowTest.calendar, locale: WindowTest.locale)
        XCTAssertEqual(none, FolderBrowser.OtherSetLine(text: "The set “Containers” backs up this folder. It has no backup yet."))
        // The folder beside it isn't that set's, and in that set's own backup nothing is said.
        answer(&browser, browser.goUp(), from: tree)
        XCTAssertNil(browser.otherSet(settings: WindowTest.settings))
        var own = FolderBrowser()
        let containers = home + "/Library/Containers"
        answer(&own, own.pick(target(other, section: "set:containers", root: containers, title: "Containers")), from: [containers: []])
        XCTAssertNil(own.otherSet(settings: WindowTest.settings))
    }

    // MARK: - the order

    func testSortingByEachColumnWithFoldersAmongFiles() {
        func item(_ name: String, _ kind: ItemKind = .file, size: Int? = nil, seconds: Int = 0, _ status: OnThisMac.Status? = nil) -> FolderItem {
            FolderItem(path: "/f/" + name, name: name, kind: kind, size: kind == .file ? size ?? 0 : nil, modified: FileTime(seconds: seconds, nanoseconds: 0),
                       dateText: "", sizeText: "", onThisMac: status)
        }
        let items = [item("file10.txt", size: 30, seconds: 5), item("File2.txt", size: 10, seconds: 9, .missing), item("archive", .folder, seconds: 7, .missing),
                     item("b.txt", size: 10, seconds: 1, .different), item("Zebra", .folder, seconds: 3)]
        func names(_ column: FolderBrowser.Column, _ ascending: Bool = true) -> [String] {
            FolderBrowser.sorted(items.shuffled(), by: FolderBrowser.Sort(column: column, ascending: ascending)).map { $0.name }
        }
        // As Finder does: without regard to case, numbers by their value, folders among files.
        XCTAssertEqual(names(.name), ["archive", "b.txt", "File2.txt", "file10.txt", "Zebra"])
        XCTAssertEqual(names(.name, false), ["Zebra", "file10.txt", "File2.txt", "b.txt", "archive"])
        XCTAssertEqual(names(.modified), ["b.txt", "Zebra", "file10.txt", "archive", "File2.txt"])
        XCTAssertEqual(names(.modified, false), ["File2.txt", "archive", "file10.txt", "Zebra", "b.txt"])
        // What has no value in the column comes last both ways, by name: a folder has no size, and most rows no word in
        // "On This Mac". Where two are alike, the name decides, also when the order is turned round.
        XCTAssertEqual(names(.size), ["b.txt", "File2.txt", "file10.txt", "archive", "Zebra"])
        XCTAssertEqual(names(.size, false), ["file10.txt", "b.txt", "File2.txt", "archive", "Zebra"])
        XCTAssertEqual(names(.onThisMac), ["b.txt", "archive", "File2.txt", "file10.txt", "Zebra"])
        XCTAssertEqual(names(.onThisMac, false), ["archive", "File2.txt", "b.txt", "file10.txt", "Zebra"])
    }

    func testTheRowsFollowTheSortOrderInEveryOpenedFolder() {
        var browser = browserAtNotes()
        answer(&browser, browser.open(home + "/Projects/notes/drafts"), from: tree)
        browser.sort = FolderBrowser.Sort(column: .size, ascending: false)
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["plan.md", "old.txt", "drafts", "intro.md"])
    }

    func testForgettingKeepsWhatIsShown() {
        var browser = browserAtNotes()
        browser.forget()
        XCTAssertEqual(browser.rows.count, 3)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        // Another backup's listing is read again.
        var before = browserAtNotes()
        answer(&before, before.pick(target(two)), from: tree)
        before.forget()
        XCTAssertNotNil(before.pick(target(one)))
    }

    // MARK: - what the fresh read found

    func testTryAgainAsksOnceMoreForWhatFailed() {
        var browser = browserAtNotes()
        // A flip to another backup, whose call fails.
        let asked = browser.pick(target(two))
        XCTAssertNotNil(asked)
        browser.giveUp()
        XCTAssertFalse(browser.isWaiting)
        XCTAssertEqual(browser.target?.backup, one)
        XCTAssertEqual(browser.retry(), asked)
        XCTAssertEqual(browser.pendingBackup, two)
        answer(&browser, asked, from: tree)
        XCTAssertEqual(browser.target?.backup, two)
        // Nothing failed, and nothing is unread: nothing to ask.
        XCTAssertNil(browser.retry())
        XCTAssertFalse(browser.isWaiting)
    }

    func testBackNeverNamesAFolderOutsideTheRootOfAnotherSetsBackup() {
        var browser = browserAtNotes()
        answer(&browser, browser.go(to: home + "/Library/Containers"), from: tree)
        answer(&browser, browser.go(to: home + "/Projects/notes"), from: tree)
        answer(&browser, browser.goBack(), from: tree)
        XCTAssertEqual(browser.shown, home + "/Library/Containers")
        XCTAssertTrue(browser.canGoBack)
        XCTAssertTrue(browser.canGoForward)
        // The Containers set's backup: its root is that folder, and the folders gone through before are outside it.
        let containers = [home + "/Library/Containers": [WindowTest.item(home + "/Library/Containers/app", .folder)], home + "/Library/Containers/app": [HelperLine]()]
        answer(&browser, browser.pick(target(other, section: "set:containers", root: home + "/Library/Containers", title: "Containers")), from: containers)
        XCTAssertEqual(browser.shown, home + "/Library/Containers")
        XCTAssertFalse(browser.canGoBack)
        XCTAssertFalse(browser.canGoForward)
        XCTAssertNil(browser.goBack())
        answer(&browser, browser.go(to: home + "/Library/Containers/app"), from: containers)
        XCTAssertTrue(browser.canGoBack)
    }

    func testTryAgainNeverDoesAFlipThatWasGivenUpBeforeTheCallThatFailedLast() {
        var browser = browserAtNotes()
        // A flip that is stopped.
        XCTAssertNotNil(browser.pick(target(two)))
        browser.giveUp()
        // Then a triangle, whose call fails.
        let triangle = browser.open(home + "/Projects/notes/drafts")
        XCTAssertEqual(triangle, FolderBrowser.Request(backup: one, paths: [home + "/Projects/notes/drafts"]))
        browser.giveUp()
        // Try Again asks for the triangle's folder, in the backup that is shown.
        XCTAssertEqual(browser.retry(), triangle)
        XCTAssertNil(browser.pendingBackup)
        XCTAssertEqual(browser.target?.backup, one)
    }
}
