import CProtectedFile
import Foundation
import XCTest
@testable import ResticBarCore

/// A temporary home folder with settings for a set called "home", and the stand-ins for restic, the preferences and the keychain.
final class TestHome {
    let root: URL
    let locations: Locations
    let preferences = FakePreferences()
    let secrets = FakeSecrets()
    let resticFolder: URL
    let dataFolder: URL

    var store: StateStore { StateStore(folder: locations.stateFolder) }
    var restic: String { resticFolder.appendingPathComponent("restic").path }

    init() throws {
        let manager = FileManager.default
        // The real path, so that it compares equal to what a child process reports.
        root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("resticbar-tests-\(UUID().uuidString)", isDirectory: true)
        var made = Locations(home: root, preferences: preferences)
        // Not there, so a run counts Full Disk Access as given.
        made.protectedFolder = root.appendingPathComponent("protected", isDirectory: true)
        locations = made
        resticFolder = root.appendingPathComponent("fake", isDirectory: true)
        dataFolder = root.appendingPathComponent("data", isDirectory: true)
        for folder in [locations.supportFolder, resticFolder, dataFolder] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let standIn = try XCTUnwrap(Bundle.module.url(forResource: "fake-restic", withExtension: nil))
        try manager.copyItem(at: standIn, to: resticFolder.appendingPathComponent("restic"))
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: restic)
        try Data("x\n".utf8).write(to: root.appendingPathComponent("excludes"))
        try writeSettings(settingsObject())
        try fake("snapshots.stdout", ownSnapshots())
    }

    func remove() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locations.protectedFolder.path)
        try? FileManager.default.removeItem(at: root)
    }

    /// Good settings as an installer hands them over, for a test to change before it saves them.
    func settingsObject() -> [String: Any] {
        [
            "version": 2,
            "restic": restic,
            "repository": [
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

    /// Saves them as they are, right or wrong. Through JSON, so that the values are of the kinds that come from there.
    func writeSettings(_ object: [String: Any]) throws {
        preferences.values = try XCTUnwrap(try JSONSerialization.jsonObject(with: json(object)) as? [String: Any])
    }

    func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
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

    func unfake(_ name: String) {
        try? FileManager.default.removeItem(at: resticFolder.appendingPathComponent(name))
    }

    func fake(_ name: String, fixture: String) throws {
        try fixtureData(fixture).write(to: resticFolder.appendingPathComponent(name))
    }

    /// What the stand-in was called with, one entry for each call.
    func calls() -> [String] { noted("calls.log") }

    /// How many calls have begun to wait for a signal so far.
    var holding: Int { noted("holding.log").count }

    private func noted(_ name: String) -> [String] {
        let text = (try? String(contentsOf: resticFolder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// What the stand-in got in its descriptors 3 and 4, one entry for each call.
    func given() -> [String] {
        let text = (try? String(contentsOf: resticFolder.appendingPathComponent("given.log"), encoding: .utf8)) ?? ""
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
             repository: Settings.Repository(host: "example-mac", lockWaitMinutes: 0),
             sets: sets.map { Settings.BackupSet(name: $0.name, title: $0.title, paths: $0.paths, excludeFiles: [],
                                                 skipCloudOnlyFiles: false,
                                                 schedule: unscheduled.contains($0.name) ? [] : [Settings.ScheduleEntry(minute: 0)]) },
             pauseChoicesDays: [1], openAtLogin: true, pushover: false)
}

/// A stand-in for the app's preferences, in memory. No test reaches the real ones.
final class FakePreferences: PreferenceStore {
    var values: [String: Any] = [:]
    /// macOS takes nothing.
    var refuses = false
    private(set) var writes = 0

    func read(_ keys: [String]) -> [String: Any] { values.filter { keys.contains($0.key) } }

    func write(_ values: [String: Any], removing keys: [String]) -> Bool {
        guard !refuses else { return false }
        writes += 1
        keys.forEach { self.values[$0] = nil }
        self.values.merge(values) { $1 }
        return true
    }
}

/// A stand-in for the keychain, in memory. No test reaches the real one. Each item belongs to the build that saved it, as in
/// the real one: another build is refused, and can delete it and save it anew.
final class FakeSecrets: SecretStore {
    struct Item {
        var value: String
        var build: Int
        var written: Date
    }

    var items: [Secret: Item] = [:]
    /// The names of items that an older version left behind.
    var left: Set<String> = []
    /// Which build of the app this is.
    var build = 1
    var isLocked = false
    /// Called before each answer to a read: a test uses it to change something meanwhile.
    var onRead: (() -> Void)?
    /// These don't answer.
    var silent: Set<Secret> = []
    /// These can't be saved, or are saved and can't be read afterwards.
    var unsavable: Set<Secret> = []
    var unreadable: Set<Secret> = []
    /// This one can be saved once more, and not after that.
    var unsavableAfterwards: Secret?
    /// These can't be saved the next time, and can after that: the old value can be put back.
    var refusesOnce: Set<Secret> = []
    var clock = Date(timeIntervalSince1970: 1_700_000_000)
    /// What was asked, as "read password".
    private(set) var calls: [String] = []

    static let another: SecretRefusal = .refused(-25293)

    init() {
        self[.repository] = "made-up-address-0"
        self[.password] = "made-up-password-0"
    }

    subscript(secret: Secret) -> String? {
        get { items[secret]?.value }
        set { items[secret] = newValue.map { Item(value: $0, build: build, written: clock) } }
    }

    func read(_ secret: Secret) -> Result<String, SecretRefusal> {
        calls.append("read \(secret.rawValue)")
        onRead?()
        if silent.contains(secret) { return .failure(.noAnswer) }
        guard let item = items[secret] else { return .failure(.missing) }
        if isLocked { return .failure(.locked) }
        return item.build == build && !unreadable.contains(secret) ? .success(item.value) : .failure(FakeSecrets.another)
    }

    func save(_ value: String, as secret: Secret) -> SecretRefusal? {
        calls.append("save \(secret.rawValue)")
        if silent.contains(secret) { return .noAnswer }
        items[secret] = nil
        if unsavable.contains(secret) || refusesOnce.remove(secret) != nil { return .refused(-61) }
        self[secret] = value
        if unsavableAfterwards == secret { unsavable.insert(secret) }
        return nil
    }

    func remove(_ secret: Secret) -> Result<Bool, SecretRefusal> {
        calls.append("remove \(secret.rawValue)")
        if silent.contains(secret) { return .failure(.noAnswer) }
        defer { items[secret] = nil }
        return .success(items[secret] != nil)
    }

    /// Of the names whose removal isn't answered.
    var silentNames: Set<String> = []

    func remove(named name: String) -> Result<Bool, SecretRefusal> {
        calls.append("remove \(name)")
        return silentNames.contains(name) ? .failure(.noAnswer) : .success(left.remove(name) != nil)
    }

    func written(_ secret: Secret) -> Date? { items[secret]?.written }

    func forgetTheCalls() { calls = [] }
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

extension OpenFolder {
    /// The names in it, or nil when it can't be read.
    var names: [String]? {
        let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0, let stream = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return nil
        }
        defer { closedir(stream) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
            errno = 0
        }
        return errno == 0 ? names : nil
    }
}

/// When anything about a file last changed, its tags and permissions too: the `ctime` of restic's listing.
func changeTime(_ path: String) -> FileTime? {
    var status = stat()
    return lstat(path, &status) == 0 ? FileTime(status.st_ctimespec) : nil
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
    /// It loads nothing.
    var refuses = false
    /// How long a job stays loaded after it was unloaded, as one whose backup has to stop first.
    var lingers: TimeInterval = 0
    private var leaves: [String: Date] = [:]

    func isLoaded(label: String) -> Bool {
        if let time = leaves[label], time <= Date() {
            leaves[label] = nil
            loaded.remove(label)
        }
        return loaded.contains(label)
    }

    func bootstrap(file: URL) -> Bool {
        let label = String(file.lastPathComponent.dropLast(".plist".count))
        calls.append("bootstrap \(label)")
        guard !refuses, !isLoaded(label: label) else { return false }
        loaded.insert(label)
        return true
    }

    func bootout(label: String) -> Bool {
        calls.append("bootout \(label)")
        if lingers > 0 { leaves[label] = Date().addingTimeInterval(lingers) } else { loaded.remove(label) }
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
        queue(method, path, .failure(WebFailure("timed out")))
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
    /// Good settings with Pushover in them, and its made-up keys in the keychain.
    func settingsWithPushover() throws -> [String: Any] {
        secrets[.pushoverToken] = "made-up-token-123"
        secrets[.pushoverUser] = "made-up-user-456"
        var object = settingsObject()
        object["pushover"] = true
        return object
    }
}

extension TestHome {
    /// An executable file in a folder that nobody else can write to.
    func script(_ lines: String, name: String = "pause", mode: Int = 0o755, folder: String = "bin", folderMode: Int = 0o755) throws -> String {
        let manager = FileManager.default, place = root.appendingPathComponent(folder)
        try manager.createDirectory(at: place, withIntermediateDirectories: true)
        let file = place.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(lines)\n".utf8).write(to: file)
        try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        try manager.setAttributes([.posixPermissions: folderMode], ofItemAtPath: place.path)
        return file.path
    }

    /// One that notes each of its calls in the home's "calls".
    func notingScript() throws -> String { try script(#"echo "$@" >> "\#(root.path)/calls""#) }

    /// What that one was called with.
    func scriptCalls() -> [String] {
        ((try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}
