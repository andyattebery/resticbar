import XCTest
@testable import ResticBarCore

/// A file's data protection class, read from real files in a temporary folder outside the home folder.
final class FileProtectionTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("resticbar-protection-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAnOrdinaryFileIsNotOfAClassThatClosesIt() throws {
        let file = folder.appendingPathComponent("ordinary")
        try Data("x".utf8).write(to: file)
        let fileClass = try XCTUnwrap(FileProtection.protectionClass(ofFileAt: file.path))
        XCTAssertFalse(ProtectedFiles.closedClasses.contains(fileClass), "\(fileClass)")
    }

    func testOnlyARegularFileHasAClass() throws {
        let file = folder.appendingPathComponent("ordinary")
        try Data("x".utf8).write(to: file)
        XCTAssertNotNil(FileProtection.protectionClass(ofFileAt: file.path))
        XCTAssertNil(FileProtection.protectionClass(ofFileAt: folder.path))
        XCTAssertNil(FileProtection.protectionClass(ofFileAt: folder.appendingPathComponent("missing").path))
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNil(FileProtection.protectionClass(ofFileAt: link.path))
    }

    /// A file that only its maker can open. It is made in this test's own temporary folder, which the teardown removes.
    func testAFileThatOnlyItsMakerCanOpenSaysClass6() throws {
        let file = folder.appendingPathComponent("closed-6")
        try makeProtectedFile(at: file, protectionClass: 6)
        XCTAssertEqual(FileProtection.protectionClass(ofFileAt: file.path), 6)
    }

    /// Files that are closed at times. macOS makes none while the screen is locked, and the test is skipped then.
    func testAFileThatIsClosedAtTimesSaysItsClass() throws {
        for fileClass in [1, 2] {
            let file = folder.appendingPathComponent("closed-\(fileClass)")
            try makeProtectedFile(at: file, protectionClass: fileClass)
            XCTAssertEqual(FileProtection.protectionClass(ofFileAt: file.path), fileClass)
        }
    }
}
