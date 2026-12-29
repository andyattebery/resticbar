import XCTest
@testable import ResticBarCore

final class OutcomeTests: XCTestCase {
    func testEveryRowOfTheExitCodeTable() {
        let table: [(Int32, Outcome)] = [
            (0, .ok), (3, .unreadable), (10, .noRepository), (11, .locked), (12, .wrongPassword),
            (130, .cancelled), (1, .failed), (2, .failed), (99, .failed),
        ]
        for (code, outcome) in table {
            XCTAssertEqual(Outcome(resticExitCode: code), outcome, "exit code \(code)")
        }
    }

    func testWhichOutcomesAreFailures() {
        let failures: [Outcome] = [.unreadable, .noRepository, .locked, .wrongPassword, .failed, .noFullDiskAccess, .keychainRefused, .badSettings]
        let others: [Outcome] = [.ok, .cancelled, .interrupted]
        XCTAssertTrue(failures.allSatisfy { $0.isFailure })
        XCTAssertTrue(others.allSatisfy { !$0.isFailure })
    }

    func testWhatTheHelperExitsWith() {
        XCTAssertEqual(Outcome.ok.helperExitCode(resticExitCode: 0), 0)
        XCTAssertEqual(Outcome.cancelled.helperExitCode(resticExitCode: 130), 0)
        XCTAssertEqual(Outcome.interrupted.helperExitCode(resticExitCode: nil), 0)
        XCTAssertEqual(Outcome.unreadable.helperExitCode(resticExitCode: 3), 3)
        XCTAssertEqual(Outcome.noRepository.helperExitCode(resticExitCode: 10), 10)
        XCTAssertEqual(Outcome.locked.helperExitCode(resticExitCode: 11), 11)
        XCTAssertEqual(Outcome.wrongPassword.helperExitCode(resticExitCode: 12), 12)
        XCTAssertEqual(Outcome.failed.helperExitCode(resticExitCode: 99), 99)
        XCTAssertEqual(Outcome.failed.helperExitCode(resticExitCode: nil), 1)
        XCTAssertEqual(Outcome.noFullDiskAccess.helperExitCode(resticExitCode: nil), 40)
        XCTAssertEqual(Outcome.keychainRefused.helperExitCode(resticExitCode: nil), 42)
        XCTAssertEqual(Outcome.badSettings.helperExitCode(resticExitCode: nil), 41)
    }

    func testTheNamesInTheStateFiles() {
        XCTAssertEqual(Outcome.noRepository.rawValue, "no-repository")
        XCTAssertEqual(Outcome.wrongPassword.rawValue, "wrong-password")
        XCTAssertEqual(Outcome.noFullDiskAccess.rawValue, "no-full-disk-access")
        XCTAssertEqual(Outcome.keychainRefused.rawValue, "keychain-refused")
        XCTAssertEqual(Outcome.badSettings.rawValue, "bad-settings")
    }

    /// Exit code 3 is a good run when every item that couldn't be read is one of Apple's own that macOS keeps closed.
    func testExitCode3WithWhatCouldNotBeRead() {
        XCTAssertEqual(Outcome(resticExitCode: 3, unreadable: 0, applesOwn: 2), .ok)
        XCTAssertEqual(Outcome(resticExitCode: 3, unreadable: 1, applesOwn: 2), .unreadable)
        XCTAssertEqual(Outcome(resticExitCode: 3, unreadable: 2, applesOwn: 0), .unreadable)
        // restic said 3 and named nothing: that stays a failure.
        XCTAssertEqual(Outcome(resticExitCode: 3, unreadable: 0, applesOwn: 0), .unreadable)
        let others: [(Int32, Outcome)] = [(0, .ok), (1, .failed), (10, .noRepository), (11, .locked), (12, .wrongPassword), (130, .cancelled)]
        for (code, outcome) in others {
            XCTAssertEqual(Outcome(resticExitCode: code, unreadable: 0, applesOwn: 2), outcome, "\(code)")
            XCTAssertEqual(Outcome(resticExitCode: code, unreadable: 1, applesOwn: 0), outcome, "\(code)")
        }
        XCTAssertEqual(Outcome.ok.helperExitCode(resticExitCode: 3), 0)
    }
}
