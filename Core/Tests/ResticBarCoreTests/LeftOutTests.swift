import XCTest
@testable import ResticBarCore

final class LeftOutTests: XCTestCase {
    private let home = "/data/alex"

    private func set(_ title: String, _ paths: String...) -> Settings.BackupSet {
        Settings.BackupSet(name: title.lowercased(), title: title, paths: paths, excludeFiles: [], skipCloudOnlyFiles: true, schedule: [])
    }

    private var both: [Settings.BackupSet] { [set("Home", home), set("Containers", home + "/Library/Containers")] }

    func testWhatALineLooksLike() {
        XCTAssertEqual(LeftOut.shown("/data/alex/Library/Caches", home: home), "~/Library/Caches")
        XCTAssertEqual(LeftOut.shown("/data/alex", home: home), "~")
        XCTAssertEqual(LeftOut.shown("/data/alexander/x", home: home), "/data/alexander/x")
        XCTAssertEqual(LeftOut.line(typed: " ~/a b \n", home: home), "/data/alex/a b")
        XCTAssertEqual(LeftOut.line(typed: "~", home: home), "/data/alex")
        XCTAssertEqual(LeftOut.line(typed: "*.tmp", home: home), "*.tmp")
        XCTAssertEqual(LeftOut.line(typed: "~other/x", home: home), "~other/x")
        XCTAssertEqual(LeftOut.line(chosen: "/a/[x]*?/$y\\z"), "/a/\\[x]\\*\\?/$$y\\\\z")
    }

    /// restic cuts the space off a line's end, and a line break would make two lines of it.
    func testAChosenNameThatALineCanNotHold() {
        let set = set("Home", home)
        for (path, line) in [("/data/alex/x ", "/data/alex/x[ ]"), ("/data/alex/x  ", "/data/alex/x [ ]"), ("/data/alex/x\u{A0}", "/data/alex/x[\u{A0}]"), ("/data/alex/Icon\r", "/data/alex/Icon?"),
                             ("/data/alex/a\nb ", "/data/alex/a?b[ ]"), ("/data/alex/a\r\nb", "/data/alex/a??b"), ("/data/alex/ x/y", "/data/alex/ x/y")] {
            XCTAssertEqual(LeftOut.line(chosen: path), line)
            XCTAssertTrue(LeftOut.matches(line, path: path), line)
            XCTAssertNil(LeftOut.problem(line, sets: [set]), line)
            // It comes back from the field that it is typed into.
            XCTAssertEqual(LeftOut.line(typed: LeftOut.shown(line, home: home), home: home), line)
        }
    }

    /// The same answer as line by line, but for a "!".
    func testManyFilesAgainstManyEntries() {
        let lines = ["/data/alex/a", "*.tmp", "/data/alex/b/*.log", "!/data/alex/a/keep", "["]
        let entries = LeftOut.Entries(lines)
        for (path, covered) in [("/data/alex/a", true), ("/data/alex/a/x/y", true), ("/data/alex/c/x.tmp", true), ("/data/alex/b/x.log", true), ("/data/alex/b/c/x.log", false), ("/data/alex/d", false),
                                // restic leaves it out with its folder. That isn't worked out here, and nothing is promised.
                                ("/data/alex/a/keep", false), ("/data/alex/a/keep/x", false)] {
            XCTAssertEqual(entries.cover(path), covered, path)
        }
        XCTAssertFalse(LeftOut.Entries([]).cover("/data/alex/a"))
    }

    func testCommentsAndEmptyLinesAreNoEntries() {
        XCTAssertEqual(LeftOut.entries("# made by hand\n\n/a\n  /b  \n  # c\n"), ["/a", "/b"])
        XCTAssertEqual(LeftOut.entries(""), [])
    }

    func testEntriesThatCanNotBeInAList() {
        let unreadable = "Invalid pattern: [ without ], or \\ at the end."
        let cases: [(String, String?)] = [
            ("/data/alex/x", nil), ("*.tmp", nil), ("node_modules", nil), ("/data/alex/a/**/b", nil), ("/data/alex/a$$b", nil), ("/data/alex/[a-c]x", nil),
            ("", "Enter a pattern."),
            ("#x", "Patterns can’t start with #."),
            ("!x", "Patterns can’t start with !."),
            ("/data/alex/$x", "Use $$ for a dollar sign."),
            ("/data/alex/$$$x", "Use $$ for a dollar sign."),
            ("x\ny", "Patterns can’t contain line breaks, or start or end with a space."),
            ("/data/alex/x ", "Patterns can’t contain line breaks, or start or end with a space."),
            ("[abc", unreadable), ("/data/alex/[a-]", unreadable), ("/data/alex/x\\", unreadable),
            ("[z-a]", "Invalid pattern: the range is reversed."),
        ]
        for (line, problem) in cases { XCTAssertEqual(LeftOut.problem(line, sets: both), problem, line) }
    }

