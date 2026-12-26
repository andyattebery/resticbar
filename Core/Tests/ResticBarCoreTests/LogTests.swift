import XCTest
@testable import ResticBarCore

final class LogTests: XCTestCase {
    private var home: TestHome!

    override func setUpWithError() throws {
        home = try TestHome()
    }

    override func tearDown() {
        home.remove()
    }

    func testALinesFormAndTheFolderIsMade() throws {
        let file = home.locations.logFile
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        let log = Log(file: file, clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        log.write(set: "home", "restic backup starts")
        log.write(set: nil, "two\nlines")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), """
            2027-01-15T08:00:00Z home restic backup starts
            2027-01-15T08:00:00Z - two
            2027-01-15T08:00:00Z - lines

            """)
    }

    func testTheFullFileIsSetAsideAndTheOneBeforeItDeleted() throws {
        let file = home.locations.logFile
        let old = file.appendingPathExtension("1")
        let log = Log(file: file, maxBytes: 200)
        log.write(set: "home", String(repeating: "a", count: 250))
        log.write(set: "home", "second")
        XCTAssertTrue(try String(contentsOf: old, encoding: .utf8).contains("aaaa"))
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("aaaa"))
        log.write(set: "home", String(repeating: "b", count: 250))
        log.write(set: "home", "third")
        let oldText = try String(contentsOf: old, encoding: .utf8)
        XCTAssertTrue(oldText.contains("second"))
        XCTAssertFalse(oldText.contains("aaaa"))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count, 1)
    }
}
