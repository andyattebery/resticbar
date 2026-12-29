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
