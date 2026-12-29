import XCTest
@testable import ResticBarCore

/// The real restic, with its address and password through the two pipes, against a repository in the test's own temporary
/// folder. Everything it writes is in there, its cache too. Skipped where Homebrew's restic isn't installed.
final class RealResticTests: XCTestCase {
    private static let restic = "/opt/homebrew/bin/restic"
    private var home: TestHome!

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: RealResticTests.restic) else { throw XCTSkip("no restic at \(RealResticTests.restic)") }
        home = try TestHome()
    }

    override func tearDown() {
        home?.remove()
    }

    private func restic(_ arguments: [String], password: String = "made-up-password-1") throws -> (end: ChildProcess.End, out: [String]) {
        var settings = try home.settings()
        settings.restic = RealResticTests.restic
        let access = RepositoryAccess(address: home.root.appendingPathComponent("repository").path, password: password)
        var out: [String] = []
        let end = ChildProcess(command: .passthrough(settings: settings, arguments: arguments), access: access,
                               environment: ["RESTIC_CACHE_DIR": home.root.appendingPathComponent("cache").path, "HOME": home.root.path])
            .run(onStdout: { out.append($0) }, onStderr: { out.append($0) })
        return (end, out)
    }

    func testABackupAndItsRestore() throws {
        try Data("made-up content\n".utf8).write(to: home.dataFolder.appendingPathComponent("a.txt"))
        XCTAssertEqual(try restic(["init"]).end, .exit(0))
        XCTAssertEqual(try restic(["backup", home.dataFolder.path]).end, .exit(0))
        XCTAssertEqual(try restic(["unlock"]).end, .exit(0))
        let list = try restic(["snapshots", "--json"])
        XCTAssertEqual(list.end, .exit(0))
        XCTAssertEqual(try Snapshots.parse(Data(list.out.joined(separator: "\n").utf8)).map { $0.paths }, [[home.dataFolder.path]])
        let back = home.root.appendingPathComponent("back")
        XCTAssertEqual(try restic(["restore", "latest", "--target", back.path]).end, .exit(0))
        XCTAssertEqual(try String(contentsOf: back.appendingPathComponent(home.dataFolder.path + "/a.txt"), encoding: .utf8), "made-up content\n")
        XCTAssertEqual(try restic(["snapshots"], password: "another").end, .exit(12))
    }
}
