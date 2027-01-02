import XCTest
@testable import ResticBarCore

final class PauseTests: XCTestCase {
    private var home: TestHome!
    private let start = at("2026-01-05T15:00:00Z")
    private var store: StateStore { home.store }

    override func setUpWithError() throws {
        home = try TestHome()
    }

    override func tearDown() {
        chmod(home.locations.stateFolder.path, 0o755)
        home.remove()
    }

    private func write(_ json: String) throws {
        try store.makeFolder()
        try Data(json.utf8).write(to: store.pauseFile)
    }

    private var isThere: Bool { FileManager.default.fileExists(atPath: store.pauseFile.path) }

    func testDaysFromTheFieldsText() {
        for (text, days) in [("1", 1), (" 14 ", 14), ("365", 365), ("007", 7)] { XCTAssertEqual(Pause.days(from: text), days, text) }
        for text in ["", " ", "0", "366", "-1", "1.5", "two", "1 day", "٣"] { XCTAssertNil(Pause.days(from: text), text) }
    }

    func testStartingAPause() throws {
        // The state folder isn't there yet, and is made.
        let pause = try XCTUnwrap(Pause.start(days: 3, store: store, now: start))
        XCTAssertEqual(pause, PauseState(started: start, ends: at("2026-01-08T15:00:00Z")))
        XCTAssertEqual(Pause.read(store: store), pause)
        XCTAssertTrue(pause.isOn(start))
        XCTAssertTrue(pause.isOn(at("2026-01-08T14:59:59Z")))
        XCTAssertFalse(pause.isOn(at("2026-01-08T15:00:00Z")))
        // While one is on no other starts, and it stays as it is.
        XCTAssertNil(Pause.start(days: 1, store: store, now: start.addingTimeInterval(60)))
        XCTAssertEqual(Pause.read(store: store), pause)
        // One that ran out is replaced, also when nobody has noticed that yet.
        XCTAssertEqual(Pause.start(days: 1, store: store, now: at("2026-01-09T15:00:00Z"))?.ends, at("2026-01-10T15:00:00Z"))
    }

    func testEndingIsTrueForOneCallerAndDeletesTheFile() {
        XCTAssertFalse(Pause.end(store: store, now: start))
        XCTAssertNotNil(Pause.start(days: 3, store: store, now: start))
        XCTAssertTrue(Pause.end(store: store, now: start.addingTimeInterval(60)))
        XCTAssertFalse(isThere)
        XCTAssertFalse(Pause.end(store: store, now: start.addingTimeInterval(60)))
        XCTAssertFalse(Pause.finishIfOver(store: store, now: start.addingTimeInterval(60)))
    }

    /// "End Pause" a moment after it ran out does nothing: whoever looks next notices, and starts the sets.
    func testAPauseThatRanOutIsNoticedByOneCaller() {
        XCTAssertNotNil(Pause.start(days: 1, store: store, now: start))
        XCTAssertFalse(Pause.finishIfOver(store: store, now: start.addingTimeInterval(86399)))
        XCTAssertTrue(isThere)
        XCTAssertFalse(Pause.end(store: store, now: start.addingTimeInterval(86400)))
        XCTAssertTrue(Pause.finishIfOver(store: store, now: start.addingTimeInterval(86400)))
        XCTAssertFalse(isThere)
        XCTAssertFalse(Pause.finishIfOver(store: store, now: start.addingTimeInterval(86400)))
    }

    /// The menu bar item and the helpers of both sets, all at the same instant.
    func testOfManyCallersAtOnceOneIsTrue() throws {
        for ask in [{ Pause.end(store: $0, now: $1) }, { Pause.finishIfOver(store: $0, now: $1.addingTimeInterval(200_000)) }] as [(StateStore, Date) -> Bool] {
            for _ in 0..<20 {
                XCTAssertNotNil(Pause.start(days: 1, store: store, now: start))
                let lock = NSLock()
                var yes = 0
                DispatchQueue.concurrentPerform(iterations: 8) { _ in
                    if ask(store, start) { lock.withLock { yes += 1 } }
                }
                XCTAssertEqual(yes, 1)
            }
        }
    }

