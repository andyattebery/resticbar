import XCTest
@testable import ResticBarCore

/// A search by name, from the lines of the helper's `search`.
final class BackupSearchTests: XCTestCase {
    private let one = "aaaaaaaa11", two = "bbbbbbbb22", three = "cccccccc33"
    private let home = "/data/alex"

    /// Newest first, as the sidebar has them.
    private func search(_ text: String = "plan", _ scope: BackupSearch.Scope = .all, origin: String? = nil, section: String = "set:home", backups: [String]? = nil) -> BackupSearch {
        BackupSearch(text: text, scope: scope, origin: origin ?? three, section: section, root: home, home: home, backups: backups ?? [three, two, one])
    }

    private func hit(_ path: String, in backup: String, _ kind: ItemKind = .file, size: Int = 4, modified: String = "2026-12-24T15:02:00Z") -> HelperLine {
        var line = WindowTest.item(home + path, kind, size: size, modified: modified)
        line.type = .hit
        line.backup = backup
        return line
    }

    private func searched(_ backup: String, more: Bool = false, incomplete: Bool = false) -> HelperLine {
        var line = HelperLine(.searched)
        line.backup = backup
        line.more = more
        line.incomplete = incomplete
        return line
    }

    private func gone(_ backup: String) -> HelperLine {
        var line = HelperLine(.gone)
        line.backup = backup
        return line
    }

    private func take(_ search: inout BackupSearch, _ lines: [HelperLine], disk: DiskLook = FakeDisk()) {
        for line in lines { search.take(line, disk: disk) }
    }

    // MARK: - what is found

    /// The lines of several backups come mixed. Each backup has its own results, and those that have any are named, newest first.
    func testEachBackupHasItsOwnResults() throws {
        var found = search()
        XCTAssertEqual(found.withResults, [])
        take(&found, [hit("/notes/plan.md", in: one), hit("/plan b", in: three), hit("/notes/plan.md", in: three), searched(two)])
        XCTAssertEqual(found.withResults, [three, one])
        XCTAssertEqual(Set(found.rows(in: three).map { $0.name }), ["plan b", "plan.md"])
        XCTAssertEqual(found.rows(in: one).map { $0.path }, [home + "/notes/plan.md"])
        XCTAssertEqual(found.rows(in: two), [])
        XCTAssertEqual(found.rows(in: nil), [])
        XCTAssertEqual([three, two, one].map { found.count(in: $0) }, [2, 0, 1])
        let row = try XCTUnwrap(found.rows(in: one).first)
        XCTAssertEqual([row.name, row.folder, row.sizeText], ["plan.md", "~/notes", "4 bytes"])
        XCTAssertEqual(row.modified, FileTime("2026-12-24T15:02:00Z"))
        XCTAssertEqual(row.onThisMac, .missing)
        // Directly in the home folder.
        XCTAssertEqual(found.rows(in: three).first { $0.name == "plan b" }?.folder, "~")
    }

    /// Another size, or another date to the nanosecond, is another version, and each backup has its own. A folder's date changes with
    /// every file that is put into it: each backup says its own.
    func testEachBackupHasItsOwnVersion() {
        var found = search()
        take(&found, [hit("/plan.md", in: three), hit("/plan.md", in: two, size: 5), hit("/plan.md", in: one, modified: "2026-12-24T15:02:00.000000001Z")])
        XCTAssertEqual([three, two, one].map { found.rows(in: $0).map { $0.size } }, [[4], [5], [4]])
        XCTAssertEqual([three, one].map { found.rows(in: $0).first?.modified }, [FileTime("2026-12-24T15:02:00Z"), FileTime("2026-12-24T15:02:00.000000001Z")])
        var folder = search()
        take(&folder, [hit("/plans", in: two, .folder, modified: "2026-12-20T08:00:00Z"), hit("/plans", in: three, .folder, modified: "2026-12-22T08:00:00Z")])
        XCTAssertEqual([three, two].map { folder.rows(in: $0).map { $0.modified } }, [[FileTime("2026-12-22T08:00:00Z")], [FileTime("2026-12-20T08:00:00Z")]])
        XCTAssertEqual(folder.rows(in: two).first?.sizeText, "--")
        // What was a folder in one backup and is a file in another.
        take(&folder, [hit("/plans", in: one, .file, size: 0, modified: "2026-12-20T08:00:00Z")])
        XCTAssertEqual([two, one].map { folder.rows(in: $0).map { $0.kind } }, [[.folder], [.file]])
    }

