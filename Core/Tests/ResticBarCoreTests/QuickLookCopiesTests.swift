import XCTest
@testable import ResticBarCore

/// The copies that Quick Look shows, on the real disk in a temporary folder.
final class QuickLookCopiesTests: XCTestCase {
    private var folder: URL!
    private var copies: QuickLookCopies!
    private let one = QuickLookFile(backup: "0123abcd", path: "/a/letter.txt", size: 3), two = QuickLookFile(backup: "0123abcd", path: "/b/letter.txt", size: 3)

    override func setUp() {
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("resticbar-tests-\(UUID().uuidString)/copies", isDirectory: true)
        copies = QuickLookCopies(folder: folder)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    /// As the helper makes it: new, for the owner alone.
    private func fetch(_ text: String, to path: String) {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        XCTAssertTrue(LineWriter.write(Data(text.utf8), to: descriptor), path)
        close(descriptor)
    }

    /// Two files of one name don't meet, and each keeps its own name, which Quick Look shows.
    func testEachCopyHasAFolderOfItsOwn() throws {
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let first = try XCTUnwrap(copies.place(for: one)), second = try XCTUnwrap(copies.place(for: two))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual([PathText.name(first), PathText.name(second)], ["letter.txt", "letter.txt"])
        XCTAssertEqual(FileLook.at(first), .missing, "the helper makes it")
        fetch("one", to: first)
        fetch("two", to: second)
        XCTAssertNil(copies.copy(of: one), "not before it is whole")
        copies.keep(one, at: first)
        copies.keep(two, at: second)
        XCTAssertEqual(copies.copy(of: one), first)
        XCTAssertEqual(copies.copy(of: two), second)
        XCTAssertEqual(try String(contentsOfFile: first, encoding: .utf8), "one")
        // The same path in another backup is another file.
        XCTAssertNil(copies.copy(of: QuickLookFile(backup: "4567abcd", path: "/a/letter.txt", size: 3)))
    }

    /// For the owner alone, and not to be written to: what a program saved there would go with the window.
    func testTheModes() throws {
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let path = try XCTUnwrap(copies.place(for: one))
        XCTAssertEqual(FileLook.at(folder.path).look?.mode, 0o700)
        XCTAssertEqual(FileLook.at(PathText.parent(path)).look?.mode, 0o700)
        fetch("one", to: path)
        copies.keep(one, at: path)
        XCTAssertEqual(FileLook.at(path).look?.mode, 0o400)
    }

    func testAllAreRemovedAndNothingElse() throws {
        let above = folder.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: above, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: above.appendingPathComponent("beside"))
        let path = try XCTUnwrap(copies.place(for: one))
        fetch("one", to: path)
        copies.keep(one, at: path)
        copies.removeAll()
        XCTAssertEqual(FileLook.at(folder.path), .missing)
        XCTAssertNil(copies.copy(of: one))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: above.path), ["beside"])
        copies.removeAll()
        // Another start of the app finds what a crash left, and can go on after it.
        let left = try XCTUnwrap(copies.place(for: one))
        fetch("one", to: left)
        QuickLookCopies(folder: folder).removeAll()
        XCTAssertEqual(FileLook.at(folder.path), .missing)
        XCTAssertNotNil(copies.place(for: two))
    }

    /// A copy that somebody took away is fetched again, and a fetch that failed leaves no empty folder.
    func testACopyThatIsGoneAndAFetchThatFailed() throws {
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let path = try XCTUnwrap(copies.place(for: one))
        fetch("one", to: path)
        copies.keep(one, at: path)
        unlink(path)
        XCTAssertNil(copies.copy(of: one))
        let failed = try XCTUnwrap(copies.place(for: two))
        copies.discard(failed)
        XCTAssertEqual(FileLook.at(PathText.parent(failed)), .missing)
        XCTAssertNotEqual(FileLook.at(folder.path), .missing)
    }

    /// The folder is a link to somewhere else: nothing is put there, and nothing there is removed.
    func testAFolderThatIsALink() throws {
        let above = folder.deletingLastPathComponent(), elsewhere = above.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: elsewhere.appendingPathComponent("a"))
        symlink(elsewhere.path, folder.path)
        XCTAssertNil(copies.place(for: one))
        copies.removeAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), ["a"])
        XCTAssertNotNil(copies.place(for: one), "the link is gone, and a folder can be made")
    }
}
