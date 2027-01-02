import XCTest
@testable import ResticBarCore

/// The real restic, with its address and password through the two pipes, against a repository in the test's own temporary
/// folder. Everything it writes is in there, its cache too. Skipped where Homebrew's restic isn't installed.
final class RealResticTests: XCTestCase {
    private static let restic = "/opt/homebrew/bin/restic"
    private var home: TestHome!

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: RealResticTests.restic) else { throw XCTSkip("no restic at \(RealResticTests.restic)") }
        home = try TestHome()
    }

    override func tearDown() {
        home?.remove()
    }

    private func restic(_ arguments: [String], password: String = "made-up-password-1") throws -> (end: ChildProcess.End, out: [String]) {
        var settings = try home.settings()
        settings.restic = RealResticTests.restic
        let access = RepositoryAccess(address: home.root.appendingPathComponent("repository").path, password: password)
        var out: [String] = []
        let end = ChildProcess(command: .passthrough(settings: settings, arguments: arguments), access: access,
                               environment: ["RESTIC_CACHE_DIR": home.root.appendingPathComponent("cache").path, "HOME": home.root.path])
            .run(onStdout: { out.append($0) }, onStderr: { out.append($0) })
        return (end, out)
    }

    func testABackupAndItsRestore() throws {
        try Data("made-up content\n".utf8).write(to: home.dataFolder.appendingPathComponent("a.txt"))
        XCTAssertEqual(try restic(["init"]).end, .exit(0))
        XCTAssertEqual(try restic(["backup", home.dataFolder.path]).end, .exit(0))
        XCTAssertEqual(try restic(["unlock"]).end, .exit(0))
        let list = try restic(["snapshots", "--json"])
        XCTAssertEqual(list.end, .exit(0))
        XCTAssertEqual(try Snapshots.parse(Data(list.out.joined(separator: "\n").utf8)).map { $0.paths }, [[home.dataFolder.path]])
        let back = home.root.appendingPathComponent("back")
        XCTAssertEqual(try restic(["restore", "latest", "--target", back.path]).end, .exit(0))
        XCTAssertEqual(try String(contentsOf: back.appendingPathComponent(home.dataFolder.path + "/a.txt"), encoding: .utf8), "made-up content\n")
        XCTAssertEqual(try restic(["snapshots"], password: "another").end, .exit(12))
    }

    /// What can't be read counts once, a folder too: restic names that one in its estimate of the size as well.
    func testAClosedFolderAndAClosedFileAreNamedOnceEach() throws {
        try make(["open.txt", "shut.txt", "closed/a.txt"])
        let data = home.dataFolder.path, shut = [data + "/closed", data + "/shut.txt"]
        for path in shut { try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path) }
        defer { for path in shut { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) } }
        let run = try restic(["backup", "--json", data])
        XCTAssertEqual(run.end, .exit(3))
        let named = run.out.compactMap { line -> String? in
            if case .unreadable(let item, _) = ResticOutput.parse(line: line) { return item } else { return nil }
        }
        XCTAssertEqual(named.sorted(), shut)
    }

    /// What the settings window takes for a readable entry, and for one that leaves out everything, against what restic
    /// does with it. In parts, which the runner starts side by side.
    private func compareWithRestic(_ entries: (_ data: String) -> [String]) throws {
        let files = RealResticTests.files
        try make(files)
        let data = home.dataFolder.path
        let set = Settings.BackupSet(name: "home", title: "Home", paths: [data], excludeFiles: [], skipCloudOnlyFiles: false, schedule: [])
        let list = home.root.appendingPathComponent("list")
        var asked = 0
        for entry in entries(data) {
            asked += 1
            try Data((entry + "\n").utf8).write(to: list)
            let run = try restic(["backup", "--json", "--exclude-file", list.path, data])
            let valid = Pattern(entry).isValid
            XCTAssertEqual(run.end == .exit(0), valid, "\(entry): \(run.out.last ?? "")")
            guard valid, run.end == .exit(0) else {
                XCTAssertNotNil(LeftOut.problem(entry, sets: [set]), entry)
                continue
            }
            let stored = try stored()
            XCTAssertEqual(stored, Set(files.map { LeftOut.onDisk(data + "/" + $0) }.filter { !LeftOut.matches(entry, path: $0) }), entry)
            // Refused for that, and only for that: what empties a backup, not what leaves a part.
            XCTAssertEqual(LeftOut.problem(entry, sets: [set]) == "This excludes everything in Home.", stored.isEmpty, entry)
        }
        XCTAssertGreaterThan(asked, 8)
    }

    /// A repository, and made-up files in the folder that is backed up.
    private func make(_ files: [String]) throws {
        for file in files {
            let place = home.dataFolder.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("made-up\n".utf8).write(to: place)
        }
        XCTAssertEqual(try restic(["init"]).end, .exit(0))
    }

    /// The files of the newest backup.
    private func stored() throws -> Set<String> {
        Set(try restic(["ls", "--json", "latest"]).out.compactMap { line -> String? in
            let item = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
            return item?["type"] as? String == "file" ? item?["path"] as? String : nil
        })
    }

    /// Each choice of the menu "Exclude" leaves out what its title says, and nothing else. What that is stands here by hand.
    private func exclude(_ files: [String], _ cases: [(selected: [String], choices: [(title: String, gone: Set<String>)])]) throws {
        try make(files)
        let data = home.dataFolder.path, list = home.root.appendingPathComponent("list")
        let set = Settings.BackupSet(name: "home", title: "Home", paths: [data], excludeFiles: [], skipCloudOnlyFiles: false, schedule: [])
        for (selected, wanted) in cases {
            // restic names a file as the disk has it, its accents too.
            let items = selected.map { LeftOut.onDisk(data + "/" + $0) }.map { LastResult.UnreadableItem(item: $0, message: "open \($0): permission denied") }
            let choices = Exclusion.choices(for: UnreadableFiles.rows(items, home: home.root.path), in: set)
            XCTAssertEqual(choices.map { $0.title }, wanted.map { $0.title })
            for (choice, gone) in zip(choices, wanted.map { $0.gone }) {
                try Data(choice.entries.map { $0 + "\n" }.joined().utf8).write(to: list)
                XCTAssertEqual(try restic(["backup", "--json", "--exclude-file", list.path, data]).end, .exit(0), choice.title)
                let kept = try stored()
                XCTAssertEqual(Set(files.filter { !kept.contains(data + "/" + $0) }), gone, "\(choice.title) for \(selected)")
                // The window takes the same files off its table.
                let entries = LeftOut.Entries(choice.entries)
                XCTAssertEqual(Set(files.filter { entries.cover(LeftOut.onDisk(data + "/" + $0)) }), gone, "\(choice.title) for \(selected)")
            }
        }
    }

    func testWhatExcludeLeavesOut() throws {
        let caches: Set = ["Caches/a.sqlite", "Caches/b.sqlite", "Caches/c.txt", "Caches/sub/d.sqlite", "Caches/.DS_Store", "Caches/plain"]
        try exclude(Array(caches) + ["Caches.sqlite", "Other/e.sqlite", "Other/f.txt", "Other/.DS_Store", "Other/plain", "h.txt", "my Caches/i.sqlite", "a.sqlite.txt"], [
            (["Caches/a.sqlite"], [("“a.sqlite”…", ["Caches/a.sqlite"]), ("Folder “Caches”…", caches), ("All “.sqlite” Files in “Caches”…", ["Caches/a.sqlite", "Caches/b.sqlite"])]),
            (["Caches/a.sqlite", "Caches/c.txt"], [("2 Selected Files…", ["Caches/a.sqlite", "Caches/c.txt"]), ("Folder “Caches”…", caches)]),
            (["Caches/b.sqlite", "Other/e.sqlite"], [("2 Selected Files…", ["Caches/b.sqlite", "Other/e.sqlite"]),
                                                      ("All “.sqlite” Files…", ["Caches/a.sqlite", "Caches/b.sqlite", "Caches/sub/d.sqlite", "Caches.sqlite", "Other/e.sqlite", "my Caches/i.sqlite"])]),
            // In the folder that the backup starts at.
            (["h.txt"], [("“h.txt”…", ["h.txt"]), ("All “.txt” Files in “data”…", ["h.txt", "a.sqlite.txt"])]),
            (["Caches/.DS_Store"], [("“.DS_Store”…", ["Caches/.DS_Store"]), ("Folder “Caches”…", caches)]),
            (["Caches/plain"], [("“plain”…", ["Caches/plain"]), ("Folder “Caches”…", caches)]),
        ])
    }

    func testWhatExcludeLeavesOutWithOddNames() throws {
        let odd = "o[d]d $x"
        try exclude([odd + "/a*b.t?t", odd + "/aXb.t?t", odd + "/aXb.tXt", "od $x/a*b.t?t", "odd/a*b.t?t", "do$lar.$x", "do$lar.x", "back\\slash.a\\b", "end ", "end", "Icon\r", "Icon",
                     "caf\u{E9}/caf\u{E9}.cafe\u{301}", "cafe/cafe.cafe", "#hash", "!bang", "~tilde/x"], [
            ([odd + "/a*b.t?t"], [("“a*b.t?t”…", [odd + "/a*b.t?t"]), ("Folder “o[d]d $x”…", [odd + "/a*b.t?t", odd + "/aXb.t?t", odd + "/aXb.tXt"]),
                                  ("All “.t?t” Files in “o[d]d $x”…", [odd + "/a*b.t?t", odd + "/aXb.t?t"])]),
            (["do$lar.$x"], [("“do$lar.$x”…", ["do$lar.$x"]), ("All “.$x” Files in “data”…", ["do$lar.$x"])]),
            (["back\\slash.a\\b"], [("“back\\slash.a\\b”…", ["back\\slash.a\\b"]), ("All “.a\\b” Files in “data”…", ["back\\slash.a\\b"])]),
            (["end "], [("“end ”…", ["end "])]),
            (["Icon\r"], [("“Icon\r”…", ["Icon\r"])]),
            (["caf\u{E9}/caf\u{E9}.cafe\u{301}"], [("“caf\u{E9}.cafe\u{301}”…", ["caf\u{E9}/caf\u{E9}.cafe\u{301}"]), ("Folder “caf\u{E9}”…", ["caf\u{E9}/caf\u{E9}.cafe\u{301}"]),
                                                   ("All “.cafe\u{301}” Files in “caf\u{E9}”…", ["caf\u{E9}/caf\u{E9}.cafe\u{301}"])]),
            (["#hash", "!bang"], [("2 Selected Files…", ["#hash", "!bang"])]),
            (["~tilde/x"], [("“x”…", ["~tilde/x"]), ("Folder “~tilde”…", ["~tilde/x"])]),
        ])
    }

    private static let files = ["a.txt", "b.log", "sub/a.txt", "sub/deep/c.txt", "Library/x", "sp ace/d", "[odd]/e", "do$lar/f", "back\\slash/g", ".hidden/h", "caf\u{E9}/i"]

    func testEntriesOfAListNames() throws {
        try compareWithRestic { ["*", "**", "?.txt", "*.log", "sub", "Library", "data", "deep/c.txt", $0, $0 + "/", "/"] }
    }

    func testEntriesOfAListFolders() throws {
        try compareWithRestic { [$0 + "/*", $0 + "/**", $0 + "/sub", $0 + "/sub/**", $0 + "/**/c.txt", $0 + "/sp ace", $0 + "/.*", $0 + "/../data/sub",
                                 $0 + "//sub/./deep", self.home.root.path, $0 + "/??", $0 + "/[^.]*", $0 + "/[^a-s]*", $0 + "/[a-zA-Z0-9]*", "/../.." + $0, "/.." + $0 + "/sub", $0 + "/SUB", $0 + "/caf\u{E9}", $0 + "/cafe\u{301}"] }
    }

    func testEntriesOfAListBrackets() throws {
        try compareWithRestic { [$0 + "/s?b", $0 + "/[a-s]*", $0 + "/[^a-s]*", $0 + "/\\[odd]", $0 + "/[odd]", $0 + "/do$$lar", $0 + "/back\\\\slash", "[\\]x]", "[a\\-z]*"] }
    }

    func testEntriesOfAListThatResticCanNotRead() throws {
        try compareWithRestic { _ in ["[abc", "a[", "[]a]", "[a-]", "[-a]", "[a-z", "x\\", "[", "[^]"] }
    }

    func testEntriesOfAListThatWereChosen() throws {
        try compareWithRestic { data in RealResticTests.files.map { LeftOut.line(chosen: LeftOut.onDisk(data + "/" + $0)) } }
    }
}
