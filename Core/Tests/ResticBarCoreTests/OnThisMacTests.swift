import XCTest
@testable import ResticBarCore

final class OnThisMacTests: XCTestCase {
    private let time = FileTime(seconds: 1_800_000_000, nanoseconds: 123_456_789)

    private func status(_ kind: ItemKind, size: Int? = 4, there: DiskItem?, unknown: Bool = false) -> OnThisMac.Status? {
        let disk = FakeDisk(there: there.map { ["/a": $0] } ?? [:], unknown: unknown ? ["/a"] : [])
        return OnThisMac.status(path: "/a", kind: kind, size: size, modified: time, disk: disk)
    }

    func testMissingWhenNothingIsAtThePath() {
        XCTAssertEqual(status(.file, there: nil), .missing)
        XCTAssertEqual(status(.folder, size: nil, there: nil), .missing)
        XCTAssertEqual(status(.link, size: nil, there: nil), .missing)
    }

    func testAFileIsDifferentBySizeOrDateToTheNanosecond() {
        XCTAssertNil(status(.file, there: DiskItem(kind: .file, size: 4, modified: time)))
        XCTAssertEqual(status(.file, there: DiskItem(kind: .file, size: 5, modified: time)), .different)
        XCTAssertEqual(status(.file, there: DiskItem(kind: .file, size: 4, modified: FileTime(seconds: time.seconds, nanoseconds: 123_456_788))), .different)
    }

    func testSomethingOfAnotherKindIsDifferentAndAFolderIsOnlyEverMissing() {
        XCTAssertEqual(status(.file, there: DiskItem(kind: .folder, size: 4, modified: time)), .different)
        XCTAssertEqual(status(.link, size: nil, there: DiskItem(kind: .file, size: 4, modified: time)), .different)
        XCTAssertNil(status(.link, size: nil, there: DiskItem(kind: .link, size: 9, modified: FileTime(seconds: 1, nanoseconds: 0))))
        XCTAssertNil(status(.folder, size: nil, there: DiskItem(kind: .folder, size: 64, modified: FileTime(seconds: 1, nanoseconds: 0))))
        XCTAssertNil(status(.folder, size: nil, there: DiskItem(kind: .file, size: 4, modified: time)))
    }

    func testWhatCannotBeLookedAtSaysNothing() {
        XCTAssertNil(status(.file, there: nil, unknown: true))
    }

    func testTheWordsAreTheColumns() {
        XCTAssertEqual(OnThisMac.Status.missing.rawValue, "Missing")
        XCTAssertEqual(OnThisMac.Status.different.rawValue, "Different")
        XCTAssertNotEqual(OnThisMac.Status.missing.explanation, OnThisMac.Status.different.explanation)
    }

    func testTheMacsOwnDiskLooksAtALinkItself() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("resticbar-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file.txt").path, link = folder.appendingPathComponent("link").path
        try Data("four".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertEqual(symlink(file, link), 0)
        var status = stat()
        XCTAssertEqual(lstat(file, &status), 0)
        let disk = SystemDisk()
        XCTAssertEqual(disk.look(file), .there(DiskItem(kind: .file, size: 4, modified: FileTime(status.st_mtimespec))))
        guard case .there(let found) = disk.look(link) else { return XCTFail("the link is there") }
        XCTAssertEqual(found.kind, .link)
        XCTAssertEqual(disk.look(folder.path).there?.kind, .folder)
        XCTAssertEqual(disk.look(folder.appendingPathComponent("none").path), .missing)
        // Through a file, where no path can lead.
        XCTAssertEqual(disk.look(file + "/below"), .missing)
        XCTAssertNil(OnThisMac.status(path: file, kind: .file, size: 4, modified: FileTime(status.st_mtimespec), disk: disk))
        XCTAssertEqual(OnThisMac.status(path: link, kind: .file, size: 4, modified: FileTime(status.st_mtimespec), disk: disk), .different)
    }
}

private extension DiskAnswer {
    var there: DiskItem? {
        if case .there(let item) = self { return item }
        return nil
    }
}
