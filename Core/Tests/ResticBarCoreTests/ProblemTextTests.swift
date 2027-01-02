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

    /// Why a backup failed, in one sentence, for the alert behind the menu's line: nothing of what the button does, and no times.
    func testWhyABackupFailed() {
        let rows: [(LastResult, String)] = [
            (madeUpResult(outcome: .locked, message: "unable to create lock in backend", exitCode: 11), "The repository is locked."),
            (madeUpResult(outcome: .wrongPassword, message: "Fatal: wrong password or no key found", exitCode: 12), "The repository password is incorrect."),
            (madeUpResult(outcome: .noRepository, message: "Fatal: repository does not exist", exitCode: 10), "The repository can’t be found."),
            (madeUpResult(outcome: .noFullDiskAccess), "ResticBar needs Full Disk Access."),
            (madeUpResult(outcome: .noFiles, message: ProblemText.missingFolder("~/Projects")), "The folder “~/Projects” can’t be found."),
            (madeUpResult(outcome: .noFiles, message: ProblemText.emptyBackup), "The backup contains no files: its folders are empty or everything in them is excluded."),
            // Any other: restic's own words, all of its lines.
            (madeUpResult(outcome: .failed, message: "Fatal: unable to save snapshot\nno space left on device\n", exitCode: 1), "Fatal: unable to save snapshot\nno space left on device"),
            (madeUpResult(outcome: .failed, message: " \n", exitCode: 2), "restic exited with code 2."),
            (madeUpResult(outcome: .failed), "restic couldn’t be started."),
        ]
        for (result, reason) in rows { XCTAssertEqual(ProblemText.reason(for: result), reason) }
        XCTAssertEqual(ProblemText.alertTitle("Home"), "“Home” couldn’t be backed up.")
    }

    func testALongMessageOfResticsIsCutForTheAlert() {
        func reason(_ count: Int) -> String { ProblemText.reason(for: madeUpResult(outcome: .failed, message: String(repeating: "x", count: count), exitCode: 1)) }
        XCTAssertEqual(reason(600), String(repeating: "x", count: 600))
        XCTAssertEqual(reason(700), String(repeating: "x", count: 600) + "…")
    }

    /// The run's own record says which way, so the alert needs no advice of its own beside its button.
    func testWhyTheKeychainRefused() {
        let rows: [(SecretsMissing, String)] = [
            (SecretsMissing(secret: .password, why: .missing), "The repository password can’t be found in the keychain."),
            (SecretsMissing(secret: .repository, why: .missing), "The repository address can’t be found in the keychain."),
            (SecretsMissing(secret: .password, why: .refused(-25293)), "ResticBar can’t access the repository password in the keychain (error -25293)."),
            (SecretsMissing(secret: .repository, why: .refused(-61)), "ResticBar can’t access the repository address in the keychain (error -61)."),
            (SecretsMissing(secret: .password, why: .locked), "The keychain is locked. Unlock it in Keychain Access, or log out and back in."),
            (SecretsMissing(secret: .password, why: .noAnswer), "The keychain didn’t respond within 20 seconds."),
        ]
        for (refusal, reason) in rows {
            var result = madeUpResult(outcome: .keychainRefused, message: refusal.message)
            result.keychain = refusal
            XCTAssertEqual(ProblemText.reason(for: result), reason)
            // The notification has no button, so it says what to do too.
            XCTAssertTrue(ProblemText.message(for: result).hasPrefix(reason), reason)
            XCTAssertTrue(ProblemText.message(for: result).hasSuffix(" Nothing was backed up."))
            // A record from before 0.7.1 has the message alone.
            result.keychain = nil
            XCTAssertEqual(ProblemText.reason(for: result), refusal.message)
        }
    }

    /// A server that isn't reached: why, in the words that a failed ping has. In the alert and in the notification alike.
    func testAServerThatIsNotReached() throws {
        let recorded = try fixtureLines("backup-unreachable.stderr").compactMap { line -> String? in
            if case .exitError(_, let text) = ResticOutput.parse(line: line) { return text } else { return nil }
        }
        XCTAssertEqual(recorded.count, 1)
        let head = "Fatal: unable to open config file: Head \"https://backup.example.com:8000/config\": "
        let rows: [(String, String?)] = [
            (recorded[0], "connection refused"),
            (head + "dial tcp: lookup backup.example.com: no such host", "server not found"),
            (head + "dial tcp: lookup backup.example.com on 192.0.2.1:53: no such host\nrest:https://backup.example.com:8000/", "server not found"),
            (head + "dial tcp 192.0.2.10:8000: i/o timeout", "timed out"),
            (head + "dial tcp 192.0.2.10:8000: connect: operation timed out", "timed out"),
            (head + "dial tcp 192.0.2.10:8000: connect: network is unreachable", "no network connection"),
            (head + "dial tcp 192.0.2.10:8000: connect: no route to host", "no route to host"),
            // It was reached, and answered something else: restic's own words.
            ("Fatal: unable to open config file: unexpected HTTP response (502): 502 Bad Gateway", nil),
            (head + "tls: failed to verify certificate: x509: certificate signed by unknown authority", nil),
            ("Fatal: it broke\nsecond line with dial tcp 192.0.2.10:8000: connection refused", nil),
            ("", nil),
        ]
        for (message, why) in rows {
            let result = madeUpResult(outcome: .failed, message: message, exitCode: 1)
            guard let why else {
                XCTAssertFalse(ProblemText.reason(for: result).contains("can’t be reached"), message)
                XCTAssertFalse(ProblemText.message(for: result).contains("can’t be reached"), message)
                continue
            }
            XCTAssertEqual(ProblemText.reason(for: result), "The repository can’t be reached: \(why).", message)
            XCTAssertEqual(ProblemText.message(for: result), "The repository can’t be reached: \(why).", message)
        }
        // Another outcome with such words in its message is said as that outcome.
        XCTAssertEqual(ProblemText.reason(for: madeUpResult(outcome: .locked, message: recorded[0])), "The repository is locked.")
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
    }

    /// Apple's own files don't count, so a failure's message has nothing of them, for the Mac and for the phone.
    func testAFailuresMessageHasNothingOfApplesOwnFiles() {
        var result = madeUpResult(outcome: .unreadable, exitCode: 3, unreadable: 1)
        result.applesOwn = LastResult.Unreadable(count: 2, items: [])
        XCTAssertEqual(ProblemText.line(for: result), "1 file couldn’t be read")
        XCTAssertEqual(ProblemText.message(for: result), "1 file couldn’t be read. Everything else was backed up.")
        XCTAssertEqual(ProblemText.phoneMessage(for: result), ProblemText.message(for: result))
    }
}
