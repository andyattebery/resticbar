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

    // MARK: -

    func testANewFolderIsTheExactCopy() throws {
        let id = try backup(), new = root + "/Restored/one"
        let request = RestoreRequest(backup: id, items: [notes], place: new)
        XCTAssertEqual(try run("check", request), 0, "\(call.lines) \(call.complaints)")
        XCTAssertEqual(call.lines.last?.files, names.count + 3)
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
            XCTAssertEqual(try run("write", RestoreRequest(backup: id, items: [notes + "/" + name], place: new)), 0, "\(name): \(call.lines)")
            XCTAssertEqual(OpenFolder(path: new)?.names?.count, 1, name)
            XCTAssertEqual(text(new + "/" + PathText.name(name)), "the backup's \(name)", name)
        }
    }

    /// So many names that restic is started twice, in a folder that has no write permission after the first start.
    func testMoreNamesThanOneStartTakes() throws {
        let many = notes + "/closed", new = root + "/Restored/one"
        let long = String(repeating: "x", count: 200)
        for index in 0..<520 { try write("\(index)", many + "/\(long)\(index)") }
        chmod(many, 0o555)
        let id = try backup()
        // The folder is on the way to them, and isn't selected itself.
        let items = (0..<520).map { many + "/\(long)\($0)" } + [notes + "/plain.txt"]
        XCTAssertGreaterThan(PathText.batches((0..<520).map { "/closed/\(long)\($0)" }).count, 1)
        XCTAssertEqual(try run("write", RestoreRequest(backup: id, items: items, place: new)), 0, "\(call.complaints.prefix(3))")
        XCTAssertEqual(call.lines.last?.restored, 521)
        XCTAssertEqual(OpenFolder(path: new + "/closed")?.names?.count, 520)
        XCTAssertEqual(FileLook.at(new + "/closed").look?.mode, 0o555)
    }

    func testReadingWithTheRealRestic() throws {
        let old = try backup()
        try write("mine, newer", notes + "/plain.txt")
        let new = try backup()
        XCTAssertEqual(call.run(["search", "CAFÉ", old]), 0)
        XCTAssertEqual(call.lines.first?.path?.hasSuffix("/cafe\u{301}.txt"), true)
        call.lines = []
        // Each hit with its own size, and with the backup as it was asked for.
        XCTAssertEqual(call.run(["search", "plain", new, String(old.prefix(8))]), 0)
        XCTAssertEqual(call.lines.map { $0.size }, [11, nil, 22, nil])
        XCTAssertEqual(call.lines.map { $0.backup }, [new, new, String(old.prefix(8)), String(old.prefix(8))])
        call.lines = []
        XCTAssertEqual(call.run(["search", "plain", String(repeating: "0", count: 64), new]), 0)
        XCTAssertEqual(call.lines.map { $0.type }, [.gone, .hit, .searched])
        call.lines = []
        XCTAssertEqual(call.run(["fetch", old, notes + "/plain.txt", "22", root + "/fetched"]), 0)
        XCTAssertEqual(text(root + "/fetched"), "the backup's plain.txt")
        // A folder comes as an archive, which isn't of that size.
        XCTAssertEqual(call.run(["fetch", old, notes, "22", root + "/folder"]), 1)
        XCTAssertEqual(FileLook.at(root + "/folder"), .missing)
    }

    /// Several backups at once find what one after the other finds, each result with its own backup.
    func testASearchOfSeveralBackupsAtOnce() throws {
        var backups = [try backup()]
        for index in 1...4 {
            try write(String(repeating: "x", count: index), notes + "/plain.txt")
            try write("another", notes + "/plain \(index).txt")
            backups.append(try backup())
        }
        func found(atOnce width: Int) -> [String] {
            call.lines = []
            call.width = { _ in width }
            XCTAssertEqual(call.run(["search", "PLAIN"] + backups.reversed()), 0, "\(call.complaints)")
            XCTAssertEqual(call.lines.filter { $0.type == .searched }.map { $0.backup ?? "" }.sorted(), backups.sorted())
            return call.lines.filter { $0.type == .hit }.map { "\($0.backup ?? "") \($0.path ?? "") \($0.size ?? -1) \($0.modified ?? "")" }.sorted()
        }
        let oneByOne = found(atOnce: 1), several = found(atOnce: 3)
        XCTAssertEqual(oneByOne.count, 1 + 2 + 3 + 4 + 5)
        XCTAssertEqual(several, oneByOne)
        XCTAssertEqual(Set(several).count, 15)
        XCTAssertEqual(locks, [])
    }

    /// Stopped in the middle, by the owner and by an app that is gone: no lock is left, and no folder without its record.
    func testStoppedInTheMiddle() throws {
        let big = root + "/Projects/big"
        mkdir(big, 0o755)
        for index in 0..<6 {
            var bytes = Data(count: 40_000_000)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try bytes.write(to: URL(fileURLWithPath: big + "/\(index).bin"))
        }
        let id = try backup(big), new = root + "/Restored/one"
        let request = RestoreRequest(backup: id, items: [big], place: new)
        for isCancel in [true, false] {
            let call = HelperCall(home)
            call.environment = self.call.environment
            call.onLine = { line in
                guard line.phase == .restoring else { return }
                if isCancel { call.cancellation.cancel() } else { call.isRead = false }
            }
            XCTAssertEqual(call.run(["restore", "write"], request: String(decoding: try JSONEncoder().encode(request), as: UTF8.self)), 130, "\(isCancel) \(call.complaints)")
            XCTAssertEqual(locks, [], "\(isCancel)")
            // Had restic written nothing yet, the folder is gone again, and the record with it.
            XCTAssertEqual(RestoreRecord.read(store: home.store) == nil, FileLook.at(new) == .missing, "\(isCancel)")
            XCTAssertTrue(RestoreRecord.leave(store: home.store))
            try? FileManager.default.removeItem(atPath: new)
        }
        self.call = HelperCall(home)
        call.environment = ["RESTIC_CACHE_DIR": root + "/cache", "HOME": root, "TMPDIR": root]
        XCTAssertEqual(try run("write", request), 0)
        XCTAssertEqual(OpenFolder(path: new + "/big")?.names?.count, 6)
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
        let request = RestoreRequest(backup: id, items: [notes + "/big"], place: new)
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
        let request = RestoreRequest(backup: id, items: [notes], place: new)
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
        XCTAssertEqual(try run("write", RestoreRequest(backup: id, items: [notes], place: root + "/Restored/two")), 43)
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

    /// A restore in which a file fails comes to its end all the same, and gives the folders the backup's permissions. In one
    /// without write permission the finish has to make what is missing, and restic makes each link anew, also one that is there.
    func testAFinishWritesIntoFoldersWithoutWritePermission() throws {
        let closed = notes + "/closed"
        try write("one", closed + "/one.txt")
        try write("two", closed + "/inner/two.txt")
        symlink("one.txt", closed + "/link")
        link(closed + "/inner/two.txt", closed + "/inner/hard.txt")
        let data = root + "/repository/data"
        let packs = { Set((try? FileManager.default.subpathsOfDirectory(atPath: data)) ?? []) }
        _ = try backup()
        let before = packs()
        // The next backup adds the content of these two in one pack, which is bigger than that of its listings.
        for file in [closed + "/inner/late.bin", notes + "/late.bin"] {
            var bytes = Data(count: 500_000)
            bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try bytes.write(to: URL(fileURLWithPath: file))
        }
        chmod(closed + "/inner", 0o555)
        chmod(closed, 0o555)
        let id = try backup(), new = root + "/Restored/one"
        let size = { (path: String) in FileLook.at(data + "/" + path).look?.size ?? 0 }
        let pack = data + "/" + (try XCTUnwrap(packs().subtracting(before).max { size($0) < size($1) }))
        let request = RestoreRequest(backup: id, items: [notes], place: new)

        // A part of the repository can't be read, and can be again afterwards.
        XCTAssertEqual(rename(pack, root + "/aside"), 0)
        XCTAssertEqual(try run("write", request), 1)
        XCTAssertEqual(rename(root + "/aside", pack), 0)
        XCTAssertEqual(FileLook.at(new + "/notes/closed/inner/late.bin"), .missing)
        for folder in ["/notes/closed", "/notes/closed/inner"] { XCTAssertEqual(FileLook.at(new + folder).look?.mode, 0o555, folder) }
        XCTAssertNotNil(RestoreRecord.unfinished(store: home.store))

        var finish = request
        finish.finish = true
        XCTAssertEqual(try run("write", finish), 0, "\(call.lines.filter { $0.result == .failed }.map { "\($0.path ?? "") \($0.why ?? "")" })")
        let copy = state(new + "/notes"), original = state(notes)
        XCTAssertEqual(copy.keys.sorted(), original.keys.sorted())
        for (path, was) in original { XCTAssertEqual(copy[path], was, path) }
        XCTAssertNil(RestoreRecord.read(store: home.store))
        XCTAssertEqual(locks, [])
    }
}
