import XCTest
@testable import ResticBarCore

final class BackupItemTests: XCTestCase {
    private let notes = "/private/tmp/resticbar-fixtures-restore/data/notes"

    private func items(_ fixture: String) throws -> [BackupItem] { try fixtureLines(fixture).compactMap { BackupItem(line: $0) } }

    func testATimeToTheNanosecond() {
        XCTAssertEqual(FileTime("2026-01-05T15:00:03.123456789-06:00"), FileTime(seconds: 1_767_646_803, nanoseconds: 123_456_789))
        XCTAssertEqual(FileTime("2026-01-05T21:00:03.5Z"), FileTime(seconds: 1_767_646_803, nanoseconds: 500_000_000))
        XCTAssertEqual(FileTime("2026-01-05T21:00:03Z"), FileTime(seconds: 1_767_646_803, nanoseconds: 0))
        XCTAssertEqual(FileTime("1969-12-31T23:59:59.25+00:00"), FileTime(seconds: -1, nanoseconds: 250_000_000))
        // Against the system's own calendar, over leap years and both signs of a zone.
        let formatter = ISO8601DateFormatter()
        for text in ["2024-02-29T12:00:00Z", "2100-03-01T00:00:00Z", "2000-12-31T23:59:59Z", "2026-07-01T00:30:00+05:30", "1970-01-01T00:00:00Z"] {
            XCTAssertEqual(FileTime(text)?.seconds, formatter.date(from: text).map { Int($0.timeIntervalSince1970) }, text)
        }
        for text in ["", "yesterday", "2026-01-05", "2026-01-05T15:00:03", "2026-01-05T15:00:03.-06:00", "2026-13-05T15:00:03Z", "2026-01-05T15:00:03Zx"] {
            XCTAssertNil(FileTime(text), text)
        }
    }

    func testEveryItemOfARecordedListingIsRead() throws {
        let read = try items("ls-recursive.stdout")
        let kinds = Dictionary(uniqueKeysWithValues: read.map { (PathText.relative($0.path, to: notes) ?? "", $0.kind) })
        XCTAssertEqual(read.count, 25)
        XCTAssertEqual(Set(kinds.filter { $0.value == .folder }.keys), ["", "/drafts", "/empty", "/archive [old]"])
        XCTAssertEqual(kinds.filter { $0.value == .link }.map { $0.key }, ["/link"])
        for name in ["a [1].txt", "star*.txt", "q?.txt", #"back\slash.txt"#, "with space.txt", "cödé.txt", "cafe\u{301}.txt", "quote\".txt", "brace{].txt"] {
            XCTAssertEqual(kinds["/" + name], .file, name)
        }
        let plain = try XCTUnwrap(read.first { $0.path == notes + "/plain.txt" })
        XCTAssertEqual(plain.size, 18)
        // The date has more than whole seconds, and is kept as restic wrote it.
        XCTAssertGreaterThan(try XCTUnwrap(plain.modified.flatMap(FileTime.init)).nanoseconds, 0)
        XCTAssertNotNil(plain.changed.flatMap(FileTime.init))
        XCTAssertNil(read.first { $0.kind == .link }?.size)
        XCTAssertNil(read.first { $0.kind == .folder }?.size)
    }

    func testASocketAndOtherKinds() {
        func item(_ type: String) -> BackupItem? { BackupItem(line: #"{"message_type":"node","path":"/a","type":"\#(type)"}"#) }
        XCTAssertEqual(item("socket")?.isSocket, true)
        XCTAssertEqual(item("fifo")?.kind, .other)
        XCTAssertEqual(item("fifo")?.isSocket, false)
        XCTAssertEqual(item("file")?.size, 0)
        XCTAssertNil(BackupItem(line: #"{"message_type":"snapshot","id":"0123abcd"}"#))
        XCTAssertNil(BackupItem(line: "no JSON"))
    }

    func testPaths() {
        XCTAssertEqual(PathText.parent("/a/b"), "/a")
        XCTAssertEqual(PathText.parent("/a"), "/")
        XCTAssertEqual(PathText.name("/a/b c"), "b c")
        XCTAssertEqual(PathText.relative("/a/b/c", to: "/a"), "/b/c")
        XCTAssertEqual(PathText.relative("/a/b", to: "/"), "/a/b")
        XCTAssertNil(PathText.relative("/ab", to: "/a"))
        XCTAssertNil(PathText.relative("/a", to: "/a"))
        XCTAssertEqual(PathText.clean("/a/b/"), "/a/b")
        XCTAssertEqual(PathText.clean("/"), "/")
        for path in ["a", "", "/a//b", "/a/../b", "/./a", "//"] { XCTAssertNil(PathText.clean(path), path) }
        // In Swift "/" and an accent after it are one character.
        XCTAssertEqual(PathText.parts("/way/\u{301}x/f"), ["way", "\u{301}x", "f"])
        XCTAssertNil(PathText.clean("/a/../\u{301}x"))
        XCTAssertEqual(PathText.clean("/\u{301}x/"), "/\u{301}x")
        XCTAssertEqual(PathText.join("/a", "/\u{301}x"), "/a/\u{301}x")
        XCTAssertEqual(PathText.relative("/a/\u{301}x", to: "/a"), "/\u{301}x")
        XCTAssertEqual(PathText.batches(["aaaa", "bbbb", "cccc"], bytes: 40), [["aaaa", "bbbb"], ["cccc"]])
        XCTAssertEqual(PathText.batches([]), [])
    }

    // MARK: - taking a search's answer apart

    private func parts(_ data: Data, cutAt size: Int) -> (parts: [MatchSplitter.Part], hadText: Bool) {
        var splitter = MatchSplitter(), parts: [MatchSplitter.Part] = []
        for start in stride(from: 0, to: data.count, by: size) {
            data.subdata(in: start..<min(start + size, data.count)).withUnsafeBytes { splitter.feed($0) { parts.append($0) } }
        }
        return (parts, splitter.hadText)
    }

    func testARecordedAnswerIsTakenApartWhereverItIsCut() throws {
        for name in ["find-every-name", "find-path", "find-name", "find-none"] {
            let data = try fixtureData(name + ".stdout")
            let groups = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for size in [1, 7, 65536] {
                let read = parts(data, cutAt: size)
                XCTAssertFalse(read.hadText, name)
                var matches: [String] = [], backups: [String] = []
                for part in read.parts {
                    switch part {
                    case .match(let data): matches.append(try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["path"] as? String))
                    case .backup(let id): backups.append(id)
                    }
                }
                XCTAssertEqual(matches, groups.flatMap { ($0["matches"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String } }, name)
                XCTAssertEqual(backups, groups.compactMap { $0["snapshot"] as? String }, name)
            }
        }
        XCTAssertEqual(try fixtureData("find-none.stdout"), Data("[]\n".utf8))
    }

    /// For a folder it can't load, `restic find` prints text to the same place.
    func testTextInBetweenIsPassedOver() {
        let text = "Unable to load tree \"0123abcd [{\n ... which belongs to snapshot 4567\n"
        let answer = text + #"[{"matches":[{"path":"/a"}"# + "" + #","# + text + #"{"path":"/b]}\""}],"hits":2,"snapshot":"0123abcd"}]"#
        let read = parts(Data(answer.utf8), cutAt: 3)
        XCTAssertTrue(read.hadText)
        XCTAssertEqual(read.parts, [.match(Data(#"{"path":"/a"}"#.utf8)), .match(Data(#"{"path":"/b]}\""}"#.utf8)), .backup("0123abcd")])
    }
}