    /// restic would end well with an empty backup, and nothing would say so.
    func testAnEntryThatLeavesABackupEmptyIsRefused() {
        let all = ["/data/alex", "/data", "/", "/data/alex/*", "/data/alex/**", "*", "**", "alex", "/data/alex/../alex", "/data/a*/", "?*", "/../../data/alex", "/data/alex/../../../data/alex/*"]
        for line in all { XCTAssertEqual(LeftOut.problem(line, sets: both), "This excludes everything in Home.", line) }
        for line in ["Library", "/data/alex/Library", "/data/alex/Library/*", "/data/alex/Library/Containers", "Containers", "/data/alex/*/Containers"] {
            XCTAssertEqual(LeftOut.problem(line, sets: both), "This excludes everything in Containers.", line)
            // In a list that only Home uses it leaves out a part.
            XCTAssertNil(LeftOut.problem(line, sets: [both[0]]), line)
        }
        // A part of what is in there is fine.
        for line in ["/data/alex/??", "/data/alex/[^.]*", "/data/alex/[^a-s]*", "/data/alex/.*", "/data/alex/L*", "/data/alex/*.txt", "/data/alex/*/x"] { XCTAssertNil(LeftOut.problem(line, sets: [both[0]]), line) }
        XCTAssertEqual(LeftOut.problem("/*", sets: [set("Disk", "/")]), "This excludes everything in Disk.")
    }

    func testAChangedListKeepsItsCommentsAndItsOrder() {
        let text = "# Written by an installer.\n/a\n/b\n# why\n/c\n"
        XCTAssertEqual(LeftOut.changed(text, removing: ["/b"], adding: ["/d", "/a", "/d"]), "# Written by an installer.\n/a\n# why\n/c\n/d\n")
        XCTAssertEqual(LeftOut.changed("", removing: ["/b"], adding: ["/d"]), "/d\n")
        XCTAssertEqual(LeftOut.changed("/a", removing: [], adding: ["/b"]), "/a\n/b\n")
        XCTAssertEqual(LeftOut.changed("/a\n", removing: ["/a"], adding: []), "")
    }

    /// For Swift the two are one text, and restic finds a file under one of them only.
    func testAnAccentThatIsStoredAnotherWay() throws {
        let whole = "/a/caf\u{E9}", apart = "/a/cafe\u{301}"
        XCTAssertEqual(whole, apart)
        XCTAssertFalse(LeftOut.matches(whole, path: apart))
        let text = LeftOut.changed(whole + "\n", removing: [], adding: [apart])
        XCTAssertTrue(text.isSame(whole + "\n" + apart + "\n"))
        XCTAssertTrue(LeftOut.changed(text, removing: [whole], adding: []).isSame(apart + "\n"))
        // As the disk has it, whatever hands the path over.
        let home = try TestHome()
        defer { home.remove() }
        let folder = home.root.path + "/caf\u{E9}", link = home.root.path + "/Link"
        mkdir(folder, 0o755)
        symlink(folder, link)
        XCTAssertTrue(LeftOut.onDisk(home.root.path + "/cafe\u{301}").hasSuffix("/caf\u{E9}") && LeftOut.onDisk(home.root.path + "/cafe\u{301}").utf8.count == folder.utf8.count)
        XCTAssertEqual(LeftOut.onDisk(home.root.path + "/link"), link)
        XCTAssertEqual(LeftOut.onDisk(home.root.path + "/gone"), home.root.path + "/gone")
    }

    func testAListIsWrittenInOneMoveAndForItsOwnerAlone() throws {
        let home = try TestHome()
        defer { home.remove() }
        let list = home.root.appendingPathComponent("excludes")
        XCTAssertTrue(LeftOut.write("/x\n", to: list, stateFolder: home.locations.stateFolder))
        XCTAssertEqual(try String(contentsOf: list, encoding: .utf8), "/x\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: list.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.locations.stateFolder.path), [])
        XCTAssertFalse(LeftOut.write("/y\n", to: home.root.appendingPathComponent("no/such/list"), stateFolder: home.locations.stateFolder))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.locations.stateFolder.path), [])
    }
}
