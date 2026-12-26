import XCTest
@testable import ResticBarCore

/// The helper's other commands, against the stand-in for restic.
final class CommandsTests: XCTestCase {
    private var home: TestHome!
    private var printed: [String] = []

    override func setUpWithError() throws {
        home = try TestHome()
        printed = []
    }

    override func tearDown() {
        home.remove()
    }

    private func breakSettings() throws {
        var object = home.settingsObject()
        object["colour"] = "blue"
        try home.writeSettings(object)
    }

    func testResticWithTheOwnersArguments() throws {
        try home.fake("other.exit", "7")
        let code = Commands.restic(arguments: ["find", "x"], locations: home.locations) { self.printed.append($0) }
        XCTAssertEqual(code, 7)
        XCTAssertEqual(home.calls(), ["--repository-file \(home.root.path)/secrets/repository --password-file \(home.root.path)/secrets/password find x"])
    }

    func testResticWithWrongSettings() throws {
        try breakSettings()
        let code = Commands.restic(arguments: ["find", "x"], locations: home.locations) { self.printed.append($0) }
        XCTAssertEqual(code, 41)
        XCTAssertEqual(printed, ["the settings has a key this app doesn't know: \"colour\""])
        XCTAssertTrue(home.calls().isEmpty)
    }

    func testSnapshots() throws {
        let code = Commands.snapshots(locations: home.locations) { self.printed.append($0) }
        XCTAssertEqual(code, 0)
        let settings = try home.settings()
        XCTAssertEqual(home.calls(), [ResticCommand.snapshots(settings: settings, latestOnly: false).arguments.joined(separator: " ")])
        XCTAssertEqual(printed, [home.ownSnapshots().trimmingCharacters(in: .newlines)])
        let state = try XCTUnwrap(home.store.read(RepositoryState.self, from: home.store.repositoryFile))
        XCTAssertEqual(state.sets["home"]?.snapshotId, "0123abcd0123abcd")
        XCTAssertNotNil(state.asked)
    }

    func testSnapshotsWhenResticFails() throws {
        try home.fake("snapshots.exit", "12")
        let code = Commands.snapshots(locations: home.locations) { self.printed.append($0) }
        XCTAssertEqual(code, 12)
        XCTAssertTrue(printed.isEmpty)
        XCTAssertNotNil(home.store.read(RepositoryState.self, from: home.store.repositoryFile)?.askFailed)
    }

    func testSnapshotsWithWrongSettings() throws {
        try breakSettings()
        XCTAssertEqual(Commands.snapshots(locations: home.locations) { self.printed.append($0) }, 41)
        XCTAssertTrue(home.calls().isEmpty)
    }

    func testCheckSettings() throws {
        XCTAssertEqual(Commands.checkSettings(locations: home.locations) { self.printed.append($0) }, 0)
        XCTAssertEqual(printed, ["settings: ok"])
        printed = []
        try breakSettings()
        XCTAssertEqual(Commands.checkSettings(locations: home.locations) { self.printed.append($0) }, 41)
        XCTAssertEqual(printed, ["the settings has a key this app doesn't know: \"colour\""])
    }

    func testVersion() {
        XCTAssertEqual(Commands.version(), "resticbar-helper 0.1.0")
    }
}
