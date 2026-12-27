import XCTest
@testable import ResticBarCore

final class PauseTests: XCTestCase {
    private var home: TestHome!
    private var web: FakeWeb!
    private var said: [String] = []
    private let api = "/api/alertmanager/grafana/api/v2"
    /// The start of every pause in these tests. The margin of the test's settings is 120 minutes.
    private let start = at("2026-01-05T15:00:00Z")
    private let margin: TimeInterval = 7200
    private let pausedUntilThe8th = "Backups paused in ResticBar on example-mac until 2026-01-08 15:00 UTC"

    override func setUpWithError() throws {
        home = try TestHome()
        web = FakeWeb()
        said = []
        try home.store.makeFolder()
        try home.writeSettings(try home.settingsWithServices())
    }

    override func tearDown() {
        home.remove()
    }

    private func state() -> PauseState? { Pause.read(store: home.store) }
    private var fileIsThere: Bool { FileManager.default.fileExists(atPath: home.store.pauseFile.path) }

    private func write(_ state: PauseState) throws {
        try home.store.write(state, to: home.store.pauseFile)
    }

    private func tend(at now: Date, grafana: Bool = true) throws {
        Pause.tend(grafana: grafana ? try XCTUnwrap(try home.settings().grafana) : nil, host: "example-mac", store: home.store,
                   transport: web, now: now, lockPatience: 0.3, say: { self.said.append($0) })
    }

    private func silence(_ id: String, _ endsAt: Date) -> GrafanaClient.Silence { GrafanaClient.Silence(id: id, endsAt: endsAt) }

    /// Grafana makes a silence with this identifier.
    private func grafanaMakes(_ id: String) {
        web.answer("POST", "\(api)/silences", status: 202, body: "{\"silenceID\": \"\(id)\"}")
    }

    /// Grafana lists these silences, each as identifier, comment and end.
    private func grafanaLists(_ silences: [(String, String, String)]) {
        let entries = silences.map { "{\"id\": \"\($0.0)\", \"comment\": \"\($0.1)\", \"endsAt\": \"\($0.2)\", \"status\": {\"state\": \"active\"}}" }
        web.answer("GET", "\(api)/silences", status: 200, body: "[" + entries.joined(separator: ",") + "]")
    }

