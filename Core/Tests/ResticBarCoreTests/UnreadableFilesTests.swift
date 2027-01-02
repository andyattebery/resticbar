import XCTest
@testable import ResticBarCore

/// The files that a set's latest backup couldn't read, as their window shows them.
final class UnreadableFilesTests: XCTestCase {
    private let home = "/data/alex"
    private let british = Locale(identifier: "en_GB")
    /// A Wednesday evening. The run began at 18:18 and ended at 18:22, and its backup is of 18:20.
    private let now = at("2026-01-07T19:00:00Z")
    private let began = at("2026-01-07T18:18:00Z"), ended = at("2026-01-07T18:22:00Z"), stored = at("2026-01-07T18:20:00Z")

    private func item(_ path: String, _ why: String = "permission denied", _ fileClass: Int? = 3) -> LastResult.UnreadableItem {
        LastResult.UnreadableItem(item: path, message: "open \(path): \(why)", protectionClass: fileClass)
    }

    private func row(_ name: String, _ folder: String, _ reason: String = "Permission denied", id: Int = 0) -> UnreadableFiles.Row {
        UnreadableFiles.Row(id: id, name: name, folder: folder, reason: reason, path: folder.replacingOccurrences(of: "~", with: home) + "/" + name)
    }

    // MARK: - the rows

    func testARowIsAFilesNameItsFolderAndWhy() {
        let rows: [(String, String, String)] = [
            ("/data/alex/Documents/Taxes/A scan.pdf", "A scan.pdf", "~/Documents/Taxes"),
            ("/data/alex/notes.txt", "notes.txt", "~"),
            // Another user's folder whose name begins like this one's.
            ("/data/alexandra/notes.txt", "notes.txt", "/data/alexandra"),
            ("/Volumes/Backup/x", "x", "/Volumes/Backup"),
            ("/x", "x", "/"),
            ("/", "/", ""),
            ("relative", "relative", ""),
        ]
        for (path, name, folder) in rows {
            XCTAssertEqual(UnreadableFiles.rows([item(path)], home: home),
                           [UnreadableFiles.Row(id: 0, name: name, folder: folder, reason: "Permission denied", path: path)], path)
        }
        // A file can be in the record twice: each has its own row.
        XCTAssertEqual(UnreadableFiles.rows([item("/data/alex/a"), item("/data/alex/a")], home: home).map { $0.id }, [0, 1])
    }

    func testWhyAFileCouldNotBeRead() {
        let file = "/data/alex/Music/a: b.wav"
        let rows: [(message: String, fileClass: Int?, reason: String)] = [
            ("open \(file): permission denied", 3, "Permission denied"),
            ("read \(file): input/output error", nil, "Input/output error"),
            // A file that macOS keeps closed: what that means, and no term of macOS's own.
            ("open \(file): operation not permitted", 6, "Only for the app that created it"),
            ("open \(file): operation not permitted", 1, "Unavailable while the Mac is locked"),
            ("open \(file): operation not permitted", 2, "Unavailable while the Mac is locked"),
            ("open \(file): operation not permitted", 3, "Operation not permitted"),
            ("open \(file): operation not permitted", nil, "Operation not permitted"),
            // Its class isn't why: the file's own permissions are.
            ("open \(file): permission denied", 1, "Permission denied"),
            ("openfile for readdirnames failed: open \(file): operation not permitted", nil, "Operation not permitted"),
            ("can not obtain extended attribute x for \(file): no such file or directory", nil, "No such file or directory"),
            // Words without the path, or that end with it, stay as they are.
            ("incomplete metadata", nil, "Incomplete metadata"),
            ("can't read \(file)", nil, "Can't read \(file)"),
            ("open \(file): ", nil, "Open \(file): "),
            ("", nil, ""),
        ]
        for (message, fileClass, reason) in rows {
            let item = LastResult.UnreadableItem(item: file, message: message, protectionClass: fileClass)
            XCTAssertEqual(UnreadableFiles.rows([item], home: home).first?.reason, reason, "\(message), \(String(describing: fileClass))")
        }
    }

