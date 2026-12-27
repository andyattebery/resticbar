import XCTest
@testable import ResticBarCore

final class SettingsTests: XCTestCase {
    private var home: TestHome!

    override func setUpWithError() throws {
        home = try TestHome()
    }

    override func tearDown() {
        home.remove()
    }

    private func problems(_ change: (inout [String: Any]) -> Void) throws -> [String] {
        var object = home.settingsObject()
        change(&object)
        try home.writeSettings(object)
        guard case .wrong(let problems) = SettingsReader.read(locations: home.locations) else {
            XCTFail("the settings were taken as right")
            return []
        }
        return problems
    }

    private func changeSet(_ object: inout [String: Any], _ change: (inout [String: Any]) -> Void) {
        var sets = object["sets"] as! [[String: Any]]
        change(&sets[0])
        object["sets"] = sets
    }

    private func changeRepository(_ object: inout [String: Any], _ change: (inout [String: Any]) -> Void) {
        var repository = object["repository"] as! [String: Any]
        change(&repository)
        object["repository"] = repository
    }

    /// The example in docs/ARCHITECTURE.md is right, once the files it names exist.
    func testTheDocumentsExampleIsRight() throws {
        let document = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/ARCHITECTURE.md")
        let text = try String(contentsOf: document, encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "```json\n"))
        let end = try XCTUnwrap(text.range(of: "\n```", range: start.upperBound..<text.endIndex))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text[start.upperBound..<end.lowerBound].utf8)) as? [String: Any])
        // The example's restic is a real program's place. Here it is the stand-in.
        object["restic"] = home.restic
        let manager = FileManager.default
        let secrets = home.locations.supportFolder.appendingPathComponent("secrets")
        try manager.createDirectory(at: secrets, withIntermediateDirectories: true)
        for name in ["repository", "password", "healthchecks-key", "grafana-token", "pushover-token", "pushover-user"] {
            try Data("x".utf8).write(to: secrets.appendingPathComponent(name))
        }
        try Data().write(to: home.locations.supportFolder.appendingPathComponent("excludes"))
        try manager.createDirectory(at: home.root.appendingPathComponent("Library/Containers"), withIntermediateDirectories: true)
        try home.writeSettings(object)

        guard case .ok(let settings) = SettingsReader.read(locations: home.locations) else {
            return XCTFail("\(SettingsReader.read(locations: home.locations))")
        }
        XCTAssertEqual(settings.repository.host, "example-mac")
        XCTAssertEqual(settings.repository.lockWaitMinutes, 360)
        XCTAssertEqual(settings.repository.passwordFile, secrets.appendingPathComponent("password").path)
        XCTAssertEqual(settings.sets.map { $0.name }, ["home", "containers"])
        XCTAssertEqual(settings.sets[0].paths, [home.root.path])
        XCTAssertEqual(settings.sets[0].schedule, [Settings.ScheduleEntry(minute: 0)])
        XCTAssertEqual(settings.sets[1].schedule, [Settings.ScheduleEntry(minute: 30, hour: 12)])
        XCTAssertEqual(settings.sets[1].title, "Containers")
        XCTAssertTrue(settings.sets[0].skipCloudOnlyFiles)
        XCTAssertEqual(settings.pauseChoicesDays, [1, 3, 7])
        XCTAssertTrue(settings.openAtLogin)
        XCTAssertEqual(settings.healthchecks?.checks, ["nightly-prune", "restore-test", "full-read"])
        XCTAssertEqual(settings.grafana?.silenceMarginMinutes, 120)
        XCTAssertEqual(settings.grafana?.matchers.first?.name, "__alert_rule_uid__")
        XCTAssertNotNil(settings.pushover)
    }

    func testTheServicesAndTwoDefaultsCanBeLeftOut() throws {
        let settings = try home.settings()
        XCTAssertNil(settings.healthchecks)
        XCTAssertNil(settings.grafana)
        XCTAssertNil(settings.pushover)
        XCTAssertEqual(settings.pauseChoicesDays, [1, 3, 7])
        XCTAssertTrue(settings.openAtLogin)
        XCTAssertEqual(settings.set(named: "home")?.paths, [home.dataFolder.path])
        XCTAssertNil(settings.set(named: "other"))
    }

    func testNoFile() throws {
        try FileManager.default.removeItem(at: home.locations.settingsFile)
        guard case .wrong(let problems) = SettingsReader.read(locations: home.locations) else { return XCTFail() }
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(problems[0].hasPrefix("no settings file"))
    }

    func testNotJSON() throws {
        try Data("{ not json".utf8).write(to: home.locations.settingsFile)
        XCTAssertEqual(SettingsReader.read(locations: home.locations), .wrong(["the settings file isn't a JSON object"]))
    }

    func testAnotherVersion() throws {
        XCTAssertEqual(try problems { $0["version"] = 2 }, ["\"version\" is 2, and this app reads version 1"])
    }

    func testAnUnknownKey() throws {
        XCTAssertEqual(try problems { $0["colour"] = "blue" }, ["the settings has a key this app doesn't know: \"colour\""])
    }

    /// A misspelt key is an unknown key and a missing one.
    func testAMisspeltKeyInASet() throws {
        let found = try problems { object in
            changeSet(&object) { set in
                set["excludeFile"] = set.removeValue(forKey: "excludeFiles")
            }
        }
        XCTAssertEqual(found, ["the set \"home\" has a key this app doesn't know: \"excludeFile\"",
                               "the set \"home\" has no \"excludeFiles\""])
    }

    func testEveryKeyOfASetAndOfTheRepositoryIsRequired() throws {
        for key in ["name", "title", "paths", "excludeFiles", "skipCloudOnlyFiles", "schedule"] {
            let found = try problems { object in changeSet(&object) { $0[key] = nil } }
            XCTAssertTrue(found.contains { $0.hasSuffix("has no \"\(key)\"") }, "\(key): \(found)")
        }
        for key in ["addressFile", "passwordFile", "host", "lockWaitMinutes"] {
            let found = try problems { object in changeRepository(&object) { $0[key] = nil } }
            XCTAssertEqual(found, ["\"repository\" has no \"\(key)\""])
        }
        for key in ["version", "restic", "repository", "sets"] {
            let found = try problems { $0[key] = nil }
            XCTAssertEqual(found, ["the settings has no \"\(key)\""])
        }
    }

    func testASetsNameHasToBeSmallLettersDigitsAndHyphens() throws {
        for name in ["Home", "my set", "a/b", "ü"] {
            let found = try problems { object in changeSet(&object) { $0["name"] = name } }
            XCTAssertEqual(found, ["the name of the set \"\(name)\" isn't small letters, digits and hyphens"])
        }
        XCTAssertTrue(Settings.isValidSetName("home-2"))
        XCTAssertFalse(Settings.isValidSetName(""))
        XCTAssertFalse(Settings.isValidSetName("../x"))
    }

    func testTwoSetsWithOneName() throws {
        let found = try problems { object in
            let sets = object["sets"] as! [[String: Any]]
            object["sets"] = sets + sets
        }
        XCTAssertEqual(found, ["two sets are called \"home\""])
    }

    func testASetWithoutAPath() throws {
        XCTAssertEqual(try problems { object in changeSet(&object) { $0["paths"] = [String]() } },
                       ["the set \"home\" has no path"])
        XCTAssertEqual(try problems { $0["sets"] = [[String: Any]]() }, ["\"sets\" is empty"])
    }

    /// A set's schedule can be empty: nothing starts such a set by itself. The key has to be there all the same.
    func testASetsScheduleCanBeEmptyAndItsKeyCanNotBeLeftOut() throws {
        var object = home.settingsObject()
        changeSet(&object) { $0["schedule"] = [[String: Int]]() }
        try home.writeSettings(object)
        XCTAssertEqual(try home.settings().sets[0].schedule, [])
        XCTAssertEqual(try problems { object in changeSet(&object) { $0["schedule"] = nil } },
                       ["the set \"home\" has no \"schedule\""])
        XCTAssertEqual(try problems { object in changeSet(&object) { $0["schedule"] = "never" } },
                       ["\"schedule\" in the set \"home\" isn't a list"])
    }

    func testAScheduleNumberOutOfRange() throws {
        let cases: [(String, Int, String)] = [("minute", 60, "0 to 59"), ("hour", 24, "0 to 23"), ("day", 0, "1 to 31"),
                                              ("weekday", 8, "0 to 7"), ("month", 13, "1 to 12")]
        for (key, value, range) in cases {
            let found = try problems { object in changeSet(&object) { $0["schedule"] = [[key: value]] } }
            XCTAssertEqual(found, ["\"\(key)\" in a schedule entry of the set \"home\" is \(value), outside \(range)"])
        }
        let found = try problems { object in changeSet(&object) { $0["schedule"] = [["minutes": 5]] } }
        XCTAssertEqual(found, ["a schedule entry of the set \"home\" has a key this app doesn't know: \"minutes\""])
    }

    func testALockWaitBelowZero() throws {
        XCTAssertEqual(try problems { object in changeRepository(&object) { $0["lockWaitMinutes"] = -1 } },
                       ["\"lockWaitMinutes\" is below 0"])
    }

    func testAValueOfTheWrongKind() throws {
        XCTAssertEqual(try problems { object in changeRepository(&object) { $0["lockWaitMinutes"] = "long" } },
                       ["\"lockWaitMinutes\" in \"repository\" isn't a whole number"])
        XCTAssertEqual(try problems { object in changeSet(&object) { $0["skipCloudOnlyFiles"] = 1 } },
                       ["\"skipCloudOnlyFiles\" in the set \"home\" isn't true or false"])
    }

    func testAPathThatDoesNotExist() throws {
        XCTAssertEqual(try problems { object in changeRepository(&object) { $0["passwordFile"] = "~/secrets/none" } },
                       ["\"passwordFile\" in \"repository\" names a path that doesn't exist: ~/secrets/none"])
        XCTAssertEqual(try problems { object in changeSet(&object) { $0["paths"] = ["~/nowhere"] } },
                       ["\"paths\" in the set \"home\" names a path that doesn't exist: ~/nowhere"])
        XCTAssertEqual(try problems { object in changeSet(&object) { $0["excludeFiles"] = ["~/no-excludes"] } },
                       ["\"excludeFiles\" in the set \"home\" names a path that doesn't exist: ~/no-excludes"])
        XCTAssertEqual(try problems { $0["restic"] = "/no/such/restic" },
                       ["\"restic\" in the settings names a path that doesn't exist: /no/such/restic"])
    }

    func testResticHasToBeAProgram() throws {
        XCTAssertEqual(try problems { $0["restic"] = "~/excludes" },
                       ["\"restic\" isn't a program that can be run: \(home.root.path)/excludes"])
    }

    func testAServicesAddressAndKeyFile() throws {
        let found = try problems {
            $0["healthchecks"] = ["url": "ftp://example.com", "apiKeyFile": "~/secrets/none", "checks": ["a"]]
        }
        XCTAssertEqual(found, ["\"url\" in \"healthchecks\" isn't an https address without a query or fragment",
                               "\"apiKeyFile\" in \"healthchecks\" names a path that doesn't exist: ~/secrets/none"])
        let pushover = try problems { $0["pushover"] = ["tokenFile": "~/secrets/password"] }
        XCTAssertEqual(pushover, ["\"pushover\" has no \"userKeyFile\""])
    }

    func testTwoMistakesComeBackAsTwo() throws {
        let found = try problems { object in
            object["version"] = 3
            changeRepository(&object) { $0["host"] = nil }
        }
        XCTAssertEqual(found.count, 2)
    }

    func testAServicesAddressHasToBeHttps() throws {
        var services = try home.settingsWithServices()
        try home.writeSettings(services)
        guard case .ok = SettingsReader.read(locations: home.locations) else { return XCTFail("https has to pass") }

        var grafana = services["grafana"] as! [String: Any]
        grafana["url"] = "http://grafana.example.com"
        services["grafana"] = grafana
        var healthchecks = services["healthchecks"] as! [String: Any]
        healthchecks["url"] = "http://healthchecks.example.com"
        services["healthchecks"] = healthchecks
        try home.writeSettings(services)
        guard case .wrong(let problems) = SettingsReader.read(locations: home.locations) else { return XCTFail("http was taken") }
        XCTAssertEqual(problems, ["\"url\" in \"healthchecks\" isn't an https address without a query or fragment", "\"url\" in \"grafana\" isn't an https address without a query or fragment"])
    }

    func testAPauseChoiceIsFromOneDayToAYear() throws {
        XCTAssertEqual(try problems { $0["pauseChoicesDays"] = [1, 366] },
                       ["\"pauseChoicesDays\" isn't a list of whole days, each from 1 to 365"])
        XCTAssertEqual(try problems { $0["pauseChoicesDays"] = [0] },
                       ["\"pauseChoicesDays\" isn't a list of whole days, each from 1 to 365"])
        var object = home.settingsObject()
        object["pauseChoicesDays"] = [2, 365]
        try home.writeSettings(object)
        XCTAssertEqual(try home.settings().pauseChoicesDays, [2, 365])
    }

    func testAServiceThatCouldNotWork() throws {
        func found(_ change: (inout [String: Any]) -> Void) throws -> [String] {
            var services = try home.settingsWithServices()
            change(&services)
            try home.writeSettings(services)
            guard case .wrong(let problems) = SettingsReader.read(locations: home.locations) else { return [] }
            return problems
        }
        func set(_ services: inout [String: Any], _ service: String, _ key: String, _ value: Any) {
            var part = services[service] as! [String: Any]
            part[key] = value
            services[service] = part
        }
        // A silence without a matcher would silence nothing, or everything.
        XCTAssertEqual(try found { set(&$0, "grafana", "matchers", [[String: Any]]()) },
                       ["\"matchers\" in \"grafana\" is empty: a silence has to say which alerts it silences"])
        XCTAssertEqual(try found { set(&$0, "healthchecks", "checks", ["nightly-prune", ""]) },
                       ["\"checks\" in \"healthchecks\" isn't a list of names"])
        // An address is a base: the app puts its own paths behind it.
        XCTAssertEqual(try found { set(&$0, "grafana", "url", "https://grafana.example.com/?orgId=1") },
                       ["\"url\" in \"grafana\" isn't an https address without a query or fragment"])
        XCTAssertEqual(try found { set(&$0, "grafana", "url", "https://grafana.example.com/#alerts") },
                       ["\"url\" in \"grafana\" isn't an https address without a query or fragment"])
        // No check named: the menu would say "checks passed" for none.
        XCTAssertEqual(try found { set(&$0, "healthchecks", "checks", [String]()) },
                       ["\"checks\" in \"healthchecks\" isn't a list of names"])
    }

    // MARK: - the folders that count as Apple's own

    func testTheFoldersThatCountAsApplesOwn() throws {
        var object = home.settingsObject()
        // Left out: none.
        XCTAssertEqual(try home.settings().applesOwnFolders, [])
        // "~" is resolved, a slash at the end goes, and a folder needn't exist: macOS makes and removes such folders.
        object["applesOwnFolders"] = ["~/Library/Metadata/CoreSpotlight", "~/Library/No Such Folder/"]
        try home.writeSettings(object)
        XCTAssertEqual(try home.settings().applesOwnFolders,
                       [home.root.path + "/Library/Metadata/CoreSpotlight", home.root.path + "/Library/No Such Folder"])
        object["applesOwnFolders"] = [String]()
        try home.writeSettings(object)
        XCTAssertEqual(try home.settings().applesOwnFolders, [])
    }

    func testAFolderThatCannotCountAsApplesOwnIsAMistake() throws {
        let wrong = ["~/Library", "~/Library/", "~/Documents/x", "/private/tmp/x", "~/Library/a*", "~/Library/a?", "~/Library/[a]",
                     "~/Library/a/../../x", "~/Library/./a", "~/Library//a"]
        for entry in wrong {
            XCTAssertEqual(try problems { $0["applesOwnFolders"] = [entry] },
                           ["\"applesOwnFolders\" has an entry that isn't a folder below ~/Library: \(entry)"], entry)
        }
        XCTAssertEqual(try problems { $0["applesOwnFolders"] = ["~/Library/a", "~/b", "~/Library/c*"] }.count, 2)
        XCTAssertEqual(try problems { $0["applesOwnFolders"] = "~/Library/a" }, ["\"applesOwnFolders\" isn't a list of folders"])
        XCTAssertEqual(try problems { $0["applesOwnFolders"] = ["~/Library/a", 3] }, ["\"applesOwnFolders\" isn't a list of folders"])
    }
}
