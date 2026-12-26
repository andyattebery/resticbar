import XCTest
@testable import ResticBarCore

final class SnapshotsTests: XCTestCase {
    private let dataPath = "/private/tmp/resticbar-fixtures/data"
    private let bigPath = "/private/tmp/resticbar-fixtures/big"

    private func settings(_ sets: [(String, [String])]) -> Settings {
        Settings(restic: "/opt/restic",
                 repository: Settings.Repository(addressFile: "/s/r", passwordFile: "/s/p", host: "example-mac", lockWaitMinutes: 0),
                 sets: sets.map { Settings.BackupSet(name: $0.0, title: $0.0, paths: $0.1, excludeFiles: [],
                                                     skipCloudOnlyFiles: false, schedule: []) },
                 pauseChoicesDays: [1], openAtLogin: true, healthchecks: nil, grafana: nil, pushover: nil)
    }

    func testTheRecordedListIsRead() throws {
        let all = try Snapshots.parse(try fixtureData("snapshots.stdout"))
        XCTAssertEqual(all.count, 3)
        XCTAssertTrue(all.allSatisfy { $0.hostname == "example-mac" && $0.id.count == 64 })
        XCTAssertEqual(all.filter { $0.paths.sorted() == [bigPath, dataPath] }.count, 2)
        XCTAssertEqual(all.filter { $0.paths == [dataPath] }.count, 1)

        let latest = try Snapshots.parse(try fixtureData("snapshots-latest.stdout"))
        XCTAssertEqual(latest.count, 2)
    }

    func testEachSetGetsItsNewestBackup() throws {
        let all = try Snapshots.parse(try fixtureData("snapshots.stdout"))
        // The paths in another order, and one with a slash at its end.
        let found = Snapshots.newest(in: all, settings: settings([("both", [dataPath, bigPath + "/"]), ("data", [dataPath]),
                                                                 ("other", ["/somewhere/else"])]))
        XCTAssertEqual(Set(found.keys), ["both", "data"])
        let both = all.filter { $0.paths.count == 2 }.max { $0.time < $1.time }
        XCTAssertEqual(found["both"]?.snapshotId, both?.id)
        XCTAssertEqual(found["both"]?.time, both?.time)
        XCTAssertEqual(found["data"]?.snapshotId, all.first { $0.paths == [dataPath] }?.id)
    }

    func testResticsTimesAreRead() {
        XCTAssertEqual(Snapshots.date("2026-01-05T15:00:03.123456789-06:00"), Date(timeIntervalSince1970: 1_767_646_803))
        XCTAssertEqual(Snapshots.date("2026-01-05T21:00:03Z"), Date(timeIntervalSince1970: 1_767_646_803))
        XCTAssertNil(Snapshots.date("yesterday"))
    }

    func testWhatIsNotAListIsRefused() {
        XCTAssertThrowsError(try Snapshots.parse(Data("{}".utf8)))
        XCTAssertThrowsError(try Snapshots.parse(Data("no json".utf8)))
    }
}
