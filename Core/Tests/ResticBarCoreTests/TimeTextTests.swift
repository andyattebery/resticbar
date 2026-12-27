import XCTest
@testable import ResticBarCore

final class TimeTextTests: XCTestCase {
    /// A Wednesday noon.
    private let now = at("2026-01-07T12:00:00Z")

    func testATimeByHowLongAgoItsDayWas() {
        let rows: [(String, String)] = [
            ("2026-01-07T09:05:00Z", "today 09:05"),
            ("2026-01-07T00:00:00Z", "today 00:00"),
            ("2026-01-06T23:59:00Z", "yesterday 23:59"),
            ("2026-01-05T15:00:00Z", "Monday 15:00"),
            ("2026-01-01T08:34:00Z", "Thursday 08:34"),
            ("2025-12-31T08:34:00Z", "31 Dec 2025 08:34"),
            ("2025-06-05T15:00:00Z", "5 Jun 2025 15:00"),
        ]
        for (time, text) in rows {
            XCTAssertEqual(TimeText.time(at(time), now: now, calendar: utcCalendar), text)
        }
    }

    func testTheDayIsTheCalendarsOwn() {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 16:00 UTC of the day before is 01:00 of today in Tokyo, where it is 21:00 now.
        XCTAssertEqual(TimeText.time(at("2026-01-06T16:00:00Z"), now: now, calendar: tokyo), "today 01:00")
        XCTAssertEqual(TimeText.time(at("2026-01-06T16:00:00Z"), now: now, calendar: utcCalendar), "yesterday 16:00")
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
        let rows: [(String, String)] = [("2026-01-07T15:00:00Z", "today 15:00"), ("2026-01-08T12:00:00Z", "tomorrow 12:00"),
                                        ("2026-01-08T00:00:00Z", "tomorrow 00:00"), ("2026-01-09T09:05:00Z", "Friday 09:05"),
                                        ("2026-01-13T23:59:00Z", "Tuesday 23:59"), ("2026-01-14T12:00:00Z", "14 Jan 2026 12:00"),
                                        ("2027-01-07T12:00:00Z", "7 Jan 2027 12:00")]
        for (time, text) in rows {
            XCTAssertEqual(TimeText.until(at(time), now: now, calendar: utcCalendar), text, time)
        }
        // The day is the calendar's own: 20:00 UTC on the 7th is the 8th in Tokyo, where "now" is the 7th, 21:00.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(TimeText.until(at("2026-01-07T20:00:00Z"), now: now, calendar: tokyo), "tomorrow 05:00")
    }
}
