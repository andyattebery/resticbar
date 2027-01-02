import XCTest
@testable import ResticBarCore

/// `restore check` and `restore write` against the stand-in for restic, which "restores" by copying a folder the test made.
/// What only restic can show is in `RealRestoreTests`.
final class RestoreRunTests: XCTestCase {
    private let backup = "0123abcd"
    /// Where the folder was when it was backed up.
    private let inBackup = "/was/Projects"
    private var home: TestHome!
    private var call: HelperCall!
    private var source: String!
    /// A folder that is there.
    private var place: String!
    /// The folder of a restore, unless a test names another.
    private var new: String { home.root.path + "/Restored/new" }
    private var awake = FakeKeepAwake()

    override func setUpWithError() throws {
        home = try TestHome()
        call = HelperCall(home)
        // As the disk has it: `URL` leaves /private out, and restic and the Mac's own listing don't.
        let root = String(cString: realpath(home.root.path, nil))
        source = root + "/source"
        place = root + "/place"
        for folder in [source!, place!] { XCTAssertEqual(mkdir(folder, 0o755), 0) }
        // restic lists the backup by the file of its name, and restores with the copy of the folder.
        try home.fake("ls.run", #"case " $* " in *" 0123abcd "*) cat "$(dirname "$0")/list.0123abcd" 2>/dev/null ;; esac"#)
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

    /// A line of the backup's listing, with what is at a path of the Mac now.
    private func node(_ path: String, _ now: String, type: String? = nil) -> String {
        let look = FileLook.at(now).look!
        let types: [ItemKind: String] = [.file: "file", .folder: "dir", .link: "symlink", .other: "fifo"]
        let object: [String: Any] = ["message_type": "node", "path": path, "type": type ?? types[look.kind]!, "size": look.size,
                                     "mtime": stamp(look.modified), "ctime": stamp(changeTime(now)!)]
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

    /// Has restic know the source as the backup, and name all of it.
    private func makeBackup() throws {
        let all = tree(source)
        try home.fake("list.\(backup)", all.map { node(inBackup + $0, source + $0) }.joined())
        let lines = all.map { named("restored", $0) }.joined() + summary
        try home.fake("dry", lines)
        try home.fake("written", lines)
    }

    /// The same for these files alone, with the folders on the way to them, which restic names and doesn't list.
    private func makeBackup(of items: [String], onTheWay folders: [String]) throws {
        try home.fake("list.\(backup)", items.map { node(inBackup + $0, source + $0) }.joined())
        let lines = (items + folders).map { named("restored", $0) }.joined() + summary
        try home.fake("dry", lines)
        try home.fake("written", lines)
    }

    private func request(_ items: [String], at place: String? = nil, finish: Bool = false) -> String {
        let request = RestoreRequest(backup: backup, items: items.map { inBackup + $0 }, place: place ?? new, finish: finish ? true : nil)
        return String(decoding: try! JSONEncoder().encode(request), as: UTF8.self)
    }

    private func check(_ items: [String], at place: String? = nil, finish: Bool = false) -> Int32? {
        call.lines = []
        return call.run(["restore", "check"], request: request(items, at: place, finish: finish))
    }

    /// `restore write` with stand-ins for the power.
    private func restore(_ items: [String], at place: String? = nil, finish: Bool = false, heartbeat: TimeInterval = 5) throws -> Int32 {
        call.lines = []
        let lines = call.writer
        lines.onGone = { self.call.cancellation.cancel() }
        let session = ResticSession(settings: try home.settings(), access: try RepositoryAccess.read(from: home.secrets).get(), environment: nil,
                                    cancellation: call.cancellation, lines: lines, complain: call.complain)
        return RestoreRun(request: try RestoreRequest.read(Data(request(items, at: place, finish: finish).utf8)), session: session,
                          locations: home.locations, power: FakePower(), keepAwake: awake, heartbeat: heartbeat).write()
    }

    /// The results, as "restored /a.txt" and "leftAlone /b why".
    private func results(at place: String? = nil) -> [String] {
        call.lines.filter { $0.type == .result }.map { line in
            [line.result!.rawValue, PathText.relative(line.path!, to: place ?? new)!, line.why].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// The check's files, their bytes, and what is left alone.
    private func counts() -> [Int?] {
        let line = call.lines.first { $0.type == .counts }
        return [line?.files, line?.bytes, line?.leftAlone]
    }

    private var writes: Int { home.calls().filter { $0.hasPrefix("restore ") && !$0.contains("--dry-run") }.count }

    // MARK: - the check

    /// The folders on the way to an item aren't selected, but a finish would go through a link that stands there by now.
    func testALinkOnTheWayToAnItem() throws {
        try write("x", source + "/a/b/x.txt")
        try write("y", source + "/y.txt")
        let items = ["/a/b/x.txt", "/y.txt"]
        try makeBackup(of: items, onTheWay: ["/a/b", "/a"])
        try stopTheRestore(of: items)
        let elsewhere = home.root.path + "/elsewhere"
        XCTAssertEqual(rename(new + "/a", elsewhere), 0)
        XCTAssertEqual(symlink(elsewhere, new + "/a"), 0)
        try write("mine", elsewhere + "/b/x.txt")
        XCTAssertEqual(check(items, finish: true), 0)
        XCTAssertEqual(counts(), [2, 2, 1])
        XCTAssertEqual(call.lines.filter { $0.type == .leftAlone }.map { [$0.path, $0.why] }, [[new + "/a", "otherKind"]])
        assertRefused(try restore(items, finish: true), "“\(new)/a” is a different kind of item")
        XCTAssertEqual(text(elsewhere + "/b/x.txt"), "mine")
        XCTAssertEqual(record?.place, new)
    }

    func testLinksAndASocket() throws {
        try write("a", source + "/a.txt")
        symlink("a.txt", source + "/link")
        try makeBackup()
        // restic stores that there was a socket, and names none in a restore.
        try home.fake("list.\(backup)", text(home.resticFolder.path + "/list.\(backup)")! + node(inBackup + "/socket", source + "/link", type: "socket"))
        let items = ["/a.txt", "/link", "/socket"]
        XCTAssertEqual(check(items), 0)
        XCTAssertEqual(counts(), [3, 1, 1])
        XCTAssertEqual(call.lines.filter { $0.type == .leftAlone }.map { [$0.path, $0.why] }, [[new + "/socket", "cantBeRestored"]])
        XCTAssertEqual(try restore(items), 0)
        XCTAssertEqual(results(), ["leftAlone /socket cantBeRestored", "restored /a.txt", "restored /link"])
        XCTAssertNil(record)
    }

    // MARK: - what is refused

    private func assertRefused(_ code: Int32?, _ words: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(code, 43, file: file, line: line)
        let why = call.lines.first { $0.type == .refused }?.why ?? ""
        XCTAssertTrue(why.contains(words), why, file: file, line: line)
        XCTAssertEqual(writes, 0, file: file, line: line)
    }

    func testAPlaceThatCannotBe() throws {
        try write("x", source + "/x.txt")
        try makeBackup()
        try write("a file", place + "/file")
        for there in [place!, place + "/file"] { assertRefused(try restore(["/x.txt"], at: there), "already exists") }
        assertRefused(try restore(["/x.txt"], at: home.locations.supportFolder.path + "/new"), "~/Library")
        assertRefused(try restore(["/none"]), "isn’t in this backup")
        XCTAssertEqual(tree(place), ["/file"])
        XCTAssertEqual(FileLook.at(new), .missing)
        // A finish's folder is there, and its name comes from a file: a folder in the library, the library, and the folder above it.
        for there in [home.locations.supportFolder.path, home.root.path + "/Library", home.root.path] {
            assertRefused(check(["/x.txt"], at: there, finish: true), "~/Library")
        }
    }

    func testADryRunThatIsNotWhatWasSelected() throws {
        try write("x", source + "/x.txt")
        try write("y", source + "/y.txt")
        try makeBackup()
        let items = ["/x.txt", "/y.txt"]
        let cases = [
            (named("restored", "/x.txt"), "would skip “/y.txt”"),
            (["/x.txt", "/y.txt", "/z.txt"].map { named("restored", $0) }.joined(), "also restore “/z.txt”"),
            (["/x.txt", "/y.txt"].map { named("restored", $0) }.joined() + named("deleted", "/mine"), "unexpected output"),
            (["/x.txt", "/y.txt"].map { named("restored", $0) }.joined() + #"{"message_type":"another"}"# + "\n", "unexpected output"),
            (["/x.txt", "/y.txt"].map { named("restored", $0) }.joined() + "some text\n", "unexpected output"),
        ]
        for (dry, words) in cases {
            try home.fake("dry", dry + summary)
            assertRefused(try restore(items), words)
            assertRefused(check(items), words)
            XCTAssertEqual(FileLook.at(new), .missing, words)
        }
        // The same before a finish, where restic can find a file whole, or not the backup's.
        try home.fake("dry", items.map { named("restored", $0) }.joined() + summary)
        try stopTheRestore(of: items)
        for (dry, words) in cases {
            try home.fake("dry", dry + summary)
            assertRefused(try restore(items, finish: true), words)
            XCTAssertEqual(record?.place, new, words)
        }
        try home.fake("dry", named("unchanged", "/x.txt") + named("updated", "/y.txt") + summary)
        XCTAssertEqual(check(items, finish: true), 0)
    }

    func testASecondRestoreIsRefused() throws {
        try write("x", source + "/x.txt")
        try makeBackup()
        try home.store.makeFolder()
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        assertRefused(try restore(["/x.txt"]), "another restore")
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertEqual(FileLook.at(new), .missing)
        held.unlock()
        XCTAssertEqual(try restore(["/x.txt"]), 0)
    }

    // MARK: - what is restored

    /// A whole restore: what is there afterwards, the phases, the counts, and its line in the log.
    func testAWholeRestore() throws {
        try write("a", source + "/notes/a.txt")
        try write("deep", source + "/notes/new/deep/b.txt")
        mkdir(source + "/notes/empty", 0o700)
        try makeBackup()
        try home.fake("list.\(backup)", text(home.resticFolder.path + "/list.\(backup)")! + node(inBackup + "/notes/socket", source + "/notes/a.txt", type: "socket"))
        XCTAssertEqual(try restore(["/notes"]), 0)
        XCTAssertEqual(results(), ["leftAlone /notes/socket cantBeRestored", "restored /notes/a.txt", "restored /notes/new/deep/b.txt"])
        XCTAssertEqual(tree(new), tree(source))
        XCTAssertEqual(text(new + "/notes/new/deep/b.txt"), "deep")
        XCTAssertEqual(FileLook.at(new + "/notes/empty").look?.mode, 0o700)
        let written = try XCTUnwrap(home.calls().last { $0.contains("--verify") })
        XCTAssertTrue(written.contains("--target \(new) --include /notes \(backup):\(inBackup)"), written)
        let end = try XCTUnwrap(call.lines.last)
        XCTAssertEqual([end.failed, end.unfinished, end.leftAlone, end.restored], [0, 0, 1, 2])
        let phases = call.lines.compactMap { $0.phase }
        XCTAssertEqual(phases, [.preparing, .waiting, .restoring, .checking])
        XCTAssertEqual([awake.begun, awake.ended], [1, 1])
        XCTAssertTrue(home.log().contains("- restore from 0123abcd of \(inBackup)/notes to \(new): 2 restored, 1 left alone, 0 failed, 0 unfinished, exit code 0"), home.log())
    }

    /// A folder on the way is missing itself, and isn't selected: what else was in it isn't asked for.
    func testAFolderOnTheWayThatIsMissing() throws {
        try write("x", source + "/a/b/x.txt")
        try write("y", source + "/y.txt")
        try makeBackup(of: ["/a/b/x.txt", "/y.txt"], onTheWay: ["/a/b", "/a"])
        XCTAssertEqual(try restore(["/a/b/x.txt", "/y.txt"]), 0)
        XCTAssertEqual(results(), ["restored /a/b/x.txt", "restored /y.txt"])
        XCTAssertEqual(text(new + "/a/b/x.txt"), "x")
        XCTAssertTrue(home.calls().last!.contains("--include /y.txt --include /a/b/x.txt \(backup):"), home.calls().last!)
    }

    // MARK: - errors

    /// restic's own count says that all files were restored, also those it names in an error.
    func testAFileWithAnErrorIsFailedThoughResticCountsIt() throws {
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
        XCTAssertEqual(tree(new), tree(source))
        XCTAssertEqual(record?.place, new)
        XCTAssertTrue(home.calls().last!.contains("--dry-run --overwrite always"))
    }

    /// restic ended well, and a file isn't there, or isn't whole.
    func testAFolderThatCameIncomplete() throws {
        for name in ["folder/a.txt", "folder/b.txt", "folder/c.txt"] { try write(name, source + "/" + name) }
        try makeBackup()
        try home.fake("meanwhile", #"rm "$1/folder/b.txt"; echo x > "$1/folder/c.txt""#)
        XCTAssertEqual(try restore(["/folder"]), 1)
        XCTAssertEqual(results(), ["failed /folder/b.txt doesn’t match backup", "failed /folder/c.txt doesn’t match backup",
                                   "restored /folder/a.txt"])
        XCTAssertEqual(record?.place, new)
    }

    /// From a disk that tells the two apart, to one that doesn't. Its rule isn't just upper and lower case.
    func testTwoNamesThatThisDiskCannotTellApart() throws {
        for (one, other) in [("A.txt", "a.txt"), ("ς.txt", "σ.txt")] {
            let file = source + "/top/" + one
            try write("one", file)
            try home.fake("list.\(backup)", node(inBackup + "/top", source + "/top") + node(inBackup + "/top/" + one, file) + node(inBackup + "/top/" + other, file))
            let lines = ["/top/" + one, "/top/" + other, "/top"].map { named("restored", $0) }.joined() + summary
            try home.fake("dry", lines)
            try home.fake("written", lines)
            XCTAssertEqual(try restore(["/top"]), 1)
            XCTAssertEqual(results().sorted(), [one, other].map { "failed /top/\($0) name conflict" }.sorted())
            for path in [file, new] { try FileManager.default.removeItem(atPath: path) }
        }
    }

    func testARepositoryThatStaysLocked() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.fake("restore.2.exit", "11")
        try home.fake("restore.2.stderr", fixture: "restore-locked.stderr")
        try home.fake("restore.run", #"case " $* " in *" --dry-run "*) cat "$(dirname "$0")/dry" ;; esac"#)
        XCTAssertEqual(try restore(["/a.txt"], at: place + "/new"), 11)
        XCTAssertEqual(call.lines.compactMap { $0.phase }, [.preparing, .waiting])
        XCTAssertTrue(call.complaints.last?.contains("already locked") ?? false)
        XCTAssertNil(call.lines.first { $0.type == .end })
        // A new folder that restic never wrote into goes again.
        XCTAssertEqual(tree(place), [])
    }

    // MARK: - a new folder

    func testANewFolder() throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        try makeBackup()
        let new = home.root.path + "/Restored/2026-01-05 15-00 Home"
        XCTAssertEqual(check(["/notes"], at: new), 0)
        XCTAssertEqual(counts(), [2, 2, 0])
        XCTAssertEqual(FileLook.at(new), .missing)
        try home.fake("restore.count", "")
        try home.fake("restore.stderr", #"{"message_type":"error","error":{"message":"no space"},"during":"restore","item":"/notes/b.txt"}"# + "\n")
        try home.fake("restore.2.exit", "1")
        try home.fake("compared", named("unchanged", "/notes/a.txt") + summary)
        XCTAssertEqual(try restore(["/notes"], at: new), 1)
        XCTAssertEqual(results(at: new), ["failed /notes/b.txt no space", "restored /notes/a.txt"])
        XCTAssertEqual(text(new + "/notes/a.txt"), "a")
        XCTAssertTrue(home.calls().contains { $0.contains("--verify") && $0.contains("--target \(new)") })
    }

    /// Of the folders above a new one only the last is made.
    func testAMistypedPathMakesNoFolders() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        assertRefused(try restore(["/a.txt"], at: place + "/one/two/new"), "No such file")
        XCTAssertEqual(tree(place), [])
    }

    func testANewFolderThatAppearsBeforeResticStarts() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        let new = home.root.path + "/new"
        // After the look at the place, while the dry run runs.
        try home.fake("restore.run", #"mkdir '\#(new)'; echo mine > '\#(new)/a.txt'; cat "$(dirname "$0")/dry""#)
        assertRefused(try restore(["/a.txt"], at: new), "File exists")
        XCTAssertEqual(text(new + "/a.txt"), "mine\n")
    }

    // MARK: - stopping

    func testACancelWhilePreparing() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        call.onLine = { if $0.phase == .preparing { self.call.cancellation.cancel() } }
        XCTAssertEqual(try restore(["/a.txt"]), 130)
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertEqual(FileLook.at(new), .missing)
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
        XCTAssertEqual(FileLook.at(new), .missing)
        XCTAssertNil(record)
    }

    // MARK: - the record of a restore into a new folder, and finishing one

    private var record: RestoreRecord? { RestoreRecord.read(store: home.store) }

    private func forget(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(atPath: home.resticFolder.path + "/" + name) }
    }

    /// Two files in a folder, restored into the new folder and stopped while restic writes.
    private func stopped() throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        try makeBackup()
        try stopTheRestore(of: ["/notes"])
    }

    /// Restores them and stops while restic writes: what restic wrote is there, and the record. Afterwards restic's calls are
    /// counted anew.
    private func stopTheRestore(of items: [String]) throws {
        try home.fake("restore.count", "")
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(items), 130)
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
        XCTAssertEqual(try restore(["/notes"]), 130)
        XCTAssertEqual(results(), ["unfinished /notes/a.txt written", "unfinished /notes/b.txt notWritten", "unfinished /notes/c.txt notWritten",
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
        XCTAssertEqual(try restore(["/notes"]), 130)
        XCTAssertEqual(results(), ["unfinished /notes/a.txt unchecked", "unfinished /notes/b.txt unchecked"])
        XCTAssertNotNil(record)
    }

    /// A finish that is stopped says the same of each file: one that restic found whole it has named by then.
    func testAStoppedFinishSaysWhichFilesAreWritten() throws {
        try stopped()
        try home.fake("finished", named("unchanged", "/notes/a.txt"))
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(["/notes"], finish: true), 130)
        // b.txt is whole on the disk, from the run before. This finish didn't get to it, and says no more than that.
        XCTAssertEqual(results(), ["unfinished /notes/a.txt written", "unfinished /notes/b.txt notReached"])
    }

    /// restic ended without being stopped and without its summary: each file failed, and says what is known of it.
    func testAResticThatEndedByItselfWithoutASummaryIsAFailureOfEachFile() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("written", named("restored", "/notes/a.txt"))
        XCTAssertEqual(try restore(["/notes"]), 1)
        XCTAssertEqual(results(), ["failed /notes/a.txt written", "failed /notes/b.txt notWritten"])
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
        XCTAssertEqual(try restore(names.map { "/" + $0 }), 130)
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
        XCTAssertEqual(try restore(["/notes"]), 130)
        XCTAssertEqual(results(), ["unfinished /notes/a.txt unchecked", "unfinished /notes/b.txt unchecked"])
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
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], finish: true)), 0, "\(call.complaints)")
        XCTAssertEqual(results(), ["unfinished /notes/a.txt wholeSize", "unfinished /notes/b.txt partlyThere", "unfinished /notes/c.txt partlyThere",
                                   "unfinished /notes/d.txt notThere", "unfinished /notes/link there"])
        let lines = call.lines.filter { $0.type == .result }
        XCTAssertEqual(lines.map { $0.size }, [1, 2, 3, 4, nil])
        XCTAssertEqual(lines.map { $0.source }, ["a.txt", "b.txt", "c.txt", "d.txt", "link"].map { inBackup + "/notes/" + $0 })
        XCTAssertEqual(call.lines.last?.type, .end)
        XCTAssertEqual(call.lines.last?.unfinished, 5)
        // Nothing was written: no start of restic that writes, the folder as it was, no record.
        XCTAssertEqual(writes, 0)
        // And no content was read: restic was asked for the backup's listing alone, not to compare the folder with it.
        XCTAssertEqual(home.calls().filter { $0.hasPrefix("restore ") }, [])
        XCTAssertFalse(home.log().contains("restore"), home.log())
        XCTAssertEqual(tree(new), before)
        XCTAssertNil(record)
        // Only of a restore that didn't finish: any other request is refused, and nothing is asked of restic.
        try home.fake("calls.log", "")
        call.lines = []
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], at: home.root.path + "/Restored/other")), Outcome.exitRefused)
        XCTAssertEqual(home.calls(), [])
        XCTAssertFalse(home.log().contains("refused"), home.log())
        // A folder that is gone is refused too.
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], at: home.root.path + "/Restored/gone", finish: true)), Outcome.exitRefused)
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
        XCTAssertEqual(call.run(["restore", "look"], request: request(["/notes"], finish: true)), 0, "\(call.complaints)")
        XCTAssertEqual(results(), ["unfinished /notes/a.txt wholeSize", "unfinished /notes/drafts/b.txt notThere", "unfinished /notes/drafts/c.txt notThere"])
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
        XCTAssertEqual(try restore(["/notes"]), 130)
        XCTAssertEqual(results(), ["failed /notes/b.txt no space left on device", "unfinished /notes/a.txt written"])
        XCTAssertNotNil(record)
    }

    /// Two of the backup's names that this disk takes for one: one file is there, and neither name counts as written.
    func testTwoNamesThatTheDiskTakesForOneAreNotCalledWritten() throws {
        try write("a", source + "/notes/a.txt")
        try write("bb", source + "/notes/b.txt")
        try makeBackup()
        let list = home.resticFolder.path + "/list.\(backup)"
        try home.fake("list.\(backup)", text(list)! + node(inBackup + "/notes/A.TXT", source + "/notes/a.txt"))
        try home.fake("dry", text(home.resticFolder.path + "/dry")!.replacingOccurrences(of: summary, with: "") + named("restored", "/notes/A.TXT") + summary)
        try home.fake("written", named("restored", "/notes/a.txt") + named("restored", "/notes/A.TXT") + named("restored", "/notes/b.txt"))
        try home.fake("restore.2.hold", "")
        stopWhileResticRuns()
        XCTAssertEqual(try restore(["/notes"]), 130)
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
        XCTAssertEqual(try restore(["/notes"]), 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let seen = try decoder.decode(RestoreRecord.self, from: try XCTUnwrap(FileManager.default.contents(atPath: home.resticFolder.path + "/seen")))
        let made = try XCTUnwrap(FileLook.at(new).look)
        XCTAssertEqual(seen, RestoreRecord(backup: backup, items: [inBackup + "/notes"], place: new, started: seen.started, files: 2, bytes: 3,
                                           device: made.device, inode: made.inode))
        XCTAssertLessThan(abs(seen.started.timeIntervalSinceNow), 60)
        XCTAssertEqual(results(), ["restored /notes/a.txt", "restored /notes/b.txt"])
        XCTAssertNil(record)
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names?.filter { $0.hasPrefix("restore.json") }, [])
    }

    func testWithoutItsRecordNothingIsRestored() throws {
        try write("a", source + "/a.txt")
        try makeBackup()
        try home.store.makeFolder()
        // Something that the record can't be renamed over.
        XCTAssertEqual(mkdir(home.store.restoreFile.path, 0o755), 0)
        assertRefused(try restore(["/a.txt"]), "record")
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
            XCTAssertEqual(try restore(["/notes"], at: folder), code, what)
            XCTAssertEqual(record?.place, folder, what)
            // "Dismiss" removes the record and nothing else.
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
        XCTAssertEqual(try restore(["/a.txt"]), 11)
        XCTAssertEqual(FileLook.at(new), .missing)
        XCTAssertNil(record)
        XCTAssertEqual(FileLook.at(home.store.restoreFile.path), .missing)
    }

    func testNoOtherRestoreIntoANewFolderWhileOneIsUnfinished() throws {
        try stopped()
        let other = home.root.path + "/Restored/other"
        assertRefused(try restore(["/notes"], at: other), "is unfinished")
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertEqual(FileLook.at(other), .missing)
        XCTAssertEqual(record?.place, new)
        // A record without its folder is of nothing.
        try FileManager.default.removeItem(atPath: new)
        XCTAssertEqual(try restore(["/notes"], at: other), 0)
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
        XCTAssertEqual(try restore(["/notes"], finish: true), 0)
        XCTAssertEqual(results(), ["restored /notes/a.txt", "restored /notes/b.txt", "restored /notes/c.txt"])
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
        XCTAssertEqual(try restore(["/notes"], finish: true), 1)
        XCTAssertEqual(results(), ["failed /notes/b.txt not restored", "restored /notes/a.txt"])
        XCTAssertEqual(record?.place, new)
    }

    func testAFinishThatIsRefused() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        // What a finish would do can be asked only of a folder.
        assertRefused(check(["/notes"], finish: true), "is not a folder")
        // Without a record.
        try write("mine", new + "/notes/a.txt")
        XCTAssertEqual(check(["/notes"], finish: true), 0)
        forget(["calls.log"])
        assertRefused(try restore(["/notes"], finish: true), "unfinished")
        XCTAssertTrue(home.calls().isEmpty)
        try FileManager.default.removeItem(atPath: new)

        try stopped()
        // Another request than the record's.
        assertRefused(try restore(["/notes/a.txt"], finish: true), "unfinished")
        let other = home.root.path + "/Restored/other"
        XCTAssertEqual(mkdir(other, 0o755), 0)
        assertRefused(try restore(["/notes"], at: other, finish: true), "unfinished")
        // A folder that was exchanged for another, and a link to the one it was.
        XCTAssertEqual(rename(new, new + ".away"), 0)
        XCTAssertEqual(mkdir(new, 0o755), 0)
        assertRefused(try restore(["/notes"], finish: true), "was replaced since the restore")
        XCTAssertEqual(rmdir(new), 0)
        XCTAssertEqual(symlink(new + ".away", new), 0)
        assertRefused(try restore(["/notes"], finish: true), "was replaced since the restore")
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertEqual(unlink(new), 0)
        XCTAssertEqual(rename(new + ".away", new), 0)
        // What is in a folder that can't be read: nobody knows what restic would write over.
        XCTAssertEqual(chmod(new + "/notes", 0), 0)
        let refused = try restore(["/notes"], finish: true)
        XCTAssertEqual(chmod(new + "/notes", 0o755), 0)
        assertRefused(refused, "“\(new)/notes/a.txt” is a different kind of item")
        // Something of another kind than the backup has there: restic would delete it.
        unlink(new + "/notes/a.txt")
        try write("mine", new + "/notes/a.txt/in")
        assertRefused(try restore(["/notes"], finish: true), "would be deleted")
        XCTAssertEqual(text(new + "/notes/a.txt/in"), "mine")
        try FileManager.default.removeItem(atPath: new + "/notes")
        try write("mine", new + "/notes")
        assertRefused(try restore(["/notes"], finish: true), "would be deleted")
        XCTAssertEqual(text(new + "/notes"), "mine")
        XCTAssertEqual(record?.place, new)
    }

    func testAFolderThatIsExchangedWhileAFinishRuns() throws {
        try stopped()
        try home.fake("meanwhile", #"mv "$1" "$1.away"; mkdir "$1""#)
        XCTAssertEqual(try restore(["/notes"], finish: true), 1)
        XCTAssertEqual(results().map { String($0.prefix(20)) }, ["failed /notes/a.txt ", "failed /notes/b.txt "])
        XCTAssertTrue(results().allSatisfy { $0.contains("folder was replaced") })
        XCTAssertEqual(record?.place, new)
    }

    func testAFinishWithALockedRepository() throws {
        try stopped()
        try home.fake("written", "")
        try home.fake("restore.2.exit", "11")
        try home.fake("restore.2.stderr", fixture: "restore-locked.stderr")
        try home.fake("restore.run", #"case " $* " in *" --dry-run "*) cat "$(dirname "$0")/dry" ;; esac"#)
        let before = tree(new)
        XCTAssertEqual(try restore(["/notes"], finish: true), 11)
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
        XCTAssertEqual(text(new + "/x.txt"), "x")
    }

    /// restic can wait for hours with the new folder standing empty. If it isn't that folder any more when restic has ended,
    /// nothing counts as restored, nothing is removed by its name, and the record stays.
    func testAFolderThatIsExchangedWhileTheFirstRunWaits() throws {
        try write("a", source + "/notes/a.txt")
        try write("b", source + "/notes/b.txt")
        try makeBackup()
        try home.fake("meanwhile", #"mv "$1" "$1.away"; mkdir "$1""#)
        XCTAssertEqual(try restore(["/notes"]), 1)
        XCTAssertEqual(results().map { String($0.prefix(20)) }, ["failed /notes/a.txt ", "failed /notes/b.txt "])
        XCTAssertTrue(results().allSatisfy { $0.contains("folder was replaced") })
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
        XCTAssertEqual(try restore(["/notes"]), 11)
        XCTAssertEqual(FileLook.at(new).look?.kind, .folder)
        XCTAssertEqual(record?.place, new)
        XCTAssertEqual(results(), [])
        XCTAssertFalse(call.lines.contains { $0.type == .end })
    }

    /// A record that can't be read doesn't hold a new restore up, and isn't written over: it is kept under another name.
    func testARecordThatCannotBeReadIsPutAsideByTheNextRestore() throws {
        try write("a", source + "/notes/a.txt")
        try makeBackup()
        try home.store.makeFolder()
        try Data("not json".utf8).write(to: home.store.restoreFile)
        try home.fake("meanwhile", "cp '\(home.store.restoreFile.path)' \"$(dirname \"$0\")/seen\"")
        XCTAssertEqual(try restore(["/notes"]), 0)
        XCTAssertEqual(results(), ["restored /notes/a.txt"])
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
        assertRefused(try restore(["/notes"]), "can’t be read or renamed")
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
        assertRefused(try restore(["/notes"]), "couldn’t be opened")
        XCTAssertEqual(FileLook.at(new), .missing)
    }
}
