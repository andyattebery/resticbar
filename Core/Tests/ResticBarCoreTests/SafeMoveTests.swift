import XCTest
@testable import ResticBarCore

/// The moves of a restore into a folder that exists, on the real disk, with other programs stepping in between.
final class SafeMoveTests: XCTestCase {
    private struct Killed: Error {}
    private var home: TestHome!
    private var place: String!

    override func setUpWithError() throws {
        home = try TestHome()
        place = home.root.path + "/place"
        XCTAssertEqual(mkdir(place, 0o755), 0)
    }

    override func tearDown() { home.remove() }

    private func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: path)) }
    private func text(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }
    private func make(_ path: String, _ mode: mode_t = 0o755) { XCTAssertEqual(mkdir(path, 0o755), 0, path); chmod(path, mode) }
    private func setAside(canMove: Bool = true) throws -> SetAside { try SetAside(place: place, store: home.store, canMove: { _ in canMove }) }
    private var leftInTheStateFolder: [String] { OpenFolder(path: home.store.restoringFolder.path)?.names ?? [] }

    /// A file on the Mac, and restic's new one, noted.
    private func replacement(_ aside: SetAside, item: String = "/plan.md", spelled: String? = nil) throws -> SetAside.Replacement {
        let path = place + (spelled ?? item)
        try write("mine", path)
        try write("from the backup", aside.folder + item)
        let look = try XCTUnwrap(FileLook.at(path).look)
        let noted = SetAside.Replacement(item: item, path: path, size: look.size, modified: look.modified, changed: look.changed, inode: look.inode)
        XCTAssertTrue(aside.note([noted], before: "0123abcd"))
        return noted
    }

    // MARK: - what is missing

    func testAMissingFileAndFolder() throws {
        let aside = try setAside()
        make(place + "/there")
        make(aside.folder + "/there")
        make(aside.folder + "/there/new")
        try write("a", aside.folder + "/there/a.txt")
        try write("b", aside.folder + "/there/new/b.txt")
        XCTAssertEqual(aside.moveMissing("/there/a.txt"), .moved)
        XCTAssertEqual(aside.moveMissing("/there/new"), .moved)
        XCTAssertEqual(text(place + "/there/a.txt"), "a")
        XCTAssertEqual(text(place + "/there/new/b.txt"), "b")
        XCTAssertEqual(aside.moveMissing("/there/none"), .failed("restic didn't restore it"))
        XCTAssertEqual(aside.clearUp(), [])
        XCTAssertEqual(leftInTheStateFolder, [])
    }

    func testWhatHasAppearedStays() throws {
        let aside = try setAside()
        for name in ["file", "Straße.TXT", "folder", "link", "café"] { try write("from the backup", aside.folder + "/" + name) }
        try write("mine", place + "/file")
        try write("mine", place + "/straße.txt")
        try write("mine", place + "/cafe\u{301}")
        make(place + "/folder")
        symlink("/nowhere", place + "/link")
        for name in ["file", "Straße.TXT", "folder", "link", "café"] { XCTAssertEqual(aside.moveMissing("/" + name), .appeared, name) }
        XCTAssertEqual(text(place + "/file"), "mine")
        XCTAssertEqual(text(place + "/straße.txt"), "mine")
        XCTAssertEqual(text(place + "/cafe\u{301}"), "mine")
        XCTAssertEqual(FileLook.at(place + "/folder").look?.kind, .folder)
        XCTAssertEqual(FileLook.at(place + "/link").look?.kind, .link)
    }

    func testALinkOnTheWayIsNotFollowed() throws {
        let aside = try setAside()
        make(home.root.path + "/elsewhere")
        symlink(home.root.path + "/elsewhere", place + "/way")
        make(aside.folder + "/way")
        try write("x", aside.folder + "/way/x.txt")
        XCTAssertEqual(aside.moveMissing("/way/x.txt"), .changedMeanwhile)
        XCTAssertEqual(OpenFolder(path: home.root.path + "/elsewhere")?.names, [])
    }

    func testFoldersWithoutWritePermission() throws {
        let aside = try setAside()
        make(place + "/there")
        make(aside.folder + "/there")
        make(aside.folder + "/there/closed")
        try write("x", aside.folder + "/there/closed/x.txt")
        try write("y", aside.folder + "/there/y.txt")
        chmod(aside.folder + "/there/closed", 0o555)
        chmod(aside.folder + "/there", 0o555)
        XCTAssertEqual(aside.moveMissing("/there/closed"), .moved)
        XCTAssertEqual(aside.moveMissing("/there/y.txt"), .moved)
        XCTAssertEqual(FileLook.at(place + "/there/closed").look?.mode, 0o555)
        XCTAssertEqual(text(place + "/there/closed/x.txt"), "x")
        // What stays behind in closed folders is removed all the same.
        make(aside.folder + "/shut")
        try write("z", aside.folder + "/shut/z.txt")
        chmod(aside.folder + "/shut", 0o000)
        XCTAssertEqual(aside.clearUp(), [])
        XCTAssertEqual(leftInTheStateFolder, [])
        chmod(place + "/there/closed", 0o755)
    }

    // MARK: - what is replaced

    func testAReplacedFile() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        XCTAssertEqual(try aside.replace("/plan.md"), .moved)
        XCTAssertEqual(text(place + "/plan.md"), "from the backup")
        XCTAssertEqual(text(aside.folder + "/plan.md"), "mine")
        XCTAssertEqual(aside.clearUp(), [])
        XCTAssertEqual(leftInTheStateFolder, [])
        XCTAssertEqual(try aside.replace("/other"), .failed("it isn't in the list of moves"))
    }

    func testAFileThatChangedBeforeTheExchangeStays() throws {
        let changes: [(String, (String) throws -> Void)] = [
            ("content", { try self.write("mine, longer", $0) }),
            ("a tag", { setxattr($0, "com.example.tag", "x", 1, 0, 0) }),
            ("gone", { unlink($0) }),
            ("a link now", { unlink($0); symlink("/nowhere", $0) }),
            // The same size, and the date put back: only the time of any change tells.
            ("the date put back", { path in
                var times = stat()
                lstat(path, &times)
                let handle = try XCTUnwrap(FileHandle(forWritingAtPath: path))
                handle.write(Data("else".utf8))
                try handle.close()
                var both = [times.st_atimespec, times.st_mtimespec]
                utimensat(AT_FDCWD, path, &both, 0)
            }),
        ]
        for (name, change) in changes {
            let aside = try setAside()
            _ = try replacement(aside)
            Thread.sleep(forTimeInterval: 0.002)
            try change(place + "/plan.md")
            let before = FileLook.at(place + "/plan.md")
            XCTAssertEqual(try aside.replace("/plan.md"), .changedMeanwhile, name)
            XCTAssertEqual(FileLook.at(place + "/plan.md"), before, name)
            XCTAssertEqual(aside.clearUp(), [], name)
            unlink(place + "/plan.md")
        }
    }

    func testAFileThatIsSavedInTheInstantOfTheExchangeComesBack() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        aside.onStep = { step in
            guard step == .looked else { return }
            // As an editor saves: a new file under the old name.
            unlink(self.place + "/plan.md")
            try self.write("mine, saved again", self.place + "/plan.md")
        }
        XCTAssertEqual(try aside.replace("/plan.md"), .changedMeanwhile)
        XCTAssertEqual(text(place + "/plan.md"), "mine, saved again")
        XCTAssertEqual(aside.clearUp(), [])
        XCTAssertEqual(leftInTheStateFolder, [])
    }

    func testAFileThatIsSavedBetweenTheTwoExchangesIsKept() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        aside.onStep = { step in
            if step == .looked { try self.write("mine, changed", self.place + "/plan.md") }
            if step == .lookedAgain {
                unlink(self.place + "/plan.md")
                try self.write("mine, saved in between", self.place + "/plan.md")
            }
        }
        XCTAssertEqual(try aside.replace("/plan.md"), .changedMeanwhile)
        XCTAssertEqual(text(place + "/plan.md"), "mine, changed")
        let kept = aside.clearUp()
        XCTAssertEqual(kept, [.init(path: place + "/plan.md", now: aside.folder + "/plan.md")])
        XCTAssertEqual(text(aside.folder + "/plan.md"), "mine, saved in between")
        // The next restore says it again, and still doesn't touch it.
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).keptAside, kept)
        XCTAssertEqual(text(aside.folder + "/plan.md"), "mine, saved in between")
    }

    func testAFileThatIsGoneBetweenTheTwoExchangesGoesBackOverNothing() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        aside.onStep = { step in
            if step == .looked { try self.write("mine, changed", self.place + "/plan.md") }
            if step == .lookedAgain { unlink(self.place + "/plan.md") }
        }
        XCTAssertEqual(try aside.replace("/plan.md"), .changedMeanwhile)
        XCTAssertEqual(text(place + "/plan.md"), "mine, changed")
    }

    /// A program that holds the old file open and writes on: the version isn't the backup's any more, so it stays.
    func testAnOldVersionThatIsWrittenToAfterTheExchangeIsKept() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        let open = try XCTUnwrap(FileHandle(forWritingAtPath: place + "/plan.md"))
        XCTAssertEqual(try aside.replace("/plan.md"), .moved)
        open.write(Data("written later".utf8))
        try open.close()
        XCTAssertEqual(aside.clearUp().map { $0.now }, [aside.folder + "/plan.md"])
        XCTAssertEqual(text(aside.folder + "/plan.md"), "written later")
    }

    func testANameInAnotherSpelling() throws {
        let aside = try setAside()
        _ = try replacement(aside, item: "/Plan.md", spelled: "/plan.MD")
        XCTAssertEqual(try aside.replace("/Plan.md"), .moved)
        XCTAssertEqual(text(place + "/plan.MD"), "from the backup")
        XCTAssertEqual(aside.clearUp(), [])
        let folder = try XCTUnwrap(OpenFolder(path: place))
        let inode = try XCTUnwrap(FileLook.at(place + "/plan.md").look?.inode)
        XCTAssertEqual(folder.trueName(of: "PLAN.md", inode: inode, names: folder.names ?? []), folder.names?.first)
    }

    // MARK: - what a reader of this code found

    /// The owner was told where the kept version is, opened the folder, and put something beside it.
    func testWhatIsPutBesideAKeptVersionStays() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        let open = try XCTUnwrap(FileHandle(forWritingAtPath: place + "/plan.md"))
        XCTAssertEqual(try aside.replace("/plan.md"), .moved)
        open.write(Data("written later".utf8))
        try open.close()
        XCTAssertEqual(aside.clearUp().count, 1)
        try write("mine, merged", aside.folder + "/plan merged.md")
        for _ in 0..<2 {
            XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).keptAside.count, 1)
            XCTAssertEqual(text(aside.folder + "/plan merged.md"), "mine, merged")
        }
        // The version itself was taken out. What is beside it is still not touched, and is named.
        unlink(aside.folder + "/plan.md")
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).keptAside, [])
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).unknown, [aside.folder])
        XCTAssertEqual(text(aside.folder + "/plan merged.md"), "mine, merged")
    }

    /// Between the two exchanges the new file is at the place, and a program can write into it as well as replace it.
    func testAFileThatIsWrittenIntoBetweenTheTwoExchangesIsKept() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        aside.onStep = { step in
            if step == .looked { try self.write("mine, changed", self.place + "/plan.md") }
            guard step == .lookedAgain, let open = FileHandle(forWritingAtPath: self.place + "/plan.md") else { return }
            open.write(Data("mine, saved in between".utf8))
            try open.close()
        }
        XCTAssertEqual(try aside.replace("/plan.md"), .changedMeanwhile)
        XCTAssertEqual(aside.clearUp().map { $0.now }, [aside.folder + "/plan.md"])
        XCTAssertEqual(text(aside.folder + "/plan.md"), "mine, saved in between")
        XCTAssertEqual(text(place + "/plan.md"), "mine, changed")
    }

    /// The list spells the way in other letters than the folder has.
    func testAKeptVersionIsToldByWhatItIs() throws {
        let aside = try setAside()
        make(place + "/Notes")
        make(aside.folder + "/Notes")
        _ = try replacement(aside, item: "/notes/plan.md")
        let open = try XCTUnwrap(FileHandle(forWritingAtPath: place + "/notes/plan.md"))
        XCTAssertEqual(try aside.replace("/notes/plan.md"), .moved)
        open.write(Data("written later".utf8))
        try open.close()
        let kept = aside.clearUp()
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(text(try XCTUnwrap(kept.first).now), "written later")
    }

    func testAPlaceThatWasMovedAway() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        try write("x", aside.folder + "/x.txt")
        rename(place, place + " moved")
        make(place)
        guard case .failed = aside.moveMissing("/x.txt") else { return XCTFail("moved") }
        guard case .failed = try aside.replace("/plan.md") else { return XCTFail("replaced") }
        XCTAssertEqual(OpenFolder(path: place)?.names, [])
        XCTAssertEqual(OpenFolder(path: place + " moved")?.names, ["plan.md"])
        XCTAssertEqual(text(place + " moved/plan.md"), "mine")
    }

    /// Two names of one file: the exchange of the first sets the time of any change for both.
    func testTwoNamesOfOneFile() throws {
        let aside = try setAside()
        try write("mine", place + "/one.txt")
        link(place + "/one.txt", place + "/two.txt")
        let look = try XCTUnwrap(FileLook.at(place + "/one.txt").look)
        let noted = try ["/one.txt", "/two.txt"].map { item in
            try write("from the backup", aside.folder + item)
            return SetAside.Replacement(item: item, path: place + item, size: look.size, modified: look.modified, changed: look.changed, inode: look.inode)
        }
        XCTAssertTrue(aside.note(noted, before: "0123abcd"))
        Thread.sleep(forTimeInterval: 0.002)
        for item in ["/one.txt", "/two.txt"] { XCTAssertEqual(try aside.replace(item), .moved, item) }
        XCTAssertEqual(aside.clearUp(), [])
    }

    /// The content is on the disk before the first move, and the moves before an old version goes.
    func testTheDiskIsAskedToWrite() throws {
        let aside = try setAside()
        var flushed: [String?] = []
        aside.flush = { flushed.append(self.text($0 + "/plan.md")); return true }
        _ = try replacement(aside)
        XCTAssertTrue(aside.settle())
        XCTAssertEqual(try aside.replace("/plan.md"), .moved)
        XCTAssertEqual(aside.clearUp(), [])
        XCTAssertEqual(flushed, ["from the backup", "mine"])
    }

    /// A disk that didn't write the moves: the old version stays.
    func testADiskThatDoesNotWrite() throws {
        let aside = try setAside()
        _ = try replacement(aside)
        aside.flush = { _ in false }
        XCTAssertFalse(aside.settle())
        XCTAssertEqual(try aside.replace("/plan.md"), .moved)
        XCTAssertEqual(aside.clearUp().count, 1)
        XCTAssertEqual(text(aside.folder + "/plan.md"), "mine")
    }

    /// restic is asked about each file, which takes seconds, and a program saves one of them anew meanwhile.
    func testAKeptVersionThatIsSavedAnewWhileTheBackupIsAsked() throws {
        for isTold in [false, true] {
            var aside: SetAside? = try setAside()
            let folder = try XCTUnwrap(aside?.folder)
            let items = ["/a.txt", "/b.txt"]
            let noted = try items.map { item in
                try write("mine", place + item)
                try write("from the backup", folder + item)
                let look = try XCTUnwrap(FileLook.at(place + item).look)
                return SetAside.Replacement(item: item, path: place + item, size: look.size, modified: look.modified, changed: look.changed, inode: look.inode)
            }
            XCTAssertEqual(aside?.note(noted, before: "0123abcd"), true)
            for item in items { XCTAssertEqual(try aside?.replace(item), .moved) }
            aside = nil
            if isTold { XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in false }).keptAside.count, 2) }
            let left = SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { file, _ in
                if file.item == "/b.txt" {
                    unlink(folder + "/a.txt")
                    try! self.write("mine, saved anew", folder + "/a.txt")
                }
                return true
            })
            XCTAssertEqual(left.keptAside.map { $0.now }, [folder + "/a.txt"], "\(isTold)")
            XCTAssertEqual(text(folder + "/a.txt"), "mine, saved anew", "\(isTold)")
            XCTAssertNil(text(folder + "/b.txt"))
            try FileManager.default.removeItem(at: home.store.restoringFolder)
        }
    }

    /// A program puts a folder where the file was, in the instant of the exchange: the helper is killed then, or changes back.
    func testAFolderInPlaceOfTheFileIsKeptWithWhatIsInIt() throws {
        for isKilled in [true, false] {
            for isEmpty in [false, true] {
                let what = "killed: \(isKilled), empty: \(isEmpty)"
                var aside: SetAside? = try setAside()
                let folder = try XCTUnwrap(aside?.folder)
                _ = try replacement(XCTUnwrap(aside))
                let putAFolder = {
                    unlink(self.place + "/plan.md")
                    self.make(self.place + "/plan.md")
                    if !isEmpty { try self.write("mine", self.place + "/plan.md/inside.txt") }
                }
                aside?.onStep = { step in
                    if isKilled, step == .looked { try putAFolder() }
                    if isKilled, step == .exchanged { throw Killed() }
                    if !isKilled, step == .looked { try self.write("mine, changed", self.place + "/plan.md") }
                    if !isKilled, step == .lookedAgain { try putAFolder() }
                }
                _ = try? aside?.replace("/plan.md")
                let kept = isKilled ? [] : aside?.clearUp()
                aside = nil
                let later = (0..<2).map { _ in SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).keptAside }
                for kept in later + (isKilled ? [] : [kept ?? []]) { XCTAssertEqual(kept.map { $0.now }, [folder + "/plan.md"], what) }
                XCTAssertEqual(FileLook.at(folder + "/plan.md").look?.kind, .folder, what)
                if !isEmpty { XCTAssertEqual(text(folder + "/plan.md/inside.txt"), "mine", what) }
                try FileManager.default.removeItem(at: home.store.restoringFolder)
                try FileManager.default.removeItem(atPath: place + "/plan.md")
            }
        }
    }

    /// A change to the second name, after the first was exchanged.
    func testASecondNameThatChanged() throws {
        let aside = try setAside()
        try write("mine", place + "/one.txt")
        link(place + "/one.txt", place + "/two.txt")
        let look = try XCTUnwrap(FileLook.at(place + "/one.txt").look)
        XCTAssertTrue(aside.note(try ["/one.txt", "/two.txt"].map { item in
            try write("from the backup", aside.folder + item)
            return .init(item: item, path: place + item, size: look.size, modified: look.modified, changed: look.changed, inode: look.inode)
        }, before: "0123abcd"))
        XCTAssertEqual(try aside.replace("/one.txt"), .moved)
        Thread.sleep(forTimeInterval: 0.002)
        setxattr(place + "/two.txt", "com.example.tag", "x", 1, 0, 0)
        XCTAssertEqual(try aside.replace("/two.txt"), .changedMeanwhile)
        XCTAssertEqual(text(place + "/two.txt"), "mine")
    }

    /// The list for a folder on another disk waits until that is there again.
    func testAListForADiskThatIsNotThereNowStays() throws {
        try home.store.makeFolder()
        let own = home.store.restoringFolder.path, hidden = place + "/" + SetAside.hiddenPrefix + "one"
        make(own)
        try write(#"{"folder":"\#(hidden)","before":"0123abcd","replacements":[{"item":"/a","path":"/a","size":1,"inode":1,"modified":{"seconds":1,"nanoseconds":1},"changed":{"seconds":1,"nanoseconds":1}}]}"#, own + "/one.json")
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }), .init())
        XCTAssertEqual(leftInTheStateFolder, ["one.json"])
        make(hidden)
        try write("mine", hidden + "/a")
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).keptAside, [.init(path: "/a", now: hidden + "/a")])
    }

    // MARK: - after a kill

    /// Killed after each step, and cleared by the next restore: no version is lost that the backup doesn't have.
    func testKilledAfterEachStep() throws {
        for kill in [SetAside.Step.looked, .exchanged, .lookedAgain, .exchangedBack] {
            for changes in [false, true] {
                for isInBackup in [true, false] {
                    let what = "\(kill), changes: \(changes), in the backup: \(isInBackup)"
                    var aside: SetAside? = try setAside()
                    _ = try replacement(XCTUnwrap(aside))
                    let folder = try XCTUnwrap(aside?.folder)
                    aside?.onStep = { step in
                        if step == .looked, changes { try self.write("mine, changed", self.place + "/plan.md") }
                        if step == kill { throw Killed() }
                    }
                    let ended = try? aside?.replace("/plan.md")
                    aside = nil
                    let mine = changes ? "mine, changed" : "mine"
                    var asked: [String] = []
                    let left = SetAside.clearLeftovers(store: home.store, place: place, stillInBackup: { noted, before in
                        asked.append("\(noted.path) in \(before)")
                        return isInBackup
                    })
                    XCTAssertEqual(left.unknown, [], what)
                    let atThePlace = text(place + "/plan.md"), setAside = text(folder + "/plan.md")
                    if atThePlace == mine {
                        XCTAssertNil(setAside, what)
                        XCTAssertEqual(left.keptAside, [], what)
                    } else {
                        XCTAssertEqual(atThePlace, "from the backup", what)
                        // The noted version goes only when the backup still has it. A changed one is in no backup.
                        let mayGo = !changes && isInBackup
                        XCTAssertEqual(setAside, mayGo ? nil : mine, what)
                        XCTAssertEqual(left.keptAside.count, mayGo ? 0 : 1, what)
                        if !changes { XCTAssertEqual(asked, [place + "/plan.md in 0123abcd"], what) }
                    }
                    XCTAssertTrue(ended == nil || !changes, what)
                    try? FileManager.default.removeItem(at: home.store.restoringFolder)
                    unlink(place + "/plan.md")
                }
            }
        }
    }

    func testAFolderWithoutAListIsNamedAndNotTouched() throws {
        try home.store.makeFolder()
        let own = home.store.restoringFolder.path
        make(own)
        make(own + "/one")
        try write("x", own + "/one/x.txt")
        try write("{", own + "/two.json")
        let hidden = place + "/" + SetAside.hiddenPrefix + "three"
        make(hidden)
        let left = SetAside.clearLeftovers(store: home.store, place: place, stillInBackup: { _, _ in true })
        XCTAssertEqual(left, .init(keptAside: [], unknown: [own + "/two.json", hidden, own + "/one"].sorted { $0 == own + "/two.json" || ($1 != own + "/two.json" && $0 < $1) }))
        XCTAssertEqual(text(own + "/one/x.txt"), "x")
    }

    /// A list can't send the clearing up anywhere else.
    func testAListForAnotherFolderIsNotFollowed() throws {
        try home.store.makeFolder()
        let own = home.store.restoringFolder.path
        make(own)
        try write("mine", place + "/keep.txt")
        try write(#"{"folder":"\#(place!)","replacements":[]}"#, own + "/one.json")
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: nil, stillInBackup: { _, _ in true }).unknown, [own + "/one.json"])
        XCTAssertEqual(text(place + "/keep.txt"), "mine")
    }

    /// Killed while restic still restored: the list is empty, and everything in the folder is restic's.
    func testKilledBeforeTheFirstMove() throws {
        var aside: SetAside? = try setAside()
        try write("x", XCTUnwrap(aside).folder + "/x.txt")
        aside = nil
        XCTAssertEqual(SetAside.clearLeftovers(store: home.store, place: place, stillInBackup: { _, _ in false }), .init())
        XCTAssertEqual(leftInTheStateFolder, [])
    }

    // MARK: - the disk

    func testADiskThatCannotMoveIsRefused() throws {
        XCTAssertThrowsError(try setAside(canMove: false)) { XCTAssertEqual($0 as? SetAside.Trouble, .diskCannotMove) }
        XCTAssertEqual(leftInTheStateFolder, [])
        XCTAssertTrue(SetAside.diskCanMove(place), "the disk the tests run on")
    }
}
