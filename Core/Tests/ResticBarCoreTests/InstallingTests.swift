import XCTest
@testable import ResticBarCore

/// What an installer hands over, against stand-ins for the preferences and the keychain.
final class InstallingTests: XCTestCase {
    private var home: TestHome!
    private var said: [String] = []

    override func setUpWithError() throws {
        home = try TestHome()
        said = []
    }

    override func tearDown() {
        home.remove()
    }

    private func writeSettings(_ object: [String: Any]) throws -> Int32 {
        said = []
        return Installing.writeSettings(json: try home.json(object), locations: home.locations) { self.said.append($0) }
    }

    private func checkSettings(_ object: [String: Any]) throws -> Int32 {
        said = []
        return Installing.checkSettings(json: try home.json(object), locations: home.locations, secrets: home.secrets) { self.said.append($0) }
    }

    private func writeSecrets(_ object: [String: Any]) throws -> Int32 {
        said = []
        home.secrets.forgetTheCalls()
        return Installing.writeSecrets(json: try home.json(object), locations: home.locations, secrets: home.secrets) { self.said.append($0) }
    }

    // MARK: - the settings

    func testTheFirstTimeEveryKeyIsSaved() throws {
        home.preferences.values = ["NSWindow Frame details": "0 0 620 440"]
        let object = try home.settingsWithPushover()
        XCTAssertEqual(try writeSettings(object), 0)
        XCTAssertEqual(said, object.keys.sorted().map { "changed: \($0)" })
        XCTAssertEqual(try home.settings().sets.map { $0.name }, ["home"])
        // What AppKit keeps for the app stays.
        XCTAssertEqual(home.preferences.values["NSWindow Frame details"] as? String, "0 0 620 440")
    }

    func testASecondTimeNothingIsSaved() throws {
        let object = try home.settingsWithPushover()
        XCTAssertEqual(try writeSettings(object), 0)
        let writes = home.preferences.writes
        XCTAssertEqual(try writeSettings(object), 0)
        XCTAssertEqual(said, ["settings: unchanged"])
        XCTAssertEqual(home.preferences.writes, writes)
    }

    /// Whoever saves last wins, and the keys that this changes are said: that is what an installer put back.
    func testWhatDiffersIsPutBackAndWhatIsGoneIsRemoved() throws {
        var object = try home.settingsWithPushover()
        XCTAssertEqual(try writeSettings(object), 0)
        home.preferences.values["openAtLogin"] = false
        home.preferences.values["pauseChoicesDays"] = [2]
        object["pauseChoicesDays"] = [1, 3, 7]
        object["pushover"] = nil
        XCTAssertEqual(try writeSettings(object), 0)
        XCTAssertEqual(said, ["changed: pauseChoicesDays", "removed: openAtLogin", "removed: pushover"])
        XCTAssertFalse(try home.settings().pushover)
        XCTAssertTrue(try home.settings().openAtLogin)
        XCTAssertEqual(try home.settings().pauseChoicesDays, [1, 3, 7])
    }

    /// 1 and true are equal as values. Only one of them is right for a switch.
    func testATrueThatWasSavedAsANumberIsPutRight() throws {
        var object = home.settingsObject()
        object["openAtLogin"] = true
        XCTAssertEqual(try writeSettings(object), 0)
        home.preferences.values["openAtLogin"] = 1
        XCTAssertEqual(try writeSettings(object), 0)
        XCTAssertEqual(said, ["changed: openAtLogin"])
        XCTAssertTrue(try home.settings().openAtLogin)
    }

    func testWithOneMistakeNothingIsSaved() throws {
        var object = home.settingsObject()
        object["openAtLogin"] = false
        object["colour"] = "blue"
        object["pauseChoicesDays"] = [0]
        let before = home.preferences.writes
        XCTAssertEqual(try writeSettings(object), 41)
        XCTAssertEqual(said, ["unknown key in the settings: \"colour\"",
                              "\"pauseChoicesDays\" must be a list of whole numbers from 1 to 365"])
        XCTAssertEqual(home.preferences.writes, before)
        XCTAssertTrue(try home.settings().openAtLogin)
    }

    func testInputThatIsNoObject() {
        for text in ["", "{ not json", "[1]"] {
            said = []
            XCTAssertEqual(Installing.writeSettings(json: Data(text.utf8), locations: home.locations) { self.said.append($0) }, 41)
            XCTAssertEqual(said, ["invalid input: expected the settings as a JSON object"], text)
        }
        XCTAssertEqual(home.preferences.writes, 0)
    }

    func testPreferencesThatTakeNothing() throws {
        home.preferences.refuses = true
        var object = home.settingsObject()
        object["openAtLogin"] = false
        XCTAssertEqual(try writeSettings(object), 1)
        XCTAssertEqual(said, ["the settings couldn’t be saved"])
    }

