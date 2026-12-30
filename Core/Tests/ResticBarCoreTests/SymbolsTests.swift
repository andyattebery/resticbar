import AppKit
import XCTest
@testable import ResticBarCore

final class SymbolsTests: XCTestCase {
    func testADaysPageHasItsDayOfTheMonth() {
        XCTAssertEqual(Symbols.calendar(day: 1), "1.calendar")
        XCTAssertEqual(Symbols.calendar(day: 31), "31.calendar")
        XCTAssertEqual(Symbols.calendar(day: 0), "calendar")
        XCTAssertEqual(Symbols.calendar(day: 32), "calendar")
        XCTAssertTrue(Symbols.all.contains("17.calendar"))
    }

    func testMacOSHasEverySymbolTheMenuBarItemUses() {
        for name in Symbols.all {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }
}
