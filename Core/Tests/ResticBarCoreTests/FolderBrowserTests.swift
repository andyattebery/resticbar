import XCTest
@testable import ResticBarCore

final class FolderBrowserTests: XCTestCase {
    private let one = "aaaaaaaa11", two = "bbbbbbbb22", other = "cccccccc33"
    private let home = "/data/alex"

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
        browser.take(FolderListing.read(lines(tree, asked: request.paths), backup: request.backup, asked: request.paths, disk: disk))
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
        let listing = FolderListing.read(all, backup: one, asked: asked, disk: FakeDisk())
        XCTAssertEqual(listing.folders.keys.sorted(), [home, home + "/Projects"])
        XCTAssertEqual(listing.folders[home]?.map { $0.name }, ["Projects", "b.txt", "Library"])
        XCTAssertEqual(listing.absent, [home + "/gone", home + "/b.txt"])
        // The root has no line of its own, and an empty folder none for what is in it.
        let root = FolderListing.read([WindowTest.item("/data", .folder)], backup: one, asked: ["/", "/data"], disk: FakeDisk())
        XCTAssertEqual(root.folders["/"]?.map { $0.path }, ["/data"])
        XCTAssertEqual(root.folders["/data"], [])
        XCTAssertTrue(root.absent.isEmpty)
        // A backup always has its root, also when nothing is in it.
        let bare = FolderListing.read([], backup: one, asked: ["/"], disk: FakeDisk())
        XCTAssertEqual(bare.folders, ["/": []])
        XCTAssertTrue(bare.absent.isEmpty)
    }

    func testAnItemIsComparedWithTheMac() throws {
        let modified = try XCTUnwrap(FileTime("2026-12-26T13:40:00.5Z"))
        var line = WindowTest.item(home + "/plan.md", size: 11_000)
        line.modified = "2026-12-26T13:40:00.5Z"
        let disk = FakeDisk(there: [home + "/plan.md": DiskItem(kind: .file, size: 11_000, modified: modified), home + "/drafts": DiskItem(kind: .folder, size: 0, modified: modified)])
        let item = try XCTUnwrap(FolderItem.listed(line, disk: disk))
        XCTAssertEqual([item.name, item.sizeText, item.folder], ["plan.md", "11 KB", ""])
        XCTAssertEqual(item.modified, modified)
        XCTAssertNil(item.onThisMac)
        line.size = 11_001
        XCTAssertEqual(FolderItem.listed(line, disk: disk)?.onThisMac, .different)
        XCTAssertEqual(FolderItem.listed(line, disk: FakeDisk())?.onThisMac, .missing)
        let folder = try XCTUnwrap(FolderItem.listed(WindowTest.item(home + "/drafts", .folder), disk: disk))
        XCTAssertEqual([folder.sizeText, folder.onThisMac?.rawValue ?? ""], ["--", ""])
        XCTAssertNil(folder.size)
        XCTAssertNil(FolderItem.listed(HelperLine(.absent, path: "/a"), disk: disk))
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

    /// As in Finder: a move to a folder above the one that was shown selects the row that leads back to it, and brings it into view.
    func testAMoveUpSelectsTheRowThatLeadsBack() {
        let projects = home + "/Projects", notes = projects + "/notes"
        var up = browserAtNotes()
        up.selection = [notes + "/plan.md"]
        var before = up.revealed
        XCTAssertNil(up.goUp())
        XCTAssertEqual(up.selection, [notes])
        XCTAssertEqual(up.revealed, before + 1)
        before = up.revealed
        XCTAssertNil(up.goUp())
        XCTAssertEqual(up.selection, [projects])
        XCTAssertEqual(up.revealed, before + 1)
        // Two folders up in one step, by Back and by a click on the path: the row in the folder that is shown now.
        var back = browserAtNotes()
        XCTAssertNil(back.goBack())
        XCTAssertEqual(back.shown, home)
        XCTAssertEqual(back.selection, [projects])
        var path = browserAtNotes()
        XCTAssertNil(path.go(to: home))
        XCTAssertEqual(path.selection, [projects])
        // Also when that folder is open in place, and something in it was selected.
        var opened = browserAtNotes()
        answer(&opened, opened.goUp(), from: tree)
        answer(&opened, opened.open(notes), from: tree)
        answer(&opened, opened.go(to: notes), from: tree)
        opened.selection = [notes + "/plan.md"]
        XCTAssertNil(opened.goUp())
        XCTAssertEqual(opened.selection, [notes])
    }

    func testAMoveThatDoesNotLeadUpSelectsNothing() {
        let projects = home + "/Projects", notes = projects + "/notes"
        // Into a folder, by a double-click and by Forward.
        var browser = browserAtNotes()
        XCTAssertNil(browser.goUp())
        let before = browser.revealed
        XCTAssertNil(browser.go(to: notes))
        XCTAssertEqual(browser.selection, [])
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.selection, [notes])
        XCTAssertNil(browser.goForward())
        XCTAssertEqual(browser.selection, [])
        XCTAssertEqual(browser.revealed, before + 1, "only Back led up")
        // To a folder beside it.
        answer(&browser, browser.go(to: home + "/Library"), from: tree)
        XCTAssertEqual(browser.selection, [])
        // The same folder again, as by a click on the last part of the path, keeps what is selected.
        browser.selection = [home + "/Library/Containers"]
        XCTAssertNil(browser.go(to: home + "/Library"))
        XCTAssertEqual(browser.selection, [home + "/Library/Containers"])
    }

    /// A backup of another set that lacks the folder shows its own top. The row that would lead back is there, and nobody went up.
    func testAnotherBackupSelectsNoRowThatLeadsBack() {
        var without = tree
        without[home + "/Projects/notes"] = nil
        without[home + "/Projects"] = [WindowTest.item(home + "/Projects/a.txt")]
        var browser = browserAtNotes()
        answer(&browser, browser.pick(target(two, section: "set:other")), from: without)
        XCTAssertEqual(browser.shown, home)
        XCTAssertTrue(browser.rows.contains { $0.id == home + "/Projects" })
        XCTAssertEqual(browser.selection, [])
        // A move up, made while that backup is on its way, is one: the row in the folder that shows.
        var moved = browserAtNotes()
        XCTAssertNotNil(moved.pick(target(two)))
        answer(&moved, moved.goUp(), from: tree)
        XCTAssertEqual(moved.target?.backup, two)
        XCTAssertEqual(moved.shown, home + "/Projects")
        XCTAssertEqual(moved.selection, [home + "/Projects/notes"])
        // Where the row isn't there, nothing is selected.
        var lacking = browserAtNotes()
        XCTAssertNotNil(lacking.pick(target(two)))
        answer(&lacking, lacking.goUp(), from: without)
        XCTAssertEqual(lacking.shown, home + "/Projects")
        XCTAssertEqual(lacking.selection, [])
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
        XCTAssertEqual(browser.rows.last?.item.sizeText, "9 KB")
        // And back: everything was read before.
        XCTAssertNil(browser.pick(target(one)))
        XCTAssertEqual(browser.target?.backup, one)
        XCTAssertEqual(browser.rows.count, 4)
        XCTAssertEqual(browser.rows.last?.item.sizeText, "11 KB")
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
                       onThisMac: status)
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

    /// The first click on a heading gives the newest or the largest first, as in Finder, and words from A on.
    func testTheFirstClickOnAHeading() {
        XCTAssertEqual(FolderBrowser.Column.allCases.filter { !$0.startsAscending }, [.modified, .size])
        XCTAssertEqual(RestoreReport.Column.allCases.filter { !$0.startsAscending }, [.size])
    }

    func testTheRowsFollowTheSortOrderInEveryOpenedFolder() {
        var browser = browserAtNotes()
        answer(&browser, browser.open(home + "/Projects/notes/drafts"), from: tree)
        browser.sort = FolderBrowser.Sort(column: .size, ascending: false)
        XCTAssertEqual(browser.rows.map { $0.item.name }, ["plan.md", "old.txt", "drafts", "intro.md"])
    }

    /// What is selected in a folder that is opened in place stays so when that folder is gone to.
    func testASelectionInAFolderThatIsOpened() {
        let drafts = home + "/Projects/notes/drafts"
        var browser = browserAtNotes()
        answer(&browser, browser.open(drafts), from: tree)
        browser.selection = [drafts + "/intro.md"]
        answer(&browser, browser.go(to: drafts), from: tree)
        XCTAssertEqual(browser.shown, drafts)
        XCTAssertEqual(browser.selection, [drafts + "/intro.md"])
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

    // MARK: - the results of a search among the folders

    /// Back and Forward go through the results as through a folder, and the results stay until the folder is there.
    func testTheResultsAreAPlaceAmongTheFolders() {
        var browser = browserAtNotes()
        XCTAssertFalse(browser.showsResults)
        XCTAssertTrue(browser.canGoUp)
        browser.showResults()
        XCTAssertTrue(browser.showsResults)
        XCTAssertFalse(browser.canGoForward)
        XCTAssertFalse(browser.canGoUp)
        XCTAssertNil(browser.goBack())
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goForward())
        XCTAssertTrue(browser.showsResults)
        // A folder from the results: they stay until it is read.
        let request = browser.go(to: home + "/Library")
        XCTAssertEqual(request?.paths, [home + "/Library"])
        XCTAssertTrue(browser.showsResults)
        answer(&browser, request, from: tree)
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Library")
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        XCTAssertNil(browser.goForward())
        XCTAssertEqual(browser.shown, home + "/Library")
        XCTAssertFalse(browser.showsResults)
        XCTAssertNil(browser.goBack())
        // What was shown before the results is still before them.
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.canGoBack)
    }

    /// They are one place: shown again, they aren't there twice.
    func testTheResultsAreThereOnce() {
        var browser = browserAtNotes()
        browser.showResults()
        browser.showResults()
        answer(&browser, browser.go(to: home + "/Library"), from: tree)
        browser.showResults()
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home + "/Library")
        XCTAssertNil(browser.goBack())
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        // Also not the folder, when they are asked for from the one that they were asked for from before.
        browser.showResults()
        XCTAssertNil(browser.go(to: home + "/Projects/notes"))
        browser.showResults()
        XCTAssertNil(browser.goBack())
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
    }

    func testAClickThatFailsLeavesTheResults() {
        var browser = browserAtNotes()
        browser.showResults()
        XCTAssertNotNil(browser.go(to: home + "/Library"))
        browser.giveUp()
        XCTAssertTrue(browser.showsResults)
        answer(&browser, browser.retry(), from: tree)
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Library")
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
    }

    /// Back to the results while a folder is still being read: its answer doesn't take them away.
    func testBackToTheResultsDropsWhatWasOnItsWay() {
        var browser = browserAtNotes()
        browser.showResults()
        XCTAssertNil(browser.go(to: home))
        let late = browser.go(to: home + "/Library")
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        XCTAssertFalse(browser.isWaiting)
        answer(&browser, late, from: tree)
        XCTAssertTrue(browser.showsResults)
    }

    /// Another backup was clicked, and before its folder is there the owner goes on: the click isn't lost, the move is made in that backup.
    func testAMoveWhileAnotherBackupIsOnItsWay() {
        let moves: [(String, String, (inout FolderBrowser) -> FolderBrowser.Request?)] = [
            ("Back", home, { $0.goBack() }), ("Enclosing Folder", home + "/Projects", { $0.goUp() }),
            ("a double-click", home + "/Projects/notes/drafts", { $0.go(to: self.home + "/Projects/notes/drafts") })
        ]
        for (name, folder, move) in moves {
            var browser = browserAtNotes()
            XCTAssertNotNil(browser.pick(target(two)))
            // The same once more before that is there: still in that backup.
            _ = move(&browser)
            let request = move(&browser)
            XCTAssertEqual(request?.backup, two, name)
            XCTAssertEqual(browser.shown, home + "/Projects/notes", name)
            answer(&browser, request, from: tree)
            XCTAssertEqual(browser.target?.backup, two, name)
            XCTAssertEqual(browser.shown, folder, name)
        }
        var ahead = browserAtNotes()
        XCTAssertNil(ahead.goBack())
        XCTAssertNotNil(ahead.pick(target(two)))
        answer(&ahead, ahead.goForward(), from: tree)
        XCTAssertEqual(ahead.target?.backup, two)
        XCTAssertEqual(ahead.shown, home + "/Projects/notes")
        XCTAssertTrue(ahead.canGoBack)
        // Another set's backup doesn't have the folder: its top.
        let containers = [home + "/Library/Containers": [WindowTest.item(home + "/Library/Containers/app", .folder)]]
        var set = browserAtNotes()
        XCTAssertNotNil(set.pick(target(other, section: "set:containers", root: home + "/Library/Containers", title: "Containers")))
        answer(&set, set.goBack(), from: containers)
        XCTAssertEqual(set.target?.backup, other)
        XCTAssertEqual(set.shown, home + "/Library/Containers")
        XCTAssertNil(set.note)
        XCTAssertFalse(set.canGoBack)
        XCTAssertFalse(set.canGoForward)
        // An opened folder comes along, as with the click alone.
        var open = browserAtNotes()
        answer(&open, open.open(home + "/Projects/notes/drafts"), from: tree)
        XCTAssertNil(open.goUp())
        XCTAssertNotNil(open.pick(target(two)))
        XCTAssertEqual(open.goBack()?.paths, [home + "/Projects/notes", home + "/Projects", home, home + "/Projects/notes/drafts"])
    }

    /// Another backup's folder takes the results' place, as when the backup of a folder that was asked for from them is gone, and Back leads
    /// to the results. That holds for the backup that is beneath them too.
    func testAnotherBackupsFolderFromTheResults() {
        var browser = browserAtNotes()
        browser.showResults()
        XCTAssertNil(browser.pick(target(one)))
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        answer(&browser, browser.pick(target(two)), from: tree)
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.target?.backup, two)
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        // Another set's backup has another root. The folders outside it can't be gone back to, and the results can.
        let containers = [home + "/Library/Containers": [WindowTest.item(home + "/Library/Containers/app", .folder)]]
        answer(&browser, browser.pick(target(other, section: "set:containers", root: home + "/Library/Containers", title: "Containers")), from: containers)
        XCTAssertFalse(browser.showsResults)
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        XCTAssertFalse(browser.canGoBack)
        // Nothing is before them: Esc shows what is beneath them, and Forward the results.
        XCTAssertNil(browser.leaveResults())
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Library/Containers")
        XCTAssertNil(browser.goForward())
        XCTAssertTrue(browser.showsResults)
        // What was ahead of the results isn't any more, as after every other move.
        var ahead = browserAtNotes()
        ahead.showResults()
        answer(&ahead, ahead.go(to: home + "/Library"), from: tree)
        XCTAssertNil(ahead.goBack())
        XCTAssertTrue(ahead.canGoForward)
        answer(&ahead, ahead.pick(target(two)), from: tree)
        XCTAssertFalse(ahead.showsResults)
        XCTAssertFalse(ahead.canGoForward)
    }

    /// The backup that was shown is gone, and the list picks the nearest: the folder beneath changes, and the results stay.
    func testABackupThatTheListPicksLeavesTheResultsWhereTheyAre() {
        var browser = browserAtNotes()
        browser.showResults()
        let request = browser.pick(target(two), keepsResults: true)
        XCTAssertNotNil(request)
        XCTAssertTrue(browser.showsResults)
        answer(&browser, request, from: tree)
        XCTAssertTrue(browser.showsResults)
        XCTAssertEqual(browser.target?.backup, two)
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertFalse(browser.showsResults)
        // With the results elsewhere on the way it is the same.
        let again = browser.pick(target(one), keepsResults: true)
        browser.showResults()
        XCTAssertNil(again)
        XCTAssertEqual(browser.target?.backup, one)
        XCTAssertTrue(browser.showsResults)
    }

    func testWhatTheListPickedIsStillOnItsWayAfterTheResultsAreShown() {
        var browser = browserAtNotes()
        let request = browser.pick(target(two), keepsResults: true)
        browser.showResults()
        XCTAssertTrue(browser.isWaiting)
        answer(&browser, request, from: tree)
        XCTAssertEqual(browser.target?.backup, two)
        XCTAssertTrue(browser.showsResults)
    }

    /// The owner stays with the results: only a folder that would take their place is forgotten, not one that comes beneath them.
    func testAFolderThatIsForgotten() {
        var browser = browserAtNotes()
        browser.showResults()
        XCTAssertNotNil(browser.pick(target(two), keepsResults: true))
        browser.forgetWhatLeadsAway()
        XCTAssertTrue(browser.isWaiting)
        XCTAssertNotNil(browser.pick(target(two)))
        XCTAssertTrue(browser.isLeavingResults)
        browser.forgetWhatLeadsAway()
        XCTAssertFalse(browser.isWaiting)
    }

    /// "Show in Enclosing Folder": the result's folder in the result's backup, with the result selected and brought into view.
    func testAResultIsShownInItsFolder() {
        var browser = browserAtNotes()
        browser.selection = [home + "/Projects/notes/old.txt"]
        browser.showResults()
        let before = browser.revealed
        let request = browser.show(target(two), folder: home + "/Projects/notes", selecting: [home + "/Projects/notes/plan.md"])
        XCTAssertEqual(request?.backup, two)
        XCTAssertTrue(browser.showsResults)
        XCTAssertEqual(browser.revealed, before)
        answer(&browser, request, from: tree)
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.target?.backup, two)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertEqual(browser.selection, [home + "/Projects/notes/plan.md"])
        XCTAssertEqual(browser.revealed, before + 1)
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        // A part of the path below a result: the folder, with nothing selected in it that wasn't, and nothing brought into view.
        XCTAssertNil(browser.show(target(two), folder: home + "/Projects", selecting: []))
        XCTAssertEqual(browser.shown, home + "/Projects")
        XCTAssertEqual(browser.revealed, before + 1)
        // A folder outside the backup's root is nowhere to go.
        XCTAssertNil(browser.show(target(two), folder: "/elsewhere", selecting: []))
        XCTAssertEqual(browser.shown, home + "/Projects")
        XCTAssertFalse(browser.isWaiting)
    }

    /// The search is over: the results are no place any more, wherever they were among the folders.
    func testTheResultsAreDropped() {
        var browser = browserAtNotes()
        browser.showResults()
        browser.dropResults()
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.canGoBack)
        browser.showResults()
        answer(&browser, browser.go(to: home + "/Library"), from: tree)
        browser.dropResults()
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.showsResults)
        XCTAssertFalse(browser.canGoBack)
        browser.dropResults()
        XCTAssertEqual(browser.shown, home)
        browser.showResults()
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.canGoForward)
        browser.dropResults()
        XCTAssertFalse(browser.canGoForward)
    }

    /// The folder that shows once the results are gone is on neither side of itself, whichever way they were come to.
    func testAFolderIsNotBesideItselfOnceTheResultsAreDropped() {
        var browser = browserAtNotes()
        browser.showResults()
        answer(&browser, browser.go(to: home + "/Library"), from: tree)
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        browser.dropResults()
        XCTAssertEqual(browser.shown, home + "/Library")
        XCTAssertFalse(browser.canGoForward)
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        // A folder that leads to the results and that a result leads to is on both sides of them.
        browser.showResults()
        XCTAssertNil(browser.go(to: home + "/Projects/notes"))
        XCTAssertNil(browser.goBack())
        XCTAssertTrue(browser.showsResults)
        browser.dropResults()
        XCTAssertFalse(browser.canGoForward)
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.canGoBack)
    }

    /// The same when the field is emptied while a folder shows that was come to from the results.
    func testNoWayLeadsToTheFolderThatShows() {
        // A click on a backup from the results shows the folder that was shown before them.
        var browser = browserAtNotes()
        browser.showResults()
        answer(&browser, browser.pick(target(two)), from: tree)
        browser.dropResults()
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertNil(browser.goBack())
        XCTAssertEqual(browser.shown, home)
        XCTAssertFalse(browser.canGoBack)
        // Back over the results to the folder before them, which is also the one ahead.
        var ahead = browserAtNotes()
        ahead.showResults()
        XCTAssertNil(ahead.go(to: home + "/Projects/notes"))
        XCTAssertNil(ahead.goBack())
        XCTAssertNil(ahead.goBack())
        XCTAssertFalse(ahead.showsResults)
        ahead.dropResults()
        XCTAssertFalse(ahead.canGoForward)
        // Another backup doesn't have the folder: the nearest above it shows, which was the place before.
        var flipped = browserAtNotes()
        answer(&flipped, flipped.go(to: home + "/Projects/notes/drafts"), from: tree)
        var other = tree
        other[home + "/Projects/notes/drafts"] = nil
        other[home + "/Projects/notes"] = [WindowTest.item(home + "/Projects/notes/plan.md")]
        answer(&flipped, flipped.pick(target(two)), from: other)
        XCTAssertEqual(flipped.shown, home + "/Projects/notes")
        XCTAssertNil(flipped.goBack())
        XCTAssertEqual(flipped.shown, home)
    }

    /// Esc goes back to where the results were asked from, also when another folder was looked at since and is beneath them now.
    func testEscGoesToThePlaceBeforeTheResults() {
        var browser = browserAtNotes()
        browser.showResults()
        answer(&browser, browser.go(to: home + "/Library"), from: tree)
        XCTAssertNil(browser.goBack())
        XCTAssertNil(browser.leaveResults())
        XCTAssertFalse(browser.showsResults)
        XCTAssertEqual(browser.shown, home + "/Projects/notes")
        XCTAssertTrue(browser.canGoForward)
    }

    func testACountHasItsCommas() {
        XCTAssertEqual(FolderBrowser.countText(5000, selected: 0), "\(5000.formatted()) items")
        XCTAssertEqual(FolderBrowser.countText(12_345, selected: 1200), "\(1200.formatted()) of \(12_345.formatted()) selected")
        XCTAssertEqual(FolderBrowser.countText(1, selected: 0), "1 item")
        XCTAssertEqual(FolderBrowser.countText(1, selected: 1), "1 of 1 selected")
        XCTAssertNotEqual(5000.formatted(), "5000", "a Mac without separators would prove nothing here")
    }

    // MARK: - the order of the results

    /// Files of one name stand by their folder, as Finder sorts it, whatever way the names go.
    func testTheOrderOfResults() {
        func item(_ path: String, _ seconds: Int, folder: String) -> FolderItem {
            var item = FolderItem(path: path, name: PathText.name(path), kind: .file, size: 1, modified: FileTime(seconds: seconds, nanoseconds: 0), onThisMac: nil)
            item.folder = folder
            return item
        }
        // By the folder as Finder sorts it, and not by the path's letters, which have 10 before 9.
        let items = [item("/h/b10/plan", 1, folder: "~/b10"), item("/h/b9/plan", 9, folder: "~/b9"), item("/h/z/an", 5, folder: "~/z")]
        func order(_ column: FolderBrowser.Column, _ ascending: Bool = true) -> [String] { FolderBrowser.sorted(items, by: FolderBrowser.Sort(column: column, ascending: ascending)).map { $0.path } }
        XCTAssertEqual(order(.name), ["/h/z/an", "/h/b9/plan", "/h/b10/plan"])
        XCTAssertEqual(order(.folder), ["/h/b9/plan", "/h/b10/plan", "/h/z/an"])
        XCTAssertEqual(order(.folder, false), ["/h/z/an", "/h/b10/plan", "/h/b9/plan"])
        XCTAssertEqual(order(.modified), ["/h/b10/plan", "/h/z/an", "/h/b9/plan"])
    }
}
