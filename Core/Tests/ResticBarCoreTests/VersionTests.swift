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

    /// Without them any program could load its code into the helper and read the keychain through it.
    func testTheProgramsAreBuiltSoThatNoOtherCodeGetsIntoThem() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("project.yml")
        let text = try String(contentsOf: project, encoding: .utf8)
        let common = try XCTUnwrap(text.range(of: "settingGroups:\n  common:\n")), targets = try XCTUnwrap(text.range(of: "\ntargets:\n"))
        for setting in ["ENABLE_HARDENED_RUNTIME: YES", "CODE_SIGN_INJECT_BASE_ENTITLEMENTS: NO"] {
            XCTAssertEqual(text.components(separatedBy: setting).count, 2, setting)
            XCTAssertNotNil(text.range(of: setting, range: common.upperBound..<targets.lowerBound), setting)
        }
        // The app, the helper and the test copy.
        XCTAssertEqual(text.components(separatedBy: "groups: [common]").count, 4)
    }
}
