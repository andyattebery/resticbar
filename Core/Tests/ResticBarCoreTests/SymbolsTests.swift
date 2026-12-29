import AppKit
import XCTest
@testable import ResticBarCore

final class SymbolsTests: XCTestCase {
    func testMacOSHasEverySymbolTheMenuBarItemUses() {
        for name in Symbols.all {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }
}
