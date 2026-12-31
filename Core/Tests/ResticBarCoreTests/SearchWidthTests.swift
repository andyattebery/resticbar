import XCTest
@testable import ResticBarCore

/// How many backups a search reads at once, from made-up numbers.
final class SearchWidthTests: XCTestCase {
    private func width(_ peak: Int, gigabytes: Int, cores: Int) -> Int { SearchWidth.of(peak: peak, memory: gigabytes << 30, cores: cores) }

    /// As many as fit into an eighth of the memory, and at most half of the cores.
    func testAsManyAsFit() {
        XCTAssertEqual(width(330_000_000, gigabytes: 48, cores: 14), 7, "the cores")
        XCTAssertEqual(width(1_800_000_000, gigabytes: 48, cores: 14), 3, "the memory")
        XCTAssertEqual(width(330_000_000, gigabytes: 16, cores: 8), 4)
        XCTAssertEqual(width(330_000_000, gigabytes: 8, cores: 8), 3)
    }

    func testAtLeastOne() {
        XCTAssertEqual(width(1_800_000_000, gigabytes: 8, cores: 8), 1)
        XCTAssertEqual(width(1_000, gigabytes: 48, cores: 1), 1)
        // macOS didn't say what the first one took: nothing is risked.
        XCTAssertEqual(width(0, gigabytes: 48, cores: 14), 1)
    }

    /// This Mac's own numbers are used without being named.
    func testThisMac() {
        XCTAssertEqual(SearchWidth.of(peak: Int.max), 1)
        XCTAssertEqual(SearchWidth.of(peak: 1), max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    }
}
