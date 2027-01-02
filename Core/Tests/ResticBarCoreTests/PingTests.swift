import XCTest
@testable import ResticBarCore

final class PingTests: XCTestCase {
    private let url = URL(string: "https://ping.example.com/abc?rid=7")!

    private func answer(_ status: Int, _ body: String = "") -> String? {
        let web = FakeWeb()
        web.answer("GET", "/abc", status: status, body: body)
        let why = Ping.send(url, transport: web)
        // The URL as it is, and nothing with it.
        XCTAssertEqual(web.requests, [WebRequest(method: "GET", url: url)])
        return why
    }

    func testWhichAnswersAreGood() {
        for (status, body) in [(200, "OK"), (200, ""), (204, ""), (200, "{\"ok\":true}"), (201, "x"), (200, "OK (rate limited)")] {
            XCTAssertNil(answer(status, body), "\(status) \(body)")
        }
        // Healthchecks says 200 to an address that no check has.
        XCTAssertEqual(answer(200, "OK (not found)"), "check not found")
        XCTAssertEqual(answer(200, "OK (not found)\n"), "check not found")
        // A redirect isn't followed: it is the answer.
        XCTAssertEqual(answer(301), "server returned 301")
        XCTAssertEqual(answer(404, "not found: https://ping.example.com/abc"), "server returned 404")
        XCTAssertEqual(answer(500), "server returned 500")
    }

    func testNoAnswer() {
        let web = FakeWeb()
        web.noAnswer("GET", "/abc")
        XCTAssertEqual(Ping.send(url, transport: web), "timed out")
    }

    func testWhatCanBeAPingURL() {
        for text in ["https://hc.example.com/ping/0f1e2d3c", "https://kuma.example.com/api/push/x?status=up&msg=OK", "https://192.0.2.10:8443/x", "https://example.com"] {
            XCTAssertEqual(Ping.url(text)?.absoluteString, text)
        }
        for text in ["", "http://example.com/x", "example.com/x", "https://", "https:///x", "https://example.com/x#y", "https://example.com/#", "ftp://example.com/x", "file:///x"] {
            XCTAssertNil(Ping.url(text), text)
        }
    }
}
