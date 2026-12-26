import XCTest
@testable import ResticBarCore

final class FixturesPrivacyTests: XCTestCase {
    /// The recordings are public. None may hold a home folder's path. The two texts are written in pieces,
    /// so that a search of this repo for them doesn't find this file.
    func testNoRecordingHoldsAHomeFoldersPath() throws {
        let folder = try fixtureURL("")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertGreaterThan(names.count, 10)
        let forbidden = ["/Us" + "ers/", "/ho" + "me/"]
        for name in names {
            let text = String(decoding: try Data(contentsOf: folder.appendingPathComponent(name)), as: UTF8.self)
            for word in forbidden {
                XCTAssertFalse(text.contains(word), "\(name) holds \(word)")
            }
        }
    }
}
