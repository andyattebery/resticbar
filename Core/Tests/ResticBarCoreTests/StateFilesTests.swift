import XCTest
@testable import ResticBarCore

final class StateFilesTests: XCTestCase {
    private var home: TestHome!

    override func setUpWithError() throws {
        home = try TestHome()
        try home.store.makeFolder()
    }

    override func tearDown() {
        home.remove()
    }

    private let time = Date(timeIntervalSince1970: 1_800_000_000)

    func testARunStateIsWrittenAndReadBack() throws {
        let state = RunState(set: "home", started: time, phase: .running, since: time.addingTimeInterval(2),
                             progress: ResticStatus(percentDone: 0.42, secondsRemaining: 180, bytesDone: 420,
                                                    totalBytes: 1000, filesDone: 4, totalFiles: 10, errorCount: 0))
        try home.store.write(state, to: home.store.runFile(set: "home"))
        XCTAssertEqual(home.store.read(RunState.self, from: home.store.runFile(set: "home")), state)
        let text = try String(contentsOf: home.store.runFile(set: "home"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"phase\" : \"running\""))
        XCTAssertTrue(text.contains("\"percentDone\" : 0.42"))
    }

    func testALastResultIsWrittenAndReadBack() throws {
        let result = LastResult(set: "home", started: time, ended: time.addingTimeInterval(60), outcome: .unreadable,
                                resticExitCode: 3, message: "",
                                unreadable: LastResult.Unreadable(count: 2, items: [.init(item: "/tmp/x", message: "denied")]),
                                stored: ResticSummary(snapshotId: "0123abcd", filesNew: 1, filesChanged: 2, dataAdded: 300,
                                                      totalFilesProcessed: 40, totalBytesProcessed: 4000, totalDuration: 12.5),
                                lastOk: time.addingTimeInterval(-3600))
        try home.store.write(result, to: home.store.lastFile(set: "home"))
        XCTAssertEqual(home.store.read(LastResult.self, from: home.store.lastFile(set: "home")), result)
        let text = try String(contentsOf: home.store.lastFile(set: "home"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"outcome\" : \"unreadable\""))
        XCTAssertTrue(text.contains("\"started\" : \"2027-01-15T08:00:00Z\""))
    }

    func testTheRepositoryStateIsWrittenAndReadBack() throws {
        let state = RepositoryState(asked: time, askFailed: nil,
                                    sets: ["home": .init(time: time, snapshotId: "0123abcd")])
        try home.store.write(state, to: home.store.repositoryFile)
        XCTAssertEqual(home.store.read(RepositoryState.self, from: home.store.repositoryFile), state)
    }

    func testAFileThatIsNotThereOrNotJSONReadsAsNothing() throws {
        XCTAssertNil(home.store.read(RunState.self, from: home.store.runFile(set: "home")))
        try Data("{ half".utf8).write(to: home.store.runFile(set: "home"))
        XCTAssertNil(home.store.read(RunState.self, from: home.store.runFile(set: "home")))
    }

    /// While one thread writes the file again and again, a reader always gets a whole file.
    func testAReaderNeverSeesHalfAFile() throws {
        let file = home.store.repositoryFile
        let store = home.store
        var big = RepositoryState(asked: time, sets: [:])
        for index in 0..<400 {
            big.sets["set-\(index)"] = .init(time: time, snapshotId: String(repeating: "a", count: 64))
        }
        try store.write(big, to: file)
        let writing = DispatchGroup()
        writing.enter()
        Thread.detachNewThread {
            for _ in 0..<200 { try? store.write(big, to: file) }
            writing.leave()
        }
        var whole = 0
        for _ in 0..<400 {
            XCTAssertEqual(store.read(RepositoryState.self, from: file)?.sets.count, 400)
            whole += 1
        }
        writing.wait()
        XCTAssertEqual(whole, 400)
    }

