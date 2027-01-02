import XCTest
@testable import ResticBarCore

final class HealthchecksClientTests: XCTestCase {
    private var home: TestHome!
    private var web: FakeWeb!
    private let path = "/api/v3/checks/"
    private let now = at("2026-01-05T16:00:00Z")

    override func setUpWithError() throws {
        home = try TestHome()
        web = FakeWeb()
        try home.writeSettings(try home.settingsWithServices())
    }

    override func tearDown() {
        home.remove()
    }

    private func client(url: String? = nil, checks: [String]? = nil) throws -> HealthchecksClient {
        var settings = try XCTUnwrap(try home.settings().healthchecks)
        if let url { settings.url = URL(string: url)! }
        if let checks { settings.checks = checks }
        return HealthchecksClient(settings: settings, secrets: home.secrets, transport: web)
    }

    func testTheRequestEndsInASlashWhateverTheBase() throws {
        for base in ["https://healthchecks.example.com", "https://healthchecks.example.com/"] {
            web = FakeWeb()
            try web.answer("GET", path, fixture: "healthchecks-checks")
            _ = try client(url: base).ask(now: now)
            let request = try XCTUnwrap(web.requests.first)
            XCTAssertEqual(request.url.absoluteString, "https://healthchecks.example.com/api/v3/checks/")
            XCTAssertEqual(request.method, "GET")
            XCTAssertEqual(request.headers, ["X-Api-Key": "made-up-read-key"])
            XCTAssertNil(request.body)
        }
    }

    func testTheNamedChecksInTheSettingsOrder() throws {
        try web.answer("GET", path, fixture: "healthchecks-checks")
        let results = try client(checks: ["full-read", "restore-test", "never-ran", "not-listed"]).ask(now: now)
        XCTAssertEqual(results.asked, now)
        XCTAssertNil(results.askFailed)
        XCTAssertEqual(results.checks, [
            ServerCheck(name: "full-read", status: .grace, started: true, lastPing: at("2025-12-01T03:00:00Z")),
            ServerCheck(name: "restore-test", status: .down, started: false, lastPing: at("2026-01-03T09:00:00Z")),
            ServerCheck(name: "never-ran", status: .new, started: false, lastPing: nil),
        ])
        XCTAssertEqual(results.missing, ["not-listed"])
    }

    // MARK: - since when a check is down

    private let changes = "/api/v3/checks/b1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2/flips/"

    /// restore-test failed on 27 December and again on 3 January. Since when it is down is the first of the two: the newest
    /// change, and not the newest report.
    func testSinceWhenACheckIsDown() throws {
        try web.answer("GET", path, fixture: "healthchecks-checks")
        try web.answer("GET", changes, fixture: "healthchecks-flips")
        let results = try client().ask(now: now)
        XCTAssertEqual(results.checks.map { $0.downSince }, [nil, at("2025-12-27T09:00:05Z"), nil])
        XCTAssertEqual(results.checks[1].lastPing, at("2026-01-03T09:00:00Z"))
        // Only the one that is down is asked about, with the same key, and to the last slash: without it there is a redirect.
        XCTAssertEqual(web.asked, ["GET " + path, "GET " + changes])
        XCTAssertEqual(web.requests[1].headers, ["X-Api-Key": "made-up-read-key"])
        XCTAssertEqual(ServerResults(json: results.json()), results)
    }

