import CProtectedFile
import Foundation
import XCTest
@testable import ResticBarCore

/// A temporary home folder with settings for a set called "home", and the stand-in for restic.
final class TestHome {
    let root: URL
    let locations: Locations
    let resticFolder: URL
    let dataFolder: URL

    var store: StateStore { StateStore(folder: locations.stateFolder) }
    var restic: String { resticFolder.appendingPathComponent("restic").path }

    init() throws {
        let manager = FileManager.default
        // The real path, so that it compares equal to what a child process reports.
        root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("resticbar-tests-\(UUID().uuidString)", isDirectory: true)
        var made = Locations(home: root)
        // Not there, so a run counts Full Disk Access as given.
        made.protectedFolder = root.appendingPathComponent("protected", isDirectory: true)
        locations = made
        resticFolder = root.appendingPathComponent("fake", isDirectory: true)
        dataFolder = root.appendingPathComponent("data", isDirectory: true)
        for folder in [locations.supportFolder, resticFolder, dataFolder, root.appendingPathComponent("secrets")] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let standIn = try XCTUnwrap(Bundle.module.url(forResource: "fake-restic", withExtension: nil))
        try manager.copyItem(at: standIn, to: resticFolder.appendingPathComponent("restic"))
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restic)
        for name in ["secrets/repository", "secrets/password", "excludes"] {
            try Data("x\n".utf8).write(to: root.appendingPathComponent(name))
        }
        try writeSettings(settingsObject())
        try fake("snapshots.stdout", ownSnapshots())
    }

    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locations.protectedFolder.path)
        try? FileManager.default.removeItem(at: root)
    }

    /// Good settings as a JSON object, for a test to change before it writes them.
    func settingsObject() -> [String: Any] {
        [
            "version": 1,
            "restic": restic,
            "repository": [
                "addressFile": "~/secrets/repository",
                "passwordFile": "~/secrets/password",
                "host": "example-mac",
                "lockWaitMinutes": 360,
            ],
            "sets": [[
                "name": "home",
                "title": "Home",
                "paths": ["~/data"],
                "excludeFiles": ["~/excludes"],
                "skipCloudOnlyFiles": true,
                "schedule": [["minute": 0]],
            ]],
        ]
    }

    func writeSettings(_ object: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: locations.settingsFile)
    }

    func settings() throws -> Settings {
        guard case .ok(let settings) = SettingsReader.read(locations: locations) else {
            throw TestFailure(what: "the test's own settings are wrong")
        }
        return settings
    }

    /// A file beside the stand-in for restic.
    func fake(_ name: String, _ content: String) throws {
        try Data(content.utf8).write(to: resticFolder.appendingPathComponent(name))
    }

    func fake(_ name: String, fixture: String) throws {
        try fixtureData(fixture).write(to: resticFolder.appendingPathComponent(name))
    }

    /// What the stand-in was called with, one entry for each call.
    func calls() -> [String] {
        let text = (try? String(contentsOf: resticFolder.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// A list as `restic snapshots --json` prints it, with one backup of this home's set.
    func ownSnapshots() -> String {
        """
        [{"time":"2026-01-05T15:00:03.123456789-06:00","paths":["\(dataFolder.path)"],"hostname":"example-mac","id":"0123abcd0123abcd","short_id":"0123abcd"}]

        """
    }

    func log() -> String {
        (try? String(contentsOf: locations.logFile, encoding: .utf8)) ?? ""
    }
}

/// A finished run's record, for tests that need one without a run.
func madeUpResult(set: String = "home", outcome: Outcome, ended: Date = Date(timeIntervalSince1970: 1_800_000_000),
                  message: String = "", exitCode: Int32? = nil, unreadable: Int = 0, lastOk: Date? = nil) -> LastResult {
    let items = (0..<unreadable).map { LastResult.UnreadableItem(item: "/data/file-\($0).txt", message: "permission denied") }
    return LastResult(set: set, started: ended.addingTimeInterval(-60), ended: ended, outcome: outcome, resticExitCode: exitCode,
                      message: message, unreadable: LastResult.Unreadable(count: unreadable, items: items), stored: nil, lastOk: lastOk)
}

/// Makes a small file of a data protection class: 6 is closed to every program but the one that made it, and 1
/// and 2 are closed at times, as while the screen is locked. Only ever in a temporary folder that the test removes,
/// and never under the home folder: a backup of that folder would fail on the file. Skips the test where macOS
/// can't make one.
func makeProtectedFile(at file: URL, protectionClass: Int) throws {
    let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
    // The path as it is written, and then the folder as it really is: a path that isn't there yet resolves no link.
    guard !file.standardizedFileURL.path.hasPrefix(home + "/") else {
        throw TestFailure(what: "a protected file is never made under the home folder")
    }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard !(file.deletingLastPathComponent().resolvingSymlinksInPath().path + "/").hasPrefix(home + "/") else {
        throw TestFailure(what: "a protected file is never made under the home folder")
    }
    let descriptor = resticbar_make_protected_file(file.path, Int32(protectionClass))
    guard descriptor >= 0 else {
        throw XCTSkip("this Mac can't make a file of protection class \(protectionClass): \(String(cString: strerror(errno)))")
    }
    _ = "made-up\n".withCString { write(descriptor, $0, 8) }
    close(descriptor)
}

/// A time from its ISO 8601 text, for tests that read better with a date than with a number.
func at(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

/// A calendar in UTC, so that "today" in a test doesn't depend on the machine that runs it.
var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

/// Settings with the usual two sets, without a file behind them. Every set has a schedule but those named in `unscheduled`.
func madeUpSettings(sets: [(name: String, title: String, paths: [String])] = [("home", "Home", ["/data/home"]),
                                                                              ("containers", "Containers", ["/data/containers"])],
                    unscheduled: [String] = []) -> Settings {
    Settings(restic: "/opt/restic",
             repository: Settings.Repository(addressFile: "/s/r", passwordFile: "/s/p", host: "example-mac", lockWaitMinutes: 0),
             sets: sets.map { Settings.BackupSet(name: $0.name, title: $0.title, paths: $0.paths, excludeFiles: [],
                                                 skipCloudOnlyFiles: false,
                                                 schedule: unscheduled.contains($0.name) ? [] : [Settings.ScheduleEntry(minute: 0)]) },
             pauseChoicesDays: [1], openAtLogin: true, healthchecks: nil, grafana: nil, pushover: nil)
}

struct TestFailure: Error {
    let what: String
}

func fixtureURL(_ name: String) throws -> URL {
    let folder = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures", isDirectory: true)
    return folder.appendingPathComponent(name)
}

func fixtureData(_ name: String) throws -> Data {
    try Data(contentsOf: fixtureURL(name))
}

func fixtureLines(_ name: String) throws -> [String] {
    String(decoding: try fixtureData(name), as: UTF8.self).split(separator: "\n").map(String.init)
}

func fixtureExitCode(_ name: String) throws -> Int32 {
    let text = String(decoding: try fixtureData(name + ".exit"), as: UTF8.self)
    return try XCTUnwrap(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
}

/// Waits until a condition holds, for at most a few seconds.
func eventually(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return condition()
}

final class FakePower: PowerSource {
    var onMains: Bool
    init(onMains: Bool = true) { self.onMains = onMains }
    func isOnMains() -> Bool { onMains }
}

final class FakeKeepAwake: KeepAwake {
    var begun = 0
    var ended = 0
    func begin() { begun += 1 }
    func end() { ended += 1 }
}

final class FakeLaunchctl: Launchctl {
    var loaded: Set<String> = []
    var calls: [String] = []

    func isLoaded(label: String) -> Bool { loaded.contains(label) }

    func bootstrap(file: URL) -> Bool {
        let label = String(file.lastPathComponent.dropLast(".plist".count))
        calls.append("bootstrap \(label)")
        loaded.insert(label)
        return true
    }

    func bootout(label: String) -> Bool {
        calls.append("bootout \(label)")
        loaded.remove(label)
        return true
    }

    func kickstart(label: String) -> Bool {
        calls.append("kickstart \(label)")
        return loaded.contains(label)
    }

    func kill(label: String, signal: String) -> Bool {
        calls.append("kill \(signal) \(label)")
        return loaded.contains(label)
    }
}

final class FakeBackgroundItems: BackgroundItems {
    var answer: BackgroundStatus = .enabled
    /// A different answer for some job files, by path.
    var answers: [String: BackgroundStatus] = [:]
    var asked: [String] = []

    func status(ofJobFile file: URL) -> BackgroundStatus {
        asked.append(file.path)
        return answers[file.path] ?? answer
    }
}

/// A stand-in for the network. Answers are queued by method and path; every request is recorded.
/// A request that nothing was queued for gets "no answer".
final class FakeWeb: WebTransport {
    private let lock = NSLock()
    private var queued: [String: [Result<WebAnswer, WebFailure>]] = [:]
    private(set) var requests: [WebRequest] = []
    /// Called on every request, before its answer is handed back: a test uses it to change something meanwhile.
    var onRequest: ((WebRequest) -> Void)?

    func answer(_ method: String, _ path: String, status: Int, body: String = "") {
        queue(method, path, .success(WebAnswer(status: status, body: Data(body.utf8))))
    }

    /// The recording `<name>.json`, with the status in `<name>.status`.
    func answer(_ method: String, _ path: String, fixture name: String) throws {
        let status = try XCTUnwrap(Int(String(decoding: try fixtureData(name + ".status"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        queue(method, path, .success(WebAnswer(status: status, body: try fixtureData(name + ".json"))))
    }

    func noAnswer(_ method: String, _ path: String) {
        queue(method, path, .failure(WebFailure("no answer in time")))
    }

    private func queue(_ method: String, _ path: String, _ result: Result<WebAnswer, WebFailure>) {
        lock.lock()
        queued["\(method) \(path)", default: []].append(result)
        lock.unlock()
    }

    func send(_ request: WebRequest) -> Result<WebAnswer, WebFailure> {
        onRequest?(request)
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        let key = "\(request.method) \(FakeWeb.path(request))"
        guard var list = queued[key], !list.isEmpty else { return .failure(WebFailure("nothing queued for \(key)")) }
        let next = list.removeFirst()
        queued[key] = list
        return next
    }

    /// What was asked, as "METHOD path".
    var asked: [String] { requests.map { "\($0.method) \(FakeWeb.path($0))" } }

    /// A request's path as it was sent, with a slash at its end if it has one: `URL.path` drops that.
    static func path(_ request: WebRequest) -> String {
        URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.path ?? request.url.path
    }

    /// A request's form fields, by name.
    static func fields(_ request: WebRequest) -> [String: String] {
        var fields: [String: String] = [:]
        for pair in String(decoding: request.body ?? Data(), as: UTF8.self).split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            fields[parts[0].removingPercentEncoding ?? parts[0]] = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
        }
        return fields
    }
}

extension TestHome {
    /// A key file under the home's secrets folder, and its path as the settings name it.
    @discardableResult
    func key(_ name: String, _ content: String) throws -> String {
        try Data(content.utf8).write(to: root.appendingPathComponent("secrets/\(name)"))
        return "~/secrets/\(name)"
    }

    /// Good settings with the three services in them, each with a made-up key.
    func settingsWithServices() throws -> [String: Any] {
        var object = settingsObject()
        object["healthchecks"] = ["url": "https://healthchecks.example.com", "apiKeyFile": try key("healthchecks-key", "made-up-read-key\n"),
                                  "checks": ["nightly-prune", "restore-test", "full-read"]]
        object["grafana"] = ["url": "https://grafana.example.com", "tokenFile": try key("grafana-token", "made-up-grafana-token\n"),
                             "matchers": [["name": "__alert_rule_uid__", "value": "no-new-backups", "isRegex": false, "isEqual": true]],
                             "silenceMarginMinutes": 120]
        object["pushover"] = ["tokenFile": try key("pushover-token", "made-up-token-123\n"),
                              "userKeyFile": try key("pushover-user", "made-up-user-456\n")]
        return object
    }
}
