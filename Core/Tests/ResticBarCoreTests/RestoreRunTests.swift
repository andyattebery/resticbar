import XCTest
@testable import ResticBarCore

/// `restore check` and `restore write` against the stand-in for restic, which "restores" by copying a folder the test made.
/// What only restic can show is in `RealRestoreTests`.
final class RestoreRunTests: XCTestCase {
    private let backup = "0123abcd", before = "4567abcd"
    /// Where the folder was when it was backed up.
    private let inBackup = "/was/Projects"
    private var home: TestHome!
    private var call: HelperCall!
    private var source: String!
    private var place: String!
    private var awake = FakeKeepAwake()

    override func setUpWithError() throws {
        home = try TestHome()
        call = HelperCall(home)
        // As the disk has it: `URL` leaves /private out, and restic and the Mac's own listing don't.
        let root = String(cString: realpath(home.root.path, nil))
        source = root + "/source"
        place = root + "/place"
        for folder in [source!, place!] { XCTAssertEqual(mkdir(folder, 0o755), 0) }
        // restic lists a backup by the file of its name, and restores with the copy of the folder.
        try home.fake("ls.run", #"for id in 0123abcd 4567abcd; do case " $* " in *" $id "*) cat "$(dirname "$0")/list.$id" 2>/dev/null ;; esac; done"#)
        try home.fake("restore.run", """
            D=$(dirname "$0"); T=""; P=""
            for a in "$@"; do [ "$P" = --target ] && T=$a; P=$a; done
            case " $* " in
              *" --overwrite if-changed "*) cat "$D/dry" ;;
              *" --overwrite always "*) cat "$D/compared" ;;
              *) cp -Rp "\(source!)/." "$T/"; [ -f "$D/meanwhile" ] && /bin/bash "$D/meanwhile" "$T"; cat "$D/written" ;;
            esac
            """)
    }

    override func tearDown() { home.remove() }

    // MARK: - making a backup

    private func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: PathText.parent(path), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func text(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }

    private func stamp(_ time: FileTime) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(time.seconds))).dropLast() + String(format: ".%09dZ", time.nanoseconds)
    }

    private func node(_ path: String, _ look: FileLook, type: String? = nil) -> String {
        let types: [ItemKind: String] = [.file: "file", .folder: "dir", .link: "symlink", .other: "fifo"]
        let object: [String: Any] = ["message_type": "node", "path": path, "type": type ?? types[look.kind]!, "size": look.size,
                                     "mtime": stamp(look.modified), "ctime": stamp(look.changed)]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]), as: UTF8.self) + "\n"
    }

    /// Everything in the folder, folders first.
    private func tree(_ root: String) -> [String] {
        var found: [String] = []
        func walk(_ relative: String) {
            for name in (OpenFolder(path: root + relative)?.names ?? []).sorted() {
                found.append(relative + "/" + name)
                if FileLook.at(root + relative + "/" + name).look?.kind == .folder { walk(relative + "/" + name) }
            }
        }
        walk("")
        return found
    }

    private func named(_ action: String, _ item: String) -> String {
        let object = ["message_type": "verbose_status", "action": action, "item": item]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]), as: UTF8.self) + "\n"
    }

    private let summary = #"{"message_type":"summary","total_files":9,"files_restored":9}"# + "\n"

    /// Has restic know the source as the backup, all of it or these, and say what it would say.
    private func makeBackup(only: [String]? = nil) throws {
        let all = tree(source).filter { path in only?.contains { PathText.isWithin(path, $0) } ?? true }
        try home.fake("list.\(backup)", all.map { node(inBackup + $0, FileLook.at(source + $0).look!) }.joined())
        let dry = all.map { path -> String in
            let mine = text(place + path)
            return named(FileLook.at(source + path).look?.kind != .file || mine == nil ? "restored" : mine == text(source + path) ? "unchanged" : "updated", path)
        }
        try home.fake("dry", dry.joined() + summary)
        try home.fake("written", all.map { named("restored", $0) }.joined() + summary)
    }

    /// The backup that was made before, with these files of the Mac as they are now.
    private func makeBackupBefore(_ paths: [String]) throws {
        try home.fake("list.\(before)", paths.map { node($0, FileLook.at($0).look!) }.joined())
    }

    private func request(_ items: [String], new: Bool = false, at place: String? = nil, replace: [String]? = nil) -> String {
        let request = RestoreRequest(backup: backup, items: items.map { inBackup + $0 }, place: place ?? self.place, new: new,
                                     replace: replace?.map { self.place + $0 }, before: replace == nil ? nil : before)
        return String(decoding: try! JSONEncoder().encode(request), as: UTF8.self)
    }

    private func check(_ items: [String], new: Bool = false, at place: String? = nil) -> Int32? {
        call.lines = []
        return call.run(["restore", "check"], request: request(items, new: new, at: place))
    }

    /// `restore write` with stand-ins for the power and the disk.
    private func restore(_ items: [String], new: Bool = false, at place: String? = nil, replace: [String]? = nil, canMove: Bool = true, heartbeat: TimeInterval = 5,
                         _ prepare: (RestoreRun) -> Void = { _ in }) throws -> Int32 {
        call.lines = []
        let lines = call.writer
        lines.onGone = { self.call.cancellation.cancel() }
        let session = ResticSession(settings: try home.settings(), access: try RepositoryAccess.read(from: home.secrets).get(), environment: nil,
                                    cancellation: call.cancellation, lines: lines, complain: call.complain)
        let run = RestoreRun(request: try RestoreRequest.read(Data(request(items, new: new, at: place, replace: replace).utf8)), session: session,
                             locations: home.locations, power: FakePower(), keepAwake: awake, heartbeat: heartbeat, canMove: { _ in canMove })
        prepare(run)
        return run.write()
    }

    /// The results, as "restored /a.txt" and "leftAlone /b why".
    private func results(at place: String? = nil) -> [String] {
        call.lines.filter { $0.type == .result }.map { line in
            [line.result!.rawValue, PathText.relative(line.path!, to: place ?? self.place)!, line.why].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func counts() -> [Int?] {
        let line = call.lines.first { $0.type == .counts }
        return [line?.missing, line?.unchanged, line?.different, line?.kept, line?.leftAlone]
    }

    private var writes: Int { home.calls().filter { $0.hasPrefix("restore ") && !$0.contains("--dry-run") }.count }
    private var setAside: [String] { (OpenFolder(path: home.store.restoringFolder.path)?.names ?? []) }

    // MARK: - the check

    func testWhatIsThereAlready() throws {
        try write("same", source + "/notes/same.txt")
        try write("the backup's", source + "/notes/differs.txt")
        try write("missing", source + "/notes/missing.txt")
        try write("in", source + "/notes/new folder/in.txt")
        try write("spelled", source + "/notes/Spelled.txt")
        // Another kind of thing at the place.
        try write("in", source + "/notes/a folder/in.txt")
        try write("in", source + "/notes/a folder/deep/in.txt")
        try write("in", source + "/notes/by a link/in.txt")
        try write("a file", source + "/notes/a file")
        try write("same", place + "/notes/same.txt")
        try write("mine", place + "/notes/differs.txt")
        try write("spelled", place + "/notes/SPELLED.TXT")
        try write("mine", place + "/notes/a folder")
        try write("mine", place + "/notes/a file/mine.txt")
        try write("mine", home.root.path + "/elsewhere/in.txt")
        symlink(home.root.path + "/elsewhere", place + "/notes/by a link")
        try write("mine", place + "/notes/mine.txt")
        try write("mine", place + "/notes/my folder/deep/mine.txt")
        symlink("/nowhere", place + "/notes/my link")
        try write("not selected", place + "/beside.txt")
        try makeBackup()
        let state = tree(place)
        XCTAssertEqual(check(["/notes"]), 0)
        XCTAssertEqual(counts(), [2, 2, 1, 3, 3])
        func paths(_ type: HelperLine.Kind) -> [String] { call.lines.filter { $0.type == type }.map { PathText.relative($0.path!, to: place + "/notes")! } }
        XCTAssertEqual(paths(.different), ["/differs.txt"])
        XCTAssertEqual(paths(.kept).sorted(), ["/mine.txt", "/my folder/deep/mine.txt", "/my link"])
        XCTAssertEqual(paths(.leftAlone), ["/a file", "/a folder", "/by a link"])
        XCTAssertEqual(call.lines.filter { $0.type == .leftAlone }.map { $0.below }, [0, 2, 1])
        XCTAssertEqual(call.lines.filter { $0.type == .leftAlone }.map { $0.why }, ["otherKind", "otherKind", "otherKind"])
        XCTAssertEqual(call.lines.last?.files, 9)
        XCTAssertEqual(tree(place), state)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(setAside, [])
    }

    func testALinkOnTheWayToAnItem() throws {
        try write("x", source + "/a/b/x.txt")
        try makeBackup(only: ["/a/b/x.txt"])
        mkdir(home.root.path + "/elsewhere", 0o755)
        symlink(home.root.path + "/elsewhere", place + "/a")
        try write("y", source + "/y.txt")
        try home.fake("list.\(backup)", ["/a/b/x.txt", "/y.txt"].map { node(inBackup + $0, FileLook.at(source + $0).look!) }.joined())
        try home.fake("dry", ["/a/b/x.txt", "/a/b", "/a", "/y.txt"].map { named("restored", $0) }.joined() + summary)
        XCTAssertEqual(check(["/a/b/x.txt", "/y.txt"]), 0)
        XCTAssertEqual(counts(), [1, 0, 0, 0, 1])
        XCTAssertEqual(call.lines.first { $0.type == .leftAlone }?.path, place + "/a")
    }

    /// restic compares neither a second name of a file nor one that it can't read: size and date decide then.
    func testAFileThatResticDidNotCompare() throws {
        for name in ["same", "other date"] {
            try write("x", source + "/\(name)")
            try FileManager.default.copyItem(atPath: source + "/\(name)", toPath: place + "/\(name)")
        }
        utimes(place + "/other date", nil)
        try makeBackup()
        try home.fake("dry", ["/same", "/other date"].map { named("restored", $0) }.joined() + summary)
        XCTAssertEqual(check(["/same", "/other date"]), 0)
        XCTAssertEqual(counts(), [0, 1, 1, 0, 0])
    }

    func testLinksAndASocket() throws {
        for (name, mine) in [("same", "to"), ("other", "elsewhere")] {
            symlink("to", source + "/" + name)
            symlink(mine, place + "/" + name)
        }
        try makeBackup()
        let nodes = ["same", "other"].map { node(inBackup + "/" + $0, FileLook.at(source + "/" + $0).look!) }
        try home.fake("list.\(backup)", nodes.joined() + node(inBackup + "/socket", FileLook.at(source + "/same").look!, type: "socket"))
        try home.fake("find.stdout", #"[{"matches":[{"path":"\#(inBackup)/other","type":"symlink","linktarget":"to"},{"path":"\#(inBackup)/same","type":"symlink","linktarget":"to"}],"hits":2,"snapshot":"0123abcd"}]"#)
        XCTAssertEqual(check(["/same", "/other", "/socket"]), 0)
        XCTAssertEqual(counts(), [0, 1, 0, 0, 2])
        XCTAssertEqual(call.lines.filter { $0.type == .leftAlone }.map { $0.why! }.sorted(), ["cantBeRestored", "link"])
    }

    // MARK: - what is refused

    private func assertRefused(_ code: Int32?, _ words: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(code, 43, file: file, line: line)
        let why = call.lines.first { $0.type == .refused }?.why ?? ""
        XCTAssertTrue(why.contains(words), why, file: file, line: line)
        XCTAssertEqual(writes, 0, file: file, line: line)
        XCTAssertEqual(setAside, [], file: file, line: line)
    }

    func testAPlaceThatCannotBe() throws {
        try write("x", source + "/x.txt")
        try makeBackup()
        assertRefused(try restore(["/x.txt"], at: place + "/none"), "isn't there")
        try write("a file", place + "/file")
        assertRefused(try restore(["/x.txt"], at: place + "/file"), "isn't a folder")
        assertRefused(try restore(["/x.txt"], new: true), "is there already")
        assertRefused(try restore(["/x.txt"], at: home.locations.supportFolder.path), "~/Library")
        assertRefused(try restore(["/x.txt"], new: true, at: home.locations.supportFolder.path + "/new"), "~/Library")
        assertRefused(try restore(["/x.txt"], canMove: false), "only a new folder")
        assertRefused(try restore(["/none"]), "isn't in this backup")
        XCTAssertEqual(tree(place), ["/file"])
        // An item that is the folder above it.
        assertRefused(try restore(["/" + home.root.lastPathComponent], at: PathText.parent(home.root.path)), "~/Library")
    }

    func testADryRunThatIsNotWhatWasSelected() throws {
        try write("x", source + "/x.txt")
        try write("y", source + "/y.txt")
        for (dry, words) in [
            (named("restored", "/x.txt"), "wouldn't restore /y.txt"),
            (["/x.txt", "/y.txt", "/z.txt"].map { named("restored", $0) }.joined(), "also restore /z.txt"),
            (["/x.txt", "/y.txt"].map { named("restored", $0) }.joined() + named("deleted", "/mine"), "doesn't know"),
            (["/x.txt", "/y.txt"].map { named("restored", $0) }.joined() + #"{"message_type":"another"}"# + "\n", "doesn't know"),
            (["/x.txt", "/y.txt"].map { named("restored", $0) }.joined() + "some text\n", "doesn't know"),
        ] {
            try makeBackup()
            try home.fake("dry", dry + summary)
            assertRefused(try restore(["/x.txt", "/y.txt"]), words)
            assertRefused(check(["/x.txt", "/y.txt"]), words)
        }
    }

    func testASecondRestoreIsRefused() throws {
        try write("x", source + "/x.txt")
        try makeBackup()
        try home.store.makeFolder()
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        assertRefused(try restore(["/x.txt"]), "another restore")
        XCTAssertTrue(home.calls().isEmpty)
        held.unlock()
        XCTAssertEqual(try restore(["/x.txt"]), 0)
    }

    // MARK: - what is missing

    func testWhatIsMissingIsMovedToItsPlace() throws {
        try write("a", source + "/notes/a.txt")
        try write("deep", source + "/notes/new/deep/b.txt")
        mkdir(source + "/notes/empty", 0o700)
        try write("the backup's", source + "/notes/differs.txt")
        try write("in", source + "/notes/a folder/in.txt")
        try write("mine", place + "/notes/differs.txt")
        try write("mine", place + "/notes/a folder")
        try makeBackup()
        XCTAssertEqual(try restore(["/notes"]), 0)
        XCTAssertEqual(results(), ["leftAlone /notes/a folder otherKind", "restored /notes/a.txt", "restored /notes/new/deep/b.txt"])
        XCTAssertEqual(text(place + "/notes/new/deep/b.txt"), "deep")
        XCTAssertEqual(FileLook.at(place + "/notes/empty").look?.mode, 0o700)
        XCTAssertEqual(text(place + "/notes/differs.txt"), "mine")
        XCTAssertEqual(text(place + "/notes/a folder"), "mine")
        // By name, the topmost that is missing: nothing that is there.
        let written = try XCTUnwrap(home.calls().last { $0.contains("--verify") })
        XCTAssertTrue(written.contains("--include /notes/a.txt --include /notes/empty --include /notes/new \(backup):\(inBackup)"), written)
        XCTAssertFalse(written.contains(place), written)
        XCTAssertEqual(setAside, [])
        let end = try XCTUnwrap(call.lines.last)
        XCTAssertEqual([end.failed, end.unfinished, end.leftAlone, end.replaced, end.restored], [0, 0, 1, 0, 2])
        let phases = call.lines.compactMap { $0.phase }
        XCTAssertEqual(phases, [.preparing, .waiting, .restoring, .checking, .moving])
        XCTAssertEqual([awake.begun, awake.ended], [1, 1])
        XCTAssertTrue(home.log().contains("- restore from 0123abcd of \(inBackup)/notes to \(place!): 2 restored, 0 replaced, 1 left alone, 0 failed, 0 unfinished, exit code 0"), home.log())
        // Once more: there is nothing to do, and restic isn't started to write.
        let writes = writes
        try makeBackup()
        XCTAssertEqual(try restore(["/notes"]), 0)
        XCTAssertEqual(results(), ["leftAlone /notes/a folder otherKind"])
        XCTAssertEqual(self.writes, writes)
    }

    /// A folder on the way is missing itself, and isn't selected: what else was in it isn't asked for.
    func testAFolderOnTheWayThatIsMissing() throws {
        try write("x", source + "/a/b/x.txt")
        try write("y", source + "/y.txt")
        try home.fake("list.\(backup)", ["/a/b/x.txt", "/y.txt"].map { node(inBackup + $0, FileLook.at(source + $0).look!) }.joined())
        let lines = ["/a/b/x.txt", "/a/b", "/a", "/y.txt"].map { named("restored", $0) }.joined() + summary
        try home.fake("dry", lines)
        try home.fake("written", lines)
        XCTAssertEqual(try restore(["/a/b/x.txt", "/y.txt"]), 0)
        XCTAssertEqual(results(), ["restored /a/b/x.txt", "restored /y.txt"])
        XCTAssertEqual(text(place + "/a/b/x.txt"), "x")
        XCTAssertTrue(home.calls().last!.contains("--include /a/b/x.txt --include /y.txt "), home.calls().last!)
    }

    func testWhatAppearsMeanwhileStays() throws {
        try write("a", source + "/a.txt")
        try write("in", source + "/new/in.txt")
        try makeBackup()
        try home.fake("meanwhile", "echo mine > '\(place!)/a.txt'; mkdir '\(place!)/new'")
        XCTAssertEqual(try restore(["/a.txt", "/new"]), 0)
        XCTAssertEqual(results(), ["leftAlone /a.txt appeared", "leftAlone /new/in.txt appeared"])
        XCTAssertEqual(text(place + "/a.txt"), "mine\n")
        XCTAssertEqual(tree(place), ["/a.txt", "/new"])
        XCTAssertEqual(setAside, [])
    }

    // MARK: - errors

    /// restic's own count says that all files were restored, also those it names in an error.
    func testAFileWithAnErrorIsNotMoved() throws {
        for name in ["good.txt", "bad.txt", "unchecked.txt", "folder/good.txt", "folder/bad.txt"] { try write(name, source + "/" + name) }
        try makeBackup()
        let error = #"{"message_type":"error","error":{"message":"no space"},"during":"restore","item":"/bad.txt"}"# + "\n"
            + #"{"message_type":"error","error":{"message":"no space"},"during":"restore","item":"/folder/bad.txt"}"# + "\n"
        try home.fake("restore.stderr", error)
        // After an error restic ends without its check, so a run that writes nothing has to call a file unchanged.
        try home.fake("compared", ["/good.txt", "/bad.txt", "/folder/good.txt", "/folder/bad.txt"].map { named("unchanged", $0) }.joined()
            + named("updated", "/unchecked.txt") + summary)
        try home.fake("restore.2.exit", "1")
        XCTAssertEqual(try restore(["/good.txt", "/bad.txt", "/unchecked.txt", "/folder"]), 1)
        XCTAssertEqual(results(), ["failed /bad.txt no space", "failed /folder/bad.txt no space", "failed /unchecked.txt it couldn't be checked",
                                   "restored /folder/good.txt", "restored /good.txt"])
        XCTAssertEqual(tree(place), ["/folder", "/folder/good.txt", "/good.txt"])
        XCTAssertEqual(setAside, [])
        XCTAssertTrue(home.calls().last!.contains("--dry-run --overwrite always"))
    }

    /// restic ended well, and a file isn't there, or isn't whole.
    func testAFolderThatCameIncomplete() throws {
        for name in ["folder/a.txt", "folder/b.txt", "folder/c.txt"] { try write(name, source + "/" + name) }
        try makeBackup()
        try home.fake("meanwhile", #"rm "$1/folder/b.txt"; echo x > "$1/folder/c.txt""#)
        XCTAssertEqual(try restore(["/folder"]), 1)
        XCTAssertEqual(results(), ["failed /folder/b.txt what restic restored isn't what the backup has", "failed /folder/c.txt what restic restored isn't what the backup has",
                                   "restored /folder/a.txt"])
        XCTAssertEqual(tree(place), ["/folder", "/folder/a.txt"])
    }

    func testWithoutASummaryNothingIsMoved() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("written", named("restored", "/a.txt"))
        for code in ["0", "1"] {
            try home.fake("restore.count", "")
            try home.fake("restore.2.exit", code)
            XCTAssertEqual(try restore(["/a.txt"]), 1)
            XCTAssertEqual(results(), ["failed /a.txt restic didn't finish"])
            XCTAssertEqual(tree(place), [])
            XCTAssertEqual(setAside, [])
        }
    }

    func testARepositoryThatStaysLocked() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("written", "")
        try home.fake("restore.2.exit", "11")
        try home.fake("restore.2.stderr", fixture: "restore-locked.stderr")
        XCTAssertEqual(try restore(["/a.txt"]), 11)
        XCTAssertEqual(call.lines.compactMap { $0.phase }, [.preparing, .waiting])
        XCTAssertTrue(call.complaints.last?.contains("already locked") ?? false)
        XCTAssertNil(call.lines.first { $0.type == .end })
        XCTAssertEqual(setAside, [])
        // A new folder that restic never wrote into goes again.
        try home.fake("restore.count", "")
        try home.fake("restore.run", #"case " $* " in *" --dry-run "*) cat "$(dirname "$0")/dry" ;; esac"#)
        XCTAssertEqual(try restore(["/a.txt"], new: true, at: place + "/new"), 11)
        XCTAssertEqual(tree(place), [])
    }

    // MARK: - a new folder

    func testANewFolder() throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        try makeBackup()
        let new = home.root.path + "/Restored/2026-01-05 15-00 Home"
        XCTAssertEqual(check(["/notes"], new: true, at: new), 0)
        XCTAssertEqual(counts(), [2, 0, 0, 0, 0])
        XCTAssertEqual(FileLook.at(new), .missing)
        try home.fake("restore.count", "")
        try home.fake("restore.stderr", #"{"message_type":"error","error":{"message":"no space"},"during":"restore","item":"/notes/b.txt"}"# + "\n")
        try home.fake("restore.2.exit", "1")
        try home.fake("compared", named("unchanged", "/notes/a.txt") + summary)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 1)
        XCTAssertEqual(results(at: new), ["failed /notes/b.txt no space", "restored /notes/a.txt"])
        XCTAssertEqual(text(new + "/notes/a.txt"), "a")
        XCTAssertTrue(home.calls().contains { $0.contains("--verify") && $0.contains("--target \(new)") })
        XCTAssertEqual(setAside, [])
    }

    /// Of the folders above a new one only the last is made.
    func testAMistypedPathMakesNoFolders() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        assertRefused(try restore(["/a.txt"], new: true, at: place + "/one/two/new"), "No such file")
        XCTAssertEqual(tree(place), [])
    }

    func testANewFolderThatAppearsBeforeResticStarts() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        let new = home.root.path + "/new"
        // After the look at the place, while the dry run runs.
        try home.fake("restore.run", #"mkdir '\#(new)'; echo mine > '\#(new)/a.txt'; cat "$(dirname "$0")/dry""#)
        assertRefused(try restore(["/a.txt"], new: true, at: new), "File exists")
        XCTAssertEqual(text(new + "/a.txt"), "mine\n")
    }

    // MARK: - what is replaced

    /// A file that differs, at the place and in the backup.
    private func differing(_ names: [String]) throws {
        for name in names {
            try write("the backup's", source + "/" + name)
            try write("mine", place + "/" + name)
        }
        try makeBackup()
    }

    func testOnlyWhatTheBackupBeforeHoldsIsReplaced() throws {
        let names = ["good.txt", "content.txt", "absent.txt", "locked.txt", "date.txt", "tag.txt", "not asked.txt"]
        try differing(names)
        try write("same", source + "/same.txt")
        try write("same", place + "/same.txt")
        try write("missing", source + "/missing.txt")
        chflags(place + "/locked.txt", UInt32(UF_IMMUTABLE))
        defer { chflags(place + "/locked.txt", 0) }
        try makeBackup()
        try makeBackupBefore(names.filter { $0 != "absent.txt" }.map { place + "/" + $0 })
        // One nanosecond earlier.
        let look = try XCTUnwrap(FileLook.at(place + "/date.txt").look)
        let list = try XCTUnwrap(text(home.resticFolder.path + "/list.\(before)"))
        var earlier = look
        earlier.modified.nanoseconds += look.modified.nanoseconds == 0 ? 1 : -1
        try home.fake("list.\(before)", list.replacingOccurrences(of: node(place + "/date.txt", look), with: node(place + "/date.txt", earlier)))
        Thread.sleep(forTimeInterval: 0.002)
        setxattr(place + "/tag.txt", "com.example.tag", "x", 1, 0, 0)
        // Another content of the same size, with the date put back.
        var times = stat()
        lstat(place + "/content.txt", &times)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: place + "/content.txt"))
        handle.write(Data("MINE".utf8))
        try handle.close()
        var both = [times.st_atimespec, times.st_mtimespec]
        utimensat(AT_FDCWD, place + "/content.txt", &both, 0)

        let asked = (names + ["same.txt", "missing.txt"]).filter { $0 != "not asked.txt" }.map { "/" + $0 }
        XCTAssertEqual(try restore(asked + ["/not asked.txt"], replace: asked), 0)
        XCTAssertEqual(results(), ["leftAlone /absent.txt notInTheBackupBefore", "leftAlone /content.txt notInTheBackupBefore", "leftAlone /date.txt notInTheBackupBefore",
                                   "leftAlone /locked.txt locked", "leftAlone /missing.txt gone", "leftAlone /same.txt unchanged",
                                   "leftAlone /tag.txt notInTheBackupBefore", "replaced /good.txt"])
        XCTAssertEqual(text(place + "/good.txt"), "the backup's")
        for name in ["absent.txt", "date.txt", "locked.txt", "tag.txt", "not asked.txt"] { XCTAssertEqual(text(place + "/" + name), "mine", name) }
        XCTAssertEqual(text(place + "/content.txt"), "MINE")
        // restic is asked for that file alone.
        let written = home.calls().last { $0.contains("--verify") } ?? ""
        XCTAssertTrue(written.contains("--include /good.txt \(backup):"), written)
        XCTAssertEqual(FileLook.at(place + "/missing.txt"), .missing)
        XCTAssertEqual(setAside, [])
    }

    func testAFileThatChangesWhileResticRestores() throws {
        try differing(["a.txt", "b.txt"])
        try makeBackupBefore([place + "/a.txt", place + "/b.txt"])
        try home.fake("meanwhile", "echo 'mine, changed' > '\(place!)/a.txt'")
        XCTAssertEqual(try restore(["/a.txt", "/b.txt"], replace: ["/a.txt", "/b.txt"]), 0)
        XCTAssertEqual(results(), ["leftAlone /a.txt changedMeanwhile", "replaced /b.txt"])
        XCTAssertEqual(text(place + "/a.txt"), "mine, changed\n")
        XCTAssertEqual(setAside, [])
    }

    func testANameInOtherLettersIsLookedUpAsTheMacSpellsIt() throws {
        try write("the backup's", source + "/notes/Plan.md")
        try write("mine", place + "/Notes/plan.MD")
        try makeBackup()
        try home.fake("dry", named("restored", "/notes") + named("updated", "/notes/Plan.md") + summary)
        try makeBackupBefore([place + "/Notes/plan.MD"])
        XCTAssertEqual(try restore(["/notes"], replace: ["/notes/Plan.md"]), 0)
        XCTAssertEqual(results(), ["replaced /notes/Plan.md"])
        XCTAssertEqual(tree(place), ["/Notes", "/Notes/plan.MD"])
        XCTAssertEqual(text(place + "/Notes/plan.MD"), "the backup's")
    }

    func testWhatIsNotAFileOfTheSelectionIsRefused() throws {
        try differing(["notes/a.txt"])
        for path in ["/notes", "/other.txt"] { assertRefused(try restore(["/notes"], replace: [path]), "isn't a file of what is selected") }
    }

    /// A program that has the file open writes on after the exchange: that version is in no backup, so it is kept, and named also
    /// by the next restore.
    func testAVersionThatIsInNoBackupIsKeptAndNamed() throws {
        try differing(["a.txt"])
        try makeBackupBefore([place + "/a.txt"])
        let open = try XCTUnwrap(FileHandle(forWritingAtPath: place + "/a.txt"))
        _ = try restore(["/a.txt"], replace: ["/a.txt"]) { run in
            run.onStep = { step in
                guard step == .exchanged else { return }
                open.write(Data("mine, written later".utf8))
                throw TestFailure(what: "stopped")
            }
        }
        try open.close()
        for again in [false, true] {
            if again { XCTAssertEqual(try restore(["/a.txt"]), 0) }
            let kept = try XCTUnwrap(call.lines.first { $0.type == .keptAside })
            XCTAssertEqual(kept.path, place + "/a.txt")
            XCTAssertEqual(text(try XCTUnwrap(kept.now)), "mine, written later")
        }
        XCTAssertTrue(home.log().contains("a version of \(place!)/a.txt was kept: "))
    }

    /// What a killed helper left is cleared by the next one, if the backup still has the old version.
    func testLeftoversAreClearedByTheNextRestore() throws {
        for isInBackup in [false, true] {
            try write("mine", place + "/a.txt")
            try write("x", source + "/x.txt")
            unlink(place + "/x.txt")
            try makeBackup(only: ["/x.txt"])
            var aside: SetAside? = try SetAside(place: place, store: home.store)
            let folder = try XCTUnwrap(aside?.folder)
            try write("the backup's", folder + "/a.txt")
            let look = try XCTUnwrap(FileLook.at(place + "/a.txt").look)
            XCTAssertEqual(aside?.note([.init(item: "/a.txt", path: place + "/a.txt", size: look.size, modified: look.modified, changed: look.changed, inode: look.inode)], before: before), true)
            try makeBackupBefore(isInBackup ? [place + "/a.txt"] : [])
            XCTAssertEqual(try aside?.replace("/a.txt"), .moved)
            aside = nil
            XCTAssertEqual(try restore(["/x.txt"]), 0)
            XCTAssertEqual(results(), ["restored /x.txt"])
            let kept = call.lines.filter { $0.type == .keptAside }
            XCTAssertEqual(kept.map { $0.path }, isInBackup ? [] : [place + "/a.txt"])
            XCTAssertEqual(text(folder + "/a.txt"), isInBackup ? nil : "mine")
            try? FileManager.default.removeItem(at: home.store.restoringFolder)
        }
        try FileManager.default.createDirectory(at: home.store.restoringFolder.appendingPathComponent("unknown"), withIntermediateDirectories: true)
        unlink(place + "/x.txt")
        XCTAssertEqual(try restore(["/x.txt"]), 0)
        XCTAssertEqual(call.lines.filter { $0.type == .leftover }.map { $0.path }, [home.store.restoringFolder.path + "/unknown"])
    }

    /// restic can wait for hours for a cleanup, and that can remove the very backup that holds the old versions.
    func testABackupBeforeThatIsGoneWhenResticHasEnded() throws {
        try differing(["a.txt"])
        try makeBackupBefore([place + "/a.txt"])
        try home.fake("meanwhile", "rm '\(home.resticFolder.path)/list.\(before)'")
        XCTAssertEqual(try restore(["/a.txt"], replace: ["/a.txt"]), 0)
        XCTAssertEqual(results(), ["leftAlone /a.txt notInTheBackupBefore"])
        XCTAssertEqual(text(place + "/a.txt"), "mine")
        XCTAssertEqual(setAside, [])
    }

    /// Which is an exit code of its own with the real restic.
    func testABackupBeforeThatCannotBeReadAgain() throws {
        try differing(["a.txt"])
        try makeBackupBefore([place + "/a.txt"])
        try home.fake("meanwhile", "echo 1 > '\(home.resticFolder.path)/ls.exit'")
        XCTAssertEqual(try restore(["/a.txt"], replace: ["/a.txt"]), 1)
        XCTAssertEqual(results(), ["failed /a.txt the backup that holds it couldn't be read again"])
        XCTAssertEqual(call.lines.last?.type, .end)
        XCTAssertEqual(text(place + "/a.txt"), "mine")
        XCTAssertEqual(setAside, [])
        XCTAssertTrue(home.log().contains("1 failed, 0 unfinished, exit code 1"))
    }

    func testADiskThatDoesNotWriteWhatWasRestored() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        XCTAssertEqual(try restore(["/a.txt"]) { $0.flush = { _ in false } }, 1)
        XCTAssertEqual(results(), ["failed /a.txt what was restored couldn't be written to the disk"])
        XCTAssertEqual(tree(place), [])
        XCTAssertEqual(setAside, [])
    }

    func testAPlaceThatWasMovedAwayMeanwhile() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("meanwhile", "mv '\(place!)' '\(place!) moved'; mkdir '\(place!)'")
        XCTAssertEqual(try restore(["/a.txt"]), 1)
        XCTAssertEqual(results(), ["failed /a.txt the folder to restore to was moved or replaced meanwhile"])
        XCTAssertEqual(tree(place) + tree(place + " moved"), [])
    }

    func testAnEmptyFolderThatCannotBeMovedIsSaid() throws {
        try FileManager.default.createDirectory(atPath: source + "/closed/empty", withIntermediateDirectories: true)
        mkdir(place + "/closed", 0o555)
        defer { chmod(place + "/closed", 0o755) }
        try makeBackup()
        XCTAssertEqual(try restore(["/closed"]), 1)
        XCTAssertEqual(results(), ["failed /closed/empty Permission denied"])
    }

    /// From a disk that tells the two apart, to one that doesn't. Its rule isn't just upper and lower case.
    func testTwoNamesThatThisDiskCannotTellApart() throws {
        for (one, other) in [("A.txt", "a.txt"), ("ς.txt", "σ.txt")] {
            try write("one", source + "/top/" + one)
            let look = try XCTUnwrap(FileLook.at(source + "/top/" + one).look)
            try home.fake("list.\(backup)", node(inBackup + "/top", FileLook.at(source + "/top").look!) + node(inBackup + "/top/" + one, look) + node(inBackup + "/top/" + other, look))
            let lines = ["/top/" + one, "/top/" + other, "/top"].map { named("restored", $0) }.joined() + summary
            try home.fake("dry", lines)
            try home.fake("written", lines)
            XCTAssertEqual(try restore(["/top"]), 1)
            XCTAssertEqual(results().filter { $0.hasPrefix("failed /top/") }.count, 2, "\(results())")
            XCTAssertEqual(tree(place), ["/top"])
            for path in [source + "/top/" + one, place + "/top"] { try FileManager.default.removeItem(atPath: path) }
        }
    }

    // MARK: - stopping

    func testACancelWhileResticRestores() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("restore.2.hold", "")
        call.onLine = { line in if line.phase == .waiting { DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.call.cancellation.cancel() } } }
        XCTAssertEqual(try restore(["/a.txt"]), 130)
        XCTAssertEqual(results(), ["unfinished /a.txt restic didn't finish"])
        XCTAssertEqual(home.calls().last, "INT")
        XCTAssertEqual(tree(place), [])
        XCTAssertEqual(setAside, [])
    }

    /// After restic's summary the check still runs, or the moves have begun.
    func testACancelAfterTheSummaryMovesNothing() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        call.onLine = { if $0.phase == .checking { self.call.cancellation.cancel() } }
        XCTAssertEqual(try restore(["/a.txt"]), 130)
        XCTAssertEqual(tree(place), [])
        XCTAssertEqual(setAside, [])
    }

    func testACancelDuringTheMovesLeavesWholeFiles() throws {
        try differing(["a.txt", "b.txt", "c.txt"])
        let all = ["/a.txt", "/b.txt", "/c.txt"]
        try makeBackupBefore(all.map { place + $0 })
        var exchanges = 0
        XCTAssertEqual(try restore(all, replace: all) { run in
            run.onStep = { step in
                if step == .exchanged { exchanges += 1 }
                if exchanges == 2 { self.call.cancellation.cancel() }
            }
        }, 130)
        XCTAssertEqual(results(), ["unfinished /c.txt", "replaced /a.txt", "replaced /b.txt"])
        XCTAssertEqual(all.map { text(place + $0) }, ["the backup's", "the backup's", "mine"])
        XCTAssertEqual(setAside, [])
    }

    func testACancelWhilePreparing() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        call.onLine = { if $0.phase == .preparing { self.call.cancellation.cancel() } }
        XCTAssertEqual(try restore(["/a.txt"]), 130)
        XCTAssertTrue(home.calls().isEmpty)
    }

    /// restic says nothing while it waits for a lock. The line that is said again is what notices that the app is gone.
    func testAnAppThatIsGoneIsNoticedWhileNothingIsPrinted() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("restore.2.hold", "")
        try home.fake("restore.run", #"case " $* " in *" --dry-run "*) cat "$(dirname "$0")/dry" ;; esac"#)
        call.onLine = { if $0.phase == .waiting { self.call.isRead = false } }
        let start = Date()
        XCTAssertEqual(try restore(["/a.txt"], heartbeat: 0.3), 130)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
        XCTAssertEqual(home.calls().last, "INT")
        XCTAssertEqual(setAside, [])
        XCTAssertEqual(tree(place), [])
    }
}
