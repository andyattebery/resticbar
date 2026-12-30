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
              *" --dry-run "*) cat "$D/compared" ;;
              *) cp -Rp "\(source!)/." "$T/"; [ -f "$D/meanwhile" ] && /bin/bash "$D/meanwhile" "$T"
                 F="$D/written"; case " $* " in *" --overwrite always "*) [ -f "$D/finished" ] && F="$D/finished" ;; esac; cat "$F" ;;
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

    private func request(_ items: [String], new: Bool = false, at place: String? = nil, replace: [String]? = nil, finish: Bool = false) -> String {
        let request = RestoreRequest(backup: backup, items: items.map { inBackup + $0 }, place: place ?? self.place, new: new,
                                     replace: replace?.map { self.place + $0 }, before: replace == nil ? nil : before, finish: finish ? true : nil)
        return String(decoding: try! JSONEncoder().encode(request), as: UTF8.self)
    }

    private func check(_ items: [String], new: Bool = false, at place: String? = nil, finish: Bool = false) -> Int32? {
        call.lines = []
        return call.run(["restore", "check"], request: request(items, new: new, at: place, finish: finish))
    }

    /// `restore write` with stand-ins for the power and the disk.
    private func restore(_ items: [String], new: Bool = false, at place: String? = nil, replace: [String]? = nil, finish: Bool = false, canMove: Bool = true,
                         heartbeat: TimeInterval = 5, _ prepare: (RestoreRun) -> Void = { _ in }) throws -> Int32 {
        call.lines = []
        let lines = call.writer
        lines.onGone = { self.call.cancellation.cancel() }
        let session = ResticSession(settings: try home.settings(), access: try RepositoryAccess.read(from: home.secrets).get(), environment: nil,
                                    cancellation: call.cancellation, lines: lines, complain: call.complain)
        let run = RestoreRun(request: try RestoreRequest.read(Data(request(items, new: new, at: place, replace: replace, finish: finish).utf8)), session: session,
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
        XCTAssertEqual(results(), ["failed /bad.txt no space", "failed /folder/bad.txt no space", "failed /unchecked.txt not verified",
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
        XCTAssertEqual(results(), ["failed /folder/b.txt doesn't match backup", "failed /folder/c.txt doesn't match backup",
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
            XCTAssertEqual(results(), ["failed /a.txt interrupted"])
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
        XCTAssertEqual(results(), ["failed /a.txt can't read backup"])
        XCTAssertEqual(call.lines.last?.type, .end)
        XCTAssertEqual(text(place + "/a.txt"), "mine")
        XCTAssertEqual(setAside, [])
        XCTAssertTrue(home.log().contains("1 failed, 0 unfinished, exit code 1"))
    }

    func testADiskThatDoesNotWriteWhatWasRestored() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        XCTAssertEqual(try restore(["/a.txt"]) { $0.flush = { _ in false } }, 1)
        XCTAssertEqual(results(), ["failed /a.txt can't write to disk"])
        XCTAssertEqual(tree(place), [])
        XCTAssertEqual(setAside, [])
    }

    func testAPlaceThatWasMovedAwayMeanwhile() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("meanwhile", "mv '\(place!)' '\(place!) moved'; mkdir '\(place!)'")
        XCTAssertEqual(try restore(["/a.txt"]), 1)
        XCTAssertEqual(results(), ["failed /a.txt folder was replaced"])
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
        XCTAssertEqual(results(), ["unfinished /a.txt interrupted"])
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


    // MARK: - the record of a restore into a new folder, and finishing one

    private var record: RestoreRecord? { RestoreRecord.read(store: home.store) }
    private var new: String { home.root.path + "/Restored/new" }

    private func forget(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(atPath: home.resticFolder.path + "/" + name) }
    }

    /// Two files in a folder, restored into a new folder and stopped while restic writes: what restic wrote is there, and the
    /// record. Afterwards restic's calls are counted anew.
    private func stopped(_ items: [String] = ["/notes"]) throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("restore.count", "")
        try home.fake("restore.2.hold", "")
        call.onLine = { line in if line.phase == .waiting { DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.call.cancellation.cancel() } } }
        XCTAssertEqual(try restore(items, new: true, at: new), 130)
        XCTAssertEqual(record?.place, new)
        call = HelperCall(home)
        forget(["restore.2.hold", "calls.log"])
        try home.fake("restore.count", "")
    }

    private func stopWhileResticRuns() {
        call.onLine = { line in if line.phase == .waiting { DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.call.cancellation.cancel() } } }
    }

    /// A stop while restic writes: a file that restic had named, and that is there in the backup's size, is called written,
    /// and every other one not. Each result says where the file is in the backup, and a file's size.
    func testAStopSaysOfEachFileWhetherItsContentWasWritten() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try write("ccc", source + "/notes/c.txt")
        try FileManager.default.createSymbolicLink(atPath: source + "/notes/link", withDestinationPath: "a.txt")
        try makeBackup()
        // restic had named a.txt, c.txt and the link when it was stopped, and c.txt isn't of the backup's size on the disk.
        try home.fake("written", named("restored", "/notes/a.txt") + named("restored", "/notes/c.txt") + named("restored", "/notes/link"))
        try home.fake("meanwhile", #"echo x > "$1/notes/c.txt""#)
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 130)
        XCTAssertEqual(results(at: new), ["unfinished /notes/a.txt written", "unfinished /notes/b.txt notWritten", "unfinished /notes/c.txt notWritten",
                                          "unfinished /notes/link written"])
        let lines = call.lines.filter { $0.type == .result }
        XCTAssertEqual(lines.map { $0.source }, ["a.txt", "b.txt", "c.txt", "link"].map { inBackup + "/notes/" + $0 })
        XCTAssertEqual(lines.map { $0.size }, [1, 2, 3, nil])
        XCTAssertEqual(lines.map { $0.path }, ["a.txt", "b.txt", "c.txt", "link"].map { new + "/notes/" + $0 })
        XCTAssertNotNil(record)
    }

    /// Stopped after restic had ended by itself: dates and permissions are set, and only the check was cut short.
    func testAStopAfterResticsEndSaysThatTheFilesWereNotChecked() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        call.onLine = { if $0.phase == .checking { self.call.cancellation.cancel() } }
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 130)
        XCTAssertEqual(results(at: new), ["unfinished /notes/a.txt unchecked", "unfinished /notes/b.txt unchecked"])
        XCTAssertNotNil(record)
    }

    /// A finish that is stopped says the same of each file: one that restic found whole it has named by then.
    func testAStoppedFinishSaysWhichFilesAreWritten() throws {
        try stopped()
        try home.fake("finished", named("unchanged", "/notes/a.txt"))
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(["/notes"], new: true, at: new, finish: true), 130)
        // b.txt is whole on the disk, from the run before. This finish didn't get to it, and says no more than that.
        XCTAssertEqual(results(at: new), ["unfinished /notes/a.txt written", "unfinished /notes/b.txt notReached"])
    }

    /// restic ended without being stopped and without its summary: each file failed, and says what is known of it.
    func testAResticThatEndedByItselfWithoutASummaryIsAFailureOfEachFile() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("written", named("restored", "/notes/a.txt"))
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 1)
        XCTAssertEqual(results(at: new), ["failed /notes/a.txt written", "failed /notes/b.txt notWritten"])
        XCTAssertEqual(call.lines.first { $0.type == .result }?.size, 1)
        XCTAssertNotNil(record)
    }

    /// More names than one start of restic takes, stopped after the first start's summary: restic's last pass has run for
    /// the first names only, so no file is called checked but for its check.
    func testAStopBetweenTwoStartsOfResticDoesNotSayThatOnlyTheCheckIsMissing() throws {
        let names = (0..<420).map { String(format: "%03d-", $0) + String(repeating: "n", count: 240) + ".txt" }
        XCTAssertEqual(PathText.batches(names.map { inBackup + "/" + $0 }).count, 2)
        for name in names { try write("x", source + "/" + name) }
        try makeBackup()
        var stopped = false
        call.onLine = { line in
            if line.phase == .checking, !stopped {
                stopped = true
                self.call.cancellation.cancel()
            }
        }
        XCTAssertEqual(try restore(names.map { "/" + $0 }, new: true, at: new), 130)
        XCTAssertEqual(Set(call.lines.filter { $0.type == .result }.map { $0.why }), ["written"])
        XCTAssertEqual(Set(call.lines.filter { $0.type == .result }.map { $0.path }).count, 420)
        XCTAssertEqual(call.lines.last?.type, .end)
    }

    /// Stopped while the files are compared with the backup, after a restic that ended with an error: restic had ended by
    /// itself, so dates and permissions are set.
    func testAStopWhileTheFilesAreComparedSaysThatTheyWereNotChecked() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("restore.stderr", #"{"message_type":"error","error":{"message":"chmod"},"during":"restore","item":"/notes"}"# + "\n")
        try home.fake("restore.2.exit", "1")
        try home.fake("compared", named("unchanged", "/notes/a.txt") + named("unchanged", "/notes/b.txt") + summary)
        try home.fake("restore.3.hold", "")
        call.onLine = { line in if line.phase == .checking { DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.call.cancellation.cancel() } } }
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 130)
        XCTAssertEqual(results(at: new), ["unfinished /notes/a.txt unchecked", "unfinished /notes/b.txt unchecked"])
        XCTAssertEqual(home.calls().last, "INT")
    }

    /// `restore look`: what the folder of a restore that didn't finish holds now, file by file, by a look that reads no
    /// content and writes nothing.
    func testALookSaysWhatTheFolderHoldsAndWritesNothing() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try write("ccc", source + "/notes/c.txt")
        try write("dddd", source + "/notes/d.txt")
        try FileManager.default.createSymbolicLink(atPath: source + "/notes/link", withDestinationPath: "a.txt")
        try makeBackup()
        // The folder as a stop left it: one file whole, one in part, one longer than the backup's, one missing, and the link.
        try write("a", new + "/notes/a.txt")
        try write("b", new + "/notes/b.txt")
        try write("cccc", new + "/notes/c.txt")
        try FileManager.default.createSymbolicLink(atPath: new + "/notes/link", withDestinationPath: "a.txt")
        let before = tree(new)
        try home.fake("restore.count", "")
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], new: true, at: new, finish: true)), 0, "\(call.complaints)")
        XCTAssertEqual(results(at: new), ["unfinished /notes/a.txt wholeSize", "unfinished /notes/b.txt partlyThere", "unfinished /notes/c.txt partlyThere",
                                          "unfinished /notes/d.txt notThere", "unfinished /notes/link there"])
        let lines = call.lines.filter { $0.type == .result }
        XCTAssertEqual(lines.map { $0.size }, [1, 2, 3, 4, nil])
        XCTAssertEqual(lines.map { $0.source }, ["a.txt", "b.txt", "c.txt", "d.txt", "link"].map { inBackup + "/notes/" + $0 })
        XCTAssertEqual(call.lines.last?.type, .end)
        XCTAssertEqual(call.lines.last?.unfinished, 5)
        // Nothing was written: no start of restic that writes, the folder as it was, no record, no folder for moves.
        XCTAssertEqual(writes, 0)
        // And no content was read: restic was asked for the backup's listing alone, not to compare the folder with it.
        XCTAssertEqual(home.calls().filter { $0.hasPrefix("restore ") }, [])
        XCTAssertFalse(home.log().contains("restore"), home.log())
        XCTAssertEqual(tree(new), before)
        XCTAssertNil(record)
        XCTAssertEqual(setAside, [])
        // Only of a restore that didn't finish: any other request is refused, and nothing is asked of restic.
        try home.fake("calls.log", "")
        call.lines = []
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], new: true, at: home.root.path + "/Restored/other")), Outcome.exitRefused)
        XCTAssertEqual(home.calls(), [])
        XCTAssertFalse(home.log().contains("refused"), home.log())
        // A folder that is gone is refused too.
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], new: true, at: home.root.path + "/Restored/gone", finish: true)), Outcome.exitRefused)
    }

    /// A look at a folder where a file stands in the place of one of the backup's folders: the files below it aren't there,
    /// and the look says so of each, so that none is missing from the list.
    func testALookCountsTheFilesBelowSomethingThatStandsInTheirWay() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/drafts/b.txt")
        try write("ccc", source + "/notes/drafts/c.txt")
        try makeBackup()
        try write("a", new + "/notes/a.txt")
        try write("mine", new + "/notes/drafts")
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], new: true, at: new, finish: true)), 0, "\(call.complaints)")
        XCTAssertEqual(results(at: new), ["unfinished /notes/a.txt wholeSize", "unfinished /notes/drafts/b.txt notThere", "unfinished /notes/drafts/c.txt notThere"])
        XCTAssertEqual(call.lines.last?.unfinished, 3)
        XCTAssertEqual(text(new + "/notes/drafts"), "mine")
    }

    /// restic said that a file went wrong, and was then stopped: the file failed, with restic's words, whatever is on the disk.
    func testAFileWithAnErrorIsFailedAlsoAfterAStop() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("written", named("restored", "/notes/a.txt") + named("restored", "/notes/b.txt"))
        try home.fake("restore.stderr", #"{"message_type":"error","error":{"message":"no space left on device"},"during":"restore","item":"/notes/b.txt"}"# + "\n")
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 130)
        XCTAssertEqual(results(at: new), ["failed /notes/b.txt no space left on device", "unfinished /notes/a.txt written"])
        XCTAssertNotNil(record)
    }

    /// Two of the backup's names that this disk takes for one: one file is there, and neither name counts as written.
    func testTwoNamesThatTheDiskTakesForOneAreNotCalledWritten() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        let list = home.resticFolder.path + "/list.\(backup)"
        try home.fake("list.\(backup)", text(list)! + node(inBackup + "/notes/A.TXT", FileLook.at(source + "/notes/a.txt").look!))
        try home.fake("dry", text(home.resticFolder.path + "/dry")!.replacingOccurrences(of: summary, with: "") + named("restored", "/notes/A.TXT") + summary)
        try home.fake("written", named("restored", "/notes/a.txt") + named("restored", "/notes/A.TXT") + named("restored", "/notes/b.txt"))
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 130)
        let why = Dictionary(uniqueKeysWithValues: call.lines.filter { $0.type == .result }.map { (PathText.name($0.path!), $0.why!) })
        XCTAssertEqual(why["a.txt"], "notWritten")
        XCTAssertEqual(why["A.TXT"], "notWritten")
        // A file with one name of its own is written all the same.
        XCTAssertEqual(why["b.txt"], "written")
    }

    func testTheRecordIsOnTheDiskWhileResticWritesAndGoesAfterAWholeRestore() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("meanwhile", "cp '\(home.store.restoreFile.path)' \"$(dirname \"$0\")/seen\"")
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let seen = try decoder.decode(RestoreRecord.self, from: try XCTUnwrap(FileManager.default.contents(atPath: home.resticFolder.path + "/seen")))
        let made = try XCTUnwrap(FileLook.at(new).look)
        XCTAssertEqual(seen, RestoreRecord(backup: backup, items: [inBackup + "/notes"], place: new, started: seen.started, files: 2, bytes: 3,
                                           device: made.device, inode: made.inode))
        XCTAssertLessThan(abs(seen.started.timeIntervalSinceNow), 60)
        XCTAssertEqual(results(at: new), ["restored /notes/a.txt", "restored /notes/b.txt"])
        XCTAssertNil(record)
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names?.filter { $0.hasPrefix("restore.json") }, [])
    }

    func testWithoutItsRecordNothingIsRestored() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.store.makeFolder()
        // Something that the record can't be renamed over.
        XCTAssertEqual(mkdir(home.store.restoreFile.path, 0o755), 0)
        assertRefused(try restore(["/a.txt"], new: true, at: new), "record")
        XCTAssertEqual(FileLook.at(new), .missing)
        XCTAssertEqual(FileLook.at(home.store.restoreFile.path).look?.kind, .folder)
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names?.filter { $0.hasPrefix("restore.json") }, ["restore.json"])
    }

    func testTheRecordStaysAfterARestoreThatDidNotFinish() throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        let cases: [(String, Int32, () throws -> Void)] = [
            ("stopped", 130, {
                try self.home.fake("restore.2.hold", "")
                self.call.onLine = { line in if line.phase == .waiting { DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.call.cancellation.cancel() } } }
            }),
            ("ended by a signal", 1, { try self.home.fake("restore.2.kill", "") }),
            ("without a summary", 1, { try self.home.fake("written", self.named("restored", "/notes/a.txt") + self.named("restored", "/notes/b.txt")) }),
            ("an error that names no file", 1, {
                try self.home.fake("restore.stderr", #"{"message_type":"error","error":{"message":"chmod"},"during":"restore","item":"/notes"}"# + "\n")
                try self.home.fake("restore.2.exit", "1")
                try self.home.fake("compared", self.named("unchanged", "/notes/a.txt") + self.named("unchanged", "/notes/b.txt") + self.summary)
            }),
            ("a file that couldn't be written", 1, {
                try self.home.fake("restore.stderr", #"{"message_type":"error","error":{"message":"no space"},"during":"restore","item":"/notes/b.txt"}"# + "\n")
                try self.home.fake("restore.2.exit", "1")
                try self.home.fake("compared", self.named("unchanged", "/notes/a.txt") + self.summary)
            }),
        ]
        for (index, (what, code, prepare)) in cases.enumerated() {
            let folder = home.root.path + "/Restored/\(index)"
            forget(["restore.2.hold", "restore.2.kill", "restore.2.exit", "restore.stderr", "compared"])
            try makeBackup()
            try home.fake("restore.count", "")
            call = HelperCall(home)
            try prepare()
            XCTAssertEqual(try restore(["/notes"], new: true, at: folder), code, what)
            XCTAssertEqual(record?.place, folder, what)
            // "Leave Unfinished" removes the record and nothing else.
            let before = tree(folder)
            XCTAssertFalse(before.isEmpty, what)
            XCTAssertTrue(RestoreRecord.leave(store: home.store), what)
            XCTAssertNil(record, what)
            XCTAssertEqual(tree(folder), before, what)
        }
    }

    func testARestoreThatNeverWroteLeavesNeitherFolderNorRecord() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("written", "")
        try home.fake("restore.2.exit", "11")
        try home.fake("restore.run", #"case " $* " in *" --dry-run "*) cat "$(dirname "$0")/dry" ;; esac"#)
        XCTAssertEqual(try restore(["/a.txt"], new: true, at: new), 11)
        XCTAssertEqual(FileLook.at(new), .missing)
        XCTAssertNil(record)
        XCTAssertEqual(FileLook.at(home.store.restoreFile.path), .missing)
    }

    func testNoOtherRestoreIntoANewFolderWhileOneIsUnfinished() throws {
        try stopped()
        let other = home.root.path + "/Restored/other"
        assertRefused(try restore(["/notes"], new: true, at: other), "didn't finish")
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertEqual(FileLook.at(other), .missing)
        XCTAssertEqual(record?.place, new)
        // A record without its folder is of nothing.
        try FileManager.default.removeItem(atPath: new)
        XCTAssertEqual(try restore(["/notes"], new: true, at: other), 0)
        XCTAssertNil(record)
        XCTAssertEqual(text(other + "/notes/a.txt"), "a")
    }

    func testFinishingWritesTheWholeSelectionAgain() throws {
        XCTAssertGreaterThan(try home.settings().repository.lockWaitMinutes, 0)
        try write("c", source + "/notes/c.txt")
        try stopped()
        // What a stop can leave: a file that is half there, one that is missing, and one that was changed since.
        try write("", new + "/notes/a.txt")
        unlink(new + "/notes/b.txt")
        try write("mine", new + "/notes/c.txt")
        try home.fake("finished", named("updated", "/notes/a.txt") + named("restored", "/notes/b.txt") + named("unchanged", "/notes/c.txt")
            + named("restored", "/notes") + summary)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new, finish: true), 0)
        XCTAssertEqual(results(at: new), ["restored /notes/a.txt", "restored /notes/b.txt", "restored /notes/c.txt"])
        XCTAssertEqual(["a", "b", "c"].map { text(new + "/notes/\($0).txt") }, ["a", "b", "c"])
        XCTAssertNil(record)
        let written = try XCTUnwrap(home.calls().last { $0.hasPrefix("restore ") && !$0.contains("--dry-run") })
        XCTAssertTrue(written.contains("--overwrite always --verify --target \(new) --include /notes "), written)
        XCTAssertFalse(written.contains("--retry-lock"), written)
        XCTAssertFalse(written.contains("--no-lock"), written)
        XCTAssertEqual(writes, 1)
    }

    /// A file that restic didn't name in the finish, and one with an error, aren't good, and the record stays.
    func testAFinishInWhichAFileFails() throws {
        try stopped()
        try home.fake("finished", named("unchanged", "/notes/a.txt") + named("restored", "/notes") + summary)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new, finish: true), 1)
        XCTAssertEqual(results(at: new), ["failed /notes/b.txt not restored", "restored /notes/a.txt"])
        XCTAssertEqual(record?.place, new)
    }

    func testAFinishThatIsRefused() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        // What a finish would do can be asked only of a folder.
        assertRefused(check(["/notes"], new: true, at: new, finish: true), "isn't a folder")
        // Without a record.
        try write("mine", new + "/notes/a.txt")
        XCTAssertEqual(check(["/notes"], new: true, at: new, finish: true), 0)
        forget(["calls.log"])
        assertRefused(try restore(["/notes"], new: true, at: new, finish: true), "unfinished")
        XCTAssertTrue(home.calls().isEmpty)
        try FileManager.default.removeItem(atPath: new)

        try stopped()
        // Another request than the record's.
        assertRefused(try restore(["/notes/a.txt"], new: true, at: new, finish: true), "unfinished")
        let other = home.root.path + "/Restored/other"
        XCTAssertEqual(mkdir(other, 0o755), 0)
        assertRefused(try restore(["/notes"], new: true, at: other, finish: true), "unfinished")
        // A folder that was exchanged for another, and a link to the one it was.
        XCTAssertEqual(rename(new, new + ".away"), 0)
        XCTAssertEqual(mkdir(new, 0o755), 0)
        assertRefused(try restore(["/notes"], new: true, at: new, finish: true), "isn't the folder")
        XCTAssertEqual(rmdir(new), 0)
        XCTAssertEqual(symlink(new + ".away", new), 0)
        assertRefused(try restore(["/notes"], new: true, at: new, finish: true), "isn't the folder")
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertEqual(unlink(new), 0)
        XCTAssertEqual(rename(new + ".away", new), 0)
        // Something of another kind than the backup has there: restic would delete it.
        unlink(new + "/notes/a.txt")
        try write("mine", new + "/notes/a.txt/in")
        assertRefused(try restore(["/notes"], new: true, at: new, finish: true), "finishing would remove it")
        XCTAssertEqual(text(new + "/notes/a.txt/in"), "mine")
        try FileManager.default.removeItem(atPath: new + "/notes")
        try write("mine", new + "/notes")
        assertRefused(try restore(["/notes"], new: true, at: new, finish: true), "finishing would remove it")
        XCTAssertEqual(text(new + "/notes"), "mine")
        XCTAssertEqual(record?.place, new)
    }

    func testAFolderThatIsExchangedWhileAFinishRuns() throws {
        try stopped()
        try home.fake("meanwhile", #"mv "$1" "$1.away"; mkdir "$1""#)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new, finish: true), 1)
        XCTAssertEqual(results(at: new).map { String($0.prefix(20)) }, ["failed /notes/a.txt ", "failed /notes/b.txt "])
        XCTAssertTrue(results(at: new).allSatisfy { $0.contains("folder was replaced") })
        XCTAssertEqual(record?.place, new)
    }

    func testAFinishWithALockedRepository() throws {
        try stopped()
        try home.fake("written", "")
        try home.fake("restore.2.exit", "11")
        try home.fake("restore.2.stderr", fixture: "restore-locked.stderr")
        try home.fake("restore.run", #"case " $* " in *" --dry-run "*) cat "$(dirname "$0")/dry" ;; esac"#)
        let before = tree(new)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new, finish: true), 11)
        XCTAssertEqual(call.lines.filter { $0.type == .result || $0.type == .end }, [])
        XCTAssertEqual(tree(new), before)
        XCTAssertEqual(record?.place, new)
    }

    /// The menu bar item takes the lock for an instant to see whether a restore runs. A start in that instant waits.
    func testAStartWaitsAMomentForTheLock() throws {
        try write("x", source + "/x.txt")
        try makeBackup()
        try home.store.makeFolder()
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { held.unlock() }
        XCTAssertEqual(try restore(["/x.txt"]), 0)
        XCTAssertEqual(text(place + "/x.txt"), "x")
    }

    /// restic can wait for hours with the new folder standing empty. If it isn't that folder any more when restic has ended,
    /// nothing counts as restored, nothing is removed by its name, and the record stays.
    func testAFolderThatIsExchangedWhileTheFirstRunWaits() throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("meanwhile", #"mv "$1" "$1.away"; mkdir "$1""#)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 1)
        XCTAssertEqual(results(at: new).map { String($0.prefix(20)) }, ["failed /notes/a.txt ", "failed /notes/b.txt "])
        XCTAssertTrue(results(at: new).allSatisfy { $0.contains("folder was replaced") })
        XCTAssertEqual(record?.place, new)
        // The folder that stands there now is somebody else's, and stays.
        XCTAssertEqual(FileLook.at(new).look?.kind, .folder)
    }

    /// The same when the repository stayed locked: the folder of that name isn't the one that was made, and isn't removed.
    /// Nothing is said of any file: the exit code says it all.
    func testAFolderThatIsExchangedBeforeALockedRepositoryGivesUp() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        try home.fake("restore.count", "")
        try home.fake("written", "")
        try home.fake("restore.2.exit", "11")
        try home.fake("meanwhile", #"mv "$1" "$1.away"; mkdir "$1""#)
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 11)
        XCTAssertEqual(FileLook.at(new).look?.kind, .folder)
        XCTAssertEqual(record?.place, new)
        XCTAssertEqual(results(at: new), [])
        XCTAssertFalse(call.lines.contains { $0.type == .end })
    }

    /// A record that can't be read doesn't hold a new restore up, and isn't written over: it is kept under another name.
    func testARecordThatCannotBeReadIsPutAsideByTheNextRestore() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        try home.store.makeFolder()
        try Data("not json".utf8).write(to: home.store.restoreFile)
        try home.fake("meanwhile", "cp '\(home.store.restoreFile.path)' \"$(dirname \"$0\")/seen\"")
        XCTAssertEqual(try restore(["/notes"], new: true, at: new), 0)
        XCTAssertEqual(results(at: new), ["restored /notes/a.txt"])
        // The new restore had its own record while it ran.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let seen = try decoder.decode(RestoreRecord.self, from: try XCTUnwrap(FileManager.default.contents(atPath: home.resticFolder.path + "/seen")))
        XCTAssertEqual(seen.place, new)
        let asides = (OpenFolder(path: home.store.folder.path)?.names ?? []).filter { $0.hasPrefix("restore-unreadable-") }
        XCTAssertEqual(asides.count, 1)
        XCTAssertEqual(FileManager.default.contents(atPath: home.store.folder.path + "/" + (asides.first ?? "")), Data("not json".utf8))
        XCTAssertNil(record)
    }

    /// If the record that can't be read can't be put aside either, nothing is restored, and the file is as it was.
    func testARecordThatCannotBeReadAndCannotBePutAsideRefusesTheRestore() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        try home.store.makeFolder()
        try Data("not json".utf8).write(to: home.store.restoreFile)
        // The lock file is there already; then nothing can be renamed in the folder.
        FileLock.tryLock(at: home.store.restoreLockFile)?.unlock()
        XCTAssertEqual(chmod(home.store.folder.path, 0o555), 0)
        defer { chmod(home.store.folder.path, 0o755) }
        assertRefused(try restore(["/notes"], new: true, at: new), "couldn't be put aside")
        XCTAssertEqual(FileLook.at(new), .missing)
        XCTAssertEqual(FileManager.default.contents(atPath: home.store.restoreFile.path), Data("not json".utf8))
    }

    /// A record that couldn't be opened may be whole: nothing is restored beside it.
    func testARecordThatCannotBeOpenedRefusesTheRestore() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        try home.store.makeFolder()
        try Data("not json".utf8).write(to: home.store.restoreFile)
        XCTAssertEqual(chmod(home.store.restoreFile.path, 0), 0)
        defer { chmod(home.store.restoreFile.path, 0o600) }
        assertRefused(try restore(["/notes"], new: true, at: new), "couldn't be opened")
        XCTAssertEqual(FileLook.at(new), .missing)
    }
}