    /// The Mac is looked at once for a version, however many backups have it.
    func testWhatSeveralBackupsHaveAlikeIsLookedUpOnTheMacOnce() {
        final class Counting: DiskLook {
            var asked: [String] = []
            func look(_ path: String) -> DiskAnswer {
                asked.append(path)
                return .missing
            }
        }
        let disk = Counting()
        var found = search()
        take(&found, [hit("/plan.md", in: three), hit("/plan.md", in: two), hit("/plan.md", in: one), hit("/plan.txt", in: one)], disk: disk)
        XCTAssertEqual(disk.asked, [home + "/plan.md", home + "/plan.txt"])
        XCTAssertEqual([three, two, one].map { found.count(in: $0) }, [1, 1, 2])
    }

    /// restic finds the home folder itself, and what is above it, by their names: nobody could go on from those.
    func testNothingAtOrAboveTheSetsTopIsAResult() {
        var found = search("a")
        for path in ["/data", "/data/alex"] {
            var line = hit("", in: three, .folder)
            line.path = path
            take(&found, [line])
        }
        XCTAssertEqual(found.withResults, [])
        take(&found, [hit("/a", in: three)])
        XCTAssertEqual(found.count(in: three), 1)
    }

    // MARK: - how far it is

    func testHowFarItIsWhileItRunsAndAtItsEnd() {
        var found = search()
        XCTAssertTrue(found.isRunning)
        XCTAssertEqual(found.progressText, "0 of 3 backups")
        XCTAssertEqual(found.share, 0)
        XCTAssertEqual(found.rest, [three, two, one])
        take(&found, [searched(two), searched(three)])
        XCTAssertEqual(found.progressText, "2 of 3 backups")
        XCTAssertEqual(found.share ?? 0, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(found.rest, [one])
        XCTAssertNil(found.emptyText)
        take(&found, [searched(one)])
        found.ended(.done)
        XCTAssertFalse(found.isRunning)
        XCTAssertNil(found.progressText)
        XCTAssertNil(found.share)
        XCTAssertEqual(found.rest, [])
        XCTAssertEqual(found.emptyText, "No results for “plan”")
        var single = search(backups: [one])
        XCTAssertEqual(single.progressText, "0 of 1 backup")
        take(&single, [hit("/plan", in: one)])
        single.ended(.done)
        XCTAssertNil(single.emptyText)
    }

    /// One backup has no share: there is nothing to count.
    func testASearchOfOneBackup() {
        var found = search("plan", .thisBackup, origin: two)
        XCTAssertEqual(found.backups, [two])
        XCTAssertNil(found.progressText)
        XCTAssertNil(found.share)
        found.ended(.stopped)
        XCTAssertEqual(found.progressText, "Stopped")
        XCTAssertEqual(found.rest, [two])
    }

    /// A backup that was half read is read again, and counts once.
    func testAfterAStopTheRestIsLeftAndAHalfReadBackupCountsOnce() {
        var found = search()
        take(&found, [searched(three), hit("/plan.md", in: two), hit("/plan.txt", in: two)])
        found.ended(.stopped)
        XCTAssertEqual(found.state, .stopped)
        XCTAssertEqual(found.progressText, "Stopped at 1 of 3 backups")
        XCTAssertNil(found.share)
        XCTAssertEqual(found.count(in: two), 2)
        XCTAssertEqual(found.goOn(), [two, one])
        XCTAssertTrue(found.isRunning)
        XCTAssertEqual(found.progressText, "1 of 3 backups")
        take(&found, [hit("/plan.md", in: two), hit("/plan.txt", in: two), searched(two), hit("/plan.md", in: one), searched(one)])
        found.ended(.done)
        XCTAssertEqual([two, one].map { found.rows(in: $0).map { $0.name } }, [["plan.md", "plan.txt"], ["plan.md"]])
        // Nothing is left: it doesn't run again.
        XCTAssertEqual(found.goOn(), [])
        XCTAssertFalse(found.isRunning)
    }

    /// restic can say what it found in a backup and only then that the backup is gone, when a cleanup removes it under the search.
    /// Its results go with it, as after a new list of the backups, and it isn't asked for again.
    func testABackupThatIsGoneTakesItsResultsWithIt() {
        var found = search()
        take(&found, [hit("/plan.md", in: three), hit("/plan.md", in: two), hit("/plan.txt", in: three), searched(two), gone(three)])
        XCTAssertEqual(found.withResults, [two])
        XCTAssertEqual(found.rows(in: three), [])
        XCTAssertEqual(found.shown, two)
        XCTAssertEqual(found.progressText, "1 of 2 backups")
        XCTAssertEqual(found.share ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(found.rest, [one])
        // What it had alike with another one is there for that one still. A late line about the one that is gone counts for nothing.
        take(&found, [hit("/plan.txt", in: one), hit("/plan.md", in: three), searched(one)])
        found.ended(.done)
        XCTAssertEqual(found.withResults, [two, one])
        XCTAssertEqual(found.rows(in: one).map { $0.name }, ["plan.txt"])
        XCTAssertEqual(found.rows(in: three), [])
        // The window's list can name it still: it isn't read again for that.
        found.takeIn([three, two, one])
        XCTAssertEqual(found.backups, [two, one])
        XCTAssertEqual(found.rest, [])
        XCTAssertEqual(found.goOn(), [])
        // A search of that backup alone says so, and not that it has nothing of the name.
        var single = search("plan", .thisBackup, origin: two)
        take(&single, [hit("/plan.md", in: two), gone(two)])
        single.ended(.done)
        XCTAssertEqual(single.emptyText, "This backup is no longer available")
        XCTAssertEqual(single.rows(in: two), [])
    }

    /// Only a search that went to its end says that there is nothing.
    func testNoResultsAreSaidAtTheEndAlone() {
        for answer in [HelperAnswer.stopped, .failed("host is down"), .locked] {
            var found = search()
            XCTAssertNil(found.emptyText)
            found.ended(answer)
            XCTAssertNil(found.emptyText, "\(answer)")
        }
    }

    /// All backups of a set are gone: there is nothing of the name, and no single backup to speak of.
    func testTheWordsWhenNoBackupIsLeft() {
        for (scope, words) in [(BackupSearch.Scope.all, "No results for “plan”"), (.thisBackup, "This backup is no longer available")] {
            var found = search("plan", scope)
            found.ended(.done)
            found.keepOnly([])
            XCTAssertEqual(found.emptyText, words)
        }
    }

    func testABackupThatCouldNotBeRead() {
        var found = search()
        take(&found, [searched(three), hit("/plan.md", in: two)])
        found.ended(.failed("connect: host is down"))
        XCTAssertEqual(found.problem, HelperAnswer.Problem(title: "The repository couldn’t be read.", words: "connect: host is down", canTryAgain: true))
        XCTAssertEqual(found.progressText, "Stopped at 1 of 3 backups")
        XCTAssertNil(found.emptyText)
        XCTAssertEqual(found.goOn(), [two, one])
        XCTAssertNil(found.problem)
    }

    /// Stopped by the window: the helper's own end, which comes a moment later, changes nothing.
    func testAStopIsTheWindowsOwn() {
        var found = search()
        found.stop()
        XCTAssertEqual(found.state, .stopped)
        found.ended(.done)
        XCTAssertEqual(found.state, .stopped)
        found.ended(.failed("broken pipe"))
        XCTAssertNil(found.problem)
        var ended = search()
        ended.ended(.done)
        ended.stop()
        XCTAssertEqual(ended.state, .done)
    }

    /// No name has a "/", and the helper refuses such a text: there is nothing to search and nothing to find.
    func testATextWithASlashFindsNothing() {
        let found = search("notes/plan")
        XCTAssertFalse(found.isRunning)
        XCTAssertEqual(found.rest, [])
        XCTAssertEqual(found.emptyText, "No results for “notes/plan”")
        XCTAssertNil(BackupCall(arguments: HelperAnswer.search(text: "notes/plan", backups: [one])))
    }

    // MARK: - what is missing

    func testTheLinesAboutWhatIsMissing() {
        var found = search()
        take(&found, [searched(three)])
        XCTAssertEqual(found.missingLines, [])
        take(&found, [searched(two, more: true)])
        XCTAssertEqual(found.missingLines, ["Showing the first 5,000 results of each backup."])
        take(&found, [searched(one, more: true, incomplete: true)])
        XCTAssertEqual(found.missingLines, ["Showing the first 5,000 results of each backup.", "Some folders couldn’t be searched. Results may be incomplete."])
        XCTAssertEqual(BackupReading.mostHits, 5000)
    }

    // MARK: - the list of the backups changes

    /// A new backup is taken in when it is searched again, and the total stays as it was until then. One that is gone takes its results
    /// with it.
    func testTheListChanges() {
        var found = search(backups: [two, one])
        take(&found, [hit("/plan.md", in: two), hit("/plan.md", in: one), hit("/old plan", in: one), searched(two), searched(one)])
        found.ended(.done)
        found.keepOnly([three, two])
        XCTAssertEqual(found.backups, [two])
        XCTAssertEqual(found.withResults, [two])
        XCTAssertEqual(found.rest, [])
        // One that was read and is gone doesn't count any more.
        var stopped = search()
        take(&stopped, [searched(three), searched(two)])
        stopped.stop()
        stopped.keepOnly([three, one])
        XCTAssertEqual(stopped.progressText, "Stopped at 1 of 2 backups")
        found.takeIn([three, two])
        XCTAssertEqual(found.backups, [three, two])
        XCTAssertEqual(found.rest, [three])
        XCTAssertEqual(found.goOn(), [three])
        // The newer one stands before the older one.
        take(&found, [hit("/plan.md", in: three), searched(three)])
        found.ended(.done)
        XCTAssertEqual(found.withResults, [three, two])
        // One that is gone by then isn't picked any more either.
        found.picked = two
        found.takeIn([three])
        XCTAssertEqual(found.shown, three)
        XCTAssertEqual(found.rows(in: two), [])
        // A search of one backup stays with that one.
        var single = search("plan", .thisBackup, origin: two)
        single.takeIn([three, two])
        XCTAssertEqual(single.backups, [two])
    }

    // MARK: - the same search

    /// By text, choice and section, and for one backup by the backup too: the results of one are never shown as another's.
    func testTheSameSearch() {
        let all = search()
        XCTAssertTrue(all.isSame(as: search(origin: two, backups: [three])))
        XCTAssertFalse(all.isSame(as: search("Plan")))
        XCTAssertFalse(all.isSame(as: search("plan", .thisBackup)))
        XCTAssertFalse(all.isSame(as: search(section: "set:containers")))
        let single = search("plan", .thisBackup, origin: two)
        XCTAssertTrue(single.isSame(as: search("plan", .thisBackup, origin: two)))
        XCTAssertFalse(single.isSame(as: search("plan", .thisBackup, origin: three)))
        // é in one letter and in two are the same letter to a person, and restic is asked for both.
        XCTAssertTrue(search("caf\u{e9}").isSame(as: search("cafe\u{301}")))
    }

    // MARK: - which backup's results show

    /// The one that the owner picked, and until then the newest that has any. Nothing shows while none has.
    func testWhichBackupsResultsShow() {
        var found = search()
        XCTAssertNil(found.shown)
        take(&found, [searched(three), hit("/plan.md", in: one)])
        XCTAssertEqual(found.shown, one)
        take(&found, [hit("/plan.md", in: two)])
        XCTAssertEqual(found.shown, two)
        found.picked = one
        XCTAssertEqual(found.shown, one)
        take(&found, [hit("/plan.txt", in: two)])
        XCTAssertEqual(found.shown, one)
        // The picked one is gone: the newest again, and so it stays.
        found.keepOnly([three, two])
        XCTAssertEqual(found.shown, two)
        // A search of one backup is about that one, with results or without.
        XCTAssertEqual(search("plan", .thisBackup, origin: two).shown, two)
    }
}
