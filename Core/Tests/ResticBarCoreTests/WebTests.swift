import XCTest
@testable import ResticBarCore

final class WebTests: XCTestCase {
    func testAFormEncodesEverythingButTheUnreservedCharacters() {
        let data = Web.form([("title", "Backup failed: Home"), ("message", "a&b=c é ~-._"), ("n", "1")])
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       "title=Backup%20failed%3A%20Home&message=a%26b%3Dc%20%C3%A9%20~-._&n=1")
    }

    func testAnAddressIsTheSameWithAndWithoutASlashAtTheBasesEnd() {
        let without = Web.address(URL(string: "https://checks.example.com")!, "/api/v3/checks/")
        let with = Web.address(URL(string: "https://checks.example.com/")!, "/api/v3/checks/")
        XCTAssertEqual(without.absoluteString, "https://checks.example.com/api/v3/checks/")
        XCTAssertEqual(with, without)
        XCTAssertEqual(Web.address(URL(string: "https://example.com/grafana/")!, "/api/x").absoluteString, "https://example.com/grafana/api/x")
    }

    func testAKeyIsReadWithoutTheWhiteSpaceAroundIt() throws {
        let home = try TestHome()
        defer { home.remove() }
        let file = home.root.appendingPathComponent("secrets/key").path
        try Data("  made-up-key\n\n".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertEqual(Web.key(fromFile: file), "made-up-key")
        try Data("\n".utf8).write(to: URL(fileURLWithPath: file))
        XCTAssertNil(Web.key(fromFile: file))
        XCTAssertNil(Web.key(fromFile: file + "-not-there"))
    }

    func testTheWordsForAnAnswer() {
        XCTAssertEqual(Web.words(for: WebAnswer(status: 500), from: "Grafana"), "Grafana answered 500")
        XCTAssertEqual(Web.words(for: WebAnswer(status: 401, body: Data(#"{"message":"Invalid API key"}"#.utf8)), from: "Grafana"),
                       "Grafana answered 401: Invalid API key")
        XCTAssertEqual(Web.words(for: WebAnswer(status: 400, body: Data(#"{"errors":["one","two"],"status":0}"#.utf8)), from: "Pushover"),
                       "Pushover answered 400: one; two")
        let long = String(repeating: "x", count: 500)
        let words = Web.words(for: WebAnswer(status: 400, body: Data("{\"message\":\"\(long)\"}".utf8)), from: "Grafana")
        XCTAssertEqual(words.count, "Grafana answered 400: ".count + Web.maxWords)
    }

    func testATimeIsReadWithAndWithoutAFraction() {
        XCTAssertEqual(Web.time("2026-01-04T08:34:10+00:00"), at("2026-01-04T08:34:10Z"))
        XCTAssertEqual(Web.time("2026-01-04T08:34:10.000Z"), at("2026-01-04T08:34:10Z"))
        XCTAssertNil(Web.time("yesterday"))
        XCTAssertEqual(Web.text(at("2026-01-04T08:34:10Z")), "2026-01-04T08:34:10Z")
    }
}
