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
                          ["search", "", one], ["search", "a/b", one], ["search", "a"], ["fetch", one, "/a", "-1", "/b"], ["fetch", one, "/a", "x", "/b"],
                          ["fetch", one, "/a", "1", "b"], ["restore"], ["restore", "it"], ["restore", "check", "x"], ["other"]] {
            XCTAssertNil(call.run(arguments), "\(arguments)")
        }
        for request in ["", "[]", "{}", #"{"backup":"0123abcd","items":["/a"]}"#, #"{"backup":"0123abcd","items":["/a"],"place":"/b","finish":1}"#] {
            XCTAssertEqual(call.run(["restore", "write"], request: request), 64, request)
        }
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertTrue(call.lines.isEmpty)
    }

    /// A request that asks for another restore than one into a new folder, as with `"new": false`, must not be taken for one.
    func testARequestWithNewReplaceOrBeforeIsAWrongCall() throws {
        let place = home.root.path + "/new", request = #""backup":"0123abcd","items":["/a"],"place":"\#(place)""#
        for command in ["check", "write", "look"] {
            for (key, value) in [("new", "false"), ("new", "true"), ("replace", #"["/b/a"]"#), ("before", #""4567abcd""#)] {
                XCTAssertEqual(call.run(["restore", command], request: "{\(request),\"\(key)\":\(value)}"), 64, "\(command) \(key) \(value)")
                XCTAssertEqual(call.complaints.last, "\"\(key)\" isn't known")
            }
        }
        XCTAssertTrue(home.calls().isEmpty)
        XCTAssertTrue(call.lines.isEmpty)
        XCTAssertEqual(FileLook.at(place), .missing)
        // Without such a key it goes on to restic, which knows nothing of the item here.
        XCTAssertEqual(call.run(["restore", "check"], request: "{\(request)}"), 43)
        XCTAssertEqual(home.calls().count, 1)
    }

    func testWrongSettingsAndAClosedKeychain() throws {
        let request = #"{"backup":"0123abcd","items":["/a"],"place":"/b"}"#
        let calls = [["list", one, "/a"], ["search", "a", one], ["fetch", one, "/a", "1", home.root.path + "/b"], ["restore", "check"], ["restore", "write"]]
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
        for command in ["ls", "find", "dump"] { try home.fake(command + ".exit", "12") }
        try home.fake("snapshots.exit", "12")
        for arguments in [["list", one, "/a"], ["search", "a", one], ["fetch", one, "/a", "1", home.root.path + "/b"]] {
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

    // MARK: - a search of several backups

    /// restic's answers by the backup that it is asked about, since several are asked at once. `more` is run before each answer,
    /// with the backup as $B and the stand-in's folder as $D.
    private func answerByBackup(_ found: [String: [String]], more: String = "") throws {
        for (backup, matches) in found { try home.fake("found." + backup, answer([(backup, matches)])) }
        try home.fake("find.run", """
            D=$(dirname "$0"); B=""; P=""
            for a in "$@"; do [ "$P" = --snapshot ] && B=$a; P=$a; done
            \(more)
            [ -f "$D/found.$B" ] && cat "$D/found.$B"
            """)
    }

    private let five = ["0123abcd", "11111111", "22222222", "33333333", "44444444"]

    /// The backups that restic was asked to search, in the order of its starts.
    private var searchedBackups: [String] {
        home.calls().filter { $0.hasPrefix("find ") }.map { $0.components(separatedBy: "--snapshot ")[1].components(separatedBy: " ")[0] }
    }

    /// The first alone, which says how much memory one takes, and then as many at once as that allows.
    func testFiveBackupsThreeAtOnce() throws {
        try answerByBackup(Dictionary(uniqueKeysWithValues: five.map { ($0, [match("/a/x of \($0)"), match("/a/x")]) }), more: """
            touch "$D/running.$$"; ls "$D" | grep -c '^running' >> "$D/at-once.log"; sleep 0.4; rm "$D/running.$$"
            """)
        var peaks: [Int] = [], startedBeforeTheFirstEnded = 0
        call.width = { peaks.append($0); return 3 }
        call.onLine = { [home] in if $0.type == .searched, $0.backup == "0123abcd" { startedBeforeTheFirstEnded = home!.calls().count } }
        XCTAssertEqual(call.run(["search", "x"] + five), 0, "\(call.complaints)")
        XCTAssertEqual(startedBeforeTheFirstEnded, 1)
        XCTAssertEqual(peaks.count, 1)
        XCTAssertGreaterThan(peaks.first ?? 0, 0)
        XCTAssertEqual(searchedBackups.first, five[0])
        XCTAssertEqual(searchedBackups.sorted(), five)
        // Every result has its own backup, and each backup is said to be searched once, after its results.
        for backup in five {
            let own = call.lines.filter { $0.backup == backup }
            XCTAssertEqual(own.map { $0.type }, [.hit, .hit, .searched], backup)
            XCTAssertEqual(own.first?.path, "/a/x of \(backup)")
            XCTAssertEqual(own.last?.hits, 2)
        }
        let atOnce = try String(contentsOf: home.resticFolder.appendingPathComponent("at-once.log"), encoding: .utf8).split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        XCTAssertEqual(atOnce.max(), 3, "\(atOnce)")
        XCTAssertEqual(home.given().count, 5)
    }

    /// No further one starts, the one that runs beside it goes to its end, and the helper ends with that failure's code.
    func testOneThatFailsAmongSeveral() throws {
        try answerByBackup(Dictionary(uniqueKeysWithValues: (five + ["55555555"]).map { ($0, [match("/a/x")]) }), more: """
            if [ $B = 0123abcd ]; then echo "made-up trouble" >&2; echo 12 > "$D/exit.$PPID"; exit; fi
            [ $B = 22222222 ] && sleep 0.6
            """)
        call.width = { _ in 2 }
        XCTAssertEqual(call.run(["search", "x", "11111111", "0123abcd", "22222222", "33333333", "44444444"]), 12)
        XCTAssertEqual(searchedBackups.sorted(), ["0123abcd", "11111111", "22222222"])
        XCTAssertEqual(call.lines.filter { $0.type == .searched }.map { $0.backup }, ["11111111", "22222222"])
        XCTAssertEqual(call.lines.filter { $0.type == .gone }.count, 0)
        XCTAssertEqual(call.complaints, ["made-up trouble"])
    }

    /// The code is that of the first failure, whatever goes wrong after it.
    func testTheFirstOfTwoFailuresCounts() throws {
        try home.fake("snapshots.stdout", "[" + ["11111111", "22222222", "33333333"].map {
            #"{"time":"2026-01-05T15:00:03-06:00","paths":["/a"],"hostname":"example-mac","id":"\#($0)","short_id":"\#($0)"}"#
        }.joined(separator: ",") + "]")
        try answerByBackup(["11111111": [match("/a/x")]], more: """
            [ $B = 22222222 ] && { echo 12 > "$D/exit.$PPID"; exit; }
            [ $B = 33333333 ] && { sleep 0.6; echo 10 > "$D/exit.$PPID"; exit; }
            """)
        call.width = { _ in 2 }
        XCTAssertEqual(call.run(["search", "x", "11111111", "22222222", "33333333"]), 12)
        XCTAssertEqual(searchedBackups.sorted(), ["11111111", "22222222", "33333333"])
    }

    /// One of those that run beside each other is gone: it is named, and the others are read to their end.
    func testOneOfSeveralThatIsGone() throws {
        try answerByBackup(Dictionary(uniqueKeysWithValues: five.map { ($0, [match("/a/x")]) }), more: """
            [ $B = 22222222 ] && { echo 1 > "$D/exit.$PPID"; exit; }
            """)
        call.width = { _ in 2 }
        XCTAssertEqual(call.run(["search", "x"] + five), 0, "\(call.complaints)")
        XCTAssertEqual(call.lines.filter { $0.type == .gone }.map { $0.backup }, ["22222222"])
        XCTAssertEqual(Set(call.lines.filter { $0.type == .searched }.map { $0.backup }), Set(five.filter { $0 != "22222222" }))
        XCTAssertEqual(searchedBackups.sorted(), five)
    }

    /// Each restic that runs gets the signal, also after another one has ended, and no further one is started.
    func testAStopWithThreeRunning() throws {
        try answerByBackup([five[0]: [match("/a/x")], five[1]: [match("/a/x")]], more: #"[ $B = 11111111 ] && echo 0 > "$D/exit.$PPID""#)
        call.width = { _ in 3 }
        // From the first one's end on they wait for the signal, but for the second, which ends and makes room for the fifth.
        call.onLine = { [home] in if $0.type == .searched { try? home!.fake("find.hold", "") } }
        let cancellation = call.cancellation
        DispatchQueue.global().async {
            // Once all three wait for it: bash can drop a signal that comes earlier.
            _ = eventually { self.home.calls().count == 5 && self.home.holding == 3 }
            Thread.sleep(forTimeInterval: 0.1)
            cancellation.cancel()
        }
        XCTAssertEqual(call.run(["search", "x"] + five + ["55555555"]), 130)
        XCTAssertEqual(home.calls().filter { $0 == "INT" }.count, 3)
        XCTAssertEqual(searchedBackups.count, 5)
        XCTAssertEqual(call.lines.filter { $0.type == .searched }.map { $0.backup }, [five[0], five[1]])
    }

    /// Nobody reads any more while three run: the next one that finds something notices, and each of them is stopped.
    func testAnAppThatIsGoneWhileThreeRun() throws {
        // The first line has a match already, so one that waits for the signal has said something.
        try home.fake("find.stdout", #"[{"matches":["# + match("/a/x") + ",\n" + match("/a/x2") + #"],"hits":2,"snapshot":"0123abcd"}]"# + "\n")
        call.width = { _ in 3 }
        call.onLine = { [home, call] in
            guard $0.type == .searched else { return }
            call!.isRead = false
            try? home!.fake("find.hold", "")
        }
        // Once all three wait for the signal: bash can drop one that comes earlier.
        call.onUnread = { [home] in
            _ = eventually { home!.calls().count >= 4 && home!.holding >= 3 }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertEqual(call.run(["search", "x"] + five), 130)
        XCTAssertTrue(call.cancellation.isCancelled)
        XCTAssertEqual(home.calls().filter { $0 == "INT" }.count, 3)
        XCTAssertEqual(searchedBackups.count, 4)
    }

    /// One that is gone says nothing of the memory: the next one runs alone too.
    func testAFirstBackupThatIsGone() throws {
        try answerByBackup(Dictionary(uniqueKeysWithValues: five.map { ($0, [match("/a/x")]) }), more: """
            [ $B = 44444444 ] && { echo 1 > "$D/exit.$PPID"; exit; }
            """)
        var searchedWhenAsked: [Int] = []
        call.width = { [call] _ in searchedWhenAsked.append(call!.lines.filter { $0.type == .searched }.count); return 3 }
        XCTAssertEqual(call.run(["search", "x", "44444444", "0123abcd", "11111111", "22222222"]), 0)
        XCTAssertEqual(call.lines.first?.type, .gone)
        XCTAssertEqual(call.lines.first?.backup, "44444444")
        XCTAssertEqual(searchedWhenAsked, [1])
        XCTAssertEqual(call.lines.filter { $0.type == .searched }.count, 3)
    }

    /// A single backup asks for no width, and neither does a search whose only backup is gone.
    func testOneBackupAsksForNoWidth() throws {
        try home.fake("find.stdout", answer([(one, [match("/a/x")])]))
        call.width = { _ in XCTFail("a width was asked for"); return 1 }
        XCTAssertEqual(call.run(["search", "x", one]), 0)
        try home.fake("find.exit", "1")
        XCTAssertEqual(call.run(["search", "x", two]), 0)
        XCTAssertEqual(call.lines.last?.type, .gone)
    }

    /// After a cleanup a backup can be gone. restic ends then as after any other failure.
    func testABackupThatIsGoneIsNamedAndTheOthersAreRead() throws {
        try home.fake("find.1.stderr", fixture: "find-no-backup.stderr")
        try home.fake("find.1.exit", "1")
        try home.fake("find.2.stdout", answer([(one, [match("/a/b")])]))
        XCTAssertEqual(call.run(["search", "b", two, one]), 0)
        XCTAssertEqual(call.lines.map { $0.type }, [.gone, .hit, .searched])
        XCTAssertEqual(call.lines.first?.backup, two)
        // While a cleanup has the repository locked too, and whatever host a backup is of.
        XCTAssertTrue(home.calls()[1].hasPrefix("snapshots --json --no-lock ") && !home.calls()[1].contains("--host"), home.calls()[1])
        // It is there, so it failed for another reason.
        let other = HelperCall(home)
        try home.fake("find.exit", "1")
        XCTAssertEqual(other.run(["search", "b", one, two]), 1)
        XCTAssertTrue(other.lines.isEmpty)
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

    /// Several restics can complain at once, and a line longer than a pipe takes in one piece still comes whole.
    func testLinesOfSeveralOnStderrComeWhole() {
        let standardError = dup(STDERR_FILENO)
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        dup2(ends[1], STDERR_FILENO)
        close(ends[1])
        let read = DispatchGroup()
        var text = Data()
        read.enter()
        DispatchQueue.global().async {
            text = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true).readDataToEndOfFile()
            read.leave()
        }
        DispatchQueue.concurrentPerform(iterations: 8) { number in
            for _ in 0..<60 { Commands.toStderr(String(repeating: "\(number)", count: 9000)) }
        }
        dup2(standardError, STDERR_FILENO)
        close(standardError)
        read.wait()
        let lines = String(decoding: text, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 480)
        XCTAssertTrue(lines.allSatisfy { $0.count == 9000 && Set($0).count == 1 })
    }

    /// The line that nobody reads can be the very last.
    func testTheLastLineCountsToo() throws {
        let target = home.root.path + "/fetched"
        try home.fake("dump.stdout", fixture: "dump.stdout")
        try home.fake("find.stdout", "[]\n")
        for arguments in [["list", one, "/none"], ["search", "a", one], ["fetch", one, "/a", "18", target]] {
            let gone = HelperCall(home)
            gone.isRead = false
            XCTAssertEqual(gone.run(arguments), 130, "\(arguments)")
        }
        XCTAssertEqual(FileLook.at(target), .missing)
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

    /// How far it is, at most twice a second, for the bar while a big file is on its way.
    func testAFetchSaysHowFarItIs() throws {
        let target = home.root.path + "/fetched"
        try home.fake("dump.run", "printf 12345; sleep 0.4; printf 678; sleep 0.4; printf 9")
        // At its start, and with each of the three pieces: half a second has to go by between two lines.
        var seconds = [0, 0.1, 0.7, 0.8]
        call.clock = { Date(timeIntervalSince1970: seconds.isEmpty ? 0.8 : seconds.removeFirst()) }
        XCTAssertEqual(call.run(["fetch", one, "/a", "9", target]), 0)
        XCTAssertEqual(call.lines.map { $0.type }, [.progress, .fetched])
        XCTAssertEqual(call.lines.first?.bytes, 8)
        XCTAssertEqual(call.lines.first?.totalBytes, 9)
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "123456789")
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
    /// Called before a line that nobody reads is given back as such.
    var onUnread: (() -> Void)?
    var environment: [String: String]?
    /// How many backups a search reads at once after the first. One, for the tests that go by the number of a call.
    var width: (Int) -> Int = { _ in 1 }
    /// What a fetch goes by when it says how far it is. It stands still: how long this Mac takes to start a program doesn't matter then.
    var clock: () -> Date = { Date(timeIntervalSince1970: 0) }

    init(_ home: TestHome) { self.home = home }

    var writer: LineWriter {
        LineWriter { data in
            guard self.isRead, let line = HelperLine(json: String(decoding: data, as: UTF8.self)) else {
                self.onUnread?()
                return false
            }
            self.lock.withLock { self.lines.append(line) }
            self.onLine?(line)
            return true
        }
    }

    func complain(_ text: String) { lock.withLock { complaints.append(text) } }

    func run(_ arguments: [String], request: String = "") -> Int32? {
        Commands.backup(arguments: arguments, input: { Data(request.utf8) }, locations: home.locations, secrets: home.secrets, lines: writer,
                        cancellation: cancellation, environment: environment, width: width, clock: clock, complain: complain)
    }
}
