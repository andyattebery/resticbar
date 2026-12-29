import XCTest
@testable import ResticBarCore

final class ProblemTextTests: XCTestCase {
    func testTheWordsForEachOutcome() {
        let rows: [(LastResult, String, String)] = [
            (madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 2), "2 files couldn't be read",
             "2 files couldn't be read. A backup of everything else was stored."),
            (madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 1), "1 file couldn't be read",
             "1 file couldn't be read. A backup of everything else was stored."),
            (madeUpResult(outcome: .locked, exitCode: 11), "the repository stayed locked",
             "The repository stayed locked for the whole wait. Nothing was backed up."),
            (madeUpResult(outcome: .wrongPassword, exitCode: 12), "the repository's password is wrong",
             "The repository's password is wrong. Nothing was backed up."),
            (madeUpResult(outcome: .noRepository, exitCode: 10), "no repository at the address",
             "There is no repository at the address. Nothing was backed up."),
            (madeUpResult(outcome: .noFullDiskAccess), "no Full Disk Access",
             "ResticBar has no Full Disk Access, so restic wasn't started. Grant it in System Settings > Privacy & Security > Full Disk Access."),
            (madeUpResult(outcome: .failed, message: "Fatal: it broke", exitCode: 1), "the backup failed", "Fatal: it broke"),
        ]
        for (result, line, message) in rows {
            XCTAssertEqual(ProblemText.line(for: result), line, result.outcome.rawValue)
            XCTAssertEqual(ProblemText.message(for: result), message, result.outcome.rawValue)
        }
    }

    func testAFailuresMessageIsResticsFirstLineCut() {
        let several = madeUpResult(outcome: .failed, message: "Fatal: first line\nsecond line\nthird", exitCode: 1)
        XCTAssertEqual(ProblemText.message(for: several), "Fatal: first line")

        let long = madeUpResult(outcome: .failed, message: String(repeating: "x", count: 300), exitCode: 1)
        XCTAssertEqual(ProblemText.message(for: long), String(repeating: "x", count: 200))

        XCTAssertEqual(ProblemText.message(for: madeUpResult(outcome: .failed, exitCode: 2)), "restic ended with exit code 2.")
        XCTAssertEqual(ProblemText.message(for: madeUpResult(outcome: .failed)), "restic didn't run.")
    }

    func testWrongSettings() {
        let one = madeUpResult(outcome: .badSettings, message: "the settings has a key this app doesn't know: \"colour\"")
        XCTAssertEqual(ProblemText.message(for: one), "The settings file is wrong: the settings has a key this app doesn't know: \"colour\"")
        let three = madeUpResult(outcome: .badSettings, message: "first\nsecond\nthird")
        XCTAssertEqual(ProblemText.message(for: three), "The settings file is wrong: first (and 2 more)")
    }

    func testTheTitlesAndTheGoodAgainText() {
        XCTAssertEqual(ProblemText.failureTitle("Home"), "Backup failed: Home")
        XCTAssertEqual(ProblemText.goodAgainTitle("Home"), "Backing up again: Home")
        let since = Date(timeIntervalSince1970: 1_767_646_803)   // 2026-01-05T21:00:03Z
        XCTAssertEqual(ProblemText.goodAgainText(since: since, zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_GB")),
                       "The last backup ended well. It had failed since 5 Jan 2026 at 21:00.")
        XCTAssertEqual(ProblemText.goodAgainText(since: since, zone: TimeZone(identifier: "Asia/Tokyo")!, locale: Locale(identifier: "en_GB")),
                       "The last backup ended well. It had failed since 6 Jan 2026 at 06:00.")
        XCTAssertEqual(ProblemText.goodAgainText(since: since, zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US")),
                       "The last backup ended well. It had failed since Jan 5, 2026 at 9:00\u{202F}PM.")
    }

    func testTheWordsForApplesOwnFiles() {
        XCTAssertEqual(ProblemText.applesOwnLine(count: 1), "1 of Apple's own files wasn't backed up")
        XCTAssertEqual(ProblemText.applesOwnLine(count: 2), "2 of Apple's own files weren't backed up")
        XCTAssertEqual(ProblemText.applesOwnDetail(ended: "today 3:00 PM"),
                       "macOS keeps these files closed: to every program but the one that made them, or to everybody at times, "
                       + "as while the screen is locked. restic couldn't read them in this backup's last run, which ended today 3:00 PM. "
                       + "They don't count as a failure.")
    }

    /// A failure's message says so when Apple's own files were left out besides, for the Mac and for the phone.
    func testAFailuresMessageNamesApplesOwnFilesBesides() {
        var result = madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 1)
        result.applesOwn = LastResult.Unreadable(count: 2, items: [])
        XCTAssertEqual(ProblemText.line(for: result), "1 file couldn't be read")
        XCTAssertEqual(ProblemText.message(for: result),
                       "1 file couldn't be read, and 2 of Apple's own files, which don't count. A backup of everything else was stored.")
        XCTAssertEqual(ProblemText.phoneMessage(for: result), ProblemText.message(for: result))
        result.applesOwn.count = 1
        result.unreadable.count = 3
        XCTAssertEqual(ProblemText.message(for: result),
                       "3 files couldn't be read, and 1 of Apple's own files, which don't count. A backup of everything else was stored.")
    }

    /// The file stands beside its reason, so the reason leaves the path out.
    func testTheReasonBesideTheFile() {
        let file = "/data/alex/Music/a: b.wav"
        let rows: [(String, Int?, String)] = [
            ("open \(file): permission denied", 3, "permission denied"),
            ("open \(file): operation not permitted", 6, "operation not permitted · protection class 6: only the program that made it can open it"),
            ("openfile for readdirnames failed: open \(file): operation not permitted", nil, "operation not permitted"),
            ("can not obtain extended attribute x for \(file): no such file or directory", nil, "no such file or directory"),
            // Words without the path, or that end with it, stay as they are.
            ("incomplete metadata", nil, "incomplete metadata"),
            ("can't read \(file)", nil, "can't read \(file)"),
            ("open \(file): ", nil, "open \(file): "),
        ]
        for (message, fileClass, reason) in rows {
            XCTAssertEqual(ProblemText.reasonBesideTheFile(for: LastResult.UnreadableItem(item: file, message: message, protectionClass: fileClass)), reason)
        }
    }

    func testWhyAnItemCouldNotBeRead() {
        let words = "open /private/tmp/x: operation not permitted"
        XCTAssertEqual(ProblemText.reason(for: LastResult.UnreadableItem(item: "/private/tmp/x", message: words, protectionClass: 6)),
                       words + " · protection class 6: only the program that made it can open it")
        XCTAssertEqual(ProblemText.reason(for: LastResult.UnreadableItem(item: "/private/tmp/x", message: words, protectionClass: 3)), words)
        XCTAssertEqual(ProblemText.reason(for: LastResult.UnreadableItem(item: "/private/tmp/x", message: words)), words)
    }
}