    /// Before an installer takes anything away it asks this. It saves nothing and reads no secret.
    func testTheCheckSavesNothing() throws {
        var object = home.settingsObject()
        object["openAtLogin"] = false
        XCTAssertEqual(try checkSettings(object), 0)
        XCTAssertEqual(said, ["settings: ok"])
        XCTAssertEqual(home.preferences.writes, 0)
        XCTAssertTrue(home.secrets.calls.isEmpty)
        object["version"] = 1
        XCTAssertEqual(try checkSettings(object), 41)
        XCTAssertEqual(said, ["\"version\" is 1, and this app reads version 2"])
    }

    func testTheCheckSaysThatTheKeychainIsLocked() throws {
        home.secrets.isLocked = true
        XCTAssertEqual(try checkSettings(home.settingsObject()), 42)
        XCTAssertEqual(said, ["the keychain is locked"])
    }

    // MARK: - the secrets

    private let both = ["repository": "made-up-address-1", "password": "made-up-password-2"]

    func testTheSecretsAreSavedOnceAndLeftAloneAfterwards() throws {
        home.secrets.items = [:]
        let all = both.merging(["pushover-token": " t5\n", "pushover-user": "u6"]) { $1 }
        XCTAssertEqual(try writeSecrets(all), 0)
        XCTAssertEqual(said, ["saved: repository", "saved: password", "saved: pushover-token", "saved: pushover-user"])
        // Without the white space around it.
        XCTAssertEqual(home.secrets[.pushoverToken], "t5")
        XCTAssertEqual(try writeSecrets(all), 0)
        XCTAssertEqual(said, Secret.allCases.map { "unchanged: \($0.rawValue)" })
        XCTAssertFalse(home.secrets.calls.contains { $0.hasPrefix("save") })
    }

    /// After an install every item is another build's: this one is refused, and saves them anew.
    func testANewBuildSavesThemAnew() throws {
        XCTAssertEqual(try writeSecrets(both), 0)
        home.secrets.build = 2
        XCTAssertEqual(home.secrets.read(.password), .failure(.refused(-25293)))
        XCTAssertEqual(try writeSecrets(both), 0)
        XCTAssertEqual(said, ["saved: repository", "saved: password"])
        XCTAssertEqual(home.secrets.read(.password), .success("made-up-password-2"))
    }

    func testOneThatDiffersIsSavedAndOneThatIsNotHandedOverIsRemoved() throws {
        XCTAssertEqual(try writeSecrets(both.merging(["pushover-token": "t"]) { $1 }), 0)
        XCTAssertEqual(try writeSecrets(["repository": "made-up-address-1", "password": "another"]), 0)
        XCTAssertEqual(said, ["unchanged: repository", "saved: password", "removed: pushover-token"])
        XCTAssertNil(home.secrets[.pushoverToken])
    }

    func testAWrongInputChangesNothing() throws {
        XCTAssertEqual(try writeSecrets(["repository": "a", "colour": "blue", "pushover-token": " ", "pushover-user": 3]), 64)
        XCTAssertEqual(said, ["unknown key: colour", "pushover-token must be text, and not empty", "pushover-user must be text, and not empty",
                              "password is missing"])
        XCTAssertTrue(home.secrets.calls.isEmpty)
        XCTAssertEqual(try writeSecrets(["repository": "", "password": "p"]), 64)
        XCTAssertEqual(said, ["repository must be text, and not empty"])
        said = []
        XCTAssertEqual(Installing.writeSecrets(json: Data("{".utf8), locations: home.locations, secrets: home.secrets) { self.said.append($0) }, 64)
        XCTAssertEqual(said, ["invalid input: expected the secrets as a JSON object"])
        XCTAssertEqual(home.secrets[.password], "made-up-password-0")
    }

    /// An item that was deleted couldn't be saved anew.
    func testALockedKeychainIsLeftAlone() throws {
        home.secrets.isLocked = true
        XCTAssertEqual(try writeSecrets(both), 42)
        XCTAssertEqual(said, ["the keychain is locked"])
        XCTAssertTrue(home.secrets.calls.isEmpty)
    }

    func testOneThatCannotBeSavedOrReadBack() throws {
        home.secrets.unsavable = [.repository]
        home.secrets.unreadable = [.password]
        XCTAssertEqual(try writeSecrets(both), 42)
        XCTAssertEqual(said, ["could not save repository: the keychain refused it (error -61)",
                              "could not save password: the keychain refused it (error -25293)"])
    }

    /// The others would each wait as long.
    func testNoAnswerEndsIt() throws {
        home.secrets.silent = [.repository, .password]
        XCTAssertEqual(try writeSecrets(both), 42)
        XCTAssertEqual(said, ["could not save repository: the keychain didn’t respond within 20 seconds"])
        XCTAssertFalse(home.secrets.calls.contains("read password"))
    }

