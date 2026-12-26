import XCTest
@testable import ResticBarCore

final class BackupListTests: XCTestCase {
    private let dataPath = "/private/tmp/resticbar-fixtures/data"
    private let bigPath = "/private/tmp/resticbar-fixtures/big"

    func testTheRecordedListAsRows() throws {
        let all = try Snapshots.parse(try fixtureData("snapshots.stdout"))
        // One set has both paths, in another order. No set has the data folder alone.
        let rows = BackupList.rows(snapshots: all, settings: madeUpSettings(sets: [("both", "Both", [bigPath, dataPath + "/"])]))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0.time }, rows.map { $0.time }.sorted(by: >))
        XCTAssertEqual(rows.filter { $0.backup == "Both" }.count, 2)
        XCTAssertEqual(rows.filter { $0.backup == dataPath }.count, 1)
        let oldest = try XCTUnwrap(rows.last)
        XCTAssertEqual(oldest.id, all[0].id)
        XCTAssertEqual(oldest.shortId, String(all[0].id.prefix(8)))
        XCTAssertEqual(oldest.files, 70)
        XCTAssertEqual(oldest.size, 314_573_480)
        XCTAssertEqual(oldest.added, 314_623_063)
    }

    func testABackupWithoutASummaryHasNoNumbers() throws {
        let bare = try Snapshots.parse(Data(#"[{"time":"2026-01-05T15:00:03Z","paths":["/a","/b"],"hostname":"example-mac","id":"0123abcd4567"}]"#.utf8))
        let rows = BackupList.rows(snapshots: bare, settings: madeUpSettings())
        XCTAssertEqual(rows, [BackupRow(id: "0123abcd4567", time: at("2026-01-05T15:00:03Z"), backup: "/a, /b", files: nil, size: nil,
                                        added: nil, shortId: "0123abcd")])
    }
}
