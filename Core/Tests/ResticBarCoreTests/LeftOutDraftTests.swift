import XCTest
@testable import ResticBarCore

final class LeftOutDraftTests: XCTestCase {
    private let home = "/data/alex"
    private let shared = "/lists/shared", own = "/lists/own"

    private func values(shared entries: [String] = ["/data/alex/a", "/data/alex/b/c", "*.tmp"], own ownEntries: [String] = ["/data/alex/x"]) -> SettingsValues {
        var settings = madeUpSettings()
        settings.sets = [
            Settings.BackupSet(name: "home", title: "Home", paths: [home], excludeFiles: [shared, own], skipCloudOnlyFiles: true, schedule: []),
            Settings.BackupSet(name: "containers", title: "Containers", paths: [home + "/Library/Containers"], excludeFiles: [shared], skipCloudOnlyFiles: true, schedule: []),
        ]
        return SettingsValues(settings: settings, lists: [.init(file: shared, sets: ["home", "containers"], entries: entries), .init(file: own, sets: ["home"], entries: ownEntries)],
                              keysChangedHere: [])
    }

    private func draft(_ set: String = "home", _ values: SettingsValues? = nil) -> LeftOutDraft { LeftOutDraft(set: set, values: values ?? self.values(), home: home, ownList: "/lists/excluded-" + set) }

    func testWhatItShows() {
        let draft = draft()
        XCTAssertEqual(draft.lists.map(draft.heading), ["All Backups", "Home"])
        XCTAssertEqual(draft.rows.map { $0.text }, ["~/a", "~/b/c", "*.tmp", "~/x"])
        XCTAssertEqual(draft.rows(in: draft.lists[1]).map { $0.text }, ["~/x"])
        XCTAssertEqual(draft.changes, [])
        XCTAssertEqual(draft.takenOff, [])
        XCTAssertEqual(self.draft("containers").rows.count, 3)
        XCTAssertEqual(self.draft("gone").rows, [])
    }

    /// Every set has a section of its own, also before anything is in it. What all have comes first.
    func testTheSections() {
        XCTAssertEqual(draft("containers").lists.map(draft("containers").heading), ["All Backups", "Containers"])
        XCTAssertEqual(draft("containers").lists.map { $0.entries.count }, [3, 0])
        var values = self.values()
        values.lists.reverse()
        XCTAssertEqual(draft("home", values).lists.map(draft("home", values).heading), ["All Backups", "Home"])
        // A third set that doesn't use the shared list.
        values.settings.sets.append(Settings.BackupSet(name: "music", title: "Music", paths: ["/m"], excludeFiles: [], skipCloudOnlyFiles: true, schedule: []))
        XCTAssertEqual(draft("home", values).lists.map(draft("home", values).heading), ["Home and Containers", "Home"])
        XCTAssertEqual(draft("music", values).lists.map(draft("music", values).heading), ["Music"])
        // The one for all comes first, wherever it is in the settings.
        values.lists.append(.init(file: "/lists/all", sets: ["home", "containers", "music"], entries: []))
        XCTAssertEqual(draft("home", values).lists.map(draft("home", values).heading), ["All Backups", "Home and Containers", "Home"])
        // One set alone.
        values.settings.sets = [values.settings.sets[0]]
        values.lists = [.init(file: own, sets: ["home"], entries: [])]
        XCTAssertEqual(draft("home", values).lists.map(draft("home", values).heading), ["Home"])
    }

    func testAnEntryGoesIntoItsList() {
        var draft = draft()
        let first = draft.add("~/new", to: draft.lists[1])
        XCTAssertEqual(draft.changes, [.excluded(set: "home", list: own, removing: [], adding: ["/data/alex/new"])])
        draft.remove([first])
        let second = draft.add("", to: draft.lists[0])
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(draft.rows(in: draft.lists[0]).map { $0.id }, [0, 1, 2, second])
        XCTAssertEqual(draft.problems, [second: "Enter a pattern."])
        draft.change(second, to: "~/new")
        XCTAssertEqual(draft.changes, [.excluded(set: "home", list: shared, removing: [], adding: ["/data/alex/new"])])
        // Containers has no list of its own yet, and gets one.
        var other = self.draft("containers")
        other.add("y", to: other.lists[1])
        XCTAssertEqual(other.changes, [.excluded(set: "containers", list: "/lists/excluded-containers", removing: [], adding: ["y"])])
    }

