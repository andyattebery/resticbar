import XCTest
@testable import ResticBarCore

/// The record of a restore into a new folder, as the menu bar item asks for it and leaves it. When the helper writes, keeps
/// and removes it is in `RestoreRunTests`.
final class RestoreRecordTests: XCTestCase {
    private var home: TestHome!
    private var folder = ""

    override func setUpWithError() throws {
        home = try TestHome()
        try home.store.makeFolder()
        folder = home.root.path + "/Restored"
        XCTAssertEqual(mkdir(folder, 0o755), 0)
    }

    override func tearDown() { home.remove() }

    /// A record of a restore into the folder, as the helper writes it.
    @discardableResult
    private func save(place: String? = nil) throws -> RestoreRecord {
        let look = try XCTUnwrap(FileLook.at(folder).look)
        let record = RestoreRecord(backup: "0123abcd", items: ["/data/alex/Projects/notes"], place: place ?? folder,
                                   started: Date(timeIntervalSince1970: 1_800_000_000), files: 214, bytes: 38_000_000, device: look.device, inode: look.inode)
        XCTAssertTrue(record.save(store: home.store))
        return record
    }

    private var isThere: Bool { FileManager.default.fileExists(atPath: home.store.restoreFile.path) }

    func testWhatIsSavedIsRead() throws {
        let record = try save()
        XCTAssertEqual(RestoreRecord.read(store: home.store), record)
        // As the other state files are: text with the keys in order, and the time in UTC.
        let text = String(decoding: try XCTUnwrap(FileManager.default.contents(atPath: home.store.restoreFile.path)), as: UTF8.self)
        XCTAssertTrue(text.contains(#""started" : "2027-01-15T08:00:00Z""#), text)
        XCTAssertTrue(text.hasSuffix("}\n"))
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names?.sorted(), ["restore.json"])
        try Data("not json".utf8).write(to: home.store.restoreFile)
        XCTAssertNil(RestoreRecord.read(store: home.store))
    }

    func testUnfinishedIsARecordWhileNoRestoreRuns() throws {
        // Without a record the lock isn't asked, and no file is made.
        XCTAssertNil(RestoreRecord.unfinished(store: home.store))
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names, [])
        let record = try save()
        XCTAssertEqual(RestoreRecord.unfinished(store: home.store), record)
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names, ["restore.json"])
        // The restore that wrote it still runs.
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        XCTAssertNil(RestoreRecord.unfinished(store: home.store))
        held.unlock()
        XCTAssertEqual(RestoreRecord.unfinished(store: home.store), record)
        // Asking doesn't keep the lock.
        XCTAssertFalse(FileLock.isHeld(at: home.store.restoreLockFile))
    }

    func testARecordWhoseFolderIsGoneCountsAsNoneAndIsRemoved() throws {
        try save(place: folder + "/gone")
        // While a restore runs it is that restore's to remove.
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        XCTAssertNil(RestoreRecord.unfinished(store: home.store))
        XCTAssertTrue(isThere)
        held.unlock()
        XCTAssertNil(RestoreRecord.unfinished(store: home.store))
        XCTAssertFalse(isThere)
        // Another folder of that name is still a folder: the record stays, and a finish is what refuses.
        try save()
        XCTAssertEqual(rmdir(folder), 0)
        XCTAssertEqual(mkdir(folder, 0o755), 0)
        XCTAssertNotNil(RestoreRecord.unfinished(store: home.store))
        XCTAssertTrue(isThere)
    }

    func testWhetherTheFolderIsStillTheOneThatWasMade() throws {
        let record = try save()
        XCTAssertTrue(record.folderIsItsOwn)
        XCTAssertFalse(record.folderIsGone)
        var other = record
        other.inode += 1
        XCTAssertFalse(other.folderIsItsOwn)
        other = record
        other.device += 1
        XCTAssertFalse(other.folderIsItsOwn)
        // A link to it isn't it.
        XCTAssertEqual(symlink(folder, folder + "-link"), 0)
        other = record
        other.place = folder + "-link"
        XCTAssertFalse(other.folderIsItsOwn)
        XCTAssertFalse(other.folderIsGone)
        // A file that got the folder's number after the folder was removed isn't it either.
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder + "/file"))
        let file = try XCTUnwrap(FileLook.at(folder + "/file").look)
        XCTAssertFalse(RestoreRecord(backup: "0123abcd", items: ["/a"], place: folder + "/file", started: Date(), files: 1, bytes: 1, device: file.device,
                                     inode: file.inode).folderIsItsOwn)
        other.place = folder + "/none"
        XCTAssertFalse(other.folderIsItsOwn)
        XCTAssertTrue(other.folderIsGone)
    }

    func testWhichRequestIsTheRecords() throws {
        let record = try save()
        let same = RestoreRequest(backup: "0123abcd", items: ["/data/alex/Projects/notes"], place: folder, new: true, finish: true)
        XCTAssertTrue(record.isOf(same))
        for change in [{ $0.backup = "4567abcd" }, { $0.items = ["/data/alex/Projects"] }, { $0.items.append("/data/alex/other") }, { $0.place += "/x" },
                       { $0.new = false }] as [(inout RestoreRequest) -> Void] {
            var other = same
            change(&other)
            XCTAssertFalse(record.isOf(other), "\(other)")
        }
    }

    func testLeaveRemovesTheRecordAndNothingElse() throws {
        // Nothing to leave.
        XCTAssertTrue(RestoreRecord.leave(store: home.store))
        XCTAssertEqual(OpenFolder(path: home.store.folder.path)?.names, [])
        try save()
        try Data("half".utf8).write(to: URL(fileURLWithPath: folder + "/a.txt"))
        // While a restore holds the lock it does nothing.
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        XCTAssertFalse(RestoreRecord.leave(store: home.store))
        XCTAssertTrue(isThere)
        held.unlock()
        XCTAssertTrue(RestoreRecord.leave(store: home.store))
        XCTAssertFalse(isThere)
        XCTAssertEqual(OpenFolder(path: folder)?.names, ["a.txt"])
        XCTAssertFalse(FileLock.isHeld(at: home.store.restoreLockFile))
    }

    // MARK: - a record that can't be read

    private var asides: [String] { (OpenFolder(path: home.store.folder.path)?.names ?? []).filter { $0.hasPrefix("restore-unreadable-") }.sorted() }
    private let noon = { Date(timeIntervalSince1970: 1_800_000_000) }

    func testARecordThatCannotBeReadIsNamedAndNotPassedOver() throws {
        XCTAssertNil(RestoreRecord.unreadable(store: home.store))
        try save()
        XCTAssertNil(RestoreRecord.unreadable(store: home.store))
        try Data("not json".utf8).write(to: home.store.restoreFile)
        XCTAssertNil(RestoreRecord.unfinished(store: home.store))
        XCTAssertEqual(RestoreRecord.unreadable(store: home.store), home.store.restoreFile.path)
        // While a restore runs, nothing is said: the helper has seen to it.
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.restoreLockFile))
        XCTAssertNil(RestoreRecord.unreadable(store: home.store))
        XCTAssertNil(RestoreRecord.putAside(store: home.store, clock: noon))
        held.unlock()
        XCTAssertTrue(isThere)
    }

    func testPutAsideRenamesItAndKeepsIt() throws {
        // A record that can be read isn't put aside, and neither is nothing.
        XCTAssertNil(RestoreRecord.putAside(store: home.store, clock: noon))
        try save()
        XCTAssertNil(RestoreRecord.putAside(store: home.store, clock: noon))
        XCTAssertTrue(isThere)
        try Data("not json".utf8).write(to: home.store.restoreFile)
        let aside = try XCTUnwrap(RestoreRecord.putAside(store: home.store, clock: noon))
        XCTAssertEqual(PathText.name(aside), "restore-unreadable-2027-01-15T08-00.json")
        XCTAssertEqual(FileManager.default.contents(atPath: aside), Data("not json".utf8))
        XCTAssertFalse(isThere)
        XCTAssertNil(RestoreRecord.unreadable(store: home.store))
        // A second one in the same minute gets a number, and the first stays.
        try Data("again".utf8).write(to: home.store.restoreFile)
        XCTAssertEqual(RestoreRecord.putAside(store: home.store, clock: noon).map(PathText.name), "restore-unreadable-2027-01-15T08-00-2.json")
        XCTAssertEqual(asides.count, 2)
        XCTAssertEqual(FileManager.default.contents(atPath: aside), Data("not json".utf8))
    }

    func testWhatIsAtTheRecordsPathIsToldFromOneLook() throws {
        XCTAssertEqual(RestoreRecord.find(store: home.store), .nothing)
        try save()
        guard case .record(let record) = RestoreRecord.find(store: home.store) else { return XCTFail("the record wasn't read") }
        XCTAssertEqual(record, RestoreRecord.read(store: home.store))
        try Data("not json".utf8).write(to: home.store.restoreFile)
        XCTAssertEqual(RestoreRecord.find(store: home.store), .damaged)
        XCTAssertNil(RestoreRecord.read(store: home.store))
        // A folder of that name isn't the record, and isn't called damaged.
        try FileManager.default.removeItem(at: home.store.restoreFile)
        try FileManager.default.createDirectory(at: home.store.restoreFile, withIntermediateDirectories: false)
        XCTAssertEqual(RestoreRecord.find(store: home.store), .notAFile)
        XCTAssertFalse(RestoreRecord.isDamaged(store: home.store))
    }

    func testAFileThatCannotBeOpenedIsNotCalledDamaged() throws {
        try save()
        XCTAssertEqual(chmod(home.store.restoreFile.path, 0), 0)
        defer { chmod(home.store.restoreFile.path, 0o600) }
        XCTAssertFalse(RestoreRecord.isDamaged(store: home.store))
        XCTAssertEqual(RestoreRecord.find(store: home.store), .unopened)
        XCTAssertNil(RestoreRecord.unreadable(store: home.store))
        XCTAssertNil(RestoreRecord.putAside(store: home.store, clock: noon))
        XCTAssertTrue(isThere)
    }
}
