import XCTest
@testable import ResticBarCore

final class ClockHandsTests: XCTestCase {
    func testTheHandsPointAtTheTimeOfDay() {
        XCTAssertEqual(ClockHands(hour: 0, minute: 0).hour, ClockHands(hour: 12, minute: 0).hour)
        // Before noon an outline, from noon on filled.
        XCTAssertFalse(ClockHands(hour: 0, minute: 0).isFilled)
        XCTAssertFalse(ClockHands(hour: 11, minute: 59).isFilled)
        XCTAssertTrue(ClockHands(hour: 12, minute: 0).isFilled)
        XCTAssertTrue(ClockHands(hour: 23, minute: 59).isFilled)
        XCTAssertEqual(ClockHands(hour: 3, minute: 0).hour, 0.25)
        XCTAssertEqual(ClockHands(hour: 15, minute: 0).hour, 0.25)
        XCTAssertEqual(ClockHands(hour: 15, minute: 0).minute, 0)
        XCTAssertEqual(ClockHands(hour: 6, minute: 30).minute, 0.5)
        // Half past six: the hour hand is halfway between six and seven.
        XCTAssertEqual(ClockHands(hour: 6, minute: 30).hour, 6.5 / 12, accuracy: 0.000001)
        XCTAssertEqual(ClockHands(hour: 12, minute: 48).minute, 0.8, accuracy: 0.000001)
    }
}
