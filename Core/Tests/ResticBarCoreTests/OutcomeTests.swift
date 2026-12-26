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
        let failures: [Outcome] = [.unreadable, .noRepository, .locked, .wrongPassword, .failed, .noFullDiskAccess, .badSettings]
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
        XCTAssertEqual(Outcome.badSettings.helperExitCode(resticExitCode: nil), 41)
    }

    func testTheNamesInTheStateFiles() {
        XCTAssertEqual(Outcome.noRepository.rawValue, "no-repository")
        XCTAssertEqual(Outcome.wrongPassword.rawValue, "wrong-password")
        XCTAssertEqual(Outcome.noFullDiskAccess.rawValue, "no-full-disk-access")
        XCTAssertEqual(Outcome.badSettings.rawValue, "bad-settings")
    }
}
