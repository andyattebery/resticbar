import XCTest
@testable import ResticBarCore

/// What a restore is asked to do, what it never may, and what restic says about it.
final class RestoreRequestTests: XCTestCase {
    private func read(_ json: String) throws -> RestoreRequest { try RestoreRequest.read(Data(json.utf8)) }

    private func request(items: String, extra: String = "") throws -> RestoreRequest {
        try read(#"{"backup":"0123abcd","items":\#(items),"place":"/b/","new":false\#(extra)}"#)
    }

    func testTheFolderThatHoldsAllItems() throws {
        for (items, folder, kept) in [
            (#"["/a/b/c.txt"]"#, "/a/b", ["/a/b/c.txt"]),
            (#"["/a/b/c.txt","/a/b/d/e/f.txt"]"#, "/a/b", ["/a/b/c.txt", "/a/b/d/e/f.txt"]),
            (#"["/a/b/d/e.txt","/a/b","/a/b/"]"#, "/a", ["/a/b"]),
            (#"["/a/bc/x","/a/b/x"]"#, "/a", ["/a/b/x", "/a/bc/x"]),
            (#"["/a","/b"]"#, "/", ["/a", "/b"]),
        ] {
            let request = try request(items: items)
            XCTAssertEqual(request.folder, folder, items)
            XCTAssertEqual(request.items, kept, items)
            XCTAssertEqual(request.place, "/b")
        }
    }

    func testAWrongRequest() {
        for extra in [#","replace":["/b/x"]"#, #","before":"0123abcd""#, #","replace":[],"before":"0123abcd""#, #","replace":["x"],"before":"0123abcd""#,
                      #","replace":["/b/x"],"before":"latest""#, #","replaces":["/b/x"]"#] {
            XCTAssertThrowsError(try request(items: #"["/a/b"]"#, extra: extra), extra)
        }
        for items in ["[]", #"["/"]"#, #"["a"]"#, #"["/a","b"]"#, #""/a""#] { XCTAssertThrowsError(try request(items: items), items) }
        XCTAssertThrowsError(try read(#"{"backup":"latest","items":["/a"],"place":"/b","new":true}"#))
        XCTAssertThrowsError(try read(#"{"backup":"0123abcd","items":["/a"],"place":"/","new":true}"#))
        XCTAssertThrowsError(try read(#"{"backup":"0123abcd","items":["/a"],"place":"/b","new":true,"replace":["/b/a"],"before":"0123abcd"}"#))
        XCTAssertNoThrow(try request(items: #"["/a/b"]"#, extra: #","replace":["/b/b"],"before":"0123abcd""#))
    }

    func testNothingGoesIntoTheLibrary() throws {
        let home = try TestHome()
        defer { home.remove() }
        let root = home.root.path, library = root + "/Library"
        try FileManager.default.createDirectory(atPath: root + "/Projects/Library", withIntermediateDirectories: true)
        symlink(library, root + "/by a link")
        symlink(root, root + "/Projects/home")
        let forbidden = [library, library + "/Application Support", library + "/not there/yet", root + "/library/x", root + "/LIBRARY", root,
                         PathText.parent(root), root + "/by a link/x", root + "/by a link", root + "/Projects/home/Library/x"]
        for path in forbidden { XCTAssertTrue(LibraryRule.forbids(path, library: library), path) }
        for path in [root + "/Projects", root + "/Projects/Library", root + "/Projects/Library/x", root + "/Library 2", root + "/Restored/new/Library"] {
            XCTAssertFalse(LibraryRule.forbids(path, library: library), path)
        }
    }

    // MARK: - restic's lines

    func testTheRecordedLines() throws {
        func outcome(_ name: String) throws -> RestoreOutcome {
            var outcome = RestoreOutcome()
            for line in try fixtureLines(name + ".stdout") { outcome.take(RestoreLine(line)) }
            for line in try fixtureLines(name + ".stderr") { outcome.takeError(RestoreLine(line)) }
            return outcome
        }
        let dry = try outcome("restore-dry-run")
        XCTAssertEqual(dry.named.count, 25)
        XCTAssertEqual(dry.named["/notes/plain.txt"], .unchanged)
        XCTAssertEqual(dry.named["/notes/drafts/one.txt"], .unchanged)
        XCTAssertEqual(dry.named["/notes/differs.txt"], .updated)
        XCTAssertEqual(dry.named["/notes/drafts/two.txt"], .restored)
        XCTAssertEqual(dry.named["/notes/cafe\u{301}.txt"], .restored)
        XCTAssertEqual(dry.named[#"/notes/back\slash.txt"#], .restored)
        XCTAssertTrue(dry.hasSummary && dry.unknown.isEmpty && dry.errors.isEmpty)
        // Whatever the listing has is named, and nothing else.
        let listed = try fixtureLines("ls-recursive.stdout").compactMap { BackupItem(line: $0) }
        XCTAssertEqual(Set(dry.named.keys), Set(listed.compactMap { PathText.relative($0.path, to: "/private/tmp/resticbar-fixtures-restore/data") }))
        XCTAssertEqual(try outcome("restore-new-folder").named.count, 25)

        let refused = try outcome("restore-cannot-write")
        XCTAssertEqual(refused.named, ["/plain.txt": .restored])
        XCTAssertEqual(refused.errors.keys.sorted(), ["/plain.txt"])
        XCTAssertTrue(refused.errors["/plain.txt"]!.hasPrefix("chmod "))
        let cancelled = try outcome("restore-cancelled")
        XCTAssertFalse(cancelled.hasSummary)
        XCTAssertTrue(cancelled.unknown.isEmpty)
        XCTAssertFalse(try outcome("restore-locked").hasSummary)
        guard case .status(let bytes, let total, _, let files)? = try fixtureLines("restore-cancelled.stdout").map({ RestoreLine($0) }).first else { return XCTFail("no status") }
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertEqual(total, 209_715_200)
        XCTAssertEqual(files, 5)
    }

    /// Written after restic's source: in the check at the end an error has the file's whole path.
    func testAnErrorOfTheCheckIsTheFilesToo() {
        var outcome = RestoreOutcome()
        outcome.takeError(RestoreLine(#"{"message_type":"error","error":{"message":"first"},"during":"restore","item":"/x"}"#))
        outcome.takeError(RestoreLine(#"{"message_type":"error","error":{"message":"second"},"during":"restore","item":"/x"}"#))
        outcome.takeError(RestoreLine(#"{"message_type":"error","error":{"message":"differs"},"during":"restore","item":"/t/a/b"}"#))
        outcome.takeError(RestoreLine("signal interrupt received, cleaning up"))
        XCTAssertEqual(outcome.error(of: "/x", target: "/t"), "first")
        XCTAssertEqual(outcome.error(of: "/a/b", target: "/t"), "differs")
        XCTAssertNil(outcome.error(of: "/b", target: "/t"))
        XCTAssertTrue(outcome.unknown.isEmpty)
    }

    func testWhatThisAppDoesNotKnow() {
        for line in [#"{"message_type":"another"}"#, #"{"message_type":"verbose_status","action":"deleted","item":"/a"}"#, #"{"message_type":"verbose_status","action":"restored"}"#] {
            XCTAssertEqual(RestoreLine(line), .unknown(line))
        }
        XCTAssertEqual(RestoreLine("Warning: something"), .notJSON("Warning: something"))
        XCTAssertEqual(RestoreLine(#"{"message_type":"summary","new_field":1}"#), .summary)
    }

    func testTheCommands() throws {
        let home = try TestHome()
        defer { home.remove() }
        var settings = try home.settings()
        func arguments(_ mode: ResticCommand.RestoreMode) -> [String] {
            ResticCommand.restore(settings: settings, backup: "0123abcd", folder: "/a [1]", items: ["/b*", "/c"], target: "/t", mode: mode).arguments
        }
        let access = ["--repository-file", "/dev/fd/3", "--password-file", "/dev/fd/4"]
        let end = ["--target", "/t", "--include", #"/b\*"#, "--include", "/c", "0123abcd:/a [1]"]
        XCTAssertEqual(arguments(.dryRun(everyFile: false)), ["restore", "--json", "--verbose=2", "--no-lock"] + access + ["--dry-run", "--overwrite", "if-changed"] + end)
        XCTAssertEqual(arguments(.dryRun(everyFile: true)), ["restore", "--json", "--verbose=2", "--no-lock"] + access + ["--dry-run", "--overwrite", "always"] + end)
        XCTAssertEqual(arguments(.write), ["restore", "--json", "--verbose=2"] + access + ["--overwrite", "never", "--verify", "--retry-lock", "360m"] + end)
        // Finishing doesn't wait for a lock: a folder that is checked and then written hours later could be another by then.
        XCTAssertEqual(arguments(.finish), ["restore", "--json", "--verbose=2"] + access + ["--overwrite", "always", "--verify"] + end)
        settings.repository.lockWaitMinutes = 0
        XCTAssertFalse(arguments(.write).contains("--retry-lock"))
    }

    func testFinishGoesOnlyWithANewFolder() throws {
        let finish = try read(#"{"backup":"0123abcd","items":["/a/b"],"place":"/b","new":true,"finish":true}"#)
        XCTAssertEqual(finish.finish, true)
        XCTAssertTrue(finish.isFinish)
        XCTAssertNil(try read(#"{"backup":"0123abcd","items":["/a/b"],"place":"/b","new":true,"finish":false}"#).finish)
        XCTAssertFalse(try read(#"{"backup":"0123abcd","items":["/a/b"],"place":"/b","new":true}"#).isFinish)
        XCTAssertThrowsError(try request(items: #"["/a/b"]"#, extra: #","finish":true"#))
        XCTAssertThrowsError(try request(items: #"["/a/b"]"#, extra: #","finish":true,"replace":["/b/b"],"before":"0123abcd""#))
        XCTAssertThrowsError(try read(#"{"backup":"0123abcd","items":["/a/b"],"place":"/b","new":true,"finish":"yes"}"#))
        XCTAssertThrowsError(try read(#"{"backup":"0123abcd","items":["/a/b"],"place":"/b","new":true,"finished":true}"#))
        // What the menu bar item sends is what is read.
        let sent = RestoreRequest(backup: "0123abcd", items: ["/a/b"], place: "/b", new: true, finish: true)
        XCTAssertEqual(try RestoreRequest.read(try JSONEncoder().encode(sent)), sent)
    }
}
