import AppKit
import XCTest
@testable import ResticBarCore

final class SymbolsTests: XCTestCase {
    func testMacOSHasEverySymbolTheMenuBarItemUses() {
        let icons: [MenuState.Icon] = [.idle, .backingUp, .problem, .paused]
        for name in icons.map(Symbols.name(for:)) + [Symbols.warning] {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
        XCTAssertEqual(Set(icons.map(Symbols.name(for:))).count, 4)
    }
}
