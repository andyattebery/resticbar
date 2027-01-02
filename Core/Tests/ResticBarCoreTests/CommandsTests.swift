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
        object["version"] = 1
        try home.writeSettings(object)
    }

    func testResticWithTheOwnersArguments() throws {
        try home.fake("other.exit", "7")
        let code = Commands.restic(arguments: ["find", "x"], locations: home.locations, secrets: home.secrets) { self.printed.append($0) }
        XCTAssertEqual(code, 7)
        XCTAssertEqual(home.calls(), ["--repository-file /dev/fd/3 --password-file /dev/fd/4 find x"])
        XCTAssertEqual(home.given(), ["made-up-address-0 made-up-password-0"])
    }

    func testResticWithWrongSettings() throws {
        try breakSettings()
        let code = Commands.restic(arguments: ["find", "x"], locations: home.locations, secrets: home.secrets) { self.printed.append($0) }
        XCTAssertEqual(code, 41)
        XCTAssertEqual(printed, ["\"version\" is 1, and this app reads version 2"])
        XCTAssertTrue(home.calls().isEmpty)
    }

    func testSnapshots() throws {
        let code = Commands.snapshots(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }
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
        let code = Commands.snapshots(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }
        XCTAssertEqual(code, 12)
        XCTAssertTrue(printed.isEmpty)
        XCTAssertNotNil(home.store.read(RepositoryState.self, from: home.store.repositoryFile)?.askFailed)
    }

    func testSnapshotsWithWrongSettings() throws {
        try breakSettings()
        XCTAssertEqual(Commands.snapshots(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 41)
        XCTAssertTrue(home.calls().isEmpty)
    }

    func testCheckSettings() throws {
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 0)
        XCTAssertEqual(printed, ["settings: ok"])
        printed = []
        try breakSettings()
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 41)
        XCTAssertEqual(printed, ["\"version\" is 1, and this app reads version 2"])
    }

    func testCheckSettingsReadsEverySecretTheSettingsNeed() throws {
        try home.writeSettings(try home.settingsWithPushover())
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 0)
        XCTAssertEqual(home.secrets.calls, Secret.allCases.map { "read \($0.rawValue)" })
        printed = []
        home.secrets[.pushoverToken] = nil
        home.secrets.unreadable = [.password]
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 42)
        XCTAssertEqual(printed, ["the keychain doesn't give password: the keychain refused it (error -25293)",
                                 "the keychain doesn't give pushover-token: it isn't in the keychain"])
        // Without Pushover in the settings its keys aren't needed.
        printed = []
        home.secrets.unreadable = []
        try home.writeSettings(home.settingsObject())
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 0)
    }

    /// Beside restic's output, so that whoever reads that isn't given something else.
    func testARefusalIsSaidOnStderrAndResticIsNotStarted() throws {
        home.secrets.isLocked = true
        var complained: [String] = []
        XCTAssertEqual(Commands.restic(arguments: ["find", "x"], locations: home.locations, secrets: home.secrets, say: { self.printed.append($0) },
                                       complain: { complained.append($0) }), 42)
        XCTAssertEqual(Commands.snapshots(locations: home.locations, secrets: home.secrets, say: { self.printed.append($0) },
                                          complain: { complained.append($0) }), 42)
        XCTAssertEqual(complained, Array(repeating: "The keychain is locked. Unlock it in Keychain Access, or log out and back in.", count: 2))
        XCTAssertTrue(printed.isEmpty)
        XCTAssertTrue(home.calls().isEmpty)
    }

    // MARK: - what the menu bar item has the helper ask

    func testThePauseScriptsCommand() throws {
        func run(_ arguments: [String]) -> Int32? {
            printed = []
            return Commands.pauseScript(arguments: arguments, locations: home.locations, clock: { at("2026-01-05T15:00:00Z") }) { self.printed.append($0) }
        }
        // Without one in the settings there is nothing to do.
        XCTAssertEqual(run(["resumed"]), 0)
        XCTAssertEqual(home.log(), "")
        home.preferences.values["pauseScript"] = try home.notingScript()
        XCTAssertEqual(run(["paused", "2026-01-08T15:00:00Z"]), 0)
        // Also while the settings are wrong: a pause can be ended then.
        try breakSettings()
        home.preferences.values["pauseScript"] = "~/bin/pause"
        XCTAssertEqual(run(["resumed"]), 0)
        XCTAssertEqual(home.scriptCalls(), ["paused 2026-01-08T15:00:00Z", "resumed"])
        XCTAssertEqual(printed, [])
        XCTAssertEqual(home.log(), "2026-01-05T15:00:00Z - pause script (start): ok\n2026-01-05T15:00:00Z - pause script (end): ok\n")
        // What the menu bar item puts into its notification.
        _ = try home.script("echo no network; exit 1")
        XCTAssertEqual(run(["resumed"]), 1)
        XCTAssertEqual(printed, ["no network"])
        for wrong in [[], ["paused"], ["paused", "soon"], ["ended"]] { XCTAssertNil(run(wrong)) }
    }

    func testVersion() {
        XCTAssertEqual(Commands.version(), "resticbar-helper 0.7.0")
    }
}