    func testApplesOwnFilesAndAnItemsClassAreWrittenAndReadBack() throws {
        let closed = LastResult.UnreadableItem(item: "/private/tmp/a", message: "open /private/tmp/a: operation not permitted", protectionClass: 6)
        let result = LastResult(set: "home", started: time, ended: time.addingTimeInterval(60), outcome: .ok, resticExitCode: 3, message: "",
                                unreadable: LastResult.Unreadable(count: 0, items: []),
                                applesOwn: LastResult.Unreadable(count: 1, items: [closed]), stored: nil, lastOk: time)
        try home.store.write(result, to: home.store.lastFile(set: "home"))
        XCTAssertEqual(home.store.read(LastResult.self, from: home.store.lastFile(set: "home")), result)
        let text = try String(contentsOf: home.store.lastFile(set: "home"), encoding: .utf8)
        XCTAssertTrue(text.contains("\"applesOwn\""))
        XCTAssertTrue(text.contains("\"protectionClass\" : 6"))
    }

    /// Which way the keychain refused is in the record, and never what it holds.
    func testWhyTheKeychainRefusedIsWrittenAndReadBack() throws {
        let rows: [(SecretsMissing, String)] = [
            (SecretsMissing(secret: .password, why: .missing), #"{"secret":"password","why":"missing"}"#),
            (SecretsMissing(secret: .repository, why: .locked), #"{"secret":"repository","why":"locked"}"#),
            (SecretsMissing(secret: .password, why: .noAnswer), #"{"secret":"password","why":"no-answer"}"#),
            (SecretsMissing(secret: .password, why: .refused(-25293)), #"{"secret":"password","status":-25293,"why":"refused"}"#),
        ]
        for (refusal, json) in rows {
            var result = madeUpResult(outcome: .keychainRefused, ended: time, message: "x")
            result.keychain = refusal
            try home.store.write(result, to: home.store.lastFile(set: "home"))
            XCTAssertEqual(home.store.read(LastResult.self, from: home.store.lastFile(set: "home")), result)
            let written = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: home.store.lastFile(set: "home"))) as? [String: Any])
            XCTAssertEqual(String(decoding: try JSONSerialization.data(withJSONObject: try XCTUnwrap(written["keychain"]), options: .sortedKeys), as: UTF8.self), json)
        }
        try home.store.write(madeUpResult(outcome: .locked, ended: time), to: home.store.lastFile(set: "home"))
        XCTAssertFalse(try String(contentsOf: home.store.lastFile(set: "home"), encoding: .utf8).contains("keychain"))
    }

    /// A record from before, and one of a later version with a reason that this one doesn't know: the run is read, the reason isn't.
    func testARecordWithoutWhyTheKeychainRefused() throws {
        for keychain in ["", #", "keychain": {"secret": "password", "why": "on strike"}"#, #", "keychain": {"secret": "another", "why": "missing"}"#, #", "keychain": {"secret": "password", "why": "refused"}"#] {
            let text = #"{"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "keychain-refused", "#
                + #""message": "why", "unreadable": {"count": 0, "items": []}"# + keychain + "}"
            try Data(text.utf8).write(to: home.store.lastFile(set: "home"))
            let result = try XCTUnwrap(home.store.read(LastResult.self, from: home.store.lastFile(set: "home")), keychain)
            XCTAssertEqual(result.outcome, .keychainRefused)
            XCTAssertEqual(result.message, "why")
            XCTAssertNil(result.keychain, keychain)
        }
    }

    /// A record from before these fields is read as it was: with none of Apple's own, and no class.
    func testARecordWithoutApplesOwnFilesReadsAsNone() throws {
        let old = #"{"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "unreadable", "#
            + #""resticExitCode": 3, "message": "", "unreadable": {"count": 1, "items": [{"item": "/private/tmp/x", "message": "denied"}]}}"#
        try Data(old.utf8).write(to: home.store.lastFile(set: "home"))
        let result = try XCTUnwrap(home.store.read(LastResult.self, from: home.store.lastFile(set: "home")))
        XCTAssertEqual(result.applesOwn, LastResult.Unreadable(count: 0, items: []))
        XCTAssertEqual(result.unreadable.count, 1)
        XCTAssertNil(result.unreadable.items[0].protectionClass)
    }
}
