import XCTest
@testable import ResticBarCore

final class ProblemTextTests: XCTestCase {
    func testTheWordsForEachOutcome() {
        let rows: [(LastResult, String, String)] = [
            (madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 2), "2 files couldn’t be read",
             "2 files couldn’t be read. Everything else was backed up."),
            (madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 1), "1 file couldn’t be read",
             "1 file couldn’t be read. Everything else was backed up."),
            (madeUpResult(outcome: .locked, exitCode: 11), "repository locked",
             "Timed out waiting for the locked repository. Nothing was backed up."),
            (madeUpResult(outcome: .wrongPassword, exitCode: 12), "incorrect repository password",
             "Incorrect repository password. Nothing was backed up."),
            (madeUpResult(outcome: .noRepository, exitCode: 10), "repository not found",
             "The repository can’t be found. Nothing was backed up."),
            (madeUpResult(outcome: .noFullDiskAccess), "no Full Disk Access",
             "ResticBar needs Full Disk Access to back up. Turn it on in System Settings > Privacy & Security > Full Disk Access."),
            (madeUpResult(outcome: .failed, message: "Fatal: it broke", exitCode: 1), "backup failed", "Fatal: it broke"),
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

        XCTAssertEqual(ProblemText.message(for: madeUpResult(outcome: .failed, exitCode: 2)), "restic exited with code 2.")
        XCTAssertEqual(ProblemText.message(for: madeUpResult(outcome: .failed)), "restic couldn’t be started.")
    }

    func testWrongSettings() {
        let one = madeUpResult(outcome: .badSettings, message: "unknown key in the settings: \"colour\"")
        XCTAssertEqual(ProblemText.message(for: one), "Settings error: unknown key in the settings: \"colour\"")
        let three = madeUpResult(outcome: .badSettings, message: "first\nsecond\nthird")
        XCTAssertEqual(ProblemText.message(for: three), "Settings error: first (and 2 more)")
    }

    func testTheTitlesAndTheGoodAgainText() {
        XCTAssertEqual(ProblemText.failureTitle("Home"), "Backup failed: Home")
        XCTAssertEqual(ProblemText.goodAgainTitle("Home"), "Backup succeeded: Home")
        let since = Date(timeIntervalSince1970: 1_767_646_803)   // 2026-01-05T21:00:03Z
        XCTAssertEqual(ProblemText.goodAgainText(since: since, zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_GB")),
                       "Backups had been failing since 5 Jan 2026 at 21:00.")
        XCTAssertEqual(ProblemText.goodAgainText(since: since, zone: TimeZone(identifier: "Asia/Tokyo")!, locale: Locale(identifier: "en_GB")),
                       "Backups had been failing since 6 Jan 2026 at 06:00.")
        XCTAssertEqual(ProblemText.goodAgainText(since: since, zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US")),
                       "Backups had been failing since Jan 5, 2026 at 9:00\u{202F}PM.")
    }

    /// A reason of the background program's, as an alert has it.
    func testAReasonAsASentence() {
        XCTAssertEqual(ProblemText.sentence("another restore is in progress"), "Another restore is in progress.")
        XCTAssertEqual(ProblemText.sentence("“~/Restored/a” already exists"), "“~/Restored/a” already exists.")
        XCTAssertEqual(ProblemText.sentence("No space left on device."), "No space left on device.")
        XCTAssertEqual(ProblemText.sentence(""), "")
    }

    /// Thousands have their separator in every sentence that counts.
    func testCountsHaveTheirSeparators() {
        XCTAssertEqual(ProblemText.line(for: madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 5212)), "\(5212.formatted()) files couldn’t be read")
        XCTAssertEqual(ProblemText.applesOwnCount(1234), "\(1234.formatted()) protected macOS files")
        XCTAssertEqual(RestoreOffer.files(5212), "\(5212.formatted()) files")
        XCTAssertNotEqual(5212.formatted(), "5212")
    }

    func testTheWordsForApplesOwnFiles() {
        XCTAssertEqual(ProblemText.applesOwnCount(1), "1 protected macOS file")
        XCTAssertEqual(ProblemText.applesOwnCount(2), "2 protected macOS files")
        XCTAssertEqual(ProblemText.applesOwnLine(count: 1), "1 protected macOS file skipped")
        XCTAssertEqual(ProblemText.applesOwnLine(count: 2), "2 protected macOS files skipped")
        XCTAssertEqual(ProblemText.applesOwnDetail(ended: "today at 3:00 PM"),
                       "macOS lets no other app open these files, or none while the Mac is locked. "
                       + "They were skipped in the backup of today at 3:00 PM, which isn’t counted as a failure.")
    }

    /// Apple's own files don't count, so a failure's message has nothing of them, for the Mac and for the phone.
    func testAFailuresMessageHasNothingOfApplesOwnFiles() {
        var result = madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 1)
        result.applesOwn = LastResult.Unreadable(count: 2, items: [])
        XCTAssertEqual(ProblemText.line(for: result), "1 file couldn’t be read")
        XCTAssertEqual(ProblemText.message(for: result), "1 file couldn’t be read. Everything else was backed up.")
        XCTAssertEqual(ProblemText.phoneMessage(for: result), ProblemText.message(for: result))
    }

    /// The file stands beside its reason, so the reason leaves the path out.
    func testTheReasonBesideTheFile() {
        let file = "/data/alex/Music/a: b.wav"
        let rows: [(String, Int?, String)] = [
            ("open \(file): permission denied", 3, "permission denied"),
            ("open \(file): operation not permitted", 6, "operation not permitted · Data Protection class 6: only for the app that created it"),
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
                       words + " · Data Protection class 6: only for the app that created it")
        XCTAssertEqual(ProblemText.reason(for: LastResult.UnreadableItem(item: "/private/tmp/x", message: words, protectionClass: 3)), words)
        XCTAssertEqual(ProblemText.reason(for: LastResult.UnreadableItem(item: "/private/tmp/x", message: words)), words)
    }
}