    /// Otherwise a disk that takes no change would start the sets, and the script, at every look.
    func testAChangeThatCannotBeWrittenIsTrueForNobody() throws {
        XCTAssertNotNil(Pause.start(days: 1, store: store, now: start))
        chmod(store.folder.path, 0o555)
        XCTAssertFalse(Pause.end(store: store, now: start, lockPatience: 0.1))
        XCTAssertFalse(Pause.finishIfOver(store: store, now: start.addingTimeInterval(86400), lockPatience: 0.1))
        chmod(store.folder.path, 0o755)
        XCTAssertTrue(isThere)
        store.remove(store.pauseFile)
        chmod(store.folder.path, 0o555)
        XCTAssertNil(Pause.start(days: 1, store: store, now: start, lockPatience: 0.1))
    }

    /// Both programs look often, and mostly there is nothing to do.
    func testWithNothingToDoNobodyWaitsForTheLock() throws {
        XCTAssertNotNil(Pause.start(days: 1, store: store, now: start))
        let lock = try XCTUnwrap(FileLock.tryLock(at: store.sharedLockFile))
        let began = Date()
        XCTAssertFalse(Pause.finishIfOver(store: store, now: start, lockPatience: 5))
        store.remove(store.pauseFile)
        XCTAssertFalse(Pause.finishIfOver(store: store, now: start, lockPatience: 5))
        XCTAssertFalse(Pause.end(store: store, now: start, lockPatience: 5))
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        lock.unlock()
    }

    func testAFileThatIsNotAPauseReadsAsNone() throws {
        for text in ["", "{}", "not json", #"{"started":"2026-01-05T15:00:00Z"}"#] {
            try write(text)
            XCTAssertNil(Pause.read(store: store), text)
            XCTAssertFalse(Pause.finishIfOver(store: store, now: start))
            XCTAssertNotNil(Pause.start(days: 1, store: store, now: start))
        }
    }

    // MARK: - files of a version before 0.7.0

    /// On, with everything that version knew of Grafana: the pause goes on, and ends as any other.
    func testAnOldPauseThatIsOnGoesOn() throws {
        try write(#"""
            {"started":"2026-01-05T15:00:00Z","ends":"2026-01-08T15:00:00Z","silence":{"id":"0f1e2d3c","endsAt":"2026-01-08T17:00:00Z"},
             "old":[{"id":"9a8b7c6d","endsAt":"2026-01-08T17:00:00Z"}],"unsure":[{"comment":"c","endsAt":"2026-01-08T17:00:00Z"}],
             "trouble":{"since":"2026-01-06T09:00:05Z","last":"2026-01-06T09:03:35Z","text":"Making the silence: Grafana answered 403"}}
            """#)
        XCTAssertEqual(Pause.read(store: store), PauseState(started: start, ends: at("2026-01-08T15:00:00Z")))
        XCTAssertNil(Pause.start(days: 1, store: store, now: at("2026-01-06T15:00:00Z")))
        XCTAssertFalse(Pause.finishIfOver(store: store, now: at("2026-01-06T15:00:00Z")))
        XCTAssertTrue(Pause.end(store: store, now: at("2026-01-06T15:00:00Z")))
        XCTAssertFalse(isThere)
    }

    /// Ended by hand, and the file was still there for its silence: no pause, though `ends` is ahead, and its sets were started then.
    func testAnOldPauseThatHasEndedIsNone() throws {
        for ends in ["2026-01-08T15:00:00Z", "2026-01-06T09:00:00Z"] {
            try write(#"{"started":"2026-01-05T15:00:00Z","ends":"\#(ends)","ended":"2026-01-06T09:00:00Z","silence":{"id":"0f1e2d3c","endsAt":"2026-01-06T11:00:00Z"},"old":[],"unsure":[]}"#)
            XCTAssertNil(Pause.read(store: store))
            XCTAssertFalse(Pause.end(store: store, now: at("2026-01-06T10:00:00Z")))
            XCTAssertTrue(isThere)
            XCTAssertFalse(Pause.finishIfOver(store: store, now: at("2026-01-06T10:00:00Z")))
            XCTAssertFalse(isThere)
        }
        // A new one can start over it.
        try write(#"{"started":"2026-01-05T15:00:00Z","ends":"2026-01-08T15:00:00Z","ended":"2026-01-06T09:00:00Z"}"#)
        XCTAssertNotNil(Pause.start(days: 1, store: store, now: at("2026-01-06T10:00:00Z")))
        XCTAssertEqual(Pause.read(store: store)?.ends, at("2026-01-07T10:00:00Z"))
    }
}
