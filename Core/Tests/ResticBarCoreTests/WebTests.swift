import XCTest
@testable import ResticBarCore

final class WebTests: XCTestCase {
    func testAFormEncodesEverythingButTheUnreservedCharacters() {
        let data = Web.form([("title", "Backup failed: Home"), ("message", "a&b=c é ~-._"), ("n", "1")])
        XCTAssertEqual(String(decoding: data, as: UTF8.self),
                       "title=Backup%20failed%3A%20Home&message=a%26b%3Dc%20%C3%A9%20~-._&n=1")
    }

    func testTheWordsForAnAnswer() {
        XCTAssertEqual(Web.words(for: WebAnswer(status: 500), from: "Pushover"), "Pushover answered 500")
        XCTAssertEqual(Web.words(for: WebAnswer(status: 401, body: Data(#"{"message":"Invalid API key"}"#.utf8)), from: "Pushover"),
                       "Pushover answered 401: Invalid API key")
        XCTAssertEqual(Web.words(for: WebAnswer(status: 400, body: Data(#"{"errors":["one","two"],"status":0}"#.utf8)), from: "Pushover"),
                       "Pushover answered 400: one; two")
        let long = String(repeating: "x", count: 500)
        let words = Web.words(for: WebAnswer(status: 400, body: Data("{\"message\":\"\(long)\"}".utf8)), from: "Pushover")
        XCTAssertEqual(words.count, "Pushover answered 400: ".count + Web.maxWords)
    }

    /// Neither a key nor a ping goes on to another address. No request is sent for this.
    func testARedirectIsNotFollowed() throws {
        let transport = SystemWebTransport(), from = try XCTUnwrap(URL(string: "https://ping.example.com/a")), to = try XCTUnwrap(URL(string: "https://other.example.com/b"))
        let answer = try XCTUnwrap(HTTPURLResponse(url: from, statusCode: 301, httpVersion: nil, headerFields: ["Location": to.absoluteString]))
        var asked = 0, next: URLRequest?
        transport.urlSession(URLSession.shared, task: URLSession.shared.dataTask(with: from), willPerformHTTPRedirection: answer, newRequest: URLRequest(url: to)) {
            asked += 1
            next = $0
        }
        XCTAssertEqual(asked, 1)
        XCTAssertNil(next)
    }

    /// They stand in the log, and below a ping URL in the settings window. None names an address.
    func testTheWordsForNoAnswer() {
        let words: [(URLError.Code, String)] = [
            (.timedOut, "timed out"), (.cannotFindHost, "server not found"), (.dnsLookupFailed, "server not found"), (.cannotConnectToHost, "connection refused"),
            (.notConnectedToInternet, "no network connection"), (.networkConnectionLost, "no network connection"), (.serverCertificateUntrusted, "secure connection failed"),
            (.badServerResponse, "no response (URL error -1011)")]
        for (code, text) in words { XCTAssertEqual(SystemWebTransport.words(for: URLError(code)), text) }
        XCTAssertEqual(SystemWebTransport.words(for: nil), "no response")
    }
}
