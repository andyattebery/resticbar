import XCTest
@testable import ResticBarCore

/// Against what a real Grafana answered, recorded by scripts/record-grafana-fixtures.sh.
final class GrafanaClientTests: XCTestCase {
    private var home: TestHome!
    private var web: FakeWeb!
    private let api = "/api/alertmanager/grafana/api/v2"
    private let recordedComment = "Backups paused in ResticBar on example-mac until 2026-01-08 15:00 UTC"

    override func setUpWithError() throws {
        home = try TestHome()
        web = FakeWeb()
        try home.writeSettings(try home.settingsWithServices())
    }

    override func tearDown() {
        home.remove()
    }

    private func client() throws -> GrafanaClient {
        GrafanaClient(settings: try XCTUnwrap(try home.settings().grafana), secrets: home.secrets, transport: web)
    }

    /// The identifier of the silence in the recordings, which changes with every recording.
    private func recordedId() throws -> String {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try fixtureData("grafana-silence-made.json")) as? [String: Any])
        return try XCTUnwrap(object["silenceID"] as? String)
    }

    func testMakingASilence() throws {
        try web.answer("POST", "\(api)/silences", fixture: "grafana-silence-made")
        let from = at("2026-01-05T15:00:00Z"), to = at("2026-01-08T17:00:00Z")
        let made = try client().makeSilence(from: from, to: to, comment: "a comment").get()
        XCTAssertEqual(made, GrafanaClient.Silence(id: try recordedId(), endsAt: to))

        let request = try XCTUnwrap(web.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.absoluteString, "https://grafana.example.com/api/alertmanager/grafana/api/v2/silences")
        XCTAssertEqual(request.headers, ["Authorization": "Bearer made-up-grafana-token", "Content-Type": "application/json"])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["matchers", "startsAt", "endsAt", "createdBy", "comment"])
        XCTAssertEqual(body["startsAt"] as? String, "2026-01-05T15:00:00Z")
        XCTAssertEqual(body["endsAt"] as? String, "2026-01-08T17:00:00Z")
        XCTAssertEqual(body["createdBy"] as? String, "ResticBar")
        XCTAssertEqual(body["comment"] as? String, "a comment")
        let matcher = try XCTUnwrap((body["matchers"] as? [[String: Any]])?.first)
        XCTAssertEqual(matcher["name"] as? String, "__alert_rule_uid__")
        XCTAssertEqual(matcher["value"] as? String, "no-new-backups")
        XCTAssertEqual(matcher["isRegex"] as? Bool, false)
        XCTAssertEqual(matcher["isEqual"] as? Bool, true)
    }

    func testAWrongTokenIsAFailureWithoutTheToken() throws {
        try web.answer("POST", "\(api)/silences", fixture: "grafana-wrong-token")
        guard case .failure(let failure) = try client().makeSilence(from: Date(), to: Date(), comment: "c") else { return XCTFail("401 has to fail") }
        XCTAssertEqual(failure.text, "Grafana answered 401: Invalid API key")
        XCTAssertEqual(failure.status, 401)
        XCTAssertFalse(failure.text.contains("made-up-grafana-token"))
    }

    func testNoAnswerAndNoToken() throws {
        web.noAnswer("POST", "\(api)/silences")
        guard case .failure(let failure) = try client().makeSilence(from: Date(), to: Date(), comment: "c") else { return XCTFail() }
        XCTAssertEqual(failure.text, "Grafana wasn't reached: no answer in time")
        let client = try client()
        home.secrets.isLocked = true
        guard case .failure(let locked) = client.makeSilence(from: Date(), to: Date(), comment: "c") else { return XCTFail() }
        XCTAssertEqual(locked, WebFailure("no token for Grafana: the keychain is locked"))
        XCTAssertEqual(web.requests.count, 1)
    }

    func testFindingASilenceByItsComment() throws {
        try web.answer("GET", "\(api)/silences", fixture: "grafana-silences-list")
        let found = try XCTUnwrap(try client().findSilences(comment: recordedComment).get().first)
        XCTAssertEqual(found.id, try recordedId())
        XCTAssertGreaterThan(found.endsAt, at("2026-01-01T00:00:00Z"))

        try web.answer("GET", "\(api)/silences", fixture: "grafana-silences-list")
        XCTAssertEqual(try client().findSilences(comment: "another comment").get(), [])
    }

    func testAnExpiredSilenceIsNotFoundAndTheOneThatEndsLastIs() throws {
        let list = """
            [{"id": "aaaa-1", "comment": "c", "endsAt": "2026-01-06T11:00:00.000Z", "status": {"state": "expired"}},
             {"id": "bbbb-2", "comment": "c", "endsAt": "2026-01-06T12:00:00.000Z", "status": {"state": "active"}},
             {"id": "cccc-3", "comment": "c", "endsAt": "2026-01-06T13:00:00.000Z", "status": {"state": "pending"}},
             {"id": "dddd-4", "comment": "other", "endsAt": "2026-01-06T14:00:00.000Z", "status": {"state": "active"}}]
            """
        web.answer("GET", "\(api)/silences", status: 200, body: list)
        // Every one that isn't expired, the one that ends last first.
        XCTAssertEqual(try client().findSilences(comment: "c").get(), [GrafanaClient.Silence(id: "cccc-3", endsAt: at("2026-01-06T13:00:00Z")),
                                                                       GrafanaClient.Silence(id: "bbbb-2", endsAt: at("2026-01-06T12:00:00Z"))])
        web.answer("GET", "\(api)/silences", status: 200, body: #"[{"id": "aaaa-1", "comment": "c", "endsAt": "2026-01-06T11:00:00.000Z", "status": {"state": "expired"}}]"#)
        XCTAssertEqual(try client().findSilences(comment: "c").get(), [])
    }

    func testOnlyAListIsAnAnswerToTheLookForASilence() throws {
        // "None" has to mean that Grafana was asked and has none. A refusal doesn't say that.
        for refusal in [401, 403] {
            web.answer("GET", "\(api)/silences", status: refusal, body: #"{"message": "no"}"#)
            guard case .failure(let failure) = try client().findSilences(comment: "c") else { return XCTFail("\(refusal) has to fail") }
            XCTAssertEqual(failure, WebFailure("Grafana answered \(refusal): no", status: refusal))
        }
        web.answer("GET", "\(api)/silences", status: 200, body: "[]")
        XCTAssertEqual(try client().findSilences(comment: "c").get(), [])
        web.noAnswer("GET", "\(api)/silences")
        guard case .failure(let none) = try client().findSilences(comment: "c") else { return XCTFail("no answer has to fail") }
        XCTAssertNil(none.status)
        // A gateway's error says nothing about what Grafana has: no silence is made on a guess.
        web.answer("GET", "\(api)/silences", status: 502)
        guard case .failure(let failure) = try client().findSilences(comment: "c") else { return XCTFail("502 has to fail") }
        XCTAssertEqual(failure.text, "Grafana answered 502")
        web.answer("GET", "\(api)/silences", status: 200, body: "not a list")
        guard case .failure = try client().findSilences(comment: "c") else { return XCTFail("an answer that isn't a list has to fail") }
    }

    func testATokenThatAnAnswerHandsBackIsTakenOut() throws {
        web.answer("POST", "\(api)/silences", status: 400, body: #"{"message": "bad token made-up-grafana-token here"}"#)
        guard case .failure(let failure) = try client().makeSilence(from: Date(), to: Date(), comment: "c") else { return XCTFail() }
        XCTAssertEqual(failure.text, "Grafana answered 400: bad token <key> here")
    }

    func testEndingASilence() throws {
        let id = try recordedId()
        try web.answer("DELETE", "\(api)/silence/\(id)", fixture: "grafana-silence-ended")
        XCTAssertNoThrow(try client().endSilence(id: id).get())
        XCTAssertEqual(web.asked, ["DELETE \(api)/silence/\(id)"])
        XCTAssertEqual(web.requests.first?.headers, ["Authorization": "Bearer made-up-grafana-token"])
    }

    func testEndingOneThatWasEndedAlreadyAndOneThatNeverWas() throws {
        let id = try recordedId()
        try web.answer("DELETE", "\(api)/silence/\(id)", fixture: "grafana-silence-ended-again")
        try web.answer("GET", "\(api)/silence/\(id)", fixture: "grafana-silence-expired")
        XCTAssertNoThrow(try client().endSilence(id: id).get())

        let nobody = "00000000-0000-4000-8000-000000000000"
        try web.answer("DELETE", "\(api)/silence/\(nobody)", fixture: "grafana-silence-unknown")
        try web.answer("GET", "\(api)/silence/\(nobody)", fixture: "grafana-silence-unknown-read")
        XCTAssertNoThrow(try client().endSilence(id: nobody).get())
    }

    func testADeleteThatFailedIsReadAfterwards() throws {
        let id = try recordedId()
        // Refused, and the silence has expired meanwhile: ended.
        web.answer("DELETE", "\(api)/silence/\(id)", status: 500)
        try web.answer("GET", "\(api)/silence/\(id)", fixture: "grafana-silence-expired")
        XCTAssertNoThrow(try client().endSilence(id: id).get())
        // Refused, and it is still active: not ended, with the DELETE's words.
        web.answer("DELETE", "\(api)/silence/\(id)", status: 403, body: #"{"message": "not yours"}"#)
        try web.answer("GET", "\(api)/silence/\(id)", fixture: "grafana-silence-active")
        guard case .failure(let failure) = try client().endSilence(id: id) else { return XCTFail("a silence that is still active isn't ended") }
        XCTAssertEqual(failure.text, "Grafana answered 403: not yours")
        // Refused, and the read gets no answer.
        web.answer("DELETE", "\(api)/silence/\(id)", status: 500)
        guard case .failure = try client().endSilence(id: id) else { return XCTFail() }
    }

    func testNotFoundCountsOnlyInGrafanasOwnWords() throws {
        // Something in front of Grafana answers 404 for everything while Grafana is away. The silence may well stand.
        web.answer("DELETE", "\(api)/silence/long-1", status: 404, body: "404 page not found")
        web.answer("GET", "\(api)/silence/long-1", status: 404, body: "404 page not found")
        guard case .failure(let failure) = try client().endSilence(id: "long-1") else { return XCTFail("a 404 from anything isn't 'gone'") }
        XCTAssertEqual(failure, WebFailure("Grafana answered 404", status: 404))
        web.answer("DELETE", "\(api)/silence/long-1", status: 404, body: #"{"message": "no such page"}"#)
        web.answer("GET", "\(api)/silence/long-1", status: 404, body: #"{"message": "no such page"}"#)
        guard case .failure = try client().endSilence(id: "long-1") else { return XCTFail("a 404 without Grafana's own mark isn't 'gone'") }
    }

    func testAnIdentifierThatIsNotOneNeverReachesAnAddress() throws {
        XCTAssertNoThrow(try client().endSilence(id: "../../admin").get())
        XCTAssertNoThrow(try client().endSilence(id: "").get())
        XCTAssertTrue(web.requests.isEmpty)
    }

    /// Only Grafana's own 200 ends a silence. One from something in front of it, as a sign-in page, is followed
    /// by a read like any other answer.
    func testA200ThatIsNotGrafanasIsReadAfterwards() throws {
        web.answer("DELETE", "\(api)/silence/long-1", status: 200, body: "<html><title>Sign in</title></html>")
        web.answer("GET", "\(api)/silence/long-1", status: 200, body: "<html><title>Sign in</title></html>")
        guard case .failure = try client().endSilence(id: "long-1") else { return XCTFail("a page ended a silence") }
        XCTAssertEqual(web.asked, ["DELETE \(api)/silence/long-1", "GET \(api)/silence/long-1"])
        web.answer("DELETE", "\(api)/silence/long-1", status: 200, body: "")
        web.answer("GET", "\(api)/silence/long-1", status: 200, body: #"{"status": {"state": "expired"}}"#)
        XCTAssertNoThrow(try client().endSilence(id: "long-1").get())
    }

    /// The edges of what counts as an answer, one after the other.
    func testTheEdgesOfWhatCountsAsAnAnswer() throws {
        // A list counts only with 200.
        web.answer("GET", "\(api)/silences", status: 203, body: "[]")
        guard case .failure = try client().findSilences(comment: recordedComment) else { return XCTFail("a 203 was a list") }
        // A making counts with any 2xx that names the silence, and not without the name.
        web.answer("POST", "\(api)/silences", status: 201, body: #"{"silenceID": "made-1"}"#)
        XCTAssertEqual(try client().makeSilence(from: Date(), to: Date().addingTimeInterval(60), comment: "c").get().id, "made-1")
        web.answer("POST", "\(api)/silences", status: 202, body: #"{"silenceID": ""}"#)
        guard case .failure(let noName) = try client().makeSilence(from: Date(), to: Date(), comment: "c") else { return XCTFail("no name") }
        XCTAssertEqual(noName.status, 202)
        web.answer("POST", "\(api)/silences", status: 300, body: #"{"silenceID": "made-2"}"#)
        guard case .failure = try client().makeSilence(from: Date(), to: Date(), comment: "c") else { return XCTFail("a 300 made one") }
        // An ending counts with 200 alone. After a 204 the silence is read: expired is good, active isn't.
        web.answer("DELETE", "\(api)/silence/a-1", status: 204)
        web.answer("GET", "\(api)/silence/a-1", status: 200, body: #"{"status": {"state": "expired"}}"#)
        XCTAssertNoThrow(try client().endSilence(id: "a-1").get())
        web.answer("DELETE", "\(api)/silence/a-1", status: 204)
        web.answer("GET", "\(api)/silence/a-1", status: 200, body: #"{"status": {"state": "active"}}"#)
        guard case .failure = try client().endSilence(id: "a-1") else { return XCTFail("an active silence counted as ended") }
        // "Expired" counts only with 200, and "not found" only with 404.
        web.answer("DELETE", "\(api)/silence/a-1", status: 500)
        web.answer("GET", "\(api)/silence/a-1", status: 500, body: #"{"status": {"state": "expired"}}"#)
        guard case .failure = try client().endSilence(id: "a-1") else { return XCTFail("a 500 counted as expired") }
        web.answer("DELETE", "\(api)/silence/a-1", status: 500)
        web.answer("GET", "\(api)/silence/a-1", status: 200, body: #"{"messageId": "alerting.notifications.silences.notFound"}"#)
        guard case .failure = try client().endSilence(id: "a-1") else { return XCTFail("a 200 counted as not found") }
        // Without an answer to the ending, the silence isn't read: Grafana isn't there to be asked.
        web.noAnswer("DELETE", "\(api)/silence/a-1")
        guard case .failure = try client().endSilence(id: "a-1") else { return XCTFail("no answer counted as ended") }
        XCTAssertEqual(web.asked.last, "DELETE \(api)/silence/a-1")
    }
}
