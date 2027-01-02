import XCTest
@testable import ResticBarCore

/// restic's real output, as scripts/record-fixtures.sh recorded it.
final class ResticOutputTests: XCTestCase {
    private func lines(_ name: String) throws -> [ResticLine] {
        try (fixtureLines(name + ".stdout") + fixtureLines(name + ".stderr")).map { ResticOutput.parse(line: $0) }
    }

    private func statuses(_ lines: [ResticLine]) -> [ResticStatus] {
        lines.compactMap { if case .status(let status) = $0 { return status } else { return nil } }
    }

    private func summary(_ lines: [ResticLine]) -> ResticSummary? {
        lines.compactMap { if case .summary(let summary) = $0 { return summary } else { return nil } }.last
    }

    private func exitErrors(_ lines: [ResticLine]) -> [(Int, String)] {
        lines.compactMap { if case .exitError(let code, let message) = $0 { return (code, message) } else { return nil } }
    }

    private func plain(_ lines: [ResticLine]) -> [String] {
        lines.compactMap { if case .notJSON(let text) = $0 { return text } else { return nil } }
    }

    func testAGoodBackup() throws {
        let read = try lines("backup-ok")
        XCTAssertEqual(try fixtureExitCode("backup-ok"), 0)
        XCTAssertTrue(plain(read).isEmpty, "\(plain(read))")
        let progress = statuses(read)
        XCTAssertGreaterThan(progress.count, 1)
        XCTAssertEqual(progress.last?.totalFiles, 70)
        XCTAssertGreaterThan(progress.last?.totalBytes ?? 0, 300_000_000)
        XCTAssertTrue(progress.allSatisfy { $0.percentDone >= 0 && $0.percentDone <= 1 })
        let stored = try XCTUnwrap(summary(read))
        XCTAssertEqual(stored.snapshotId?.count, 64)
        XCTAssertEqual(stored.totalFilesProcessed, 70)
        XCTAssertEqual(stored.filesNew, 70)
        XCTAssertGreaterThan(stored.totalDuration, 1)
    }

    func testABackupWithNothingChanged() throws {
        let stored = try XCTUnwrap(summary(try lines("backup-again")))
        XCTAssertEqual(stored.filesNew, 0)
        XCTAssertEqual(stored.filesChanged, 0)
        XCTAssertEqual(stored.totalFilesProcessed, 70)
    }

    func testUnreadableFiles() throws {
        let read = try lines("backup-unreadable")
        XCTAssertEqual(try fixtureExitCode("backup-unreadable"), 3)
        let items: [(String, String)] = read.compactMap {
            if case .unreadable(let item, let message) = $0 { return (item, message) } else { return nil }
        }
        XCTAssertEqual(items.map { $0.0 }.sorted(), ["/private/tmp/resticbar-fixtures/data/a/file-0.txt",
                                                      "/private/tmp/resticbar-fixtures/data/b/file-1.txt"])
        XCTAssertTrue(items.allSatisfy { $0.1.contains("permission denied") })
        // restic stores a backup of everything else, and says so in its last line.
        XCTAssertEqual(summary(read)?.snapshotId?.count, 64)
        XCTAssertEqual(summary(read)?.totalFilesProcessed, 38)
        XCTAssertEqual(exitErrors(read).first?.0, 3)
        XCTAssertEqual(exitErrors(read).first?.1, "Warning: at least one source file could not be read")
    }

    func testTheFatalErrors() throws {
        for (name, code) in [("backup-no-repository", 10), ("backup-locked", 11), ("backup-wrong-password", 12)] {
            let read = try lines(name)
            XCTAssertEqual(try fixtureExitCode(name), Int32(code), name)
            let errors = exitErrors(read)
            XCTAssertEqual(errors.count, 1, name)
            XCTAssertEqual(errors.first?.0, code, name)
            XCTAssertFalse(errors.first?.1.isEmpty ?? true, name)
            XCTAssertNil(summary(read), name)
        }
    }

    func testADestinationThatIsNotReached() throws {
        let read = try lines("backup-unreachable")
        XCTAssertEqual(try fixtureExitCode("backup-unreachable"), 1)
        XCTAssertEqual(exitErrors(read).first?.0, 1)
        XCTAssertTrue(exitErrors(read).first?.1.contains("connection refused") ?? false)
        // restic tries again and again before it gives up, and says so each time, not as JSON.
        XCTAssertGreaterThan(plain(read).filter { $0.contains("retrying after") }.count, 5)
        XCTAssertNil(summary(read))
    }

    func testACancelledBackup() throws {
        let read = try lines("backup-cancelled")
        XCTAssertEqual(try fixtureExitCode("backup-cancelled"), 130)
        XCTAssertGreaterThanOrEqual(statuses(read).count, 1)
        XCTAssertNil(summary(read))
        XCTAssertEqual(exitErrors(read).first?.0, 130)
        XCTAssertTrue(plain(read).contains { $0.contains("signal interrupt received") })
    }

