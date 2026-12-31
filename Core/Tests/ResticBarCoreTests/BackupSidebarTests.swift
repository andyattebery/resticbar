import XCTest
@testable import ResticBarCore

final class BackupSidebarTests: XCTestCase {
    private let now = at("2026-12-28T12:00:00Z")
    private let a = "aaaaaaaa11", b = "bbbbbbbb22", c = "cccccccc33", d = "dddddddd44", e = "eeeeeeee55", f = "ffffffff66", g = "abababab77"

    private func sidebar(_ snapshots: [SnapshotInfo]? = nil) -> BackupSidebar {
        let all = snapshots ?? [
            WindowTest.snapshot(a, "2026-12-28T10:00:03Z", files: 686_825),
            WindowTest.snapshot(b, "2026-12-28T09:00:02Z"),
            WindowTest.snapshot(c, "2026-12-27T23:00:00Z"),
            WindowTest.snapshot(d, "2026-12-26T14:00:00Z"),
            WindowTest.snapshot(e, "2026-12-27T12:30:00Z", paths: ["/data/alex/Library/Containers/"]),
            WindowTest.snapshot(f, "2025-11-02T08:00:00Z", paths: ["/b", "/a"]),
            WindowTest.snapshot(g, "2026-12-20T08:00:00Z", paths: ["/a", "/b"]),
        ]
        return BackupSidebar.make(snapshots: all.shuffled(), settings: WindowTest.settings, now: now, calendar: WindowTest.calendar, locale: WindowTest.locale)
    }

    func testASectionForEachSetInTheSettingsOrderThenOneForPathsThatNoSetHas() {
        let made = sidebar()
        XCTAssertEqual(made.sections.map { $0.title }, ["Home", "Containers", "/a, /b"])
        XCTAssertEqual(made.sections.map { $0.set }, ["home", "containers", nil])
        XCTAssertEqual(made.sections[2].backups.map { $0.id }, [g, f])
        XCTAssertEqual(made.backup(e)?.section, BackupSidebar.setSection("containers"))
    }

    func testASetWithoutABackupHasNoSection() {
        let made = sidebar([WindowTest.snapshot(e, "2026-12-27T12:30:00Z", paths: ["/data/alex/Library/Containers"])])
        XCTAssertEqual(made.sections.map { $0.title }, ["Containers"])
        XCTAssertTrue(sidebar([]).isEmpty)
        XCTAssertNil(sidebar([]).first.backup)
    }

    func testNewestFirstAndADayWithSeveralBackupsIsOneRowWithItsHours() {
        let home = sidebar().sections[0]
        XCTAssertEqual(home.days.map { $0.newest.id }, [a, c, d])
        XCTAssertEqual(home.days[0].hours.map { $0.id }, [a, b])
        XCTAssertEqual(home.days[0].hours.map { $0.label }, [a, b].map { id in
            TimeText.clock(sidebar().backup(id)!.time, calendar: WindowTest.calendar, locale: WindowTest.locale)
        })
        XCTAssertTrue(home.days[1].hours.isEmpty)
        XCTAssertEqual(home.backups.map { $0.id }, [a, b, c, d])
    }

    func testTheLabelsOfTheDays() {
        let made = sidebar()
        XCTAssertEqual(made.sections[0].days.map { $0.label }.prefix(2), ["Today", "Yesterday"])
        let older = made.sections[0].days[2].label
        XCTAssertTrue(older.contains("Sat") && older.contains("Dec") && older.contains("26") && !older.contains("2026"), older)
        // Another year says which.
        XCTAssertTrue(made.sections[2].days[1].label.contains("2025"), made.sections[2].days[1].label)
    }

    func testTheDaysGoByTheCalendarsZone() {
        var calendar = WindowTest.calendar
        calendar.timeZone = TimeZone(secondsFromGMT: -6 * 3600)!
        // 23:00 and 03:00 UTC are one evening there.
        let made = BackupSidebar.make(snapshots: [WindowTest.snapshot(a, "2026-12-28T03:00:00Z"), WindowTest.snapshot(c, "2026-12-27T23:00:00Z")],
                                      settings: WindowTest.settings, now: now, calendar: calendar, locale: WindowTest.locale)
        XCTAssertEqual(made.sections[0].days.count, 1)
        XCTAssertEqual(made.sections[0].days[0].label, "Yesterday")
    }

    func testARowStandsForABackup() {
        let made = sidebar()
        let today = made.sections[0].days[0]
        XCTAssertEqual(made.backup(ofRow: today.id)?.id, a)
        XCTAssertEqual(made.backup(ofRow: b)?.id, b)
        XCTAssertNil(made.backup(ofRow: "nothing"))
        XCTAssertEqual(made.row(of: a), today.id)
        XCTAssertEqual(made.row(of: b), b)
        XCTAssertEqual(made.row(of: c), made.sections[0].days[1].id)
        // What shows as picked: in an open day the hour's own row, the newest's too; in a closed day the day's row.
        XCTAssertEqual(made.row(of: a, openDays: [today.id]), a)
        XCTAssertEqual(made.row(of: b, openDays: [today.id]), b)
        XCTAssertEqual(made.row(of: a, openDays: []), today.id)
        XCTAssertEqual(made.row(of: b, openDays: []), b)
        // A day with one backup has no hours: it is its own row, open or not.
        XCTAssertEqual(made.row(of: c, openDays: [made.sections[0].days[1].id]), made.sections[0].days[1].id)
        XCTAssertEqual(made.day(of: b)?.id, today.id)
    }

