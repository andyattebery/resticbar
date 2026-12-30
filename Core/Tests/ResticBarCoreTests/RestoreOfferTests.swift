import XCTest
@testable import ResticBarCore

final class RestoreOfferTests: XCTestCase {
    private let time = at("2026-12-26T14:00:00Z")
    private let notes = "/data/alex/Projects/notes"

    private func offer(selection: [String] = [], shown: String? = nil, shownTitle: String = "notes", contents: [String] = [], setTitle: String? = "Home",
                       there: Set<String> = []) -> RestoreOffer? {
        RestoreOffer(backup: "0123abcd4567", time: time, setTitle: setTitle, selection: selection, shown: shown ?? notes, shownTitle: shownTitle,
                     contents: contents, home: WindowTest.home, zone: TimeZone(identifier: "UTC")!, exists: there.contains)
    }

    func testWhatIsRestoredAndItsTitle() throws {
        let folder = try XCTUnwrap(offer())
        XCTAssertEqual([folder.title, folder.name], ["Restore “notes”", "notes"])
        XCTAssertEqual(folder.request, RestoreRequest(backup: "0123abcd4567", items: [notes], place: "/data/alex/Restored/2026-12-26 14-00 Home", new: true))
        let one = try XCTUnwrap(offer(selection: [notes + "/plan.md"]))
        XCTAssertEqual([one.title, one.name], ["Restore “plan.md”", "plan.md"])
        XCTAssertEqual(one.request.items, [notes + "/plan.md"])
        let three = try XCTUnwrap(offer(selection: [notes + "/plan.md", notes + "/drafts", notes + "/a.txt"]))
        XCTAssertEqual([three.title, three.name], ["Restore 3 Items", "3 items"])
        XCTAssertEqual(three.request.items, [notes + "/a.txt", notes + "/drafts", notes + "/plan.md"])
        // The root is shown under the set's title.
        XCTAssertEqual(offer(shown: "/data/alex", shownTitle: "Home")?.title, "Restore “Home”")
        // No restore can name the whole disk's root: what is in it stands for it.
        let root = try XCTUnwrap(offer(shown: "/", shownTitle: "Backup", contents: ["/data", "/other"], setTitle: nil))
        XCTAssertEqual(root.request.items, ["/data", "/other"])
        XCTAssertEqual(root.title, "Restore “Backup”")
        XCTAssertNil(offer(shown: "/", contents: []))
    }

    func testTheRequestIsOneThatTheHelperTakes() throws {
        let made = try XCTUnwrap(offer(selection: [notes + "/plan.md", notes + "/drafts"]))
        XCTAssertEqual(try RestoreRequest.read(Data(HelperAnswer.input(made.request).utf8)), made.request)
    }

    func testTheNewFolder() {
        XCTAssertEqual(RestoreOffer.folderName(time: time, setTitle: "Home", zone: TimeZone(identifier: "UTC")!), "2026-12-26 14-00 Home")
        XCTAssertEqual(RestoreOffer.folderName(time: time, setTitle: "Home", zone: TimeZone(secondsFromGMT: -6 * 3600)!), "2026-12-26 08-00 Home")
        XCTAssertEqual(RestoreOffer.folderName(time: time, setTitle: "A/B: C", zone: TimeZone(identifier: "UTC")!), "2026-12-26 14-00 A-B- C")
        XCTAssertEqual(RestoreOffer.folderName(time: time, setTitle: nil, zone: TimeZone(identifier: "UTC")!), "2026-12-26 14-00 Backup")
        XCTAssertEqual(RestoreOffer.folderName(time: time, setTitle: "", zone: TimeZone(identifier: "UTC")!), "2026-12-26 14-00 Backup")
        let base = "/data/alex/Restored/2026-12-26 14-00 Home"
        XCTAssertEqual(offer()?.place, base)
        XCTAssertEqual(offer(there: [base])?.place, base + " 2")
        XCTAssertEqual(offer(there: [base, base + " 2", base + " 3"])?.place, base + " 4")
    }

