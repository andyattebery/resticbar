import CryptoKit
import XCTest
@testable import ResticBarCore

/// The restore with the real restic and a repository in the test's own folder, its cache in it too. Skipped where Homebrew's
/// restic isn't installed.
final class RealRestoreTests: XCTestCase {
    private static let restic = "/opt/homebrew/bin/restic"
    private var home: TestHome!
    private var call: HelperCall!
    /// As the disk has it: `URL` leaves /private out, and restic and the Mac's own listing don't.
    private var root = ""
    private var notes: String { root + "/Projects/notes" }
    private let names = ["plain.txt", "a [1].txt", "star*.txt", "q?.txt", #"back\slash.txt"#, "with space.txt ", "co$t.txt", "#hash.txt", "!bang.txt", "cödé.txt",
                         "cafe\u{301}.txt", "line\nbreak.txt", "Icon\r", "-dash.txt", "drafts/one.txt", "[old] drafts/two.txt"]

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: RealRestoreTests.restic) else { throw XCTSkip("no restic at \(RealRestoreTests.restic)") }
        home = try TestHome()
        call = HelperCall(home)
        root = String(cString: realpath(home.root.path, nil))
        call.environment = ["RESTIC_CACHE_DIR": root + "/cache", "HOME": root, "TMPDIR": root]
        home.secrets[.repository] = home.root.path + "/repository"
        var object = home.settingsObject()
        object["restic"] = RealRestoreTests.restic
        try home.writeSettings(object)
        for name in names { try write("the backup's \(name)", notes + "/" + name) }
        try write("twin", notes + "/hard-1.txt")
        link(notes + "/hard-1.txt", notes + "/hard-2.txt")
        symlink("plain.txt", notes + "/link")
        mkdir(notes + "/empty", 0o750)
        setxattr(notes + "/plain.txt", "com.apple.metadata:_kMDItemUserTags", "a tag", 5, 0, 0)
        chmod(notes + "/drafts/one.txt", 0o600)
        chmod(notes + "/[old] drafts", 0o555)
        _ = try restic(["init"])
    }

    override func tearDown() {
        guard let home else { return }
        _ = try? FileManager.default.subpathsOfDirectory(atPath: root).forEach { path in
            if FileLook.at(root + "/" + path).look?.kind == .folder { chmod(root + "/" + path, 0o755) }
        }
        home.remove()
    }

    private func write(_ text: String, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: PathText.parent(path), withIntermediateDirectories: true)
        // Not through `URL`, which would take the accents of the name apart.
        let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        XCTAssertTrue(LineWriter.write(Data(text.utf8), to: descriptor), path)
        close(descriptor)
    }

    private func text(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }

    private func restic(_ arguments: [String]) throws -> [String] {
        var out: [String] = []
        let end = ChildProcess(command: .passthrough(settings: try home.settings(), arguments: arguments), access: try RepositoryAccess.read(from: home.secrets).get(),
                               environment: call.environment).run(onStdout: { out.append($0) }, onStderr: { out.append($0) })
        XCTAssertEqual(end, .exit(0), out.joined(separator: "\n"))
        return out
    }

    private func backup(_ path: String? = nil) throws -> String {
        let last = try XCTUnwrap(try restic(["--json", "backup", "--host", "example-mac", path ?? root + "/Projects"]).last)
        return try XCTUnwrap((JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])?["snapshot_id"] as? String)
    }

    private var locks: [String] { OpenFolder(path: root + "/repository/locks")?.names ?? ["no folder"] }
    private var setAside: [String] { OpenFolder(path: home.store.restoringFolder.path)?.names ?? [] }

    private func run(_ command: String, _ request: RestoreRequest) throws -> Int32? {
        call.lines = []
        return call.run(["restore", command], request: String(decoding: try JSONEncoder().encode(request), as: UTF8.self))
    }

    /// What there is to know of each thing in a folder, by its name.
    private func state(_ root: String) -> [String: String] {
        var found: [String: String] = [:]
        func walk(_ relative: String) {
            guard let look = FileLook.at(root + relative).look else { return }
            var target = [CChar](repeating: 0, count: 1025)
            let isLink = readlink(root + relative, &target, 1024) > 0
            let content = look.kind == .file ? SHA256.hash(data: FileManager.default.contents(atPath: root + relative) ?? Data()).description : isLink ? String(cString: target) : ""
            var tag = [UInt8](repeating: 0, count: 64)
            let length = getxattr(root + relative, "com.apple.metadata:_kMDItemUserTags", &tag, 64, 0, XATTR_NOFOLLOW)
            // restic doesn't give a link its date back.
            let date = look.kind == .link ? "-" : "\(look.modified.seconds).\(look.modified.nanoseconds)"
            found[relative] = "\(look.kind) \(String(look.mode, radix: 8)) \(date) \(content) \(length)"
            if look.kind == .folder { for name in OpenFolder(path: root + relative)?.names ?? [] { walk(relative + "/" + name) } }
        }
        walk("")
        return found
    }

    private func results(_ kind: HelperLine.Result) -> [String] {
        call.lines.filter { $0.result == kind }.map { PathText.relative($0.path!, to: root + "/Projects")! }.sorted()
    }

    // MARK: -

    func testANewFolderIsTheExactCopy() throws {
        let id = try backup(), new = root + "/Restored/one"
        let request = RestoreRequest(backup: id, items: [notes], place: new, new: true)
        XCTAssertEqual(try run("check", request), 0, "\(call.lines) \(call.complaints)")
        XCTAssertEqual(call.lines.last?.missing, names.count + 3)
        XCTAssertEqual(try run("write", request), 0, "\(call.lines) \(call.complaints)")
        XCTAssertEqual(call.lines.last?.restored, names.count + 3)
        let copy = state(new + "/notes"), original = state(notes)
        XCTAssertEqual(copy.keys.sorted(), original.keys.sorted())
        for (path, was) in original { XCTAssertEqual(copy[path], was, path) }
        XCTAssertEqual(FileLook.at(new + "/notes/hard-1.txt").look?.inode, FileLook.at(new + "/notes/hard-2.txt").look?.inode)
        XCTAssertEqual(locks, [])
        // A second time it is there.
        XCTAssertEqual(try run("write", request), 43)
    }

    /// Each start of restic takes half a second, so these are three tests that can run side by side.
    func testEachNameByItself1() throws { try restoreEach(names[..<6]) }
    func testEachNameByItself2() throws { try restoreEach(names[6..<11]) }
    func testEachNameByItself3() throws { try restoreEach(names[11...]) }

    private func restoreEach(_ names: ArraySlice<String>) throws {
        let id = try backup()
        for (index, name) in names.enumerated() {
            let new = root + "/single \(index)"
            XCTAssertEqual(try run("write", RestoreRequest(backup: id, items: [notes + "/" + name], place: new, new: true)), 0, "\(name): \(call.lines)")
            XCTAssertEqual(OpenFolder(path: new)?.names?.count, 1, name)
            XCTAssertEqual(text(new + "/" + PathText.name(name)), "the backup's \(name)", name)
        }
    }

    /// Everything that a restore where it was can meet: what is missing comes back, and all that is there stays as it is,
    /// with its dates, permissions and tags, folders included.
    func testWhereItWas() throws {
        let id = try backup()
        try write("mine, edited", notes + "/hard-1.txt")
        unlink(notes + "/hard-2.txt")
        unlink(notes + "/plain.txt")
        unlink(notes + "/line\nbreak.txt")
        chmod(notes + "/[old] drafts", 0o755)
        try FileManager.default.removeItem(atPath: notes + "/[old] drafts")
        try write("mine", notes + "/star*.txt")
        try write("mine", notes + "/new.txt")
        unlink(notes + "/drafts/one.txt")
        rmdir(notes + "/drafts")
        try write("mine", notes + "/drafts")
        rmdir(notes + "/empty")
        symlink(root + "/data", notes + "/empty")
        setxattr(notes, "com.apple.metadata:_kMDItemUserTags", "mine", 4, 0, 0)
        chmod(notes, 0o700)
        let before = state(notes)
        let request = RestoreRequest(backup: id, items: [notes], place: root + "/Projects", new: false)
        XCTAssertEqual(try run("check", request), 0, "\(call.lines) \(call.complaints)")
        XCTAssertEqual(state(notes), before)
        let counts = try XCTUnwrap(call.lines.last)
        XCTAssertEqual([counts.missing, counts.different, counts.kept, counts.leftAlone], [4, 2, 1, 2])

        XCTAssertEqual(try run("write", request), 0, "\(call.lines) \(call.complaints)")
        XCTAssertEqual(results(.restored), ["/notes/[old] drafts/two.txt", "/notes/hard-2.txt", "/notes/line\nbreak.txt", "/notes/plain.txt"])
        XCTAssertEqual(results(.leftAlone), ["/notes/drafts", "/notes/empty"])
        var after = state(notes)
        XCTAssertEqual(text(notes + "/hard-2.txt"), "twin")
        XCTAssertEqual(text(notes + "/hard-1.txt"), "mine, edited")
        XCTAssertEqual(after["/[old] drafts"]?.hasPrefix("folder 555 "), true)
        XCTAssertEqual(after["/plain.txt"]?.hasSuffix(" 5"), true, "its tag")
        for restored in ["/[old] drafts", "/[old] drafts/two.txt", "/hard-2.txt", "/line\nbreak.txt", "/plain.txt"] { after[restored] = nil }
        // The folder's own date is the one thing that changes, since something was put into it.
        let folder = { (state: [String: String]) in state[""]!.split(separator: " ").enumerated().filter { $0.offset != 2 }.map { String($0.element) } }
        XCTAssertEqual(folder(after), folder(before))
        after[""] = before[""]
        XCTAssertEqual(after, before)
        XCTAssertEqual(OpenFolder(path: home.dataFolder.path)?.names, [])
        XCTAssertEqual(setAside, [])
        XCTAssertEqual(locks, [])
    }

    /// So many names that restic is started twice, in a folder that has no write permission after the first start.
    func testMoreNamesThanOneStartTakes() throws {
        let many = notes + "/closed"
        let long = String(repeating: "x", count: 200)
        for index in 0..<520 { try write("\(index)", many + "/\(long)\(index)") }
        chmod(many, 0o555)
        let id = try backup()
        chmod(many, 0o755)
        for index in 0..<520 { unlink(many + "/\(long)\(index)") }
        try write("mine", many + "/mine.txt")
        XCTAssertGreaterThan(PathText.batches((0..<520).map { "/notes/closed/\(long)\($0)" }).count, 1)
        XCTAssertEqual(try run("write", RestoreRequest(backup: id, items: [many], place: notes, new: false)), 0, "\(call.complaints.prefix(3))")
        XCTAssertEqual(call.lines.last?.restored, 520)
        XCTAssertEqual(OpenFolder(path: many)?.names?.count, 521)
        XCTAssertEqual(setAside, [])
    }

    func testReplacingAfterABackup() throws {
        let old = try backup()
        let changed = ["plain.txt", "a [1].txt", "hard-1.txt", "drafts/one.txt"].map { notes + "/" + $0 }
        for path in changed { try write("mine, newer", path) }
        let before = try backup()
        try write("mine, newer still", changed[1])
        let state = state(notes)
        let request = RestoreRequest(backup: old, items: [notes], place: root + "/Projects", new: false, replace: changed, before: before)
        XCTAssertEqual(try run("write", request), 0, "\(call.lines) \(call.complaints)")
        XCTAssertEqual(results(.replaced), ["/notes/drafts/one.txt", "/notes/hard-1.txt", "/notes/plain.txt"])
        XCTAssertEqual(call.lines.filter { $0.result == .leftAlone }.map { $0.why }, ["notInTheBackupBefore"])
        XCTAssertEqual(text(notes + "/plain.txt"), "the backup's plain.txt")
        XCTAssertEqual(text(notes + "/drafts/one.txt"), "the backup's drafts/one.txt")
        XCTAssertEqual(text(changed[1]), "mine, newer still")
        XCTAssertEqual(FileLook.at(notes + "/drafts/one.txt").look?.mode, 0o600)
        let now = self.state(notes)
        for (path, was) in state where !["", "/drafts", "/drafts/one.txt", "/hard-1.txt", "/plain.txt"].contains(path) { XCTAssertEqual(now[path], was, path) }
        XCTAssertEqual(setAside, [])
        XCTAssertEqual(locks, [])
        // The versions from before are in that backup.
        XCTAssertEqual(try restic(["dump", before, notes + "/plain.txt"]), ["mine, newer"])
    }

    func testReadingWithTheRealRestic() throws {
        let old = try backup()
        try write("mine, newer", notes + "/plain.txt")
        try write("new", notes + "/new.txt")
        let new = try backup()
        XCTAssertEqual(call.run(["search", "CAFÉ", old]), 0)
        XCTAssertEqual(call.lines.first?.path?.hasSuffix("/cafe\u{301}.txt"), true)
        call.lines = []
        XCTAssertEqual(call.run(["versions", notes + "/plain.txt", new, old]), 0)
        XCTAssertEqual(call.lines.map { $0.size }, [11, 22, nil])
        XCTAssertEqual(call.lines.map { $0.backup }, [new, old, nil])
        call.lines = []
        XCTAssertEqual(call.run(["versions", notes + "/plain.txt", String(old.prefix(8))]), 0)
        XCTAssertEqual(call.lines.first?.backup, String(old.prefix(8)))
        call.lines = []
        XCTAssertEqual(call.run(["versions", notes + "/plain.txt", new, String(repeating: "0", count: 64)]), 0)
        XCTAssertEqual(call.lines.map { $0.type }, [.gone, .version, .read])
        call.lines = []
        XCTAssertEqual(call.run(["compare", old, new]), 0)
        XCTAssertEqual(call.lines.map { $0.change }, [.new, .changed, nil])
        call.lines = []
        XCTAssertEqual(call.run(["fetch", old, notes + "/plain.txt", "22", root + "/fetched"]), 0)
        XCTAssertEqual(text(root + "/fetched"), "the backup's plain.txt")
        // A folder comes as an archive, which isn't of that size.
        XCTAssertEqual(call.run(["fetch", old, notes, "22", root + "/folder"]), 1)
        XCTAssertEqual(FileLook.at(root + "/folder"), .missing)
    }

    /// Stopped in the middle, by the owner and by an app that is gone: the place is as it was, and no lock is left.
    func testStoppedInTheMiddle() throws {
        let big = root + "/Projects/big"
        mkdir(big, 0o755)
        for index in 0..<6 {
            var bytes = Data(count: 40_000_000)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try bytes.write(to: URL(fileURLWithPath: big + "/\(index).bin"))
        }
        let id = try backup(big)
        try FileManager.default.removeItem(atPath: big)
        mkdir(big, 0o755)
        let request = RestoreRequest(backup: id, items: [big], place: root + "/Projects", new: false)
        for isCancel in [true, false] {
            let call = HelperCall(home)
            call.environment = self.call.environment
            call.onLine = { line in
                guard line.phase == .restoring else { return }
                if isCancel { call.cancellation.cancel() } else { call.isRead = false }
            }
            XCTAssertEqual(call.run(["restore", "write"], request: String(decoding: try JSONEncoder().encode(request), as: UTF8.self)), 130, "\(isCancel) \(call.complaints)")
            XCTAssertEqual(OpenFolder(path: big)?.names, [], "\(isCancel)")
            XCTAssertEqual(setAside, [], "\(isCancel)")
            XCTAssertEqual(locks, [], "\(isCancel)")
        }
        self.call = HelperCall(home)
        call.environment = ["RESTIC_CACHE_DIR": root + "/cache", "HOME": root, "TMPDIR": root]
        XCTAssertEqual(try run("write", request), 0)
        XCTAssertEqual(OpenFolder(path: big)?.names?.count, 6)
    }


    /// What the real restic says before it is stopped: it names a file once that file's content is written, long before
    /// its own end. So after a stop each file is called written or not, and a written one is there in its whole size.
    func testAStopKnowsWhichFilesTheRealResticHadWritten() throws {
        try FileManager.default.createDirectory(atPath: notes + "/big", withIntermediateDirectories: true)
        for index in 0..<12 {
            var bytes = Data(count: 20_000_000)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try bytes.write(to: URL(fileURLWithPath: notes + "/big/\(index).bin"))
        }
        let id = try backup(), new = root + "/Restored/one"
        let request = RestoreRequest(backup: id, items: [notes + "/big"], place: new, new: true)
        // A disk gives 240 MB in a tenth of a second. Slowed to 30 MB a second, a stop reaches restic in the middle.
        let slow = root + "/slow-restic"
        try write("#!/bin/bash\nif [ \"$1\" = restore ]; then exec \(RealRestoreTests.restic) \"$@\" --limit-download 30000; fi\nexec \(RealRestoreTests.restic) \"$@\"\n", slow)
        chmod(slow, 0o755)
        var object = home.settingsObject()
        object["restic"] = slow
        try home.writeSettings(object)
        let stopped = HelperCall(home)
        stopped.environment = call.environment
        // As soon as the helper counts a file that restic has named.
        stopped.onLine = { line in if line.type == .progress, (line.files ?? 0) >= 1 { stopped.cancellation.cancel() } }
        XCTAssertEqual(stopped.run(["restore", "write"], request: String(decoding: try JSONEncoder().encode(request), as: UTF8.self)), 130, "\(stopped.complaints)")
        let results = stopped.lines.filter { $0.type == .result }
        XCTAssertEqual(results.count, 12)
        XCTAssertEqual(Set(results.map { $0.result }), [.unfinished])
        let written = results.filter { $0.why == "written" }, not = results.filter { $0.why == "notWritten" }
        XCTAssertEqual(written.count + not.count, 12, "\(results.map { $0.why })")
        XCTAssertGreaterThanOrEqual(written.count, 1)
        XCTAssertGreaterThanOrEqual(not.count, 1, "restic had written every file before the stop reached it")
        for line in written {
            XCTAssertEqual(FileLook.at(line.path ?? "").look?.size, 20_000_000, line.path ?? "")
            XCTAssertEqual(FileManager.default.contents(atPath: line.path ?? ""), FileManager.default.contents(atPath: line.source ?? ""), line.path ?? "")
        }
        XCTAssertEqual(Set(results.map { $0.size }), [20_000_000])
        XCTAssertEqual(results.map { $0.source }.sorted { ($0 ?? "") < ($1 ?? "") }, (0..<12).map { notes + "/big/\($0).bin" }.sorted())
    }

    /// Into a new folder, stopped while restic writes, and then finished: the folder is the exact copy, also of a file that was
    /// left half written and of one that was changed in between.
    func testANewFolderThatIsStoppedAndThenFinished() throws {
        for index in 0..<6 {
            var bytes = Data(count: 40_000_000)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try FileManager.default.createDirectory(atPath: notes + "/big", withIntermediateDirectories: true)
            try bytes.write(to: URL(fileURLWithPath: notes + "/big/\(index).bin"))
        }
        let id = try backup(), new = root + "/Restored/one"
        let request = RestoreRequest(backup: id, items: [notes], place: new, new: true)
        let stopped = HelperCall(home)
        stopped.environment = call.environment
        // Once restic has begun the first big file, and long before it has written them all.
        var watching = false
        stopped.onLine = { line in
            guard line.phase == .waiting, !watching else { return }
            watching = true
            DispatchQueue.global().async {
                let patience = Date().addingTimeInterval(60)
                while (OpenFolder(path: new + "/notes/big")?.names ?? []).isEmpty, Date() < patience { usleep(2000) }
                stopped.cancellation.cancel()
            }
        }
        XCTAssertEqual(stopped.run(["restore", "write"], request: String(decoding: try JSONEncoder().encode(request), as: UTF8.self)), 130, "\(stopped.complaints)")
        XCTAssertEqual(stopped.lines.last?.type, .end)
        XCTAssertEqual(stopped.lines.last?.unfinished, names.count + 3 + 6)
        let record = try XCTUnwrap(RestoreRecord.unfinished(store: home.store))
        XCTAssertEqual([record.backup, record.place], [id, new])
        XCTAssertEqual(record.files, names.count + 3 + 6)
        XCTAssertEqual(locks, [])
        // Whatever the stop left: one file is half there for sure, and one was changed since.
        try write("half", new + "/notes/big/0.bin")
        try write("mine, edited", new + "/notes/plain.txt")
        XCTAssertNotEqual(state(new + "/notes"), state(notes))

        // The same restore again is refused, and so is another one into a new folder.
        XCTAssertEqual(try run("write", request), 43)
        XCTAssertEqual(try run("write", RestoreRequest(backup: id, items: [notes], place: root + "/Restored/two", new: true)), 43)
        XCTAssertEqual(FileLook.at(root + "/Restored/two"), .missing)

        var finish = request
        finish.finish = true
        XCTAssertEqual(try run("write", finish), 0, "\(call.lines.filter { $0.result == .failed }) \(call.complaints)")
        XCTAssertEqual(call.lines.last?.restored, names.count + 3 + 6)
        XCTAssertEqual(call.lines.last?.failed, 0)
        let copy = state(new + "/notes"), original = state(notes)
        XCTAssertEqual(copy.keys.sorted(), original.keys.sorted())
        for (path, was) in original { XCTAssertEqual(copy[path], was, path) }
        XCTAssertEqual(text(new + "/notes/plain.txt"), "the backup's plain.txt")
        XCTAssertEqual(FileLook.at(new + "/notes/hard-1.txt").look?.inode, FileLook.at(new + "/notes/hard-2.txt").look?.inode)
        XCTAssertEqual(FileLook.at(new + "/notes/hard-1.txt").look?.links, 2)
        XCTAssertNil(RestoreRecord.read(store: home.store))
        XCTAssertEqual(locks, [])
        // It is finished: nothing is left to finish.
        XCTAssertEqual(try run("write", finish), 43)
    }
}
