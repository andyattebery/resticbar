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

    func testWhatABackupStoredIsRead() throws {
        let all = try Snapshots.parse(try fixtureData("snapshots.stdout"))
        let first = try XCTUnwrap(all.first)
        XCTAssertEqual(first.shortId, String(first.id.prefix(8)))
        XCTAssertEqual(first.totalFilesProcessed, 70)
        XCTAssertEqual(first.dataAdded, 314_623_063)
        XCTAssertEqual(first.totalBytesProcessed, 314_573_480)

        let bare = try Snapshots.parse(Data(#"[{"time":"2026-01-05T15:00:03Z","paths":["/a"],"hostname":"example-mac","id":"0123abcd"}]"#.utf8))
        XCTAssertEqual(bare.count, 1)
        XCTAssertNil(bare[0].shortId)
        XCTAssertNil(bare[0].dataAdded)
        XCTAssertNil(bare[0].totalBytesProcessed)
    }

    /// Two askings can overlap. The answer to the one that began before the file's own answer came is dropped.
    func testAnOlderAnswerDoesNotReplaceANewerOne() throws {
        let home = try TestHome()
        defer { home.remove() }
        try home.store.makeFolder()
        let settings = try home.settings()
        func answer(_ id: String, _ time: String) -> Data {
            Data(#"[{"time":"\#(time)","paths":["\#(home.dataFolder.path)"],"hostname":"example-mac","id":"\#(id)"}]"#.utf8)
        }
        // The newer asking began at 15:00:10 and was answered at 15:00:12.
        Snapshots.record(output: answer("new", "2026-01-05T15:00:05Z"), settings: settings, store: home.store,
                         began: at("2026-01-05T15:00:10Z"), now: at("2026-01-05T15:00:12Z"))
        // The older one began at 15:00:00, before that backup was stored, and its answer comes last.
        Snapshots.record(output: answer("old", "2026-01-05T14:00:00Z"), settings: settings, store: home.store,
                         began: at("2026-01-05T15:00:00Z"), now: at("2026-01-05T15:00:20Z"))
        let state = try XCTUnwrap(home.store.read(RepositoryState.self, from: home.store.repositoryFile))
        XCTAssertEqual(state.sets["home"]?.snapshotId, "new")
        XCTAssertEqual(state.asked, at("2026-01-05T15:00:12Z"))
        // An asking that began after the file's answer replaces it.
        Snapshots.record(output: answer("newest", "2026-01-05T16:00:00Z"), settings: settings, store: home.store,
                         began: at("2026-01-05T16:00:01Z"), now: at("2026-01-05T16:00:02Z"))
        XCTAssertEqual(home.store.read(RepositoryState.self, from: home.store.repositoryFile)?.sets["home"]?.snapshotId, "newest")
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
