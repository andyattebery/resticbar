import XCTest
@testable import ResticBarCore

final class ResticCommandTests: XCTestCase {
    private func settings(lockWait: Int = 360) -> Settings {
        Settings(restic: "/opt/restic",
                 repository: Settings.Repository(addressFile: "/s/repository", passwordFile: "/s/password",
                                                 host: "example-mac", lockWaitMinutes: lockWait),
                 sets: [], pauseChoicesDays: [1, 3, 7], openAtLogin: true, healthchecks: nil, grafana: nil, pushover: nil)
    }

    /// The app's own state folder, which every backup leaves out.
    private let state = "/h/Library/Application Support/ResticBar/state"

    private func set(excludeFiles: [String], skipCloud: Bool) -> Settings.BackupSet {
        Settings.BackupSet(name: "home", title: "Home", paths: ["/data/a", "/data/b"], excludeFiles: excludeFiles,
                           skipCloudOnlyFiles: skipCloud, schedule: [])
    }

    func testABackupWithEverything() {
        let command = ResticCommand.backup(settings: settings(), set: set(excludeFiles: ["/x/one", "/x/two"], skipCloud: true), stateFolder: state)
        XCTAssertEqual(command.executable, "/opt/restic")
        XCTAssertEqual(command.arguments, [
            "backup", "--json", "--repository-file", "/s/repository", "--password-file", "/s/password",
            "--host", "example-mac", "--retry-lock", "360m",
            "--exclude-file", "/x/one", "--exclude-file", "/x/two", "--iexclude", state, "--exclude-cloud-files",
            "/data/a", "/data/b",
        ])
    }

    func testABackupWithoutExcludesAndWithoutAWait() {
        let command = ResticCommand.backup(settings: settings(lockWait: 0), set: set(excludeFiles: [], skipCloud: false), stateFolder: state)
        XCTAssertEqual(command.arguments, [
            "backup", "--json", "--repository-file", "/s/repository", "--password-file", "/s/password",
            "--host", "example-mac", "--iexclude", state, "/data/a", "/data/b",
        ])
    }

    func testTheStateFoldersPatternIsLiteral() {
        // restic reads these four as part of a pattern: each is escaped, so the path names itself alone.
        XCTAssertEqual(ResticCommand.literalPattern(#"/h/a[1]/b*c?/d\e"#), #"/h/a\[1]/b\*c\?/d\\e"#)
        XCTAssertEqual(ResticCommand.literalPattern(state), state)
        let command = ResticCommand.backup(settings: settings(lockWait: 0), set: set(excludeFiles: [], skipCloud: false),
                                           stateFolder: "/h/mac[1]/state")
        XCTAssertEqual(command.arguments.suffix(4), ["--iexclude", #"/h/mac\[1]/state"#, "/data/a", "/data/b"])
        // A mark that joins the letter before it must not hide a "[" from the escape: restic reads bytes.
        XCTAssertEqual(ResticCommand.literalPattern("/h/a[\u{301}b"), "/h/a\\[\u{301}b")
    }

    func testUnlock() {
        XCTAssertEqual(ResticCommand.unlock(settings: settings()).arguments,
                       ["unlock", "--repository-file", "/s/repository", "--password-file", "/s/password"])
    }

    func testSnapshots() {
        XCTAssertEqual(ResticCommand.snapshots(settings: settings(), latestOnly: false).arguments,
                       ["snapshots", "--json", "--repository-file", "/s/repository", "--password-file", "/s/password",
                        "--host", "example-mac"])
        XCTAssertEqual(ResticCommand.snapshots(settings: settings(), latestOnly: true).arguments,
                       ["snapshots", "--json", "--latest", "1", "--repository-file", "/s/repository",
                        "--password-file", "/s/password", "--host", "example-mac"])
    }

    func testTheOwnersOwnArguments() {
        XCTAssertEqual(ResticCommand.passthrough(settings: settings(), arguments: ["find", "x"]).arguments,
                       ["--repository-file", "/s/repository", "--password-file", "/s/password", "find", "x"])
    }

    func testTheEnvironmentAsksForOneStatusLineASecond() {
        let environment = ResticCommand.environment(base: ["HOME": "/h"])
        XCTAssertEqual(environment, ["HOME": "/h", "RESTIC_PROGRESS_FPS": "1"])
    }
}