    private func body(_ request: WebRequest) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(request.body)) as? [String: Any])
    }

    // MARK: - starting, ending, running out

    func testDaysFromTheFieldsText() {
        XCTAssertEqual(Pause.days(from: "2"), 2)
        XCTAssertEqual(Pause.days(from: " 365 "), 365)
        for text in ["", "0", "366", "-1", "1.5", "two", "1 day", "٣"] {
            XCTAssertNil(Pause.days(from: text), text)
        }
    }

    func testStartingAPauseMakesTheStateFolderAndDoesNotWaitForIt() throws {
        try FileManager.default.removeItem(at: home.locations.stateFolder)
        let began = Date()
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: start, lockPatience: 5))
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertNotNil(state())
    }

    func testWithoutAStateFolderNothingWaitsForALock() throws {
        try FileManager.default.removeItem(at: home.locations.stateFolder)
        let began = Date()
        XCTAssertFalse(Pause.finishIfOver(store: home.store, now: start, lockPatience: 5))
        XCTAssertFalse(Pause.end(store: home.store, now: start, lockPatience: 5))
        try tend(at: start)
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.locations.stateFolder.path))
    }

    func testStartingAPause() {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        XCTAssertEqual(state(), PauseState(started: start, ends: at("2026-01-08T15:00:00Z")))
        XCTAssertEqual(state()?.isOn(start.addingTimeInterval(3 * 86400 - 1)), true)
        XCTAssertEqual(state()?.isOn(start.addingTimeInterval(3 * 86400)), false)
        // While one is on, no other starts.
        XCTAssertFalse(Pause.start(days: 1, store: home.store, now: start.addingTimeInterval(60)))
        XCTAssertEqual(state()?.ends, at("2026-01-08T15:00:00Z"))
    }

    func testANewPauseInheritsWhatTheLastOneKnewOfGrafana() throws {
        let standing = silence("long-1", at("2026-01-08T17:00:00Z")), old = silence("older-0", at("2026-01-07T17:00:00Z"))
        let unsure = PauseState.Unsure(comment: "a comment", endsAt: at("2026-01-09T17:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: at("2026-01-06T09:00:00Z"), silence: standing, old: [old],
                             unsure: [unsure], trouble: PauseState.Trouble(since: start, last: start, text: "x")))
        let again = at("2026-01-06T09:10:00Z")
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: again))
        XCTAssertEqual(state(), PauseState(started: again, ends: at("2026-01-07T09:10:00Z"), old: [old, standing], unsure: [unsure]))
    }

    func testAFileWithoutTheListsIsRead() throws {
        try Data(#"{"started": "2026-01-05T15:00:00Z", "ends": "2026-01-08T15:00:00Z"}"#.utf8).write(to: home.store.pauseFile)
        XCTAssertEqual(state(), PauseState(started: start, ends: at("2026-01-08T15:00:00Z")))
    }

    func testEndingIsTrueForOneCallerAndDeletesNothing() {
        XCTAssertFalse(Pause.end(store: home.store, now: start))
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        let click = at("2026-01-06T09:00:00Z")
        XCTAssertTrue(Pause.end(store: home.store, now: click))
        XCTAssertFalse(Pause.end(store: home.store, now: click.addingTimeInterval(1)))
        XCTAssertEqual(state()?.ended, click)
        XCTAssertEqual(state()?.isOn(click), false)
        XCTAssertTrue(fileIsThere)
    }

    func testAPauseThatRanOutIsNoticedByOneCaller() {
        XCTAssertFalse(Pause.finishIfOver(store: home.store, now: start))
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: start))
        XCTAssertFalse(Pause.finishIfOver(store: home.store, now: start.addingTimeInterval(86399)))
        XCTAssertNil(state()?.ended)
        XCTAssertTrue(Pause.finishIfOver(store: home.store, now: start.addingTimeInterval(86400)))
        XCTAssertFalse(Pause.finishIfOver(store: home.store, now: start.addingTimeInterval(86401)))
        XCTAssertEqual(state()?.ended, at("2026-01-06T15:00:00Z"))
        XCTAssertTrue(fileIsThere)
    }

    func testAChangeThatCannotBeWrittenIsTrueForNobody() throws {
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: start))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.locations.stateFolder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.locations.stateFolder.path) }
        // Else the sets would be started at every look, for as long as the disk is full.
        XCTAssertFalse(Pause.finishIfOver(store: home.store, now: start.addingTimeInterval(86400), lockPatience: 0.3))
        XCTAssertFalse(Pause.finishIfOver(store: home.store, now: start.addingTimeInterval(86400), lockPatience: 0.3))
        XCTAssertFalse(Pause.end(store: home.store, now: start.addingTimeInterval(60), lockPatience: 0.3))
        XCTAssertNil(state()?.ended)
    }

    // MARK: - the silence that should stand

    func testAPauseThatIsOverAndUnnoticedIsLeftAlone() throws {
        // It even has a silence of an earlier pause to end: that waits too, until somebody has noticed.
        let unnoticed = PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), old: [silence("older-0", at("2026-01-07T17:00:00Z"))])
        try write(unnoticed)
        try tend(at: at("2026-01-06T15:00:30Z"))
        try tend(at: at("2026-01-06T15:00:30Z"), grafana: false)
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(state(), unnoticed)
        // So the sets are still started by whoever notices.
        XCTAssertTrue(Pause.finishIfOver(store: home.store, now: at("2026-01-06T15:00:31Z")))
    }

    func testAPauseThatIsOnGetsItsSilence() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        grafanaMakes("made-1")
        var noteDuringTheRequest: [PauseState.Unsure]?
        web.onRequest = { _ in noteDuringTheRequest = self.state()?.unsure }
        let now = start.addingTimeInterval(5)
        try tend(at: now)
        // No look first: one request.
        XCTAssertEqual(web.asked, ["POST \(api)/silences"])
        let sent = try body(web.requests[0])
        XCTAssertEqual(sent["startsAt"] as? String, "2026-01-05T15:00:05Z")
        XCTAssertEqual(sent["endsAt"] as? String, "2026-01-08T17:00:00Z")
        XCTAssertEqual(sent["comment"] as? String, pausedUntilThe8th)
        // While the request was on its way, the file already said that a silence may be made.
        XCTAssertEqual(noteDuringTheRequest, [PauseState.Unsure(comment: pausedUntilThe8th, endsAt: at("2026-01-08T17:00:00Z"), noted: now)])
        XCTAssertEqual(state(), PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), silence: silence("made-1", at("2026-01-08T17:00:00Z"))))
        XCTAssertEqual(said, ["silence made: made-1, until 2026-01-08 17:00 UTC"])
        // The next round has nothing to do.
        web.onRequest = nil
        try tend(at: now.addingTimeInterval(30))
        XCTAssertEqual(web.requests.count, 1)
    }

    func testARefusalIsTroubleAndLeavesNoNote() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        web.answer("POST", "\(api)/silences", status: 403, body: #"{"message": "not allowed"}"#)
        try tend(at: start.addingTimeInterval(5))
        XCTAssertNil(state()?.silence)
        // Grafana answered, and made nothing: there is nothing to be unsure of.
        XCTAssertEqual(state()?.unsure, [])
        XCTAssertEqual(state()?.trouble, PauseState.Trouble(since: start.addingTimeInterval(5), last: start.addingTimeInterval(5),
                                                            text: "Making the silence: Grafana answered 403: not allowed"))
        XCTAssertEqual(said, ["the silence in Grafana: Making the silence: Grafana answered 403: not allowed"])
        // It is tried again, the trouble keeps since when, and a good round clears it.
        web.answer("POST", "\(api)/silences", status: 403)
        try tend(at: start.addingTimeInterval(35))
        XCTAssertEqual(state()?.trouble?.since, start.addingTimeInterval(5))
        XCTAssertEqual(state()?.trouble?.last, start.addingTimeInterval(35))
        grafanaMakes("made-1")
        try tend(at: start.addingTimeInterval(65))
        XCTAssertEqual(state()?.silence?.id, "made-1")
        XCTAssertNil(state()?.trouble)
    }

    /// The menu bar item reads the file whenever it changes, also between two writes of one round.
    func testTheWriteThatRecordsASilenceAlsoClearsTheTrouble() throws {
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), old: [silence("older-0", at("2026-01-07T17:00:00Z"))],
                             trouble: PauseState.Trouble(since: start, last: start, text: "Making the silence: Grafana wasn't reached")))
        grafanaMakes("made-1")
        web.answer("DELETE", "\(api)/silence/older-0", status: 200)
        var seenBetween: PauseState?
        web.onRequest = { request in
            // The round's next request comes after the silence was recorded and before the round's last write.
            if request.method == "DELETE" { seenBetween = self.state() }
        }
        try tend(at: start.addingTimeInterval(60))
        XCTAssertEqual(seenBetween?.silence?.id, "made-1")
        XCTAssertNil(seenBetween?.trouble)
        XCTAssertNil(state()?.trouble)
    }

    // MARK: - an answer that never came

    func testNoAnswerLeavesANoteAndTheNextRoundTakesTheSilenceOver() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        // Grafana makes the silence, and its answer is lost on the way.
        web.noAnswer("POST", "\(api)/silences")
        try tend(at: start.addingTimeInterval(5))
        XCTAssertNil(state()?.silence)
        XCTAssertEqual(state()?.unsure, [PauseState.Unsure(comment: pausedUntilThe8th, endsAt: at("2026-01-08T17:00:00Z"), noted: start.addingTimeInterval(5))])
        XCTAssertEqual(state()?.trouble?.text, "Making the silence: Grafana wasn't reached: no answer in time")
        // The next round asks for it before it makes anything, and takes it over.
        grafanaLists([("lost-1", pausedUntilThe8th, "2026-01-08T17:00:00.000Z")])
        try tend(at: start.addingTimeInterval(35))
        XCTAssertEqual(web.asked, ["POST \(api)/silences", "GET \(api)/silences"])
        XCTAssertEqual(state(), PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), silence: silence("lost-1", at("2026-01-08T17:00:00Z"))))
        XCTAssertEqual(said.last, "silence taken over: lost-1")
    }

    func testNoAnswerAndNothingMadeIsMadeAtTheNextRound() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        web.noAnswer("POST", "\(api)/silences")
        try tend(at: start.addingTimeInterval(5))
        // So soon after the request, "Grafana has none" isn't believed yet: the request may still be completed.
        // Nothing is made, the note stays, and that is no trouble of its own.
        grafanaLists([])
        try tend(at: start.addingTimeInterval(35))
        XCTAssertEqual(web.asked, ["POST \(api)/silences", "GET \(api)/silences"])
        XCTAssertEqual(state()?.unsure.count, 1)
        XCTAssertNil(state()?.silence)
        XCTAssertNil(state()?.trouble)
        // Two minutes on it is believed: the note goes, and the silence is made.
        grafanaLists([])
        grafanaMakes("made-2")
        try tend(at: start.addingTimeInterval(5 + Pause.settleAfter))
        XCTAssertEqual(web.asked.suffix(2), ["GET \(api)/silences", "POST \(api)/silences"])
        XCTAssertEqual(state()?.silence?.id, "made-2")
        XCTAssertEqual(state()?.unsure, [])
    }

    func testWhileANoteCannotBeSettledNothingIsMadeAndItEndsWithTheSilencesOwnEnd() throws {
        let note = PauseState.Unsure(comment: pausedUntilThe8th, endsAt: at("2026-01-08T17:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: start.addingTimeInterval(20), unsure: [note]))
        // The token may not list, or Grafana isn't reached: neither says that there is none.
        web.answer("GET", "\(api)/silences", status: 403, body: #"{"message": "no"}"#)
        try tend(at: start.addingTimeInterval(30))
        web.noAnswer("GET", "\(api)/silences")
        try tend(at: start.addingTimeInterval(60))
        XCTAssertEqual(web.asked, ["GET \(api)/silences", "GET \(api)/silences"])
        XCTAssertEqual(state()?.unsure, [note])
        XCTAssertEqual(state()?.trouble?.since, start.addingTimeInterval(30))
        XCTAssertEqual(state()?.trouble?.text, "Asking for a silence whose making got no answer: Grafana wasn't reached: no answer in time")
        XCTAssertTrue(fileIsThere)
        // Once that silence's own end has passed, it can't stand any more: nothing is asked, and the file goes.
        try tend(at: at("2026-01-08T17:00:01Z"))
        XCTAssertEqual(web.requests.count, 2)
        XCTAssertFalse(fileIsThere)
    }

    /// "Pause for 7 days", the answer is lost, "End Pause", the look fails, "Pause for 1 day": the first
    /// pause's silence must not be forgotten with its file.
    func testANewPauseKeepsTheNoteOfTheLastOne() throws {
        let week = "Backups paused in ResticBar on example-mac until 2026-01-12 15:00 UTC"
        let note = PauseState.Unsure(comment: week, endsAt: at("2026-01-12T17:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-12T15:00:00Z"), ended: start.addingTimeInterval(20), unsure: [note]))
        let again = start.addingTimeInterval(120)
        XCTAssertTrue(Pause.start(days: 1, store: home.store, now: again))
        XCTAssertEqual(state()?.unsure, [note])
        // Grafana is back: the lost one is found, the new pause gets its own silence, and then the lost one is ended.
        grafanaLists([("lost-1", week, "2026-01-12T17:00:00.000Z")])
        grafanaMakes("made-2")
        web.answer("DELETE", "\(api)/silence/lost-1", status: 200)
        try tend(at: again.addingTimeInterval(30))
        XCTAssertEqual(web.asked, ["GET \(api)/silences", "POST \(api)/silences", "DELETE \(api)/silence/lost-1"])
        XCTAssertEqual(state(), PauseState(started: again, ends: again.addingTimeInterval(86400),
                                           silence: silence("made-2", again.addingTimeInterval(86400 + margin))))
    }

    // MARK: - after the pause's end

    func testAnEarlyEndShortensTheSilence() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        let click = at("2026-01-06T09:00:00Z")
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click, silence: long))
        grafanaMakes("short-2")
        web.answer("DELETE", "\(api)/silence/long-1", status: 200)
        try tend(at: click.addingTimeInterval(2))
        // The short one first, then the long one is ended.
        XCTAssertEqual(web.asked, ["POST \(api)/silences", "DELETE \(api)/silence/long-1"])
        let sent = try body(web.requests[0])
        XCTAssertEqual(sent["endsAt"] as? String, "2026-01-06T11:00:00Z")
        XCTAssertEqual(sent["comment"] as? String, "The pause in ResticBar on example-mac ended. Silenced until 2026-01-06 11:00 UTC")
        // Nothing is left to do, so the file is gone.
        XCTAssertFalse(fileIsThere)
        XCTAssertEqual(said, ["silence made: short-2, until 2026-01-06 11:00 UTC", "silence ended: long-1"])
    }

    func testAnOldSilenceThatCannotBeEndedStaysWithTroubleThatKeepsSinceWhen() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        let click = at("2026-01-06T09:00:00Z")
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click, silence: long))
        grafanaMakes("short-2")
        web.answer("DELETE", "\(api)/silence/long-1", status: 500)
        web.answer("GET", "\(api)/silence/long-1", status: 200, body: #"{"status": {"state": "active"}}"#)
        try tend(at: click.addingTimeInterval(2))
        var now = try XCTUnwrap(state())
        XCTAssertEqual(now.silence, silence("short-2", at("2026-01-06T11:00:00Z")))
        XCTAssertEqual(now.old, [long])
        XCTAssertEqual(now.trouble, PauseState.Trouble(since: click.addingTimeInterval(2), last: click.addingTimeInterval(2),
                                                       text: "Ending an old silence: Grafana answered 500"))
        // Round after round it fails: since when stays, nothing else is asked or made, and the file never loses its trouble in between.
        for round in 1...3 {
            web.noAnswer("DELETE", "\(api)/silence/long-1")
            var between: [PauseState.Trouble?] = []
            web.onRequest = { _ in between.append(self.state()?.trouble) }
            try tend(at: click.addingTimeInterval(2 + 30 * Double(round)))
            now = try XCTUnwrap(state())
            XCTAssertEqual(now.trouble?.since, click.addingTimeInterval(2))
            XCTAssertEqual(now.trouble?.last, click.addingTimeInterval(2 + 30 * Double(round)))
            XCTAssertFalse(between.contains { $0 == nil })
        }
        XCTAssertEqual(web.asked.filter { $0.hasPrefix("POST") }.count, 1)
        XCTAssertFalse(said.contains { $0.hasPrefix("silence taken over") })
        // A good round ends it, clears the trouble, and the file goes.
        web.onRequest = nil
        web.answer("DELETE", "\(api)/silence/long-1", status: 200)
        try tend(at: click.addingTimeInterval(122))
        XCTAssertFalse(fileIsThere)
    }

    func testTooLateForAShortSilenceTheLongOneIsEnded() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: at("2026-01-06T09:00:00Z"), silence: long))
        // Grafana wasn't reached until after the margin: 11:00 has passed. The long one can't be ended yet either.
        web.noAnswer("DELETE", "\(api)/silence/long-1")
        try tend(at: at("2026-01-06T11:00:01Z"))
        XCTAssertEqual(state()?.old, [long])
        XCTAssertNil(state()?.silence)
        web.answer("DELETE", "\(api)/silence/long-1", status: 200)
        try tend(at: at("2026-01-06T11:00:31Z"))
        XCTAssertEqual(web.asked, ["DELETE \(api)/silence/long-1", "DELETE \(api)/silence/long-1"])
        XCTAssertFalse(fileIsThere)
    }

    func testAnOldSilenceWhoseEndHasPassedIsDroppedUnaskedAlsoInARoundThatFails() throws {
        // The margin has passed, so nothing is made. One old silence has passed, one is ahead and can't be ended.
        let ahead = silence("ahead-1", at("2026-01-09T12:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), ended: at("2026-01-06T15:00:00Z"),
                             old: [silence("past-0", at("2026-01-06T12:00:00Z")), ahead]))
        web.noAnswer("DELETE", "\(api)/silence/ahead-1")
        try tend(at: at("2026-01-06T17:00:30Z"))
        XCTAssertEqual(web.asked, ["DELETE \(api)/silence/ahead-1"])
        XCTAssertEqual(state()?.old, [ahead])
        // And once its own end has passed, it goes without a request, and the file with it.
        try tend(at: at("2026-01-09T12:00:01Z"))
        XCTAssertEqual(web.requests.count, 1)
        XCTAssertFalse(fileIsThere)
    }

    func testAPauseThatEndedByItselfLosesItsFileAndKeepsItsSilence() throws {
        try write(PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), ended: at("2026-01-06T15:00:00Z"),
                             silence: silence("made-1", at("2026-01-06T17:00:00Z"))))
        try tend(at: at("2026-01-06T15:00:30Z"))
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertFalse(fileIsThere)
    }

    func testAPauseThatEndedWithoutEverHavingASilenceGetsOneForTheMargin() throws {
        // Grafana wasn't reached during the whole pause. The first backups still need their time before the alert looks again.
        try write(PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), ended: at("2026-01-06T15:00:00Z")))
        grafanaMakes("after-1")
        try tend(at: at("2026-01-06T15:00:30Z"))
        XCTAssertEqual(try body(web.requests[0])["endsAt"] as? String, "2026-01-06T17:00:00Z")
        XCTAssertEqual(try body(web.requests[0])["comment"] as? String, "The pause in ResticBar on example-mac ended. Silenced until 2026-01-06 17:00 UTC")
        XCTAssertFalse(fileIsThere)
    }

    /// A 7-day pause ended on day 3 with Grafana away, then a 1-day pause ended a minute later, Grafana
    /// still away. When Grafana is back, the alert stays silent for the margin, not unsilenced at once.
    func testAnEarlyEndBeforeThePauseHadItsOwnSilenceStillKeepsTheMargin() throws {
        let inherited = silence("week-1", at("2026-01-12T17:00:00Z"))
        let second = at("2026-01-08T09:05:00Z"), click = at("2026-01-08T09:06:00Z")
        try write(PauseState(started: second, ends: second.addingTimeInterval(86400), ended: click, old: [inherited]))
        grafanaMakes("short-2")
        web.answer("DELETE", "\(api)/silence/week-1", status: 200)
        try tend(at: at("2026-01-08T09:07:00Z"))
        XCTAssertEqual(web.asked, ["POST \(api)/silences", "DELETE \(api)/silence/week-1"])
        XCTAssertEqual(try body(web.requests[0])["endsAt"] as? String, "2026-01-08T11:06:00Z")
        XCTAssertFalse(fileIsThere)
    }

    func testARefusedSilenceForTheMarginIsTriedUntilTheMarginHasPassed() throws {
        let click = at("2026-01-06T09:00:00Z")
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click))
        web.answer("POST", "\(api)/silences", status: 403)
        try tend(at: click.addingTimeInterval(30))
        XCTAssertEqual(state()?.trouble?.text, "Making the silence for the time after the pause: Grafana answered 403")
        XCTAssertTrue(fileIsThere)
        // After the margin nothing is left to want: no request, no file.
        try tend(at: click.addingTimeInterval(margin + 1))
        XCTAssertEqual(web.requests.count, 1)
        XCTAssertFalse(fileIsThere)
    }

    // MARK: - without Grafana in the settings

    func testWithoutGrafanaNothingIsAsked() throws {
        // On: nothing happens but that what has passed is dropped.
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), old: [silence("gone-0", at("2026-01-05T16:00:00Z"))],
                             unsure: [PauseState.Unsure(comment: "c", endsAt: at("2026-01-05T16:30:00Z"))]))
        try tend(at: at("2026-01-05T17:00:00Z"), grafana: false)
        XCTAssertEqual(state(), PauseState(started: start, ends: at("2026-01-08T15:00:00Z")))
        // Ended by hand, with a long silence still ahead: the file stays, for a Grafana that may come back.
        let standing = silence("long-1", at("2026-01-08T17:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: at("2026-01-06T09:00:00Z"), silence: standing))
        try tend(at: at("2026-01-06T09:01:00Z"), grafana: false)
        XCTAssertEqual(state()?.silence, standing)
        // Once that silence's own end has passed, nothing is left.
        try tend(at: at("2026-01-08T17:00:01Z"), grafana: false)
        XCTAssertFalse(fileIsThere)
        // Ended by itself: its silence ends at the right time anyway, so the file goes at once.
        try write(PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), ended: at("2026-01-06T15:00:00Z"), silence: silence("s", at("2026-01-06T17:00:00Z"))))
        try tend(at: at("2026-01-06T15:00:30Z"), grafana: false)
        XCTAssertFalse(fileIsThere)
        XCTAssertTrue(web.requests.isEmpty)
    }

    // MARK: - two things at once

    func testWhileAnotherProcessTendsNothingIsAsked() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.silenceLockFile))
        try tend(at: start.addingTimeInterval(5))
        XCTAssertTrue(web.requests.isEmpty)
        held.unlock()
    }

    func testEndPauseWhileTheSilenceIsBeingMade() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        grafanaMakes("made-1")
        let click = start.addingTimeInterval(6)
        web.onRequest = { request in
            // The owner clicks "End Pause" while the request that makes the silence is on its way.
            if request.method == "POST" { XCTAssertTrue(Pause.end(store: self.home.store, now: click)) }
        }
        try tend(at: start.addingTimeInterval(5))
        // The silence found its file, so the next round can shorten it.
        XCTAssertEqual(state()?.silence, silence("made-1", at("2026-01-08T17:00:00Z")))
        XCTAssertEqual(state()?.ended, click)
        web.onRequest = nil
        grafanaMakes("short-2")
        web.answer("DELETE", "\(api)/silence/made-1", status: 200)
        try tend(at: start.addingTimeInterval(35))
        XCTAssertEqual(web.asked.suffix(2), ["POST \(api)/silences", "DELETE \(api)/silence/made-1"])
        XCTAssertFalse(fileIsThere)
    }

    func testANewPauseThatBeginsDuringARequestGetsTheMadeSilenceToEnd() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        let click = at("2026-01-06T09:00:00Z")
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click, silence: long))
        grafanaMakes("short-2")
        let again = click.addingTimeInterval(3)
        web.onRequest = { request in
            if request.method == "POST" { XCTAssertTrue(Pause.start(days: 1, store: self.home.store, now: again)) }
        }
        try tend(at: click.addingTimeInterval(2))
        // The new pause is on, without a silence of its own yet. Neither of the old pause's silences was
        // ended in this round: the alert would be unsilenced until the new pause has its own.
        XCTAssertEqual(state(), PauseState(started: again, ends: again.addingTimeInterval(86400),
                                           old: [long, silence("short-2", at("2026-01-06T11:00:00Z"))]))
        XCTAssertTrue(web.asked.filter { $0.hasPrefix("DELETE") }.isEmpty)

        // The next round: the new pause's silence first, then the two old ones are ended.
        web.onRequest = nil
        grafanaMakes("new-3")
        web.answer("DELETE", "\(api)/silence/long-1", status: 200)
        web.answer("DELETE", "\(api)/silence/short-2", status: 200)
        try tend(at: again.addingTimeInterval(30))
        XCTAssertEqual(web.asked.suffix(3), ["POST \(api)/silences", "DELETE \(api)/silence/long-1", "DELETE \(api)/silence/short-2"])
        XCTAssertEqual(state(), PauseState(started: again, ends: again.addingTimeInterval(86400),
                                           silence: silence("new-3", again.addingTimeInterval(86400 + margin))))
    }

    /// "Pause for…" is clicked while the first of two old silences is being ended.
    func testANewPauseThatBeginsWhileOldSilencesAreEndedStopsTheEnding() throws {
        let first = silence("old-1", at("2026-01-08T17:00:00Z")), second = silence("old-2", at("2026-01-09T17:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), ended: at("2026-01-06T15:00:00Z"), old: [first, second]))
        web.answer("DELETE", "\(api)/silence/old-1", status: 200)
        web.answer("DELETE", "\(api)/silence/old-2", status: 200)
        let again = at("2026-01-06T17:10:00Z")
        web.onRequest = { request in
            if request.url.path.hasSuffix("old-1") { XCTAssertTrue(Pause.start(days: 1, store: self.home.store, now: again)) }
        }
        try tend(at: at("2026-01-06T17:10:00Z"))
        // The second stays until the new pause has its own silence.
        XCTAssertEqual(web.asked, ["DELETE \(api)/silence/old-1"])
        XCTAssertEqual(state()?.old, [second])
    }

    func testAFileThatIsNotAPauseReadsAsNone() throws {
        try Data("not json".utf8).write(to: home.store.pauseFile)
        XCTAssertNil(state())
        try tend(at: start)
        XCTAssertTrue(web.requests.isEmpty)
    }

    // MARK: - what a third reader tried

    /// Two pauses that end in the same minute have one comment. A note must not be settled by a silence the file knows already.
    func testANoteIsSettledByEverySilenceWithItsCommentThatTheFileDoesNotKnow() throws {
        let comment = "Backups paused in ResticBar on example-mac until 2026-01-08 15:00 UTC"
        let known = silence("first-1", at("2026-01-08T17:00:50Z"))
        let second = at("2026-01-06T15:00:10Z")
        try write(PauseState(started: second, ends: at("2026-01-08T15:00:10Z"), old: [known],
                             unsure: [PauseState.Unsure(comment: comment, endsAt: at("2026-01-08T17:00:10Z"), noted: second)]))
        grafanaLists([("first-1", comment, "2026-01-08T17:00:50.000Z"), ("lost-2", comment, "2026-01-08T17:00:10.000Z")])
        web.answer("DELETE", "\(api)/silence/first-1", status: 200)
        try tend(at: second.addingTimeInterval(40))
        // The lost one is this pause's own and is taken over. Nothing is made, and the first pause's is ended.
        XCTAssertEqual(web.asked, ["GET \(api)/silences", "DELETE \(api)/silence/first-1"])
        XCTAssertEqual(state(), PauseState(started: second, ends: at("2026-01-08T15:00:10Z"), silence: silence("lost-2", at("2026-01-08T17:00:10Z"))))
        XCTAssertEqual(said, ["silence taken over: lost-2", "silence ended: first-1"])
    }

    /// The ordinary early end with one lost answer: the short silence exists, so none is made.
    func testAFoundSilenceThatIsTheRightOneReplacesTheOneThatIsNot() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        let click = at("2026-01-06T09:00:00Z")
        let short = "The pause in ResticBar on example-mac ended. Silenced until 2026-01-06 11:00 UTC"
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click, silence: long,
                             unsure: [PauseState.Unsure(comment: short, endsAt: at("2026-01-06T11:00:00Z"), noted: click)]))
        grafanaLists([("lost-1", short, "2026-01-06T11:00:00.000Z")])
        web.answer("DELETE", "\(api)/silence/long-1", status: 200)
        try tend(at: click.addingTimeInterval(40))
        XCTAssertEqual(web.asked, ["GET \(api)/silences", "DELETE \(api)/silence/long-1"])
        XCTAssertFalse(fileIsThere)
        XCTAssertEqual(said, ["silence taken over: lost-1", "silence ended: long-1"])
    }

    /// "Pause for 1 day" and "End Pause" arrive while a round is asking for a note. The long silence is the only
    /// one that stands, and the new pause's margin is still ahead: it stays until the short one is made.
    func testAnOldSilenceIsNotEndedBeforeTheRightOneStands() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        let click = at("2026-01-06T09:00:00Z")
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click, old: [long],
                             unsure: [PauseState.Unsure(comment: "a comment", endsAt: at("2026-01-07T09:00:00Z"), noted: start)]))
        grafanaLists([])
        let again = click.addingTimeInterval(300)
        web.onRequest = { request in
            guard request.method == "GET" else { return }
            XCTAssertTrue(Pause.start(days: 1, store: self.home.store, now: again))
            XCTAssertTrue(Pause.end(store: self.home.store, now: again.addingTimeInterval(1)))
        }
        try tend(at: again.addingTimeInterval(2))
        XCTAssertEqual(web.asked, ["GET \(api)/silences"])
        XCTAssertEqual(state()?.old, [long])
        // The next round makes the short one for the new pause's margin, and only then ends the long one.
        web.onRequest = nil
        grafanaMakes("short-2")
        web.answer("DELETE", "\(api)/silence/long-1", status: 200)
        try tend(at: again.addingTimeInterval(32))
        XCTAssertEqual(web.asked.suffix(2), ["POST \(api)/silences", "DELETE \(api)/silence/long-1"])
        XCTAssertFalse(fileIsThere)
    }

    func testAnOldSilenceIsNotEndedInARoundWhoseMakingFailed() throws {
        let long = silence("long-1", at("2026-01-08T17:00:00Z"))
        let click = at("2026-01-06T09:00:00Z")
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: click, silence: long, old: [silence("older-0", at("2026-01-09T17:00:00Z"))]))
        web.answer("POST", "\(api)/silences", status: 500)
        try tend(at: click.addingTimeInterval(30))
        XCTAssertEqual(web.asked, ["POST \(api)/silences"])
        XCTAssertEqual(state()?.silence, long)
        XCTAssertEqual(state()?.old.map { $0.id }, ["older-0"])
        // A 5xx is no answer about the silence: the note stays.
        XCTAssertEqual(state()?.unsure.count, 1)
    }

    func testWhatHasPassedIsDroppedAlsoWhenAnEarlierOneOfTheRoundFailed() throws {
        // The one that is still ahead comes first and can't be ended, so the round stops there.
        let ahead = silence("ahead-1", at("2026-01-09T12:00:00Z"))
        try write(PauseState(started: start, ends: at("2026-01-06T15:00:00Z"), ended: at("2026-01-06T15:00:00Z"),
                             old: [ahead, silence("past-0", at("2026-01-06T12:00:00Z"))]))
        web.noAnswer("DELETE", "\(api)/silence/ahead-1")
        try tend(at: at("2026-01-06T17:00:30Z"))
        XCTAssertEqual(state()?.old, [ahead])
    }

    func testTheFileStaysWhileANoteIsUnsettledThoughTheWantedEndHasPassed() throws {
        // Ended by hand long ago. The long silence's making got no answer, and Grafana can't be asked.
        let note = PauseState.Unsure(comment: pausedUntilThe8th, endsAt: at("2026-01-08T17:00:00Z"), noted: start)
        try write(PauseState(started: start, ends: at("2026-01-08T15:00:00Z"), ended: start.addingTimeInterval(20), unsure: [note]))
        web.noAnswer("GET", "\(api)/silences")
        try tend(at: at("2026-01-07T12:00:00Z"))
        XCTAssertEqual(state()?.unsure, [note])
        XCTAssertTrue(fileIsThere)
        // Found at last: too late for a short one, so it is ended.
        grafanaLists([("lost-1", pausedUntilThe8th, "2026-01-08T17:00:00.000Z")])
        web.answer("DELETE", "\(api)/silence/lost-1", status: 200)
        try tend(at: at("2026-01-07T12:00:30Z"))
        XCTAssertEqual(web.asked.suffix(2), ["GET \(api)/silences", "DELETE \(api)/silence/lost-1"])
        XCTAssertFalse(fileIsThere)
    }

    func testARoundThatChangesNothingWritesNothingAndATroubleIsSaidOnce() throws {
        XCTAssertTrue(Pause.start(days: 3, store: home.store, now: start))
        grafanaMakes("made-1")
        try tend(at: start.addingTimeInterval(5))
        // Every write wakes whoever watches the folder. A round with nothing to do leaves the file as it is.
        let before = try FileManager.default.attributesOfItem(atPath: home.store.pauseFile.path)[.systemFileNumber] as? Int
        try tend(at: start.addingTimeInterval(35))
        let after = try FileManager.default.attributesOfItem(atPath: home.store.pauseFile.path)[.systemFileNumber] as? Int
        XCTAssertNotNil(before)
        XCTAssertEqual(before, after)

        // The same failure round after round is one line in the log.
        XCTAssertTrue(Pause.end(store: home.store, now: start.addingTimeInterval(60)))
        said = []
        for round in 1...3 {
            web.answer("POST", "\(api)/silences", status: 403)
            try tend(at: start.addingTimeInterval(60 + 30 * Double(round)))
        }
        XCTAssertEqual(said, ["the silence in Grafana: Making the silence for the time after the pause: Grafana answered 403"])
    }

    func testATroubleOfAnotherShapeDoesNotMakeThePauseUnreadable() throws {
        try Data(#"{"started": "2026-01-05T15:00:00Z", "ends": "2026-01-08T15:00:00Z", "old": [], "trouble": {"text": "from another build"}}"#.utf8)
            .write(to: home.store.pauseFile)
        XCTAssertEqual(state(), PauseState(started: start, ends: at("2026-01-08T15:00:00Z")))
        XCTAssertEqual(state()?.isOn(start.addingTimeInterval(60)), true)
    }
}
