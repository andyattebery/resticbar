import XCTest
@testable import ResticBarCore

/// The commands that read a backup, against the stand-in for restic.
final class BackupReadingTests: XCTestCase {
    private let notes = "/private/tmp/resticbar-fixtures-restore/data/notes"
    private let one = "0123abcd", two = "4567abcd"
    private var home: TestHome!
    private var call: HelperCall!

    override func setUpWithError() throws {
        home = try TestHome()
        call = HelperCall(home)
    }

    override func tearDown() { home.remove() }

    private func match(_ path: String, type: String = "file", size: Int = 3) -> String {
        #"{"path":"\#(path)","type":"\#(type)","size":\#(size),"mtime":"2026-01-05T15:00:03.25-06:00"}"#
    }

    private func answer(_ groups: [(String, [String])]) -> String {
        "[" + groups.map { #"{"matches":[\#($0.1.joined(separator: ","))],"hits":\#($0.1.count),"snapshot":"\#($0.0)"}"# }.joined(separator: ",") + "]\n"
    }

    // MARK: - every command

    func testAWrongCallStartsNothing() {
        for arguments in [[], ["list"], ["list", one], ["list", "latest", "/a"], ["list", "0123", "/a"], ["list", one, "a"], ["list", one, "/a/../b"],
                          ["search", "", one], ["search", "a/b", one], ["search", "a"], ["versions", "/", one], ["versions", "/a"],
                          ["compare", one], ["compare", one, two, two], ["fetch", one, "/a", "-1", "/b"], ["fetch", one, "/a", "x", "/b"],
                          ["fetch", one, "/a", "1", "b"], ["restore"], ["restore", "it"], ["restore", "check", "x"], ["other"]] {
            XCTAssertNil(call.run(arguments), "\(arguments)")
        }
        for request in ["", "[]", "{}", #"{"backup":"0123abcd","items":["/a"],"place":"/b"}"#, #"{"backup":"0123abcd","items":["/a"],"place":"/b","new":1}"#] {
            XCTAssertEqual(call.run(["restore", "write"], request: request), 64, request)
        }
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertTrue(call.lines.isEmpty)
    }

    func testWrongSettingsAndAClosedKeychain() throws {
        let request = #"{"backup":"0123abcd","items":["/a"],"place":"/b","new":true}"#
        let calls = [["list", one, "/a"], ["search", "a", one], ["versions", "/a", one], ["compare", one, two], ["fetch", one, "/a", "1", home.root.path + "/b"],
                     ["restore", "check"], ["restore", "write"]]
        home.secrets.isLocked = true
        for arguments in calls { XCTAssertEqual(call.run(arguments, request: request), 42, "\(arguments)") }
        XCTAssertTrue(call.complaints.allSatisfy { $0.hasPrefix("The Mac's keychain is locked") })
        var object = home.settingsObject()
        object["version"] = 1
        try home.writeSettings(object)
        for arguments in calls { XCTAssertEqual(call.run(arguments, request: request), 41, "\(arguments)") }
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertTrue(call.lines.isEmpty)
    }

    func testResticsFailureIsPassedOn() throws {
        for command in ["ls", "find", "diff", "dump"] { try home.fake(command + ".exit", "12") }
        try home.fake("snapshots.exit", "12")
        for arguments in [["list", one, "/a"], ["search", "a", one], ["versions", "/a", one], ["compare", one, two], ["fetch", one, "/a", "1", home.root.path + "/b"]] {
            XCTAssertEqual(call.run(arguments), 12, "\(arguments)")
        }
        XCTAssertTrue(call.lines.isEmpty)
        XCTAssertEqual(home.given().first, "made-up-address-0 made-up-password-0")
    }

    /// The one that is running gets SIGINT, and no further one is started.
    func testACancelAndAnOutputThatNobodyReads() throws {
        try home.fake("find.hold", "")
        try home.fake("find.stdout", "[\n")
        let cancellation = call.cancellation
        DispatchQueue.global().async {
            _ = eventually { self.home.calls().count == 1 }
            Thread.sleep(forTimeInterval: 0.2)
            cancellation.cancel()
        }
        XCTAssertEqual(call.run(["search", "a", one, two]), 130)
        XCTAssertEqual(home.calls().count, 2)
        XCTAssertEqual(home.calls().last, "INT")

        let gone = HelperCall(home)
        gone.isRead = false
        try home.fake("ls.stdout", fixture: "ls-folders.stdout")
        XCTAssertEqual(gone.run(["list", one, notes]), 130)
        XCTAssertTrue(gone.cancellation.isCancelled)
    }

    // MARK: - list

    func testListingTwoFoldersOneInsideTheOther() throws {
        try home.fake("ls.stdout", fixture: "ls-recursive.stdout")
        XCTAssertEqual(call.run(["list", one, notes + "/", notes + "/drafts"]), 0)
        XCTAssertEqual(home.calls(), ["ls --json --no-lock --repository-file /dev/fd/3 --password-file /dev/fd/4 0123abcd \(notes) \(notes)/drafts"])
        let paths = call.lines.compactMap { $0.path }
        XCTAssertEqual(call.lines.count, 24)
        XCTAssertTrue(call.lines.allSatisfy { $0.type == .item })
        XCTAssertEqual(paths.filter { $0.hasPrefix(notes + "/drafts") }, [notes + "/drafts", notes + "/drafts/one.txt", notes + "/drafts/two.txt"])
        // Of a folder that wasn't asked for only itself.
        XCTAssertEqual(paths.filter { $0.contains("archive") }, [notes + "/archive [old]"])
        let plain = try XCTUnwrap(call.lines.first { $0.path == notes + "/plain.txt" })
        XCTAssertEqual(plain.kind, .file)
        XCTAssertEqual(plain.size, 18)
        XCTAssertNotNil(plain.modified)
    }

    func testAFolderThatIsNotInTheBackup() throws {
        try home.fake("ls.stdout", fixture: "ls-absent.stdout")
        XCTAssertEqual(call.run(["list", one, notes + "/drafts", notes + "/none", "/"]), 0)
        XCTAssertEqual(call.lines.filter { $0.type == .absent }.map { $0.path }, [notes + "/none"])
        XCTAssertEqual(call.lines.filter { $0.type == .item }.count, 3)
    }

    // MARK: - search

    func testASearchTakesTheTextAsItIsAndGoesByTheItemsOwnName() throws {
        try home.fake("find.stdout", fixture: "find-name.stdout")
        XCTAssertEqual(call.run(["search", "DRAFTS", one]), 0)
        XCTAssertEqual(home.calls(), ["find --json --no-lock --repository-file /dev/fd/3 --password-file /dev/fd/4 --ignore-case --snapshot 0123abcd *DRAFTS*"])
        // restic also named the two files in the folder.
        XCTAssertEqual(call.lines.map { $0.type }, [.hit, .searched])
        XCTAssertEqual(call.lines[0].path, notes + "/drafts")
        XCTAssertEqual(call.lines[0].backup, one)
        XCTAssertEqual(call.lines[1].hits, 1)
        XCTAssertEqual(call.lines[1].more, false)
        XCTAssertEqual(call.lines[1].incomplete, false)
        XCTAssertEqual(ResticCommand.search(settings: try home.settings(), text: "a[*?\\", backup: one).arguments.last, #"*a\[\*\?\\*"#)
    }

    func testBothFormsOfAnAccent() throws {
        try home.fake("find.stdout", answer([(one, [match("/a/cafe\u{301}.txt"), match("/a/CAFÉ"), match("/a/cafe.txt")])]))
        for text in ["café", "cafe\u{301}"] {
            call.lines = []
            XCTAssertEqual(call.run(["search", text, one]), 0)
            XCTAssertEqual(call.lines.filter { $0.type == .hit }.count, 2)
            let patterns = ResticCommand.search(settings: try home.settings(), text: text, backup: one).arguments.suffix(2).map { Array($0.utf8) }
            XCTAssertEqual(patterns, [Array("*caf\u{e9}*".utf8), Array("*cafe\u{301}*".utf8)])
        }
    }

    func testASearchWithTooManyHitsEndsEarlyAndGoesOnWithTheNextBackup() throws {
        let many = (0...BackupReading.mostHits).map { match("/a/x\($0)") }
        try home.fake("find.1.stdout", answer([(one, many)]))
        try home.fake("find.2.stdout", "Unable to load tree 01\n" + answer([(two, [match("/a/x")])]))
        XCTAssertEqual(call.run(["search", "x", one, two]), 0)
        let searched = call.lines.filter { $0.type == .searched }
        XCTAssertEqual(searched.map { $0.hits }, [5000, 1])
        XCTAssertEqual(searched.map { $0.more }, [true, false])
        XCTAssertEqual(searched.map { $0.incomplete }, [false, true])
        XCTAssertEqual(call.lines.filter { $0.type == .hit }.count, 5001)
        XCTAssertEqual(call.lines.last?.backup, two)
    }

    // MARK: - versions

    func testVersionsAreReadFromFiveBackupsAtATime() throws {
        try home.fake("find.stdout", fixture: "find-path.stdout")
        let backups = (0..<12).map { String(format: "%08x", $0) }
        XCTAssertEqual(call.run(["versions", notes + "/changes.txt"] + backups), 0)
        XCTAssertEqual(home.calls().count, 3)
        XCTAssertEqual(call.lines.filter { $0.type == .read }.map { $0.backups }, [5, 5, 2])
        let versions = Array(call.lines.prefix(2))
        XCTAssertEqual(versions.map { $0.type }, [.version, .version])
        XCTAssertEqual(versions.map { $0.size }, [35, 20])
        // Each with the backup it is from, by its whole identifier.
        XCTAssertEqual(versions.map { $0.backup?.count }, [64, 64])
        XCTAssertEqual(call.lines[2].incomplete, false)
        XCTAssertNotEqual(versions[0].backup, versions[1].backup)
        XCTAssertTrue(home.calls()[0].hasSuffix("--snapshot 00000003 --snapshot 00000004 \(notes)/changes.txt"))
    }

    func testAFolderOfThatNameIsNoVersion() throws {
        try home.fake("find.stdout", answer([(one, [match("/a/b", type: "dir"), match("/a/b/c")]), (two, [match("/a/b")])]))
        XCTAssertEqual(call.run(["versions", "/a/b", one, two]), 0)
        XCTAssertEqual(call.lines.filter { $0.type == .version }.map { $0.backup }, [two])
    }

    /// restic finds nothing in any of them when one is gone.
    func testABackupThatIsGoneIsNamedAndTheOthersAreRead() throws {
        try home.fake("find.1.stderr", fixture: "find-no-backup.stderr")
        try home.fake("find.1.exit", "1")
        try home.fake("find.2.stdout", answer([(one, [match("/a/b")])]))
        XCTAssertEqual(call.run(["versions", "/a/b", one, two]), 0)
        XCTAssertEqual(call.lines.map { $0.type }, [.gone, .version, .read])
        XCTAssertEqual(call.lines[0].backup, two)
        XCTAssertFalse(home.calls().last!.contains(two))
        // While a cleanup has the repository locked too, and whatever host a backup is of.
        XCTAssertTrue(home.calls()[1].hasPrefix("snapshots --json --no-lock ") && !home.calls()[1].contains("--host"), home.calls()[1])
        // All are there, so it failed for another reason.
        let other = HelperCall(home)
        try home.fake("find.exit", "1")
        XCTAssertEqual(other.run(["versions", "/a/b", one]), 1)
        XCTAssertTrue(other.lines.isEmpty)
    }

    func testVersionsThatResticCouldNotLookFor() throws {
        try home.fake("find.stdout", "Unable to load tree 01\n" + answer([(one, [match("/a/b")])]))
        XCTAssertEqual(call.run(["versions", "/a/b", one, two]), 0)
        XCTAssertEqual(call.lines.map { $0.incomplete }, [nil, true])
    }

    func testASearchGoesOnAfterABackupThatIsGone() throws {
        try home.fake("find.1.exit", "1")
        try home.fake("find.2.stdout", answer([(one, [match("/a/x")])]))
        XCTAssertEqual(call.run(["search", "x", two, one]), 0)
        XCTAssertEqual(call.lines.map { $0.type }, [.gone, .hit, .searched])
        XCTAssertEqual(call.lines.map { $0.backup }, [two, one, one])
    }

    func testANameIsSearchedLetterByLetter() throws {
        try home.fake("find.stdout", answer([(one, [match("/a/👍🏽.txt"), match("/\u{301}x/👍")])]))
        XCTAssertEqual(call.run(["search", "👍", one]), 0)
        XCTAssertEqual(call.lines.filter { $0.type == .hit }.count, 2)
    }

    /// restic refuses a host beside a backup's identifier.
    func testAHostOfTheTerminalIsNotHandedOn() throws {
        call.environment = ["RESTIC_HOST": "example-mac", "PATH": "/usr/bin:/bin"]
        try home.fake("ls.run", #"echo "host: ${RESTIC_HOST:-none}, ${RESTIC_PROGRESS_FPS:-none}" >&2"#)
        XCTAssertEqual(call.run(["list", one, "/"]), 0)
        XCTAssertEqual(call.complaints, ["host: none, 1"])
    }

    /// As when the menu bar item was quit: both outputs are closed, and restic's last words have nowhere to go.
    func testAnAppThatIsGoneDoesNotEndTheHelper() throws {
        try home.fake("ls.stdout", fixture: "ls-folders.stdout")
        try home.fake("ls.stderr", "words\n")
        let before = signal(SIGPIPE, SIG_IGN), standardError = dup(STDERR_FILENO)
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        close(ends[0])
        dup2(ends[1], STDERR_FILENO)
        let code = Commands.backup(arguments: ["list", one, notes], input: { Data() }, locations: home.locations, secrets: home.secrets,
                                   lines: LineWriter(descriptor: ends[1]), cancellation: Cancellation())
        dup2(standardError, STDERR_FILENO)
        close(standardError)
        close(ends[1])
        signal(SIGPIPE, before)
        XCTAssertEqual(code, 130)
    }

    /// The line that nobody reads can be the very last.
    func testTheLastLineCountsToo() throws {
        let target = home.root.path + "/fetched"
        try home.fake("dump.stdout", fixture: "dump.stdout")
        try home.fake("find.stdout", "[]\n")
        for arguments in [["list", one, "/none"], ["search", "a", one], ["versions", "/a", one], ["compare", one, two], ["fetch", one, "/a", "18", target]] {
            let gone = HelperCall(home)
            gone.isRead = false
            XCTAssertEqual(gone.run(arguments), 130, "\(arguments)")
        }
        XCTAssertEqual(FileLook.at(target), .missing)
    }

    // MARK: - compare

    func testCompare() throws {
        try home.fake("diff.stdout", fixture: "diff.stdout")
        func node(_ name: String, _ type: String, _ size: Int) -> String {
            #"{"message_type":"node","path":"\#(notes)/\#(name)","type":"\#(type)","size":\#(size),"mtime":"2026-01-05T15:00:03-06:00"}"# + "\n"
        }
        // The newer backup, the older one, and what was in the folder that is a file by now.
        try home.fake("ls.1.stdout", node("changes.txt", "file", 35) + node("new.txt", "file", 16) + node("was a folder", "file", 23) + node("plain.txt", "file", 1))
        try home.fake("ls.2.stdout", node("changes.txt", "file", 20) + node("goes.txt", "file", 17) + node("was a folder", "dir", 0))
        try home.fake("ls.3.stdout", node("was a folder", "dir", 0) + node("was a folder/in.txt", "file", 28))
        XCTAssertEqual(call.run(["compare", one, two]), 0)
        let compared = call.lines.removeLast().type
        XCTAssertEqual(call.lines.map { "\($0.change!.rawValue) \(PathText.relative($0.path!, to: notes)!) \($0.kind!.rawValue) \($0.size ?? -1)" },
                       ["changed /changes.txt file 35", "gone /goes.txt file 17", "new /new.txt file 16", "changed /was a folder file 23",
                        "gone /was a folder/in.txt file 28"])
        XCTAssertEqual(compared, HelperLine.Kind.compared)
        let calls = home.calls().map { $0.components(separatedBy: "/dev/fd/4 ")[1] }
        XCTAssertEqual(calls, ["\(one) \(two)", "\(two) \(notes)", "\(one) \(notes)", "--recursive \(one) \(notes)/was a folder"])
    }

    func testTheModifiers() throws {
        let changes = [("+", "/a/new/"), ("-", "/a/gone"), ("M", "/a/m"), ("T", "/a/t"), ("M?", "/a/rot"), ("TU", "/a/tu"), ("U", "/a/only its date")]
        try home.fake("diff.stdout", changes.map { #"{"message_type":"change","path":"\#($0.1)","modifier":"\#($0.0)"}"# }.joined(separator: "\n"))
        XCTAssertEqual(call.run(["compare", one, two]), 0)
        XCTAssertEqual(call.lines.removeLast().incomplete, false)
        XCTAssertEqual(call.lines.map { "\($0.change!.rawValue) \($0.path!)" },
                       ["new /a/new", "gone /a/gone", "changed /a/m", "changed /a/t", "changed /a/rot", "changed /a/tu"])
        // Nothing changed: nothing is listed.
        try home.fake("diff.stdout", "")
        let calls = home.calls().count
        XCTAssertEqual(call.run(["compare", one, two]), 0)
        XCTAssertEqual(home.calls().count, calls + 1)
        // restic couldn't load a folder, and ends well all the same.
        try home.fake("diff.stderr", "error: tree 0123abcd: not found\n")
        XCTAssertEqual(call.run(["compare", one, two]), 0)
        XCTAssertEqual(call.lines.last?.incomplete, true)
    }

    // MARK: - fetch

    func testAFileIsFetched() throws {
        let target = home.root.path + "/fetched"
        try home.fake("dump.stdout", fixture: "dump.stdout")
        XCTAssertEqual(call.run(["fetch", one, notes + "/plain.txt", "18", target]), 0)
        XCTAssertEqual(call.lines, [HelperLine(.fetched, path: target)])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), try fixtureData("dump.stdout"))
        XCTAssertEqual(FileLook.at(target).look?.mode, 0o600)
    }

    func testAnotherSizeOrAFailureLeavesNoFile() throws {
        let target = home.root.path + "/fetched"
        try home.fake("dump.stdout", fixture: "dump.stdout")
        for size in ["17", "19", "0"] {
            XCTAssertEqual(call.run(["fetch", one, "/a", size, target]), 1, size)
            XCTAssertEqual(call.complaints.last, "/a isn't a file of \(size) bytes in this backup")
            XCTAssertEqual(FileLook.at(target), .missing, size)
        }
        try home.fake("dump.exit", "11")
        XCTAssertEqual(call.run(["fetch", one, "/a", "18", target]), 11)
        XCTAssertEqual(FileLook.at(target), .missing)
        call.cancellation.cancel()
        XCTAssertEqual(call.run(["fetch", one, "/a", "18", target]), 130)
        XCTAssertEqual(FileLook.at(target), .missing)
        XCTAssertTrue(call.lines.isEmpty)
    }

    func testATargetThatIsThereIsNotTouched() throws {
        let target = home.root.path + "/there", elsewhere = home.root.path + "/elsewhere", link = home.root.path + "/link"
        try Data("mine".utf8).write(to: URL(fileURLWithPath: target))
        symlink(elsewhere, link)
        for path in [target, link] {
            XCTAssertEqual(call.run(["fetch", one, "/a", "18", path]), 43)
            XCTAssertEqual(call.lines.last?.type, .refused)
        }
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "mine")
        XCTAssertEqual(FileLook.at(elsewhere), .missing)
        XCTAssertTrue(home.calls().isEmpty)
    }

    // MARK: - the lines

    func testALineIsReadAsItWasWritten() throws {
        var line = HelperLine(.hit, item: BackupItem(path: "/a/line\nbreak é \"", kind: .file, size: 0, modified: "2026-01-05T15:00:03.25-06:00"))
        line.backup = one
        let text = String(decoding: line.json, as: UTF8.self)
        XCTAssertFalse(text.contains("\n"))
        XCTAssertEqual(HelperLine(json: text), line)
        XCTAssertEqual(String(decoding: HelperLine(.absent, path: "/a").json, as: UTF8.self), #"{"path":"/a","type":"absent"}"#)
        XCTAssertNil(HelperLine(json: #"{"type":"another"}"#))
    }

    func testTheWriterSaysOnceThatNobodyReads() {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        let before = signal(SIGPIPE, SIG_IGN)
        defer { signal(SIGPIPE, before); close(ends[1]) }
        let writer = LineWriter(descriptor: ends[1])
        var gone = 0
        writer.onGone = { gone += 1 }
        writer.write(HelperLine(.end))
        XCTAssertEqual(gone, 0)
        close(ends[0])
        writer.write(HelperLine(.end))
        writer.write(HelperLine(.end))
        XCTAssertEqual(gone, 1)
    }
}

/// One call of the helper's, with what it printed.
final class HelperCall {
    private let home: TestHome
    private let lock = NSLock()
    var lines: [HelperLine] = []
    var complaints: [String] = []
    /// Whether anybody reads what it prints.
    var isRead = true
    let cancellation = Cancellation()
    var onLine: ((HelperLine) -> Void)?
    var environment: [String: String]?

    init(_ home: TestHome) { self.home = home }

    var writer: LineWriter {
        LineWriter { data in
            guard self.isRead, let line = HelperLine(json: String(decoding: data, as: UTF8.self)) else { return false }
            self.lock.withLock { self.lines.append(line) }
            self.onLine?(line)
            return true
        }
    }

    func complain(_ text: String) { lock.withLock { complaints.append(text) } }

    func run(_ arguments: [String], request: String = "") -> Int32? {
        Commands.backup(arguments: arguments, input: { Data(request.utf8) }, locations: home.locations, secrets: home.secrets, lines: writer,
                        cancellation: cancellation, environment: environment, complain: complain)
    }
}