    // MARK: - their order

    func testTheOrderByEachColumnBothWays() {
        let rows = [
            row("b.txt", "~/Two", "Permission denied", id: 0), row("a10.txt", "~/One", "Input/output error", id: 1),
            row("a9.txt", "~/Two", "", id: 2), row("B.txt", "~/One", "Permission denied", id: 3), UnreadableFiles.Row(id: 4, name: "/", folder: "", reason: "Permission denied", path: "/"),
        ]
        func order(_ column: UnreadableFiles.Column, _ ascending: Bool) -> [Int] {
            UnreadableFiles.sorted(rows, by: UnreadableFiles.Sort(column: column, ascending: ascending)).map { $0.id }
        }
        // As Finder sorts names: 9 before 10, and the folder where two are alike but for their letters' case.
        XCTAssertEqual(order(.name, true), [4, 2, 1, 0, 3])
        XCTAssertEqual(order(.name, false), [3, 0, 1, 2, 4])
        // What has no value in the column is last both ways.
        XCTAssertEqual(order(.folder, true), [1, 3, 2, 0, 4])
        XCTAssertEqual(order(.folder, false), [2, 0, 1, 3, 4])
        XCTAssertEqual(order(.reason, true), [1, 4, 0, 3, 2])
        XCTAssertEqual(order(.reason, false), [4, 0, 3, 1, 2])
        // It starts by name.
        XCTAssertEqual(UnreadableFiles.sorted(rows, by: UnreadableFiles.Sort()).map { $0.id }, order(.name, true))
        XCTAssertEqual(UnreadableFiles.Column.allCases.map { $0.title }, ["Name", "Folder", "Reason"])
        // Two in all alike keep restic's order, whichever way.
        let twice = [row("a", "~", id: 0), row("a", "~", id: 1)]
        for ascending in [true, false] {
            XCTAssertEqual(UnreadableFiles.sorted(twice, by: UnreadableFiles.Sort(column: .reason, ascending: ascending)).map { $0.id }, [0, 1])
        }
    }

    // MARK: - the window

    /// Home's latest backup couldn't read these files. `count`: how many there were, when that is more than the record keeps.
    private func inputs(_ paths: [String], count: Int? = nil, listed: Date? = nil) -> StatusInputs {
        var inputs = StatusInputs(settings: .ok(madeUpSettings()),
                                  repository: RepositoryState(asked: ended, sets: ["home": RepositoryState.SetState(time: listed ?? stored, snapshotId: "0123abcd")]))
        var result = madeUpResult(outcome: .unreadable, ended: ended, exitCode: 3)
        result.started = began
        result.unreadable = LastResult.Unreadable(count: count ?? paths.count, items: paths.map { item($0) })
        inputs.alerts = AlertsState(sets: ["home": AlertsState.Failure(since: at("2026-01-07T14:50:00Z"), reported: .unreadable, result: result)])
        return inputs
    }

    private func report(_ inputs: StatusInputs, file: StaticString = #filePath, line: UInt = #line) throws -> UnreadableFiles.Report {
        try XCTUnwrap(UnreadableFiles.report(of: "home", in: inputs, home: home), file: file, line: line)
    }

    private func facts(_ report: UnreadableFiles.Report, now: Date? = nil) -> [String] {
        report.facts(now: now ?? self.now, calendar: utcCalendar, locale: british).map { "\($0.label): \($0.value)" }
    }

