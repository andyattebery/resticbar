import XCTest
@testable import ResticBarCore

final class VersionTests: XCTestCase {
    /// The version is in two places: the constant, and MARKETING_VERSION in project.yml.
    func testTheConstantIsTheProjectsVersion() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("project.yml")
        let text = try String(contentsOf: project, encoding: .utf8)
        XCTAssertTrue(text.contains("MARKETING_VERSION: \"\(ResticBarVersion.current)\""))
        XCTAssertEqual(Commands.version(), "resticbar-helper \(ResticBarVersion.current)")
    }
}