    func testAChosenFileOrFolder() {
        var draft = draft("containers")
        XCTAssertEqual(draft.add(chosen: home + "/Music", to: draft.lists.last!).problem, "“~/Music” isn’t in a folder of Containers.")
        XCTAssertEqual(draft.add(chosen: home + "/Library/Containers", to: draft.lists.last!).problem, "“~/Library/Containers” isn’t in a folder of Containers.")
        let added = draft.add(chosen: home + "/Library/Containers/a [1]", to: draft.lists.last!)
        XCTAssertNil(added.problem)
        XCTAssertEqual(draft.rows.first { $0.id == added.row }?.text, "~/Library/Containers/a \\[1]")
        XCTAssertEqual(draft.changes, [.excluded(set: "containers", list: "/lists/excluded-containers", removing: [], adding: ["/data/alex/Library/Containers/a \\[1]"])])
    }

    /// The panel can hand a name over with its accents stored another way than the disk has them.
    func testAChosenFileIsNamedAsTheDiskHasIt() throws {
        let real = try TestHome()
        defer { real.remove() }
        mkdir(real.root.path + "/caf\u{E9}", 0o755)
        var values = self.values()
        values.settings.sets[0].paths = [real.root.path]
        var draft = LeftOutDraft(set: "home", values: values, home: real.root.path, ownList: "")
        XCTAssertNil(draft.add(chosen: real.root.path + "/cafe\u{301}", to: draft.lists.last!).problem)
        guard case .excluded(_, _, _, let adding)? = draft.changes.first else { return XCTFail("nothing to save") }
        XCTAssertTrue(adding[0].isSame(real.root.path + "/caf\u{E9}"))
        // The right one beside the wrong one, and the wrong one's removal.
        values.lists[1].entries = ["/data/cafe\u{301}"]
        draft = LeftOutDraft(set: "home", values: values, home: home, ownList: "")
        draft.remove([3])
        draft.add("/data/caf\u{E9}", to: draft.lists.last!)
        guard case .excluded(_, _, let removing, let added)? = draft.changes.first else { return XCTFail("nothing to save") }
        XCTAssertEqual([removing.count, added.count], [1, 1])
    }

    /// From the window with the files that couldn't be read: the new entries are in the set's own list, and nothing else is touched.
    func testItCanStartWithNewEntries() {
        let adding = ["/data/alex/Caches/a \\[1]", "/data/alex/Caches/*.sqlite"]
        let draft = LeftOutDraft(set: "home", values: values(), home: home, ownList: "/lists/excluded-home", adding: adding)
        XCTAssertEqual(draft.rows(in: draft.lists[1]).map { $0.text }, ["~/x", "~/Caches/a \\[1]", "~/Caches/*.sqlite"])
        XCTAssertEqual(draft.rows.filter { draft.added.contains($0.id) }.map { $0.text }, ["~/Caches/a \\[1]", "~/Caches/*.sqlite"])
        XCTAssertEqual(draft.changes, [.excluded(set: "home", list: own, removing: [], adding: adding)])
        XCTAssertEqual(draft.problems, [:])
        XCTAssertEqual(draft.takenOff, [])
        // Containers has no list of its own yet, and gets one. Both share the other list.
        let other = LeftOutDraft(set: "containers", values: values(), home: home, ownList: "/lists/excluded-containers", adding: ["/data/alex/Library/Containers/y"])
        XCTAssertEqual(other.changes, [.excluded(set: "containers", list: "/lists/excluded-containers", removing: [], adding: ["/data/alex/Library/Containers/y"])])
        XCTAssertEqual(self.draft().added, [])
        // One that is in the list already changes nothing.
        XCTAssertEqual(LeftOutDraft(set: "home", values: values(), home: home, ownList: "", adding: ["/data/alex/x"]).changes, [])
    }