    /// Some of a section's backups alone, as those with results: a day with one of them left is one row that stands for it, and a day
    /// without any isn't there. The section is, also while it has none: it says what is searched.
    func testSomeOfASectionsBackupsAlone() {
        let made = sidebar(), home = made.sections[0]
        let one = made.only([b, d, e], in: home.id)
        XCTAssertEqual(one.sections.map { $0.title }, ["Home"])
        XCTAssertEqual(one.sections[0].days.map { $0.id }, [home.days[0].id, home.days[2].id])
        XCTAssertEqual(one.sections[0].days.map { $0.label }, ["Today", home.days[2].label])
        XCTAssertEqual(one.sections[0].days[0].newest.id, b)
        XCTAssertEqual(one.sections[0].days[0].hours, [])
        XCTAssertEqual(one.backup(ofRow: home.days[0].id)?.id, b)
        XCTAssertEqual(one.row(of: b), home.days[0].id)
        // Both of a day are left: it opens to its hours, as before.
        XCTAssertEqual(made.only([a, b], in: home.id).sections[0].days, [home.days[0]])
        XCTAssertEqual(made.only(Set(made.backups.map { $0.id }), in: home.id).sections, [home])
        XCTAssertEqual(made.only([], in: home.id).sections.map { $0.title }, ["Home"])
        XCTAssertEqual(made.only([], in: home.id).backups, [])
        XCTAssertTrue(made.only([a], in: "gone").isEmpty)
    }

    func testWhichBackupIsPicked() {
        let made = sidebar()
        XCTAssertEqual(made.first, BackupSidebar.Pick(backup: made.backup(a)))
        XCTAssertEqual(made.again(lastSection: BackupSidebar.setSection("containers")).backup?.id, e)
        XCTAssertEqual(made.again(lastSection: "gone").backup?.id, a)
        XCTAssertEqual(made.again(lastSection: nil).backup?.id, a)
    }

    func testANewBackupDoesNotChangeThePick() {
        let before = sidebar()
        let picked = before.backup(c)
        let after = before.after(picked: picked, calendar: WindowTest.calendar, locale: WindowTest.locale)
        XCTAssertEqual(after, BackupSidebar.Pick(backup: picked))
    }

    func testAPickedBackupThatIsGoneGivesWayToTheNearestOfItsSection() {
        var gone = sidebar().backup(c)!
        gone.id = "0000000099"
        // 23:00 the day before: 10 hours to the 09:00 one, 11 to the 10:00 one, 33 to the one of the 26th.
        let pick = sidebar().after(picked: gone, calendar: WindowTest.calendar, locale: WindowTest.locale)
        XCTAssertEqual(pick.backup?.id, c)
        gone.time = at("2026-12-28T09:20:00Z")
        let near = sidebar().after(picked: gone, calendar: WindowTest.calendar, locale: WindowTest.locale)
        XCTAssertEqual(near.backup?.id, b)
        XCTAssertEqual(near.note, "The backup of \(TimeText.full(gone.time, calendar: WindowTest.calendar, locale: WindowTest.locale)) is no longer in the repository. This is the one nearest in time.")
        // As near to two: the newer.
        let between = sidebar().backup(b)!.time.addingTimeInterval(1800.5)
        XCTAssertEqual(sidebar().nearest(inSection: gone.section, to: between)?.id, a)
        XCTAssertEqual(sidebar().nearest(inSection: gone.section, to: between.addingTimeInterval(-1))?.id, b)
        // Its section is gone too.
        gone.section = "paths:/x"
        let other = sidebar().after(picked: gone, calendar: WindowTest.calendar, locale: WindowTest.locale)
        XCTAssertEqual(other.backup?.id, a)
        XCTAssertNotNil(other.note)
        XCTAssertEqual(sidebar().after(picked: nil, calendar: WindowTest.calendar, locale: WindowTest.locale), sidebar().first)
    }

    func testTheFactsAndTheSubtitle() {
        let made = sidebar()
        let facts = BackupSidebar.facts(made.backup(a)!, locale: WindowTest.locale)
        XCTAssertEqual(facts.map { $0.label }, ["Files", "Size", "Added", "ID"])
        XCTAssertEqual(facts.map { $0.value }, ["686,825", TimeText.size(686_825_000), TimeText.size(6_868_250), "aaaaaaaa"])
        XCTAssertEqual(BackupSidebar.facts(made.backup(b)!, locale: WindowTest.locale).map { $0.label }, ["ID"])
        XCTAssertEqual(made.subtitle(made.backup(d)!, calendar: WindowTest.calendar, locale: WindowTest.locale),
                       "Home, " + TimeText.full(at("2026-12-26T14:00:00Z"), calendar: WindowTest.calendar, locale: WindowTest.locale))
        XCTAssertTrue(made.subtitle(made.backup(f)!, calendar: WindowTest.calendar, locale: WindowTest.locale).hasPrefix("/a, /b, "))
    }
}
