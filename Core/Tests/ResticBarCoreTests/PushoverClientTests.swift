import XCTest
@testable import ResticBarCore

final class PushoverClientTests: XCTestCase {
    private var home: TestHome!
    private var web: FakeWeb!
    private let path = "/1/messages.json"
    private let time = at("2026-01-05T15:04:10Z")

    override func setUpWithError() throws {
        home = try TestHome()
        web = FakeWeb()
        try home.writeSettings(try home.settingsWithServices())
    }

    override func tearDown() {
        home.remove()
    }

    private func client() throws -> PushoverClient {
        PushoverClient(settings: try XCTUnwrap(try home.settings().pushover), transport: web)
    }

    func testTheRequest() throws {
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(try client().send(title: "Backup failed: Home", text: "2 files couldn't be read.", time: time), .sent)
        let request = try XCTUnwrap(web.requests.first)
        XCTAssertEqual(web.requests.count, 1)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.url.absoluteString, "https://api.pushover.net/1/messages.json")
        XCTAssertEqual(request.headers, ["Content-Type": "application/x-www-form-urlencoded"])
        XCTAssertEqual(FakeWeb.fields(request), ["token": "made-up-token-123", "user": "made-up-user-456", "title": "Backup failed: Home",
                                                 "message": "2 files couldn't be read.", "timestamp": "1767625450"])
    }

    func testALongTitleAndTextAreCut() throws {
        try web.answer("POST", path, fixture: "pushover-sent")
        _ = try client().send(title: String(repeating: "t", count: 300), text: String(repeating: "m", count: 2000), time: time)
        let fields = FakeWeb.fields(try XCTUnwrap(web.requests.first))
        XCTAssertEqual(fields["title"]?.count, 250)
        XCTAssertEqual(fields["message"]?.count, 1024)
    }

    func testEachKindOfAnswer() throws {
        try web.answer("POST", path, fixture: "pushover-refused")
        XCTAssertEqual(try client().send(title: "t", text: "m", time: time), .refused("Pushover answered 400: application token is invalid"))
        // 200 without "status": 1 isn't a sent message.
        web.answer("POST", path, status: 200, body: #"{"status":0}"#)
        XCTAssertEqual(try client().send(title: "t", text: "m", time: time), .notNow("Pushover answered 200"))
        web.answer("POST", path, status: 429)
        XCTAssertEqual(try client().send(title: "t", text: "m", time: time), .notNow("Pushover answered 429"))
        web.answer("POST", path, status: 500)
        XCTAssertEqual(try client().send(title: "t", text: "m", time: time), .notNow("Pushover answered 500"))
        web.noAnswer("POST", path)
        XCTAssertEqual(try client().send(title: "t", text: "m", time: time), .notNow("Pushover wasn't reached: no answer in time"))
    }

    func testAnEmptyKeyFileSendsNothing() throws {
        let client = try client()
        try home.key("pushover-token", "\n")
        guard case .notNow = client.send(title: "t", text: "m", time: time) else { return XCTFail("an empty key file has to be 'not now'") }
        XCTAssertTrue(web.requests.isEmpty)
    }
}