    func testNoValueIsEverSaid() throws {
        let values = ["address-x1", "password-x2", "token-x5", "user-x6"]
        let all = Dictionary(uniqueKeysWithValues: zip(Secret.allCases.map { $0.rawValue }, values))
        var everything: [String] = []
        for build in 1...2 {
            home.secrets.build = build
            for unsavable in [[], Set(Secret.allCases)] as [Set<Secret>] {
                home.secrets.unsavable = unsavable
                _ = try writeSecrets(all)
                everything += said
                _ = try writeSecrets(all.merging(["token-x9": "token-x5"]) { $1 })
                everything += said.filter { !$0.contains("token-x9") }
            }
        }
        XCTAssertGreaterThan(everything.count, 12)
        for value in values { XCTAssertFalse(everything.joined(separator: "\n").contains(value), value) }
        // Not in what a test or a log would print of them either.
        let access = RepositoryAccess(address: "address-x1", password: "password-x2")
        var dumped = ""
        dump(access, to: &dumped)
        for text in ["\(access)", String(reflecting: access), dumped] {
            XCTAssertFalse(text.contains("x1") || text.contains("x2"), text)
        }
    }

    // MARK: - the limit on a call

    func testACallThatDoesNotComeBackIsGivenUpOn() {
        let began = Date()
        XCTAssertNil(limitedCall(patience: 0.2) { () -> Int in Thread.sleep(forTimeInterval: 5); return 1 })
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertEqual(limitedCall(patience: 5) { 2 }, 2)
        // A call whose own answer is "nothing" did answer.
        XCTAssertEqual(limitedCall(patience: 5) { () -> Int? in nil }, .some(nil))
    }

    // MARK: - over a version before 0.7.0

    /// What that one saved for Healthchecks and Grafana goes, and an installer can say so. A second time nothing is left to do.
    func testWhatAnOlderVersionSavedIsRemoved() throws {
        var old = try home.settingsWithPushover()
        let new = old
        old["healthchecks"] = ["url": "https://healthchecks.example.com", "checks": ["a"]]
        old["grafana"] = ["url": "https://grafana.example.com", "matchers": [], "silenceMarginMinutes": 120]
        home.preferences.values = old
        home.preferences.values["switchedOffServices"] = ["grafana": ["url": "x"]]
        XCTAssertEqual(try writeSettings(new), 0)
        XCTAssertEqual(said, ["removed: grafana", "removed: healthchecks"])
        XCTAssertEqual(home.preferences.values.keys.sorted(), (Array(new.keys) + ["installerLists", "installerSettings"]).sorted())
        let writes = home.preferences.writes
        XCTAssertEqual(try writeSettings(new), 0)
        XCTAssertEqual(said, ["settings: unchanged"])
        XCTAssertEqual(home.preferences.writes, writes)
        // What was only kept goes too, without a word: it was no setting.
        home.preferences.values["switchedOffServices"] = ["pushover": true]
        XCTAssertEqual(try writeSettings(new), 0)
        XCTAssertEqual(said, ["settings: unchanged"])
        XCTAssertNil(home.preferences.values["switchedOffServices"])

        home.secrets.left = ["healthchecks-key", "grafana-token"]
        XCTAssertEqual(try writeSecrets(both), 0)
        XCTAssertEqual(said, ["saved: repository", "saved: password", "removed: pushover-token", "removed: pushover-user", "removed: healthchecks-key", "removed: grafana-token"])
        XCTAssertEqual(home.secrets.left, [])
        XCTAssertEqual(try writeSecrets(both), 0)
        XCTAssertEqual(said, ["unchanged: repository", "unchanged: password"])
        home.secrets.silentNames = ["healthchecks-key"]
        XCTAssertEqual(try writeSecrets(both), 42)
        XCTAssertEqual(said.last, "could not remove healthchecks-key: the keychain didn’t respond within 20 seconds")
        XCTAssertEqual(home.secrets.calls.last, "remove healthchecks-key")
    }

    func testAPauseScriptIsCheckedBeforeItIsSaved() throws {
        var object = home.settingsObject()
        object["pauseScript"] = "~/bin/pause"
        XCTAssertEqual(try checkSettings(object), 41)
        XCTAssertEqual(said, ["\"pauseScript\" names a path that can’t be found: ~/bin/pause"])
        XCTAssertEqual(try writeSettings(object), 41)
        XCTAssertNil(home.preferences.values["pauseScript"])
        _ = try home.script("exit 0")
        XCTAssertEqual(try checkSettings(object), 0)
        XCTAssertEqual(try writeSettings(object), 0)
        XCTAssertEqual(try home.settings().pauseScript, home.root.path + "/bin/pause")
    }
}
