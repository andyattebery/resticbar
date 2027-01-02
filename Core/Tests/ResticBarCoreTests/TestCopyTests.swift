import XCTest

/// The test copy is the app with other files in the place of those that reach the Mac. So no other file may do that, or a
/// click in the copy reaches the real settings, backups or notifications.
final class TestCopyTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let replaced = ["AppLog.swift", "HelperProgram.swift", "LoginItem.swift", "Notifier.swift", "Surroundings.swift"]

    /// What names the real Mac: its folders and settings, launchd, the keychain, other programs, the network, notifications,
    /// opening at login, and the log.
    private let real = ["Locations()", "AppPreferences", "SystemLaunchctl", "SystemBackgroundItems", "Keychain(", "ChildProcess(", "Process(",
                        "SystemWebTransport", "URLSession", "UNUserNotificationCenter", "SMAppService.mainApp", "Logger("]

    func testTheCopyLeavesOutWhatReachesTheMacAndHasAFileForEach() throws {
        let text = try String(contentsOf: repo.appendingPathComponent("project.yml"), encoding: .utf8)
        let copy = try XCTUnwrap(text.range(of: "\n  ResticBarTest:\n"))
        XCTAssertTrue(text[copy.upperBound...].contains("excludes: [AppIcon.icon, \(replaced.joined(separator: ", "))]"))
        let own = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent("TestCopy").path)
        XCTAssertEqual(replaced.filter { !own.contains($0) }, [])
        // The app itself has nothing to do with the copy.
        XCTAssertFalse(text[..<copy.lowerBound].contains("TestCopy"))
    }

    func testNoOtherFileOfTheAppReachesTheMac() throws {
        let folder = repo.appendingPathComponent("App")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 20)
        var found: [String] = [], seen: Set<String> = []
        for file in files {
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            for name in real where text.contains(name) {
                seen.insert(name)
                if !replaced.contains(file) { found.append("\(file): \(name)") }
            }
        }
        XCTAssertEqual(found, [])
        // A name that the app no longer has would look for nothing.
        XCTAssertTrue(seen.isSuperset(of: ["Locations()", "SystemLaunchctl", "ChildProcess(", "UNUserNotificationCenter", "SMAppService.mainApp", "Logger("]), "\(seen)")
    }
}