    func testEditingRemovingAndPuttingBack() {
        var draft = draft()
        draft.change(0, to: "~/A")
        draft.remove([3])
        XCTAssertEqual(draft.changes, [.excluded(set: "home", list: shared, removing: ["/data/alex/a"], adding: ["/data/alex/A"]), .excluded(set: "home", list: own, removing: ["/data/alex/x"], adding: [])])
        draft.change(0, to: "~/a")
        draft.add("~/x", to: draft.lists.last!)
        XCTAssertEqual(draft.changes, [])
        XCTAssertEqual(draft.takenOff, [])
        // The same twice is one.
        draft.add("n", to: draft.lists.last!)
        draft.add("n", to: draft.lists.last!)
        XCTAssertEqual(draft.changes, [.excluded(set: "home", list: own, removing: [], adding: ["n"])])
    }

    /// An entry of a list that others use has to do for all of them. One that was there before isn't looked at.
    func testMistakes() {
        // restic doesn't know "~". Such a line does nothing, and stays as it is until somebody edits it.
        let odd = self.draft("home", values(shared: ["~/a"]))
        XCTAssertEqual(odd.changes, [])
        var draft = draft("home", values(shared: ["/data/alex/$OLD", "b"]))
        XCTAssertEqual(draft.problems, [:])
        XCTAssertEqual(draft.changes, [])
        draft.change(1, to: "~/Library/Containers")
        XCTAssertEqual(draft.problems, [1: "This excludes everything in Containers."])
        draft.change(1, to: "[")
        XCTAssertEqual(draft.problems.count, 1)
        draft.remove([1])
        draft.add("~/Library/Containers", to: draft.lists.last!)
        XCTAssertEqual(draft.problems, [:])
    }

    /// What comes into the next backup, and not what another entry still leaves out.
    func testWhatWasTakenOff() {
        var draft = draft("home", values(shared: ["/data/alex/a", "/data/alex/a/b", "*.tmp", "/data/alex/c d/*.tmp"], own: ["/data/alex/a/b", "/data/alex/x\\*"]))
        draft.remove([1, 4])
        XCTAssertEqual(draft.takenOff, [])
        draft.remove([0])
        XCTAssertEqual(draft.takenOff, ["/data/alex/a", "/data/alex/a/b"])
        draft.remove([2, 5])
        XCTAssertEqual(draft.takenOff, ["/data/alex/a", "/data/alex/a/b", "*.tmp", "/data/alex/x\\*"])
        // A pattern means more than one place, so nothing is known to cover it.
        var pattern = self.draft("home", values(shared: ["/data/alex/x/*.log", "/data/alex/x/.log"]))
        pattern.remove([0])
        XCTAssertEqual(pattern.takenOff, ["/data/alex/x/*.log"])
        // Edited is taken off too.
        draft.change(3, to: "~/other")
        XCTAssertEqual(draft.takenOff.count, 5)
    }

    /// It can't be saved, so what it means doesn't count.
    func testARefusedEntryCoversNothing() {
        var draft = draft("containers", values(shared: ["/data/alex/a"]))
        draft.add("~/*", to: draft.lists.last!)
        XCTAssertEqual(draft.problems.count, 1)
        draft.remove([0])
        XCTAssertEqual(draft.takenOff, ["/data/alex/a"])
    }

    /// What only Containers excludes comes into Home's next backup.
    func testAnEntryOfOneBackupCoversNothingForTheOthers() {
        var draft = draft("containers", values(shared: ["/data/alex/a/b", "/data/alex/c"]))
        draft.add("~/a", to: draft.lists.last!)
        draft.add("~/c", to: draft.lists.last!)
        draft.remove([0, 1])
        XCTAssertEqual(draft.takenOff, ["/data/alex/a/b", "/data/alex/c"])
        // The other way round it does: every backup excludes it.
        var home = self.draft("home", values(shared: ["/data/alex/a"], own: ["/data/alex/a/b"]))
        home.remove([1])
        XCTAssertEqual(home.takenOff, [])
    }
}
