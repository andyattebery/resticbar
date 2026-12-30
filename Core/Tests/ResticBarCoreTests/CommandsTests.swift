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
        try home.writeSettings(try home.settingsWithServices())
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 0)
        XCTAssertEqual(home.secrets.calls, Secret.allCases.map { "read \($0.rawValue)" })
        printed = []
        home.secrets[.grafanaToken] = nil
        home.secrets.unreadable = [.password]
        XCTAssertEqual(Commands.checkSettings(locations: home.locations, secrets: home.secrets) { self.printed.append($0) }, 42)
        XCTAssertEqual(printed, ["the keychain doesn't give password: the keychain refused it (error -25293)",
                                 "the keychain doesn't give grafana-token: it isn't in the keychain"])
        // Of a service that isn't in the settings nothing is needed.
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
        XCTAssertEqual(complained, Array(repeating: "The Mac's keychain is locked, so the repository's address couldn't be read. Unlock it in "
                                             + "Keychain Access, or log out and in again.", count: 2))
        XCTAssertTrue(printed.isEmpty)
        XCTAssertTrue(home.calls().isEmpty)
    }

    // MARK: - what the menu bar item has the helper ask

    func testChecksPrintsHealthchecksAnswerOnOneLine() throws {
        try home.writeSettings(try home.settingsWithServices())
        let web = FakeWeb(), now = at("2026-01-05T16:00:00Z")
        try web.answer("GET", "/api/v3/checks/", fixture: "healthchecks-checks")
        XCTAssertEqual(Commands.checks(locations: home.locations, secrets: home.secrets, web: web, clock: { now }) { self.printed.append($0) }, 0)
        XCTAssertEqual(printed.count, 1)
        let results = try XCTUnwrap(ServerResults(json: Data(printed[0].utf8)))
        XCTAssertEqual(results.asked, now)
        XCTAssertEqual(results.checks.map { $0.name }, ["nightly-prune", "restore-test", "full-read"])

        // An asking that fails is an answer for the menu bar item too: exit code 0, with the reason.
        printed = []
        web.answer("GET", "/api/v3/checks/", status: 401)
        XCTAssertEqual(Commands.checks(locations: home.locations, secrets: home.secrets, web: web, clock: { now }) { self.printed.append($0) }, 0)
        XCTAssertEqual(ServerResults(json: Data(printed[0].utf8)), .failed("Healthchecks answered 401", now: now))

        printed = []
        try home.writeSettings(home.settingsObject())
        XCTAssertEqual(Commands.checks(locations: home.locations, secrets: home.secrets, web: web, clock: { now }) { self.printed.append($0) }, 0)
        XCTAssertTrue(printed.isEmpty)
        try breakSettings()
        XCTAssertEqual(Commands.checks(locations: home.locations, secrets: home.secrets, web: web, clock: { now }) { self.printed.append($0) }, 41)
    }

    func testSilenceDoesOneRoundAndSaysItInTheLog() throws {
        try home.writeSettings(try home.settingsWithServices())
        let web = FakeWeb(), now = at("2026-01-05T15:00:00Z")
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: now))
        web.answer("POST", "/api/alertmanager/grafana/api/v2/silences", status: 202, body: #"{"silenceID": "made-1"}"#)
        XCTAssertEqual(Commands.silence(locations: home.locations, secrets: home.secrets, web: web, clock: { now }) { self.printed.append($0) }, 0)
        XCTAssertEqual(Pause.read(store: home.store)?.silence?.id, "made-1")
        XCTAssertTrue(home.log().contains("- silence made: made-1, until 2026-01-06 17:00 UTC"))
        XCTAssertTrue(printed.isEmpty)

        // Without its token the trouble is on file, where the menu finds it.
        home.store.remove(home.store.pauseFile)
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: now))
        home.secrets[.grafanaToken] = nil
        XCTAssertEqual(Commands.silence(locations: home.locations, secrets: home.secrets, web: web, clock: { now }) { self.printed.append($0) }, 0)
        XCTAssertEqual(Pause.read(store: home.store)?.trouble?.text, "Making the silence: no token for Grafana: it isn't in the keychain")
        XCTAssertEqual(web.requests.count, 1)
    }

    func testVersion() {
        XCTAssertEqual(Commands.version(), "resticbar-helper 0.5.0")
    }
}