    /// Healthchecks calls a check down some seconds before it writes the change. And an answer that isn't good says nothing:
    /// the check is down all the same, and the asking hasn't failed.
    func testACheckThatIsDownWithoutATime() throws {
        let answers: [(Int, String)] = [(200, #"{"flips": [{"timestamp": "2025-12-20T09:12:40+00:00", "up": 1}]}"#), (200, #"{"flips": []}"#),
                                        (200, "not json"), (200, #"{"flips": [{"up": 0}]}"#), (404, ""), (302, ""),
                                        (500, #"{"flips": [{"timestamp": "2025-12-20T09:12:40+00:00", "up": 0}]}"#)]
        for (status, body) in answers {
            web = FakeWeb()
            try web.answer("GET", path, fixture: "healthchecks-checks")
            web.answer("GET", changes, status: status, body: body)
            let results = try client().ask(now: now)
            XCTAssertEqual(results.checks[1], ServerCheck(name: "restore-test", status: .down, lastPing: at("2026-01-03T09:00:00Z")), "\(status) \(body)")
            XCTAssertEqual(results.asked, now)
            XCTAssertNil(results.askFailed)
        }
        web = FakeWeb()
        try web.answer("GET", path, fixture: "healthchecks-checks")
        web.noAnswer("GET", changes)
        XCTAssertNil(try client().ask(now: now).checks[1].downSince)
    }

    /// The identifier becomes a part of the address, so it can only be what Healthchecks makes: hexadecimal digits.
    func testAnIdentifierThatIsNoneIsNotAskedFor() throws {
        for identifier in [#""../../../other""#, #""a1b2?x""#, "\"\"", "null", "7", #""١٢""#] {
            web = FakeWeb()
            web.answer("GET", path, status: 200, body: #"{"checks": [{"name": "nightly-prune", "status": "down", "unique_key": \#(identifier)}]}"#)
            XCTAssertEqual(try client(checks: ["nightly-prune"]).ask(now: now).checks, [ServerCheck(name: "nightly-prune", status: .down)], identifier)
            XCTAssertEqual(web.requests.count, 1, identifier)
        }
    }

    func testOfSeveralChecksOfOneNameTheEarliestFailureCounts() throws {
        func entry(_ key: String, _ status: String) -> String { #"{"name": "nightly-prune", "status": "\#(status)", "unique_key": "\#(key)"}"# }
        func down(_ time: String) -> String { #"{"flips": [{"timestamp": "\#(time)", "up": 0}]}"# }
        web.answer("GET", path, status: 200, body: #"{"checks": [\#(entry("aa", "down")), \#(entry("bb", "up")), \#(entry("cc", "down"))]}"#)
        web.answer("GET", path + "aa/flips/", status: 200, body: down("2026-01-04T08:00:00+00:00"))
        web.answer("GET", path + "cc/flips/", status: 200, body: down("2026-01-02T08:00:00+00:00"))
        XCTAssertEqual(try client(checks: ["nightly-prune"]).ask(now: now).checks,
                       [ServerCheck(name: "nightly-prune", status: .down, downSince: at("2026-01-02T08:00:00Z"))])
        XCTAssertEqual(web.requests.count, 3)
    }

    func testSeveralChecksOfOneNameCountAsTheWorstWithTheNewestReport() throws {
        try web.answer("GET", path, fixture: "healthchecks-checks")
        let results = try client(checks: ["nightly-prune"]).ask(now: now)
        // One is up, one is paused: paused is the worse. The paused one reported last.
        XCTAssertEqual(results.checks, [ServerCheck(name: "nightly-prune", status: .paused, started: false, lastPing: at("2026-01-04T10:00:00Z"))])
    }

    func testAStatusWordTheAppDoesNotKnow() throws {
        web.answer("GET", path, status: 200, body: #"{"checks": [{"name": "nightly-prune", "status": "resting", "last_ping": null}]}"#)
        XCTAssertEqual(try client(checks: ["nightly-prune"]).ask(now: now).checks,
                       [ServerCheck(name: "nightly-prune", status: .unknown)])
    }

    /// The helper asks and knows nothing of the asking before. The menu bar item puts the two together.
    func testAFailedAskingKeepsWhatWasKnownAndSaysSinceWhen() throws {
        try web.answer("GET", path, fixture: "healthchecks-checks")
        let good = try client().ask(now: now).following(nil)
        XCTAssertEqual(good.checks.count, 3)

        web.answer("GET", path, status: 401)
        let first = try client().ask(now: now.addingTimeInterval(900)).following(good)
        XCTAssertEqual(first.checks, good.checks)
        XCTAssertEqual(first.asked, now)
        XCTAssertEqual(first.askFailed, now.addingTimeInterval(900))
        XCTAssertEqual(first.failedText, "Healthchecks answered 401")

        // A second failure keeps the time of the first.
        web.noAnswer("GET", path)
        let second = try client().ask(now: now.addingTimeInterval(1800)).following(first)
        XCTAssertEqual(second.askFailed, now.addingTimeInterval(900))
        XCTAssertEqual(second.failedText, "Healthchecks wasn't reached: no answer in time")

        // A redirect is no answer either: the key doesn't follow it.
        web.answer("GET", path, status: 302)
        XCTAssertEqual(try client().ask(now: now.addingTimeInterval(1900)).following(second).failedText, "Healthchecks answered 302")

        try web.answer("GET", path, fixture: "healthchecks-checks")
        let again = try client().ask(now: now.addingTimeInterval(2700)).following(second)
        XCTAssertNil(again.askFailed)
        XCTAssertNil(again.failedText)
        XCTAssertEqual(again.asked, now.addingTimeInterval(2700))
    }

    func testAFirstAskingThatFailsHasNoChecks() throws {
        web.answer("GET", path, status: 200, body: "not json")
        let results = try client().ask(now: now).following(nil)
        XCTAssertNil(results.asked)
        XCTAssertEqual(results.askFailed, now)
        XCTAssertTrue(results.checks.isEmpty)
    }

    func testWithoutItsKeyNothingIsAsked() throws {
        home.secrets[.healthchecksKey] = nil
        let results = try client().ask(now: now)
        XCTAssertEqual(results, .failed("no key for Healthchecks: it isn't in the keychain", now: now))
        XCTAssertTrue(web.requests.isEmpty)
    }

    /// What the helper prints, the menu bar item reads back whole.
    func testTheAnswerThereAndBack() throws {
        try web.answer("GET", path, fixture: "healthchecks-checks")
        let good = try client(checks: ["full-read", "never-ran", "not-listed"]).ask(now: now)
        XCTAssertEqual(ServerResults(json: good.json()), good)
        XCTAssertFalse(String(decoding: good.json(), as: UTF8.self).contains("\n"))
        let failed = ServerResults.failed("no answer", now: now)
        XCTAssertEqual(ServerResults(json: failed.json()), failed)
        XCTAssertNil(ServerResults(json: Data()))
        XCTAssertNil(ServerResults(json: Data("the settings have a mistake\n".utf8)))
    }

    func testWhenHealthchecksIsAskedAgain() throws {
        let settings = try XCTUnwrap(try home.settings().healthchecks)
        var other = settings
        other.checks = ["another"]
        func due(_ last: Settings.Healthchecks?, minutesAgo: Double?, opened: Bool = false) -> Bool {
            HealthchecksClient.isDue(settings: settings, lastSettings: last, lastTried: minutesAgo.map { now.addingTimeInterval(-$0 * 60) },
                                     now: now, opened: opened)
        }
        XCTAssertTrue(due(nil, minutesAgo: nil))
        XCTAssertFalse(due(settings, minutesAgo: 14.9))
        XCTAssertTrue(due(settings, minutesAgo: 15))
        // When the menu is opened, an answer older than a minute is asked for again.
        XCTAssertFalse(due(settings, minutesAgo: 0.9, opened: true))
        XCTAssertTrue(due(settings, minutesAgo: 1, opened: true))
        // Changed settings are asked with at once.
        XCTAssertTrue(due(other, minutesAgo: 0.1))
    }

    func testAKeyThatAnAnswerHandsBackIsTakenOut() throws {
        web.answer("GET", path, status: 403, body: #"{"message": "the key made-up-read-key may not read"}"#)
        XCTAssertEqual(try client().ask(now: now).failedText, "Healthchecks answered 403: the key <key> may not read")
    }
}
