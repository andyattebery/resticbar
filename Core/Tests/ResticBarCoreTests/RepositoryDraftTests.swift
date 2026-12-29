import XCTest
@testable import ResticBarCore

final class RepositoryDraftTests: XCTestCase {
    func testAnAddressInParts() {
        let cases: [(String, String, String, String)] = [
            ("rest:http://example-mac:secret@backup.example.com:8000/example-mac/", "rest:http://backup.example.com:8000/example-mac/", "example-mac", "secret"),
            ("rest:https://alex@h/", "rest:https://h/", "alex", ""), ("rest:https://a:b%40c%3A@h", "rest:https://h", "a", "b@c:"), ("rest:https://a:b@c@h/x@y", "rest:https://h/x@y", "a", "b@c"),
            ("rest:https://h:8000/x@y", "rest:https://h:8000/x@y", "", ""), ("sftp:alex@host:/srv", "sftp:alex@host:/srv", "", ""), ("sftp://alex:x@host//srv", "sftp://alex:x@host//srv", "", ""),
            ("/Volumes/a", "/Volumes/a", "", ""), ("s3:https://s3.example.com/x", "s3:https://s3.example.com/x", "", ""), ("", "", "", "")]
        for (text, address, user, password) in cases {
            let parts = RepositoryAddress(text)
            XCTAssertEqual([parts.address, parts.user, parts.password], [address, user, password], text)
            // Put together again it means the same.
            XCTAssertEqual(RepositoryAddress(parts.text), parts, text)
        }
        XCTAssertEqual(RepositoryAddress("rest:http://example-mac:secret@h/").text, "rest:http://example-mac:secret@h/")
        XCTAssertEqual(RepositoryAddress("rest:https://a:b%40c@h/").text, "rest:https://a:b%40c@h/")
        XCTAssertTrue(RepositoryAddress("rest:https://h/").takesLogin)
        XCTAssertFalse(RepositoryAddress("sftp:a@h:/x").takesLogin)
        // A login means nothing in another kind of address.
        var other = RepositoryAddress("rest:https://a:b@h/")
        other.address = "/Volumes/a"
        XCTAssertEqual(other.text, "/Volumes/a")
        other.address = "s3:https://s3.example.com/x"
        XCTAssertEqual(other.text, "s3:https://s3.example.com/x")
    }

    func testAPastedAddressWithALogin() {
        var parts = RepositoryAddress("rest:http://old:one@h/")
        parts.address = " rest:https://new:two@other.example.com/\n"
        parts.split()
        XCTAssertEqual([parts.address, parts.user, parts.password], ["rest:https://other.example.com/", "new", "two"])
        parts.address = "rest:https://third.example.com/"
        parts.split()
        XCTAssertEqual([parts.user, parts.password], ["new", "two"])
    }

    func testOnlyWhatDiffersIsHandedOver() {
        let saved = RepositoryDraft(address: "rest:http://a:b@h/", password: "p", host: "example-mac")
        XCTAssertFalse(saved.isChanged)
        XCTAssertEqual(saved.new(anyway: false), .init())
        var draft = saved
        draft.address.password = "new"
        XCTAssertEqual(draft.new(anyway: true), .init(address: "rest:http://a:new@h/", anyway: true))
        draft = saved
        draft.password = "q"
        draft.host = " other "
        XCTAssertTrue(draft.hostChanged)
        XCTAssertEqual(draft.new(anyway: false), .init(password: "q", host: "other"))
        draft = saved
        draft.host = "example-mac "
        XCTAssertFalse(draft.isChanged)
        // What was there can't be emptied, but for the login.
        for empty in [\RepositoryDraft.password, \.host, \.address.address] {
            draft = saved
            draft[keyPath: empty] = ""
            XCTAssertTrue(draft.isChanged)
            XCTAssertFalse(draft.isComplete)
        }
        draft = saved
        (draft.address.user, draft.address.password) = ("", "")
        XCTAssertTrue(draft.isComplete)
        XCTAssertEqual(draft.new(anyway: false).address, "rest:http://h/")
    }

    /// The keychain gave neither: an empty field leaves the saved one alone.
    func testWhatIsNotKnown() {
        var draft = RepositoryDraft(address: nil, password: nil, host: "example-mac")
        XCTAssertTrue(draft.isComplete)
        XCTAssertFalse(draft.isChanged)
        draft.host = "other"
        XCTAssertEqual(draft.new(anyway: false), .init(host: "other"))
        draft.password = "p"
        XCTAssertEqual(draft.new(anyway: false), .init(password: "p", host: "other"))
    }
}
