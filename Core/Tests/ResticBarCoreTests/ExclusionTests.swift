import XCTest
@testable import ResticBarCore

/// What the menu "Exclude" offers for the selected files. What each choice leaves out of a backup is in `RealResticTests`.
final class ExclusionTests: XCTestCase {
    private let set = Settings.BackupSet(name: "home", title: "Home", paths: ["/data/alex"], excludeFiles: [], skipCloudOnlyFiles: true, schedule: [])

    private func choices(_ paths: String..., of set: Settings.BackupSet? = nil) -> [Exclusion] { choices(paths, of: set) }

    private func choices(_ paths: [String], of set: Settings.BackupSet? = nil) -> [Exclusion] {
        let items = paths.map { LastResult.UnreadableItem(item: $0, message: "open \($0): permission denied") }
        return Exclusion.choices(for: UnreadableFiles.rows(items, home: "/data/alex"), in: set ?? self.set)
    }

    func testOneFile() {
        XCTAssertEqual(choices("/data/alex/Documents/letter.txt"), [
            Exclusion(title: "“letter.txt”…", entries: ["/data/alex/Documents/letter.txt"]),
            Exclusion(title: "Folder “Documents”…", entries: ["/data/alex/Documents"]),
            Exclusion(title: "All “.txt” Files in “Documents”…", entries: ["/data/alex/Documents/*.txt"]),
        ])
        XCTAssertEqual(choices([]), [])
    }

    func testSeveralFilesOfOneFolder() {
        let caches = "/data/alex/Library/Caches"
        XCTAssertEqual(choices(caches + "/a.sqlite", caches + "/b.sqlite"), [
            Exclusion(title: "2 Selected Files…", entries: [caches + "/a.sqlite", caches + "/b.sqlite"]),
            Exclusion(title: "Folder “Caches”…", entries: [caches]),
            Exclusion(title: "All “.sqlite” Files in “Caches”…", entries: [caches + "/*.sqlite"]),
        ])
        // Two kinds.
        XCTAssertEqual(choices(caches + "/a.sqlite", caches + "/b.db").map { $0.title }, ["2 Selected Files…", "Folder “Caches”…"])
        // restic tells capitals apart, so ".JPG" isn't ".jpg".
        XCTAssertEqual(choices(caches + "/a.jpg", caches + "/b.JPG").map { $0.title }, ["2 Selected Files…", "Folder “Caches”…"])
        // A file that is in the record twice is one.
        XCTAssertEqual(choices(caches + "/a", caches + "/a").first, Exclusion(title: "“a”…", entries: [caches + "/a"]))
        XCTAssertEqual(choices((0..<1200).map { "\(caches)/\($0)" }).first?.title, "\(1200.formatted()) Selected Files…")
    }

    func testFilesOfSeveralFolders() {
        XCTAssertEqual(choices("/data/alex/One/a.sqlite", "/data/alex/Two/b.sqlite"), [
            Exclusion(title: "2 Selected Files…", entries: ["/data/alex/One/a.sqlite", "/data/alex/Two/b.sqlite"]),
            Exclusion(title: "All “.sqlite” Files…", entries: ["*.sqlite"]),
        ])
        XCTAssertEqual(choices("/data/alex/One/a.sqlite", "/data/alex/Two/b.txt").map { $0.title }, ["2 Selected Files…"])
    }

    func testAFileWithoutAnEnding() {
        for name in ["Makefile", ".DS_Store", "ends.", "a. ", "Report v1.2 final"] {
            XCTAssertEqual(choices("/data/alex/x/" + name).map { $0.entries.count }, [1, 1], name)
            XCTAssertEqual(choices("/data/alex/x/" + name).last?.title, "Folder “x”…", name)
        }
        XCTAssertEqual(choices("/data/alex/x/a.tar.gz").last?.entries, ["/data/alex/x/*.gz"])
        XCTAssertEqual(choices("/data/alex/x/.hidden.plist").last?.entries, ["/data/alex/x/*.plist"])
    }

    /// Without the folder that it starts at nothing would be left of the backup, and the settings refuse that.
    func testAFileInAFolderThatTheBackupStartsAt() {
        XCTAssertEqual(choices("/data/alex/letter.txt").map { $0.title }, ["“letter.txt”…", "All “.txt” Files in “alex”…"])
        var two = set
        two.paths = ["/data/alex/Music", "/data/alex/Documents/Work"]
        XCTAssertEqual(choices("/data/alex/Music/a", of: two).map { $0.title }, ["“a”…"])
        XCTAssertEqual(choices("/data/alex/Music/sub/a", of: two).map { $0.title }, ["“a”…", "Folder “sub”…"])
        // The folder itself couldn't be listed: it isn't offered either, and not among others.
        XCTAssertEqual(choices("/data/alex"), [])
        XCTAssertEqual(choices("/data/alex/Music", of: two), [])
        XCTAssertEqual(choices("/data/alex/Music", "/data/alex/Documents/Work/a", of: two), [])
        var disk = set
        disk.paths = ["/"]
        XCTAssertEqual(choices("/a.txt", of: disk), [Exclusion(title: "“a.txt”…", entries: ["/a.txt"]), Exclusion(title: "All “.txt” Files in “/”…", entries: ["/*.txt"])])
    }

    /// Without its folder nobody knows which file it is, and an entry of its name alone would mean every file of that name.
    func testAnItemWithoutItsFolder() {
        for path in ["letter.txt", "", "Documents/letter.txt"] {
            XCTAssertEqual(choices(path), [], path)
            XCTAssertEqual(choices(path, "/data/alex/Documents/letter.txt"), [], path)
        }
    }

    /// Every choice is one that the sheet can save: an entry that restic reads, and that leaves something of the backup.
    func testEveryEntryCanBeSaved() {
        let names = ["a*b.t?t", "[odd].sqlite", "do$lar.$x", "back\\slash.a\\b", " space .txt", "caf\u{E9}.cafe\u{301}", "#hash.txt", "!bang.txt", "trailing ", "Icon\r", "line\nbreak.txt", "~tilde"]
        for name in names {
            for choice in choices("/data/alex/o[d]d $x/" + name) {
                for entry in choice.entries { XCTAssertNil(LeftOut.problem(entry, sets: [set]), "\(choice.title): \(entry)") }
            }
        }
        XCTAssertEqual(choices("/data/alex/o[d]d $x/a*b.t?t").map { $0.entries[0] },
                       ["/data/alex/o\\[d]d $$x/a\\*b.t\\?t", "/data/alex/o\\[d]d $$x", "/data/alex/o\\[d]d $$x/*.t\\?t"])
    }

    /// A menu is as wide as its longest item. Both ends of a name say something.
    func testALongNameIsCutInItsMiddle() {
        let long = "a very long name that goes on and on and says nothing much until its end.sqlite"
        let titles = choices("/data/alex/\(long)/\(long)").map { $0.title }
        XCTAssertEqual(titles, ["“a very long name tha…until its end.sqlite”…", "Folder “a very long name tha…until its end.sqlite”…",
                                "All “.sqlite” Files in “a very long name tha…until its end.sqlite”…"])
        XCTAssertEqual(choices("/data/alex/x/" + String(repeating: "x", count: 40)).first?.title, "“" + String(repeating: "x", count: 40) + "”…")
        // The entries are whole.
        XCTAssertEqual(choices("/data/alex/\(long)/\(long)").first?.entries, ["/data/alex/\(long)/\(long)"])
    }
}
