import XCTest
@testable import ResticBarCore

final class TimeTextTests: XCTestCase {
    /// A Wednesday noon.
    private let now = at("2026-01-07T12:00:00Z")
    /// Hours to 12 with AM and PM, and hours to 23.
    private let twelve = Locale(identifier: "en_US")
    private let twentyFour = Locale(identifier: "en_GB")

    /// macOS puts a narrow no-break space before "AM" and "PM", and an older one an ordinary space. A test reads either.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testATimeByHowLongAgoItsDayWas() {
        let rows: [(String, String, String)] = [
            ("2026-01-07T09:05:00Z", "today at 9:05 AM", "today at 09:05"),
            ("2026-01-07T00:00:00Z", "today at 12:00 AM", "today at 00:00"),
            ("2026-01-06T23:59:00Z", "yesterday at 11:59 PM", "yesterday at 23:59"),
            ("2026-01-05T15:00:00Z", "Monday at 3:00 PM", "Monday at 15:00"),
            ("2026-01-01T08:34:00Z", "Thursday at 8:34 AM", "Thursday at 08:34"),
            ("2025-12-31T08:34:00Z", "Dec 31, 2025 at 8:34 AM", "31 Dec 2025 at 08:34"),
            ("2025-06-05T15:00:00Z", "Jun 5, 2025 at 3:00 PM", "5 Jun 2025 at 15:00"),
        ]
        for (time, to12, to23) in rows {
            XCTAssertEqual(plain(TimeText.time(at(time), now: now, calendar: utcCalendar, locale: twelve)), to12, time)
            XCTAssertEqual(plain(TimeText.time(at(time), now: now, calendar: utcCalendar, locale: twentyFour)), to23, time)
        }
    }

    func testTheDayIsTheCalendarsOwn() {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 16:00 UTC of the day before is 01:00 of today in Tokyo, where it is 21:00 now.
        XCTAssertEqual(plain(TimeText.time(at("2026-01-06T16:00:00Z"), now: now, calendar: tokyo, locale: twelve)), "today at 1:00 AM")
        XCTAssertEqual(plain(TimeText.time(at("2026-01-06T16:00:00Z"), now: now, calendar: utcCalendar, locale: twelve)), "yesterday at 4:00 PM")
        XCTAssertEqual(TimeText.time(at("2026-01-06T16:00:00Z"), now: now, calendar: tokyo, locale: twentyFour), "today at 01:00")
        XCTAssertEqual(TimeText.time(at("2026-01-06T16:00:00Z"), now: now, calendar: utcCalendar, locale: twentyFour), "yesterday at 16:00")
    }

    func testTheClockFollowsTheLocalesHours() {
        let three = at("2026-01-07T15:00:00Z")
        XCTAssertEqual(plain(TimeText.clock(three, calendar: utcCalendar, locale: twelve)), "3:00 PM")
        XCTAssertEqual(TimeText.clock(three, calendar: utcCalendar, locale: twentyFour), "15:00")
        // What "24-Hour Time" in System Settings does to a locale whose own hours go to 12.
        var parts = Locale.Components(identifier: "en_US")
        parts.hourCycle = .zeroToTwentyThree
        XCTAssertEqual(TimeText.clock(three, calendar: utcCalendar, locale: Locale(components: parts)), "15:00")
        // The clock is the calendar's zone's.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(plain(TimeText.clock(three, calendar: tokyo, locale: twelve)), "12:00 AM")
    }

    /// A whole date, as the locale writes it, in the calendar's zone.
    func testAWholeDate() {
        let time = at("2026-01-05T21:00:03Z")
        XCTAssertEqual(plain(TimeText.full(time, calendar: utcCalendar, locale: twelve)), "Jan 5, 2026 at 9:00 PM")
        XCTAssertEqual(TimeText.full(time, calendar: utcCalendar, locale: twentyFour), "5 Jan 2026 at 21:00")
        XCTAssertEqual(TimeText.full(time, calendar: utcCalendar, locale: Locale(identifier: "de_DE")), "05.01.2026, 21:00")
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(TimeText.full(time, calendar: tokyo, locale: twentyFour), "6 Jan 2026 at 06:00")
        // "24-Hour Time" in System Settings, on a Mac whose region's hours go to 12.
        var parts = Locale.Components(identifier: "en_US")
        parts.hourCycle = .zeroToTwentyThree
        XCTAssertEqual(TimeText.full(time, calendar: utcCalendar, locale: Locale(components: parts)), "Jan 5, 2026 at 21:00")
    }

    /// A date in a list, as Finder's list has it. The days are the calendar's, and not 24 hours.
    func testADateInAList() {
        let dates = ListDates(calendar: utcCalendar, locale: twelve), now = at("2026-01-05T21:00:03Z")
        let rows = [
            ("2026-01-05T15:00:00Z", "Today at 3:00 PM"), ("2026-01-05T00:00:00Z", "Today at 12:00 AM"), ("2026-01-05T23:59:59Z", "Today at 11:59 PM"),
            ("2026-01-04T23:59:59Z", "Yesterday at 11:59 PM"), ("2026-01-04T00:00:00Z", "Yesterday at 12:00 AM"), ("2026-01-03T23:59:59Z", "Jan 3, 2026 at 11:59 PM"),
            ("2026-01-06T00:00:00Z", "Tomorrow at 12:00 AM"), ("2026-01-07T00:00:00Z", "Jan 7, 2026 at 12:00 AM"), ("2025-01-05T15:00:00Z", "Jan 5, 2025 at 3:00 PM"),
        ]
        for (time, text) in rows { XCTAssertEqual(plain(dates.text(at(time), now: now)), text, time) }
        // What was today is yesterday once the next day has begun: the text is made when a row is drawn.
        XCTAssertEqual(plain(dates.text(at("2026-01-05T15:00:00Z"), now: at("2026-01-06T00:00:00Z"))), "Yesterday at 3:00 PM")
        // The clock is the locale's, and the day begins in the calendar's zone.
        XCTAssertEqual(ListDates(calendar: utcCalendar, locale: twentyFour).text(at("2026-01-05T15:00:00Z"), now: now), "Today at 15:00")
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let there = ListDates(calendar: tokyo, locale: twentyFour)
        XCTAssertEqual(["2026-01-05T15:00:00Z", "2026-01-05T14:59:00Z"].map { there.text(at($0), now: now) }, ["Today at 00:00", "Yesterday at 23:59"])
        // Cairo's April 24 begins at one o'clock and has 23 hours.
        var cairo = Calendar(identifier: .gregorian)
        cairo.timeZone = TimeZone(identifier: "Africa/Cairo")!
        let spring = ListDates(calendar: cairo, locale: twentyFour)
        XCTAssertEqual(["2026-04-23T06:00:00Z", "2026-04-24T06:00:00Z", "2026-04-25T06:00:00Z"].map { spring.text(at($0), now: at("2026-04-24T08:00:00Z")) },
                       ["Yesterday at 08:00", "Today at 09:00", "Tomorrow at 09:00"])
    }

    /// The same words as macOS's own formatter has, which Finder asks. That one knows no other time than the Mac's.
    func testADateInAListIsAsMacOSHasIt() {
        let now = Date()
        for locale in [twelve, twentyFour] {
            let theirs = DateFormatter()
            theirs.locale = locale
            theirs.dateStyle = .medium
            theirs.timeStyle = .short
            theirs.doesRelativeDateFormatting = true
            for days in -3...3 {
                let time = Calendar.current.date(byAdding: .day, value: days, to: now)!
                XCTAssertEqual(ListDates(calendar: .current, locale: locale).text(time, now: now), theirs.string(from: time))
            }
        }
    }

    /// A size in a list, as Finder's list has it: whole kilobytes, one decimal from a megabyte on, two from a gigabyte on, and no
    /// zeros at the end.
    func testASizeInAList() {
        let rows = [
            (0, "Zero bytes"), (1, "1 byte"), (2, "2 bytes"), (999, "999 bytes"), (1000, "1 KB"), (1499, "1 KB"), (1500, "2 KB"), (31_000, "31 KB"), (999_499, "999 KB"),
            (999_500, "1 MB"), (1_250_000, "1.3 MB"), (10_000_000, "10 MB"), (461_300_000, "461.3 MB"), (1_234_567_890, "1.23 GB"), (2_000_000_000_000, "2 TB"),
        ]
        let point = Locale.current.decimalSeparator ?? "."
        for (bytes, text) in rows { XCTAssertEqual(TimeText.fileSize(bytes).replacingOccurrences(of: point, with: "."), text) }
    }

    func testTheTimeLeft() {
        let rows: [(Int, String)] = [
            (0, "less than a minute left"), (59, "less than a minute left"), (60, "about 1 minute left"),
            (61, "about 2 minutes left"), (180, "about 3 minutes left"), (3599, "about 60 minutes left"),
            (3600, "about 1 h 0 min left"), (7260, "about 2 h 1 min left"),
        ]
        for (seconds, text) in rows {
            XCTAssertEqual(TimeText.timeLeft(seconds: seconds), text, "\(seconds)")
        }
    }

    func testASize() {
        let rows: [(Int, String)] = [
            (0, "0 bytes"), (1, "1 byte"), (999, "999 bytes"), (1500, "1.5 KB"), (999_949, "999.9 KB"), (999_950, "1.0 MB"),
            (314_573_480, "314.6 MB"),
            (1_200_000_000, "1.2 GB"), (118_000_000_000, "118.0 GB"), (2_500_000_000_000, "2.5 TB"),
        ]
        for (bytes, text) in rows {
            XCTAssertEqual(TimeText.size(bytes), text, "\(bytes)")
        }
    }

    func testAStamp() {
        XCTAssertEqual(TimeText.stamp(at("2026-01-05T21:00:03Z"), zone: TimeZone(identifier: "UTC")!), "2026-01-05 21:00")
        XCTAssertEqual(TimeText.stamp(at("2026-01-05T21:00:03Z"), zone: TimeZone(identifier: "Asia/Tokyo")!), "2026-01-06 06:00")
    }

    func testAPercentage() {
        let rows: [(Double, Int)] = [(0, 0), (0.29, 29), (0.429, 42), (0.999, 99), (1, 100), (1.5, 100), (-0.1, 0),
                                     (.nan, 0), (.infinity, 0)]
        for (share, percent) in rows {
            XCTAssertEqual(TimeText.percent(share), percent, "\(share)")
        }
    }

    func testATimeAheadByHowFarItsDayIs() {
        // A Wednesday noon.
        let now = at("2026-01-07T12:00:00Z")
        let rows: [(String, String, String)] = [
            ("2026-01-07T15:00:00Z", "today at 3:00 PM", "today at 15:00"), ("2026-01-08T12:00:00Z", "tomorrow at 12:00 PM", "tomorrow at 12:00"),
            ("2026-01-08T00:00:00Z", "tomorrow at 12:00 AM", "tomorrow at 00:00"), ("2026-01-09T09:05:00Z", "Friday at 9:05 AM", "Friday at 09:05"),
            ("2026-01-13T23:59:00Z", "Tuesday at 11:59 PM", "Tuesday at 23:59"),
            ("2026-01-14T12:00:00Z", "Jan 14, 2026 at 12:00 PM", "14 Jan 2026 at 12:00"),
            ("2027-01-07T12:00:00Z", "Jan 7, 2027 at 12:00 PM", "7 Jan 2027 at 12:00"),
        ]
        for (time, to12, to23) in rows {
            XCTAssertEqual(plain(TimeText.until(at(time), now: now, calendar: utcCalendar, locale: twelve)), to12, time)
            XCTAssertEqual(plain(TimeText.until(at(time), now: now, calendar: utcCalendar, locale: twentyFour)), to23, time)
        }
        // The day is the calendar's own: 20:00 UTC on the 7th is the 8th in Tokyo, where "now" is the 7th, 21:00.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(plain(TimeText.until(at("2026-01-07T20:00:00Z"), now: now, calendar: tokyo, locale: twelve)), "tomorrow at 5:00 AM")
        XCTAssertEqual(TimeText.until(at("2026-01-07T20:00:00Z"), now: now, calendar: tokyo, locale: twentyFour), "tomorrow at 05:00")
    }
}
