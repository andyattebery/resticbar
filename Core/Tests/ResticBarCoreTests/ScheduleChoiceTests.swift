import XCTest
@testable import ResticBarCore

final class ScheduleChoiceTests: XCTestCase {
    private typealias Entry = Settings.ScheduleEntry
    private let us = Locale(identifier: "en_US"), gb = Locale(identifier: "en_GB")

    func testEveryChoiceThereAndBack() throws {
        var choices: [ScheduleChoice] = [.hourly(minute: 0), .hourly(minute: 59), .daily(hour: 0, minute: 0), .daily(hour: 23, minute: 30)]
        for step in ScheduleChoice.steps { for hour in 0..<step { choices.append(.everyHours(step, hour: hour, minute: 5)) } }
        for choice in choices {
            let entries = try XCTUnwrap(choice.entries)
            XCTAssertEqual(ScheduleChoice(entries), choice)
            XCTAssertEqual(ScheduleChoice(step: choice.step!, hour: choice.start!.hour, minute: choice.start!.minute), choice)
            // The starts are as far apart as the words say, over midnight too.
            let gap: TimeInterval
            switch choice {
            case .hourly: gap = 3600
            case .everyHours(let step, _, _): gap = TimeInterval(step * 3600)
            default: gap = 86400
            }
            XCTAssertEqual(Overdue.longestGap(entries), gap, "\(choice)")
        }
    }

    func testAStartLateInTheDayIsTheSameSchedule() {
        XCTAssertEqual(ScheduleChoice(ScheduleChoice.everyHours(4, hour: 14, minute: 30).entries!), .everyHours(4, hour: 2, minute: 30))
    }

    /// What the window can't choose stays as it is.
    func testOtherSchedules() {
        let others: [[Entry]] = [[Entry(minute: 0, hour: 3, weekday: 0)], [Entry(minute: 0, hour: 3, day: 1)], [Entry(minute: 0, hour: 3, month: 1)], [Entry(hour: 3)],
                                 [Entry()], [Entry(minute: 0, hour: 1), Entry(minute: 0, hour: 5)], [Entry(minute: 0, hour: 0), Entry(minute: 30, hour: 12)],
                                 [Entry(minute: 0), Entry(minute: 30)], (0..<24).map { Entry(minute: 0, hour: $0) }]
        for entries in others { XCTAssertEqual(ScheduleChoice(entries), .other, "\(entries)") }
        XCTAssertEqual(ScheduleChoice([]), .none)
        XCTAssertNil(ScheduleChoice.other.entries)
        XCTAssertNil(ScheduleChoice.none.entries)
    }

    func testTheSteps() {
        XCTAssertEqual(ScheduleChoice.allSteps.map(ScheduleChoice.title), ["Every Hour", "Every 2 Hours", "Every 3 Hours", "Every 4 Hours", "Every 6 Hours", "Every 8 Hours", "Every 12 Hours", "Every Day"])
        // From another step to this one the hour is still a start.
        XCTAssertEqual(ScheduleChoice(step: 4, hour: 14, minute: 30), .everyHours(4, hour: 2, minute: 30))
        XCTAssertNil(ScheduleChoice.other.step)
        XCTAssertNil(ScheduleChoice.none.start)
    }

    func testTheWords() {
        let cases: [(ScheduleChoice, String)] = [
            (.hourly(minute: 0), "Every hour"), (.hourly(minute: 1), "Every hour, 1 minute past"), (.hourly(minute: 15), "Every hour, 15 minutes past"),
            (.everyHours(4, hour: 0, minute: 0), "Every 4 hours, from 12:00 AM"), (.daily(hour: 12, minute: 30), "Every day at 12:30 PM"),
            (.none, "No schedule"), (.other, "A schedule of its own")]
        // The Mac puts a narrow space before AM and PM.
        for (choice, words) in cases { XCTAssertEqual(choice.words(locale: us).replacingOccurrences(of: "\u{202F}", with: " "), words) }
        XCTAssertEqual(ScheduleChoice.daily(hour: 15, minute: 5).words(locale: gb), "Every day at 15:05")
    }

    func testWhatAMinutesFieldHolds() {
        XCTAssertEqual(["", "5", "05", "59", "75", "123", "7x", "-3", "٣"].map(ScheduleChoice.minute(typed:)), ["", "5", "05", "59", "59", "12", "7", "3", ""])
    }
}