    func testTheCheckFillsTheSheet() throws {
        var made = try XCTUnwrap(offer())
        XCTAssertEqual(made.check, .counting)
        XCTAssertNil(made.summary(calendar: WindowTest.calendar, locale: WindowTest.locale))
        XCTAssertFalse(made.canRestore(unfinished: false, running: false))
        var alone = HelperLine(.leftAlone, path: made.place + "/notes/socket", why: "cantBeRestored")
        alone.kind = .other
        made.take(alone)
        made.take(HelperLine(.different, path: "/x"))
        var counts = HelperLine(.counts)
        counts.files = 214
        counts.bytes = 38_000_000
        counts.missing = 214
        made.take(counts)
        XCTAssertEqual(made.check, .counted(files: 214, bytes: 38_000_000))
        made.ended(.done)
        XCTAssertEqual(made.check, .counted(files: 214, bytes: 38_000_000))
        XCTAssertEqual(made.summary(calendar: WindowTest.calendar, locale: WindowTest.locale),
                       "214 files, \(TimeText.size(38_000_000)), from the backup of \(TimeText.full(time, calendar: WindowTest.calendar, locale: WindowTest.locale))")
        XCTAssertEqual(made.leftAlone, [RestoreOffer.LeftAlone(path: made.place + "/notes/socket", why: "unsupported file type")])
        XCTAssertTrue(made.canRestore(unfinished: false, running: false))
        // Not while an earlier restore is unfinished, or one runs.
        XCTAssertFalse(made.canRestore(unfinished: true, running: false))
        XCTAssertFalse(made.canRestore(unfinished: false, running: true))
        counts.files = 1
        made.take(counts)
        XCTAssertTrue(made.summary(calendar: WindowTest.calendar, locale: WindowTest.locale)?.hasPrefix("1 file, ") == true)
    }

    func testACheckThatIsRefusedOrFailsCannotBeRestored() throws {
        var refused = try XCTUnwrap(offer())
        refused.ended(.refused("nothing is restored into ~/Library"))
        XCTAssertEqual(refused.check, .refused("nothing is restored into ~/Library"))
        XCTAssertFalse(refused.canRestore(unfinished: false, running: false))
        var failed = try XCTUnwrap(offer())
        failed.ended(.locked)
        XCTAssertEqual(failed.check, .failed(HelperAnswer.locked.problem!))
        XCTAssertFalse(failed.canRestore(unfinished: false, running: false))
        // A good end that never said the counts.
        var silent = try XCTUnwrap(offer())
        silent.ended(.done)
        XCTAssertFalse(silent.canRestore(unfinished: false, running: false))
        guard case .failed = silent.check else { return XCTFail("nothing is known") }
        // Stopped, as when the sheet is closed: nothing to say.
        var stopped = try XCTUnwrap(offer())
        stopped.ended(.stopped)
        XCTAssertEqual(stopped.check, .counting)
    }

    func testTheWordsForWhy() {
        let words = ["otherKind": "already exists", "link": "already exists", "unreadable": "can't read existing item", "cantBeRestored": "unsupported file type",
                     "appeared": "appeared during restore", "changedMeanwhile": "changed during restore", "notInTheBackupBefore": "not in last backup",
                     "locked": "locked", "gone": "deleted", "unchanged": "unchanged"]
        for (why, text) in words { XCTAssertEqual(RestoreOffer.words(why: why), text, why) }
        XCTAssertEqual(RestoreOffer.words(why: "restic's own words"), "restic's own words")
        XCTAssertEqual(RestoreOffer.words(why: nil), "")
    }

    func testARowInsideASelectedFolderIsNoSecondItem() {
        let both = offer(selection: [notes + "/drafts/intro.md", notes + "/drafts", notes + "/plan.md", notes + "/drafts2"])
        XCTAssertEqual(both?.request.items, [notes + "/drafts", notes + "/drafts2", notes + "/plan.md"])
        XCTAssertEqual(both?.title, "Restore 3 Items")
        let one = offer(selection: [notes + "/drafts/intro.md", notes + "/drafts"])
        XCTAssertEqual(one?.title, "Restore “drafts”")
        XCTAssertEqual(one?.request.items, [notes + "/drafts"])
    }
}