    func testWhatTheWindowSays() throws {
        let report = try report(inputs(["/data/alex/a.txt", "/data/alex/Documents/b.txt"]))
        XCTAssertEqual(report.title, "Home Backup")
        XCTAssertEqual(report.subtitle, "2 files couldn’t be read")
        XCTAssertEqual(report.rows.map { $0.path }, ["/data/alex/a.txt", "/data/alex/Documents/b.txt"])
        XCTAssertEqual(facts(report), ["Latest Backup: today at 18:20, without these files", "Failing Since: today at 14:50"])
        XCTAssertNil(report.moreText)
        XCTAssertNil(report.emptyText)
        // The window can stand there through midnight.
        XCTAssertEqual(facts(report, now: at("2026-01-08T01:00:00Z")), ["Latest Backup: yesterday at 18:20, without these files", "Failing Since: yesterday at 14:50"])
        XCTAssertEqual(try self.report(inputs(["/data/alex/a.txt"])).subtitle, "1 file couldn’t be read")
    }

    /// The record keeps the first 500. The table's last line says how many more there are.
    func testMoreFilesThanTheRecordKeeps() throws {
        let report = try report(inputs((0..<500).map { "/data/alex/f\($0)" }, count: 5212))
        XCTAssertEqual(report.subtitle, "\(5212.formatted()) files couldn’t be read")
        XCTAssertEqual(report.rows.count, 500)
        XCTAssertEqual(report.moreText, "and \(4712.formatted()) more")
        // All of them are excluded by now, and nothing is known of the others.
        let none = report.excluding(["/data/alex/f*"])
        XCTAssertEqual(none.rows, [])
        XCTAssertEqual(none.subtitle, "\(5212.formatted()) files couldn’t be read, 500 now excluded")
        XCTAssertNil(none.emptyText)
        XCTAssertEqual(none.moreText, report.moreText)
    }

    /// What was excluded since leaves the table, and comes back when the entry is taken off again.
    func testWhatIsExcludedByNowHasNoRow() throws {
        let report = try report(inputs(["/data/alex/Library/Caches/a.sqlite", "/data/alex/Library/Caches/b.sqlite", "/data/alex/notes.txt"]))
        let some = report.excluding(["*.tmp", "/data/alex/Library/Caches"])
        XCTAssertEqual(some.rows.map { $0.name }, ["notes.txt"])
        XCTAssertEqual(some.subtitle, "3 files couldn’t be read, 2 now excluded")
        XCTAssertNil(some.emptyText)
        let all = some.excluding(["/data/alex/Library/Caches", "*.txt"])
        XCTAssertEqual(all.rows, [])
        XCTAssertEqual(all.subtitle, "3 files couldn’t be read, 3 now excluded")
        XCTAssertEqual(all.emptyText, "All Files Excluded")
        // The backup that is there is still one without them.
        XCTAssertEqual(facts(all), facts(report))
        XCTAssertEqual(all.excluding([]), report)
        // A line with "!" puts back what another leaves out, so nothing is promised of a file that it names.
        XCTAssertEqual(report.excluding(["/data/alex/Library/Caches/*", "!/data/alex/Library/Caches/a.sqlite"]).rows.map { $0.name }, ["a.sqlite", "notes.txt"])
    }

    func testAfterAGoodBackupTheTableIsEmpty() throws {
        var inputs = inputs(["/data/alex/a.txt"], listed: at("2026-01-07T18:59:00Z"))
        inputs.alerts = AlertsState()
        let report = try report(inputs)
        XCTAssertEqual(report.title, "Home Backup")
        XCTAssertEqual(report.subtitle, "")
        XCTAssertEqual(report.rows, [])
        XCTAssertEqual(report.emptyText, "No Unreadable Files")
        XCTAssertNil(report.moreText)
        XCTAssertEqual(facts(report), ["Latest Backup: today at 18:59"])
        inputs.repository = nil
        XCTAssertEqual(facts(try self.report(inputs)), ["Latest Backup: no backup yet"])
    }

