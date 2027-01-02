import XCTest
@testable import ResticBarCore

final class RestoreNoticeTests: XCTestCase {
    private func record(_ items: [String], place: String) -> RestoreRecord {
        RestoreRecord(backup: "0123abcd", items: items, place: place, started: Date(timeIntervalSince1970: 0), files: 2, bytes: 20, device: 1, inode: 2)
    }

    func testThePanelAndThePageSayWhatIsKnown() {
        let one = record(["/data/alex/Projects/notes"], place: "/data/alex/Restored/2026-12-26 14-00 Home")
        XCTAssertEqual(RestoreNotice.panelLine(one), "“notes”")
        let calendar = WindowTest.calendar, locale = WindowTest.locale
        XCTAssertEqual(RestoreNotice.facts(one, home: "/data/alex", from: "Home, Dec 26", refused: nil, calendar: calendar, locale: locale).map { "\($0.label): \($0.value)" },
                       ["Status: Unfinished", "Files: 2", "Size: " + TimeText.size(20), "To: ~/Restored/2026-12-26 14-00 Home", "From: Home, Dec 26",
                        "Started: " + TimeText.full(Date(timeIntervalSince1970: 0), calendar: calendar, locale: locale)])
        // A backup that the list doesn't have any more has no row, and a finish that was refused says why.
        XCTAssertEqual(RestoreNotice.facts(one, home: "/data/alex", from: nil, refused: "already exists", calendar: calendar, locale: locale).map { $0.label },
                       ["Status", "Files", "Size", "To", "Started", "Error"])
        XCTAssertEqual(RestoreNotice.facts(one, home: "/data/alex", from: nil, refused: "x", calendar: calendar, locale: locale).first?.value, "Can’t be resumed")
        // How the files ended, when a report says, in the place of the count of all.
        func files(_ counts: String?) -> [String] {
            var record = one
            record.files = 12_000
            return RestoreNotice.facts(record, home: "/data/alex", from: nil, refused: nil, counts: counts, calendar: calendar, locale: locale).prefix(2).map { "\($0.label): \($0.value)" }
        }
        XCTAssertEqual(files("6 not restored, 6 restored"), ["Status: Unfinished", "Files: 6 not restored, 6 restored"])
        XCTAssertEqual(files(nil), ["Status: Unfinished", "Files: 12,000"])
        // What a look at the folder found, as the report of the files that aren't finished. Other lines aren't files.
        func found(_ name: String, _ why: String, _ size: Int?) -> HelperLine {
            var line = HelperLine(.result, path: one.place + "/notes/" + name, why: why)
            line.result = .unfinished
            line.source = "/data/alex/Projects/notes/" + name
            line.size = size
            return line
        }
        var end = HelperLine(.end)
        end.unfinished = 2
        let looked = RestoreNotice.looked([found("a.txt", "wholeSize", 10), HelperLine(.leftAlone, path: "/data/alex/old"), found("b.txt", "notThere", 20), end], home: "/data/alex")
        XCTAssertEqual(looked, RestoreReport(groups: [RestoreReport.Group(kind: .unfinished, count: 2, rows: [
            RestoreReport.Row(id: 0, name: "a.txt", folder: "~/Projects/notes", reason: "Restored: not verified", path: one.place + "/notes/a.txt", size: 10),
            RestoreReport.Row(id: 1, name: "b.txt", folder: "~/Projects/notes", reason: "Not restored", path: one.place + "/notes/b.txt", size: 20)])]))
        XCTAssertNil(RestoreNotice.looked([end], home: "/data/alex"))
        // What the restore's own end said is the error, and a refused finish's reason comes before it.
        func error(refused: String?, _ words: String?) -> String? {
            RestoreNotice.facts(one, home: "/data/alex", from: nil, refused: refused, error: words, calendar: calendar, locale: locale).first { $0.label == "Error" }?.value
        }
        XCTAssertEqual(error(refused: nil, "signal: killed"), "signal: killed")
        XCTAssertEqual(error(refused: "it is a link", "signal: killed"), "it is a link")
        XCTAssertNil(error(refused: nil, nil))
        let three = record(["/data/alex/a", "/data/alex/b", "/data/alex/c"], place: "/data/alex/Restored/x")
        XCTAssertEqual(RestoreNotice.panelLine(three), "3 items")
        XCTAssertEqual(RestoreNotice.selected(one, home: "/data/alex"), [RestoreNotice.Selected(id: "/data/alex/Projects/notes", name: "notes", folder: "~/Projects")])
        XCTAssertEqual(RestoreNotice.selected(three, home: "/data/alex").map { $0.name }, ["a", "b", "c"])
        // The same as rows of the report's table: no size and no status, and Copy takes the path in the backup.
        XCTAssertEqual(RestoreNotice.rows(RestoreNotice.selected(three, home: "/data/alex")),
                       [RestoreReport.Row(id: 0, name: "a", folder: "~", reason: "", path: "/data/alex/a", size: nil),
                        RestoreReport.Row(id: 1, name: "b", folder: "~", reason: "", path: "/data/alex/b", size: nil),
                        RestoreReport.Row(id: 2, name: "c", folder: "~", reason: "", path: "/data/alex/c", size: nil)])
    }

    func testTheMenusItemEndsInAnEllipsisAndNoPeriodBeforeIt() {
        // A line that says with "…" that something goes on gets no second one.
        XCTAssertEqual(MenuState.RestoreLine.running("Preparing to restore…", cancelAsksFirst: false).title, "Preparing to restore…")
        XCTAssertEqual(MenuState.RestoreLine.unfinished.title, "Unfinished restore…")
        XCTAssertEqual(MenuState.RestoreLine.running("Restoring 120 of 214 files", cancelAsksFirst: true).title, "Restoring 120 of 214 files…")
        XCTAssertEqual(MenuState.RestoreLine.running("Waiting for the repository since 8:31 AM", cancelAsksFirst: false).title,
                       "Waiting for the repository since 8:31 AM…")
    }

    func testTheWordsForARecordThatCannotBeRead() {
        XCTAssertEqual(MenuState.RestoreLine.unreadableRecord.title, "Restore record is damaged…")
        let text = RestoreNotice.unreadableText(file: "/data/alex/Library/Application Support/ResticBar/state/restore.json", home: "/data/alex")
        XCTAssertTrue(text.contains("~/Library/Application Support/ResticBar/state/restore.json"), text)
        XCTAssertTrue(text.hasPrefix("An earlier restore to ~/Restored may be incomplete. Its record can’t be read: ~/"), text)
    }

    func testWhatHoldsTheSheetsRestoreBackAndWhenTheNoticesShow() {
        XCTAssertNil(RestoreOffer.blockedLine(unfinished: false, running: false))
        XCTAssertEqual(RestoreOffer.blockedLine(unfinished: true, running: true), RestoreOffer.unfinishedLine)
        XCTAssertEqual(RestoreOffer.blockedLine(unfinished: false, running: true), RestoreOffer.runningLine)
        XCTAssertTrue(RestoreNotice.isShown(restoring: false))
        XCTAssertFalse(RestoreNotice.isShown(restoring: true))
    }
}
