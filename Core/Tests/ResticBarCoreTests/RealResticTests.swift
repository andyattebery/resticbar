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

    /// What the settings window takes for a readable entry, and for one that leaves out everything, against what restic
    /// does with it. In parts, which the runner starts side by side.
    private func compareWithRestic(_ entries: (_ data: String) -> [String]) throws {
        let files = RealResticTests.files
        for file in files {
            let place = home.dataFolder.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("made-up\n".utf8).write(to: place)
        }
        XCTAssertEqual(try restic(["init"]).end, .exit(0))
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
            let stored = Set(try restic(["ls", "--json", "latest"]).out.compactMap { line -> String? in
                let item = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
                return item?["type"] as? String == "file" ? item?["path"] as? String : nil
            })
            XCTAssertEqual(stored, Set(files.map { LeftOut.onDisk(data + "/" + $0) }.filter { !LeftOut.matches(entry, path: $0) }), entry)
            // Refused for that, and only for that: what empties a backup, not what leaves a part.
            XCTAssertEqual(LeftOut.problem(entry, sets: [set]) == "This excludes everything in Home.", stored.isEmpty, entry)
        }
        XCTAssertGreaterThan(asked, 8)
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