    /// That attempt stored no backup, so the files are still those of the latest one: the window keeps what it shows.
    func testALaterFailureOfAnotherKindChangesNothing() {
        for outcome in [Outcome.locked, .failed, .keychainRefused, .noFiles, .noFullDiskAccess, .badSettings] {
            var inputs = inputs(["/data/alex/a.txt"])
            inputs.alerts.sets["home"]?.result = madeUpResult(outcome: outcome, ended: now)
            XCTAssertNil(UnreadableFiles.report(of: "home", in: inputs, home: home), outcome.rawValue)
        }
        var wrong = inputs(["/data/alex/a.txt"])
        wrong.settings = .wrong(["a mistake"])
        XCTAssertNil(UnreadableFiles.report(of: "home", in: wrong, home: home))
        // A backup that was removed from the settings meanwhile.
        XCTAssertNil(UnreadableFiles.report(of: "old-set", in: inputs(["/data/alex/a.txt"]), home: home))
    }

    /// The repository couldn't be asked after that run: the backup that is listed is an older one, and can have had the files.
    func testAnOlderBackupIsNotCalledOneWithoutTheseFiles() throws {
        let before = at("2026-01-07T16:20:00Z")
        XCTAssertEqual(facts(try report(inputs(["/data/alex/a.txt"], listed: before))).first, "Latest Backup: today at 16:20")
        // A good one after it that the repository wasn't asked about either. The menu has the Mac's own record then, and so has the window.
        var own = inputs(["/data/alex/a.txt"], listed: before)
        own.repository?.asked = before
        own.repository?.askFailed = ended
        own.lastResults["home"] = madeUpResult(outcome: .unreadable, ended: ended, lastOk: at("2026-01-07T17:22:00Z"))
        XCTAssertEqual(MenuState.make(own, now: now, calendar: utcCalendar, locale: british).setLines.first?.lastBackup, "today at 17:22")
        XCTAssertEqual(facts(try report(own)).first, "Latest Backup: today at 17:22")
    }

    // MARK: - "Show in Finder"

    func testWhatIsShownInFinder() {
        let rows = [row("a", "~/One"), row("b", "~/One"), row("c", "~/Two/Sub")]
        func shown(_ rows: [UnreadableFiles.Row], _ there: Set<String>) -> UnreadableFiles.InFinder? { UnreadableFiles.inFinder(rows) { there.contains($0) } }
        let all: Set<String> = ["/", "/data", home, home + "/One", home + "/One/a", home + "/One/b", home + "/Two", home + "/Two/Sub/c"]
        XCTAssertEqual(shown([rows[0], rows[1]], all), .files([home + "/One/a", home + "/One/b"]))
        // One of them is gone.
        XCTAssertEqual(shown([rows[0], rows[1]], all.subtracting([home + "/One/a"])), .files([home + "/One/b"]))
        // Both are, and then their folder too: the nearest one that is there.
        XCTAssertEqual(shown([rows[0], rows[1]], all.subtracting([home + "/One/a", home + "/One/b"])), .folder(home + "/One"))
        XCTAssertEqual(shown([rows[2]], [home, "/data", "/"]), .folder(home))
        XCTAssertEqual(shown([UnreadableFiles.Row(id: 0, name: "x", folder: "/", reason: "", path: "/x")], ["/"]), .folder("/"))
        // Each folder would open a window of its own.
        XCTAssertNil(shown(rows, all))
        XCTAssertNil(shown([], all))
        XCTAssertTrue(UnreadableFiles.canShowInFinder([rows[0], rows[1]]))
        XCTAssertFalse(UnreadableFiles.canShowInFinder(rows))
        XCTAssertFalse(UnreadableFiles.canShowInFinder([]))
        // An item without its folder is nowhere.
        for path in ["letter.txt", "", "Documents/letter.txt"] {
            let nowhere = [UnreadableFiles.Row(id: 0, name: path, folder: "", reason: "", path: path)]
            XCTAssertFalse(UnreadableFiles.canShowInFinder(nowhere), path)
            // Looking for its nearest folder would never end.
            if !UnreadableFiles.canShowInFinder(nowhere) { XCTAssertNil(shown(nowhere, all), path) }
        }
    }
}
