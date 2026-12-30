import XCTest
@testable import ResticBarCore

final class BackupsReloadTests: XCTestCase {
    private func repository(_ ids: [String: String]) -> RepositoryState {
        RepositoryState(asked: at("2026-01-05T15:04:12Z"), sets: ids.mapValues { RepositoryState.SetState(time: at("2026-01-05T15:00:03Z"), snapshotId: $0) })
    }

    func testANewestBackupThatTheListDoesNotHaveIsReadOnce() {
        var reload = BackupsReload()
        let listed = ["0123abcd4567", "89ab89ab0000"]
        XCTAssertFalse(reload.isDue(repository: nil, listed: listed))
        XCTAssertFalse(reload.isDue(repository: repository(["home": "0123abcd4567", "containers": "89ab89ab"]), listed: listed))
        let new = repository(["home": "ffff00001111", "containers": "89ab89ab0000"])
        XCTAssertTrue(reload.isDue(repository: new, listed: listed))
        // The repository couldn't be reached, and the folder changes again: not asked a second time.
        XCTAssertFalse(reload.isDue(repository: new, listed: listed))
        // The next hour's backup is another one.
        XCTAssertTrue(reload.isDue(repository: repository(["home": "eeee00002222"]), listed: listed))
        // Once the list has it, nothing is due.
        var fresh = BackupsReload()
        XCTAssertFalse(fresh.isDue(repository: new, listed: listed + ["ffff00001111"]))
    }
}