    func testLinesThatAreNotForThisApp() {
        XCTAssertEqual(ResticOutput.parse(line: "repo already locked, waiting"), .notJSON("repo already locked, waiting"))
        XCTAssertEqual(ResticOutput.parse(line: #"{"message_type":"verbose_status","action":"new"}"#), .passedOver)
        XCTAssertEqual(ResticOutput.parse(line: #"{"no_type":1}"#), .notJSON(#"{"no_type":1}"#))
        XCTAssertEqual(ResticOutput.parse(line: ""), .notJSON(""))
    }

    func testALineAsTheLogHoldsIt() {
        XCTAssertEqual(ResticOutput.readable(line: #"{"message_type":"exit_error","code":11,"message":"locked by another"}"#), "locked by another")
        XCTAssertEqual(ResticOutput.readable(line: "successfully removed 1 locks"), "successfully removed 1 locks")
    }

    /// Two real lines of restic 0.20.0, from a backup of a file that grew meanwhile.
    func testTheTimeLeftOfABackupWhoseFilesGrew() {
        func seconds(_ line: String) -> Int? {
            guard case .status(let status) = ResticOutput.parse(line: line) else { return -1 }
            return status.secondsRemaining
        }
        XCTAssertEqual(seconds(#"{"message_type":"status","seconds_remaining":2,"percent_done":0.05043747670375248,"total_bytes":1659666432,"bytes_done":83709387}"#), 2)
        XCTAssertNil(seconds(#"{"message_type":"status","seconds_remaining":33279260109,"percent_done":1.0354001285241394,"total_bytes":1659666432,"bytes_done":1718418837}"#))
    }

    /// restic leaves out a field that holds 0.
    func testMissingNumbersCountAsZero() {
        XCTAssertEqual(ResticOutput.parse(line: #"{"message_type":"status","percent_done":0.5,"total_files":3}"#),
                       .status(ResticStatus(percentDone: 0.5, secondsRemaining: nil, bytesDone: 0, totalBytes: 0,
                                            filesDone: 0, totalFiles: 3, errorCount: 0)))
        XCTAssertEqual(ResticOutput.parse(line: #"{"message_type":"exit_error","code":11,"message":"locked"}"#),
                       .exitError(code: 11, message: "locked"))
        XCTAssertEqual(ResticOutput.parse(line: #"{"message_type":"error","error":{"message":"denied"},"during":"archival","item":"/x"}"#),
                       .unreadable(item: "/x", message: "denied"))
    }

    /// restic looks through the folders twice: while it estimates the size, and while it backs up. What fails only the first time isn't
    /// missing in the backup, and a folder that can't be listed fails both times.
    func testWhatFailsInTheEstimateIsPassedOver() {
        let message = #""error":{"message":"openfile for readdirnames failed: open /data/alex/closed: permission denied"}"#
        XCTAssertEqual(ResticOutput.parse(line: #"{"message_type":"error",\#(message),"during":"scan","item":"/data/alex/closed"}"#), .passedOver)
        XCTAssertEqual(ResticOutput.parse(line: #"{"message_type":"error",\#(message),"during":"archival","item":"/data/alex/closed"}"#),
                       .unreadable(item: "/data/alex/closed", message: "openfile for readdirnames failed: open /data/alex/closed: permission denied"))
    }

    /// A file that macOS keeps closed to every program but the one that made it.
    func testAFileThatMacOSKeepsClosed() throws {
        let read = try lines("backup-protected")
        XCTAssertEqual(try fixtureExitCode("backup-protected"), 3)
        let items: [(String, String)] = read.compactMap {
            if case .unreadable(let item, let message) = $0 { return (item, message) } else { return nil }
        }
        let file = "/private/tmp/resticbar-fixtures-protected/mac/Library/Group Containers/group.com.apple.example/Caches/model.bin"
        XCTAssertEqual(items.map { $0.0 }, [file])
        XCTAssertEqual(items.map { $0.1 }, ["open \(file): operation not permitted"])
        // restic stores a backup of everything else all the same.
        XCTAssertEqual(summary(read)?.snapshotId?.count, 64)
        XCTAssertEqual(exitErrors(read).first?.0, 3)
    }

    /// Files that macOS closes to everybody while the screen is locked: one of class 1 and one of class 2.
    func testFilesThatMacOSClosesWithTheScreen() throws {
        let read = try lines("backup-locked-screen")
        XCTAssertEqual(try fixtureExitCode("backup-locked-screen"), 3)
        let items: [(String, String)] = read.compactMap {
            if case .unreadable(let item, let message) = $0 { return (item, message) } else { return nil }
        }
        let folder = "/private/tmp/resticbar-fixtures-locked/mac/Library/Group Containers/group.com.apple.example/Caches"
        XCTAssertEqual(items.map { $0.0 }, ["\(folder)/class1.bin", "\(folder)/class2.bin"])
        // The same words as for a file of class 6.
        XCTAssertEqual(items.map { $0.1 }, items.map { "open \($0.0): operation not permitted" })
        // restic stores a backup of everything else all the same.
        XCTAssertEqual(summary(read)?.snapshotId?.count, 64)
        XCTAssertEqual(exitErrors(read).first?.0, 3)
    }
}
