import XCTest
@testable import ResticBarCore

/// What the settings window shows and may change, against stand-ins.
final class SettingsEditorTests: XCTestCase {
    private var home: TestHome!
    private var editor: SettingsEditor!

    override func setUpWithError() throws {
        home = try TestHome()
        editor = SettingsEditor(locations: home.locations)
        for folder in ["photos", "music", "data/sub"] {
            try FileManager.default.createDirectory(at: home.root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("# by hand\n\(home.root.path)/data/old\n".utf8).write(to: home.root.appendingPathComponent("excludes"))
        try home.writeSettings(try object())
    }

    override func tearDown() {
        home.remove()
    }

    /// Two sets and the three services. The sets share a list, and "photos" has one of its own besides.
    private func object() throws -> [String: Any] {
        var object = try home.settingsWithServices()
        var sets = object["sets"] as! [[String: Any]]
        try Data().write(to: home.root.appendingPathComponent("own"))
        sets.append(["name": "photos", "title": "Photos", "paths": ["~/photos"], "excludeFiles": ["~/excludes", "~/own"], "skipCloudOnlyFiles": false,
                     "schedule": [["hour": 12, "minute": 30]]])
        object["sets"] = sets
        return object
    }

    private func values(file: StaticString = #filePath, line: UInt = #line) throws -> SettingsValues {
        guard case .right(let values) = editor.state() else {
            XCTFail("the settings are wrong", file: file, line: line)
            throw TestFailure(what: "wrong settings")
        }
        return values
    }

    private func save(_ change: SettingsChange, file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        switch editor.next(change) {
        case .failure(let refused):
            XCTFail("refused: \(refused.problems)", file: file, line: line)
            return []
        case .success(let next):
            if let list = next.list { XCTAssertTrue(LeftOut.write(list.text, to: list.file, stateFolder: home.locations.stateFolder)) }
            return try XCTUnwrap(editor.save(next), file: file, line: line)
        }
    }

    private func install(_ object: [String: Any]? = nil) throws {
        XCTAssertEqual(Installing.writeSettings(json: try home.json(try object ?? self.object()), locations: home.locations) { _ in }, 0)
    }


    // MARK: - what it shows

    func testAClosedWindowKeepsItsPanesOrWhatIsWrong() throws {
        let before = SettingsState.right(try values())
        _ = try save(.title(set: "home", title: "Another"))
        let after = SettingsState.right(try values())
        let wrong = SettingsState.wrong(["a"])
        XCTAssertNotEqual(before, after)
        for (new, shown) in [(after, before), (.wrong(["b"]), wrong)] {
            XCTAssertTrue(new.replaces(shown, isOpen: false))
            XCTAssertTrue(new.replaces(shown, isOpen: true))
        }
        for (new, shown) in [(after, wrong), (wrong, before), (after, nil), (wrong, nil)] as [(SettingsState, SettingsState?)] {
            XCTAssertFalse(new.replaces(shown, isOpen: false), "\(new) for \(String(describing: shown))")
            XCTAssertTrue(new.replaces(shown, isOpen: true))
        }
    }

    func testWhatItShows() throws {
        let values = try values()
        XCTAssertEqual(values.settings, try home.settings())
        XCTAssertEqual(values.lists.map { URL(fileURLWithPath: $0.file).lastPathComponent }, ["excludes", "own"])
        XCTAssertEqual(values.lists[0].sets, ["home", "photos"])
        XCTAssertEqual(values.lists[0].entries, [home.root.path + "/data/old"])
        XCTAssertEqual(values.lists(of: "photos").count, 2)
        XCTAssertEqual(values.keysChangedHere, [])
        home.preferences.values["version"] = 1
        XCTAssertEqual(editor.state(), .wrong(["\"version\" is 1, and this app reads version 2"]))
        home.preferences.values = [:]
        XCTAssertEqual(editor.state(), .wrong(["no settings found: run the installer"]))
    }

    // MARK: - each change

    func testEachChangeSavesItsOwnKeyAndNothingElse() throws {
        let folder = home.root.path
        let changes: [(SettingsChange, [String], (Settings) -> Bool)] = [
            (.openAtLogin(false), ["openAtLogin"], { !$0.openAtLogin }),
            (.pauseChoices([7, 2, 2]), ["pauseChoicesDays"], { $0.pauseChoicesDays == [2, 7] }),
            (.lockWait(minutes: 60), ["repository"], { $0.repository == Settings.Repository(host: "example-mac", lockWaitMinutes: 60) }),
            (.title(set: "photos", title: " Pictures "), ["sets"], { $0.sets.map { $0.title } == ["Home", "Pictures"] }),
            (.skipCloudOnlyFiles(set: "photos", skip: true), ["sets"], { $0.sets[1].skipCloudOnlyFiles }),
            (.schedule(set: "home", entries: ScheduleChoice.everyHours(12, hour: 1, minute: 5).entries!), ["sets"], { $0.sets[0].schedule.map { $0.hour } == [1, 13] }),
            (.folders(set: "photos", folders: ["~/photos", folder + "/music"]), ["sets"], { $0.sets[1].paths == [folder + "/photos", folder + "/music"] }),
            (.healthchecks(url: "https://other.example.com", checks: ["a", " b ", "", "a"]), ["healthchecks"], { $0.healthchecks?.checks == ["a", "b"] }),
            (.grafana(url: "https://other.example.com/x", marginMinutes: 60), ["grafana"], { $0.grafana?.silenceMarginMinutes == 60 && $0.grafana?.matchers.count == 1 }),
            (.service(.pushover, on: false), ["pushover"], { !$0.pushover }),
            (.remove(set: "home"), ["sets"], { $0.sets.map { $0.name } == ["photos"] }),
        ]
        for (change, keys, holds) in changes {
            try home.writeSettings(try object())
            let before = home.preferences.values
            XCTAssertEqual(editor.problems(with: change), [])
            XCTAssertEqual(try save(change), keys, "\(change)")
            XCTAssertTrue(holds(try home.settings()), "\(change)")
            // As it goes over to the helper.
            XCTAssertEqual(try JSONDecoder().decode(SettingsChange.self, from: JSONEncoder().encode(change)), change)
            for (key, value) in before where !keys.contains(key) { XCTAssertFalse(SettingsEditor.differ(value, home.preferences.values[key] as Any), key) }
            // A second time there is nothing to save. A removed set isn't there any more.
            if case .remove = change { continue }
            let writes = home.preferences.writes
            XCTAssertEqual(try save(change), [], "\(change)")
            XCTAssertEqual(home.preferences.writes, writes)
        }
        // A folder in the home folder keeps its "~", so the settings hold no name of a Mac's user.
        try home.writeSettings(try object())
        _ = try save(.folders(set: "photos", folders: [folder + "/music"]))
        XCTAssertEqual((home.preferences.values["sets"] as? [[String: Any]])?[1]["paths"] as? [String], ["~/music"])
    }

    func testChangesThatAreRefused() throws {
        let cases: [(SettingsChange, String)] = [
            (.pauseChoices([0]), "\"pauseChoicesDays\" must be a list of whole numbers from 1 to 365"),
            (.lockWait(minutes: -1), "\"lockWaitMinutes\" is below 0"),
            (.title(set: "home", title: "  "), "Enter a name."),
            (.title(set: "gone", title: "x"), "This backup no longer exists."),
            (.schedule(set: "home", entries: []), "Choose a schedule."),
            (.schedule(set: "home", entries: [Settings.ScheduleEntry(minute: 60)]), "\"minute\" in a schedule entry of the set \"home\" is 60, outside 0 to 59"),
            (.folders(set: "home", folders: []), "Add a folder."),
            (.folders(set: "home", folders: ["~/nowhere"]), "The folder “~/nowhere” can’t be found."),
            (.folders(set: "home", folders: ["~/excludes"]), "The folder “~/excludes” can’t be found."),
            (.folders(set: "home", folders: ["~/photos"]), "Photos already backs up these folders."),
            (.add(title: "Music", folders: ["~/data"], entries: ScheduleChoice.hourly(minute: 0).entries!), "Home already backs up these folders."),
            (.add(title: " ", folders: ["~/music"], entries: ScheduleChoice.hourly(minute: 0).entries!), "Enter a name."),
            (.remove(set: "gone"), "This backup no longer exists."),
            (.excluded(set: "home", list: "/no/such/list", removing: [], adding: []), "This list no longer exists."),
            (.excluded(set: "home", list: home.root.path + "/excludes", removing: [], adding: ["photos"]), "This excludes everything in Photos."),
            (.healthchecks(url: "http://a.example.com", checks: ["a"]), "Enter an address that starts with https:// and has no ? or #."),
            (.healthchecks(url: "https://a.example.com", checks: [" "]), "Name at least one check, as Healthchecks shows it."),
            (.grafana(url: "https://a.example.com?x=1", marginMinutes: 0), "Enter an address that starts with https:// and has no ? or #."),
            (.grafana(url: "https://a.example.com", marginMinutes: -1), "The time after a pause can't be below 0."),
        ]
        let before = home.preferences.writes
        for (change, problem) in cases { XCTAssertEqual(editor.problems(with: change), [problem], "\(change)") }
        XCTAssertEqual(home.preferences.writes, before)
        try home.writeSettings(home.settingsObject())
        XCTAssertEqual(editor.problems(with: .remove(set: "home")), ["At least one backup is required."])
        XCTAssertEqual(editor.problems(with: .grafana(url: "https://a.example.com", marginMinutes: 0)), ["An installer has to name the alerts that a pause silences first."])
        XCTAssertEqual(editor.problems(with: .service(.healthchecks, on: true)), ["It isn’t set up yet."])
        home.preferences.values["version"] = 1
        XCTAssertEqual(editor.problems(with: .openAtLogin(true)), ["Settings error. Run the installer again."])
    }

    /// A folder that was deleted since is no reason to refuse anything else, and it can be put right here.
    func testWithAFolderThatIsGoneEverythingElseCanBeChanged() throws {
        try FileManager.default.removeItem(at: home.root.appendingPathComponent("photos"))
        XCTAssertEqual(try save(.openAtLogin(false)), ["openAtLogin"])
        XCTAssertEqual(try save(.title(set: "photos", title: "Pictures")), ["sets"])
        XCTAssertEqual(try save(.schedule(set: "home", entries: ScheduleChoice.hourly(minute: 9).entries!)), ["sets"])
        // Kept beside a new one, or replaced.
        XCTAssertEqual(try save(.folders(set: "photos", folders: ["~/photos", "~/music"])), ["sets"])
        XCTAssertEqual(try save(.folders(set: "photos", folders: ["~/music"])), ["sets"])
        XCTAssertEqual(try home.settings().sets[1].paths, [home.root.path + "/music"])
    }

    /// Its job can be loaded anew, and that is the same change once more.
    func testASetWithoutASchedule() throws {
        var object = try object()
        var sets = object["sets"] as! [[String: Any]]
        sets[1]["schedule"] = [[String: Any]]()
        object["sets"] = sets
        try home.writeSettings(object)
        XCTAssertEqual(try save(.schedule(set: "photos", entries: [])), [])
        XCTAssertEqual(try save(.schedule(set: "photos", entries: ScheduleChoice.hourly(minute: 9).entries!)), ["sets"])
        XCTAssertEqual(editor.problems(with: .schedule(set: "photos", entries: [])), ["Choose a schedule."])
    }

    /// What is in it would come into the next backup, and nobody would see it.
    func testAListThatCanNotBeReadIsNotWrittenOver() throws {
        let list = home.root.appendingPathComponent("excludes")
        try Data([0x2F, 0x61, 0xFF, 0x0A]).write(to: list)
        let change = SettingsChange.excluded(set: "home", list: list.path, removing: [], adding: ["*.tmp"])
        XCTAssertEqual(editor.problems(with: change), ["The list “~/excludes” can’t be read."])
        try Data("/a\n".utf8).write(to: list)
        XCTAssertEqual(editor.problems(with: change), [])
        chmod(list.path, 0)
        XCTAssertEqual(editor.problems(with: change), ["The list “~/excludes” can’t be read."])
        chmod(list.path, 0o600)
    }

    /// Its silence is in the Grafana of now, and only the settings of now can end it.
    func testGrafanaStaysWhileASilenceIsOpen() throws {
        try home.store.makeFolder()
        try Data("{}".utf8).write(to: home.store.pauseFile)
        let refused = ["A pause's silence is still being looked after. Grafana can be changed when it is over."]
        XCTAssertEqual(editor.problems(with: .grafana(url: "https://a.example.com", marginMinutes: 1)), refused)
        XCTAssertEqual(editor.problems(with: .service(.grafana, on: false)), refused)
        XCTAssertEqual(editor.problems(with: .service(.pushover, on: false)), [])
    }

    /// restic stores a link as a link, and nothing of what it leads to.
    func testAChosenLinkBecomesTheFolderItLeadsTo() throws {
        try FileManager.default.createSymbolicLink(at: home.root.appendingPathComponent("link"), withDestinationURL: home.root.appendingPathComponent("music"))
        _ = try save(.folders(set: "photos", folders: ["~/link"]))
        XCTAssertEqual(try home.settings().sets[1].paths, [home.root.path + "/music"])
    }

    /// The other way to an empty backup: moved into what its own list leaves out.
    func testAFolderThatTheSetsOwnListLeavesOut() throws {
        try Data("\(home.root.path)/mus*\n".utf8).write(to: home.root.appendingPathComponent("own"))
        XCTAssertEqual(editor.problems(with: .folders(set: "photos", folders: ["~/music"])), ["“~/mus*” excludes everything in Photos."])
        // Home doesn't use that list.
        XCTAssertEqual(editor.problems(with: .folders(set: "home", folders: ["~/music"])), [])
    }

    // MARK: - what is excluded

    /// Containers had only the list that both use. Its first own entry makes a list of its own.
    func testASetGetsAListOfItsOwn() throws {
        var object = try object()
        var sets = object["sets"] as! [[String: Any]]
        sets[1]["excludeFiles"] = ["~/excludes"]
        object["sets"] = sets
        try install(object)
        let own = home.locations.listFile(forSet: "photos")
        // One that an earlier time left behind, and looking at the change doesn't touch it.
        try FileManager.default.createDirectory(at: home.locations.supportFolder, withIntermediateDirectories: true)
        try Data("/old\n".utf8).write(to: own)
        let change = SettingsChange.excluded(set: "photos", list: own.path, removing: [], adding: [home.root.path + "/photos/raw"])
        XCTAssertEqual(editor.problems(with: change), [])
        XCTAssertEqual(try String(contentsOf: own, encoding: .utf8), "/old\n")
        XCTAssertEqual(try save(change), ["sets"])
        XCTAssertEqual(try String(contentsOf: own, encoding: .utf8), home.root.path + "/photos/raw\n")
        XCTAssertEqual(try home.settings().sets.map { $0.excludeFiles.count }, [1, 2])
        // A second one goes into the same list.
        XCTAssertEqual(try save(.excluded(set: "photos", list: own.path, removing: [], adding: ["*.tmp"])), [])
        XCTAssertEqual(try values().lists(of: "photos").last?.entries.count, 2)
        // Not another set's, and nothing that would empty this one.
        XCTAssertEqual(editor.problems(with: .excluded(set: "home", list: own.path, removing: [], adding: [])), ["This list no longer exists."])
        try home.writeSettings(object)
        XCTAssertEqual(editor.problems(with: .excluded(set: "photos", list: own.path, removing: [], adding: ["photos"])), ["This excludes everything in Photos."])
    }

    // MARK: - a new set

    func testANewSet() throws {
        XCTAssertEqual(try save(.add(title: "Müsic & more", folders: ["~/music"], entries: ScheduleChoice.daily(hour: 13, minute: 0).entries!)), ["sets"])
        let set = try XCTUnwrap(try home.settings().set(named: "music-more"))
        XCTAssertEqual(set.title, "Müsic & more")
        XCTAssertEqual(set.paths, [home.root.path + "/music"])
        XCTAssertTrue(set.skipCloudOnlyFiles)
        // What all others have excluded, and a list of its own.
        XCTAssertEqual(set.excludeFiles, [home.root.path + "/excludes", home.locations.supportFolder.path + "/excluded-music-more"])
        XCTAssertEqual(try values().lists(of: "music-more").map { $0.entries.count }, [1, 0])
        try Data("\(home.root.path)/data/s*\n".utf8).write(to: home.root.appendingPathComponent("excludes"))
        XCTAssertEqual(editor.problems(with: .add(title: "Sub", folders: ["~/data/sub"], entries: ScheduleChoice.hourly(minute: 0).entries!)), ["“~/data/s*” excludes everything in Sub."])
    }

    /// Nothing that an old set left behind is taken over, and no list is written over.
    func testItsNameIsOneThatWasNeverUsed() throws {
        let settings = try home.settings()
        func name(_ title: String) -> String { editor.freeName(for: title, now: settings) }
        XCTAssertEqual(name("Music"), "music")
        XCTAssertEqual(name("Home"), "home-2")
        XCTAssertEqual(name("写真"), "xie-zhen")
        XCTAssertEqual(name("⚡︎"), "backup")
        XCTAssertEqual(name(" -- A  b -- "), "a-b")
        try home.store.makeFolder()
        let locations = home.locations
        let taken: [URL] = [home.store.lastFile(set: "music"), home.store.setLockFile(set: "music-2"), locations.jobFile(forSet: "music-3"),
                            locations.listFile(forSet: "music-4"), locations.launchdLog(forSet: "music-5")]
        for (index, file) in taken.enumerated() {
            XCTAssertEqual(name("Music"), index == 0 ? "music" : "music-\(index + 1)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        XCTAssertEqual(name("Music"), "music-6")
        var alerts = AlertsState()
        alerts.sets["music-6"] = AlertsState.Failure(since: Date(), reported: .unreadable, result: madeUpResult(outcome: .failed))
        try home.store.write(alerts, to: home.store.alertsFile)
        XCTAssertEqual(name("Music"), "music-7")
        XCTAssertTrue(["home-2", "xie-zhen", "backup", "a-b", "music-7"].allSatisfy(Settings.isValidSetName))
    }

    /// Without it nothing would back its folder up any more.
    func testWhichSetsLeaveAFolderOut() throws {
        _ = try save(.folders(set: "photos", folders: ["~/data/sub"]))
        XCTAssertEqual(SettingsEditor.setsThatLeaveOut("photos", in: try values()), [])
        try Data("\(home.root.path)/data/s*\n".utf8).write(to: home.root.appendingPathComponent("excludes"))
        XCTAssertEqual(SettingsEditor.setsThatLeaveOut("photos", in: try values()), ["Home"])
        XCTAssertEqual(SettingsEditor.setsThatLeaveOut("home", in: try values()), [])
        // Another list leaves something else out.
        try Data("\(home.root.path)/data/x\n".utf8).write(to: home.root.appendingPathComponent("excludes"))
        XCTAssertEqual(SettingsEditor.setsThatLeaveOut("photos", in: try values()), [])
    }

    // MARK: - services

    /// Off and on again without typing anything.
    func testAServiceThatIsSwitchedOffKeepsItsValues() throws {
        let before = try home.settings()
        for service in Service.allCases {
            XCTAssertEqual(try save(.service(service, on: false)), [service.rawValue])
        }
        let off = try values()
        XCTAssertNil(off.settings.healthchecks)
        XCTAssertNil(off.settings.grafana)
        XCTAssertFalse(off.settings.pushover)
        XCTAssertEqual(off.kept, Settings.Services(healthchecks: before.healthchecks, grafana: before.grafana, pushover: true))
        for service in Service.allCases { XCTAssertEqual(try save(.service(service, on: true)), [service.rawValue]) }
        XCTAssertEqual(try home.settings(), before)
        XCTAssertEqual(try values().kept, Settings.Services())
        XCTAssertNil(home.preferences.values[SettingsEditor.Extra.switchedOff])
    }

    /// What is typed into a field of a service that is just switched off doesn't switch it on again.
    func testAServiceThatIsChangedWhileItIsOffStaysOff() throws {
        let before = try home.settings()
        _ = try save(.service(.grafana, on: false))
        _ = try save(.service(.healthchecks, on: false))
        XCTAssertEqual(try save(.grafana(url: "https://new.example.com")), [])
        XCTAssertEqual(try save(.grafana(marginMinutes: 30)), [])
        XCTAssertEqual(try save(.healthchecks(checks: ["b"])), [])
        XCTAssertEqual(editor.problems(with: .healthchecks(url: "http://x.example.com")).count, 1)
        let off = try values()
        XCTAssertNil(off.settings.grafana)
        XCTAssertNil(off.settings.healthchecks)
        XCTAssertEqual(off.kept.grafana?.url.absoluteString, "https://new.example.com")
        XCTAssertEqual(off.kept.grafana?.silenceMarginMinutes, 30)
        XCTAssertEqual(off.kept.healthchecks?.checks, ["b"])
        XCTAssertEqual(off.kept.healthchecks?.url, before.healthchecks?.url)
        _ = try save(.service(.grafana, on: true))
        XCTAssertEqual(try home.settings().grafana?.matchers, before.grafana?.matchers)
        XCTAssertEqual(try home.settings().grafana?.silenceMarginMinutes, 30)
    }

    /// Two quick changes: the second one doesn't bring back what the first one changed.
    func testAChangeLeavesTheServicesOtherValuesAlone() throws {
        let before = try home.settings()
        _ = try save(.healthchecks(url: "https://new.example.com"))
        _ = try save(.healthchecks(checks: ["b"]))
        _ = try save(.grafana(url: "https://new.example.com"))
        _ = try save(.grafana(marginMinutes: 30))
        let after = try home.settings()
        XCTAssertEqual(after.healthchecks, Settings.Healthchecks(url: URL(string: "https://new.example.com")!, checks: ["b"]))
        XCTAssertEqual(after.grafana?.url.absoluteString, "https://new.example.com")
        XCTAssertEqual(after.grafana?.silenceMarginMinutes, 30)
        XCTAssertEqual(after.grafana?.matchers, before.grafana?.matchers)
    }

    /// One that was never set up needs all of its values.
    func testASetUpNeedsEverything() throws {
        var object = try object()
        object["healthchecks"] = nil
        try install(object)
        XCTAssertFalse(editor.problems(with: .healthchecks(url: "https://a.example.com")).isEmpty)
        XCTAssertFalse(editor.problems(with: .healthchecks(checks: ["a"])).isEmpty)
        XCTAssertEqual(try save(.healthchecks(url: "https://a.example.com", checks: ["a"])), ["healthchecks"])
    }

    func testAChangeThatLeavesSomethingOutSurvivesTheWayToTheHelper() throws {
        for change in [SettingsChange.healthchecks(url: "https://a.example.com"), .healthchecks(checks: ["a"]), .grafana(marginMinutes: 0), .grafana(url: "https://a.example.com")] {
            XCTAssertEqual(try JSONDecoder().decode(SettingsChange.self, from: JSONEncoder().encode(change)), change)
        }
    }

    // MARK: - keys that were saved here

    func testTheKeysThatWereSavedHere() throws {
        try install()
        XCTAssertEqual(try values().keysChangedHere, [])
        home.preferences.values[SettingsEditor.Extra.keysChangedHere] = ["healthchecks-key", "one of a later version"]
        XCTAssertEqual(try values().keysChangedHere, [.healthchecksKey])
    }

    func testTheWaitInWords() {
        XCTAssertEqual([0, 1, 60, 90, 360].map(SettingsEditor.wait), ["no wait", "1 minute", "1 hour", "90 minutes", "6 hours"])
    }
}
