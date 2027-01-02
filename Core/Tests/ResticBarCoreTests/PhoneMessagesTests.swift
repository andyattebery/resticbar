import XCTest
@testable import ResticBarCore

final class PhoneMessagesTests: XCTestCase {
    private var home: TestHome!
    private var web: FakeWeb!
    private var said: [String] = []
    private let path = "/1/messages.json"
    private let now = at("2026-01-05T16:00:00Z")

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

    private func client() -> PushoverClient {
        PushoverClient(secrets: home.secrets, transport: web)
    }

    private func message(_ number: Int, set: String = "home", kind: OwnerMessage.Kind = .failure, minutesAgo: Double = 10) -> OwnerMessage {
        OwnerMessage(number: number, time: now.addingTimeInterval(-minutesAgo * 60), set: set, kind: kind,
                     title: kind == .failure ? "Backup failed: \(set)" : "Backup succeeded: \(set)", text: "text \(number)")
    }

    private func wait(_ messages: [OwnerMessage]) throws {
        try home.store.write(AlertsState(unsent: messages), to: home.store.alertsFile)
    }

    private func unsent() -> [Int] {
        (home.store.read(AlertsState.self, from: home.store.alertsFile) ?? AlertsState()).unsent.map { $0.number }
    }

    @discardableResult
    private func send(_ client: PushoverClient?, at time: Date? = nil) -> Int {
        PhoneMessages.sendPending(client: client, store: home.store, now: time ?? now, lockPatience: 0.3, say: { self.said.append($0) })
    }

    /// Sets when a key was last saved, as an installer that fixes one would.
    private func key(_ secret: Secret, savedAt time: Date) {
        home.secrets.items[secret]?.written = time
    }

    private func refused() -> Date? {
        (home.store.read(AlertsState.self, from: home.store.alertsFile) ?? AlertsState()).refused
    }

    private func titlesSent() -> [String] {
        web.requests.map { FakeWeb.fields($0)["title"] ?? "" }
    }

    func testEachSetsMessageIsSentAndTakenOffTheList() throws {
        try wait([message(1, set: "home"), message(2, set: "containers", minutesAgo: 5)])
        try web.answer("POST", path, fixture: "pushover-sent")
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client()), 2)
        XCTAssertEqual(titlesSent(), ["Backup failed: home", "Backup failed: containers"])
        XCTAssertEqual(FakeWeb.fields(web.requests[0])["timestamp"], String(Int(now.timeIntervalSince1970) - 600))
        XCTAssertEqual(unsent(), [])
        XCTAssertEqual(said, ["phone: sent \"Backup failed: home\"", "phone: sent \"Backup failed: containers\""])
    }

    func testNothingWaitsNothingIsAsked() throws {
        XCTAssertEqual(send(client()), 0)
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertTrue(said.isEmpty)
    }

    func testOfASetsMessagesOnlyTheNewestIsSent() throws {
        try wait([message(1, minutesAgo: 120), message(2, kind: .goodAgain, minutesAgo: 60), message(3, set: "containers", minutesAgo: 30)])
        try web.answer("POST", path, fixture: "pushover-sent")
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client()), 2)
        XCTAssertEqual(titlesSent(), ["Backup succeeded: home", "Backup failed: containers"])
        XCTAssertEqual(unsent(), [])
        XCTAssertEqual(said.first, "phone: dropped \"Backup failed: home\", a newer message of its set waits")
    }

    func testAMessageOlderThanSevenDaysIsDropped() throws {
        try wait([message(1, minutesAgo: 7 * 24 * 60 + 1), message(2, set: "containers", minutesAgo: 7 * 24 * 60 - 1)])
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client()), 1)
        XCTAssertEqual(titlesSent(), ["Backup failed: containers"])
        XCTAssertEqual(unsent(), [])
        XCTAssertEqual(said.first, "phone: dropped \"Backup failed: home\", older than 7 days")
    }

    private func notSentSince() -> Date? {
        home.store.read(AlertsState.self, from: home.store.alertsFile)?.notSentSince
    }

    /// Since when nothing gets through. A newer message of the set takes the older one's place meanwhile, and the count goes on.
    func testSinceWhenNoMessageGetsThrough() throws {
        func add(_ new: OwnerMessage) throws {
            var alerts = try XCTUnwrap(home.store.read(AlertsState.self, from: home.store.alertsFile))
            alerts.unsent.append(new)
            try home.store.write(alerts, to: home.store.alertsFile)
        }
        func later(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }
        try wait([message(1)])
        XCTAssertNil(notSentSince())
        web.noAnswer("POST", path)
        send(client())
        XCTAssertEqual(notSentSince(), now)
        for hours in [10.0, 20, 30] {
            try add(message(Int(hours), minutesAgo: -hours * 60))
            web.noAnswer("POST", path)
            send(client(), at: later(hours))
            XCTAssertEqual(unsent(), [Int(hours)])
            XCTAssertEqual(notSentSince(), now)
        }
        // One gets through. The next that doesn't begins the count anew, and so does a refusal.
        try web.answer("POST", path, fixture: "pushover-sent")
        send(client(), at: later(31))
        XCTAssertNil(notSentSince())
        try add(message(40, minutesAgo: -40 * 60))
        try web.answer("POST", path, fixture: "pushover-refused")
        send(client(), at: later(40))
        XCTAssertEqual(notSentSince(), later(40))
    }

    /// One set's message gets through and the other's doesn't: the phone is reached, so the count begins at the second.
    func testOneThatGetsThroughBeginsTheCountAnew() throws {
        try home.store.write(AlertsState(unsent: [message(1), message(2, set: "containers", minutesAgo: 5)], notSentSince: now.addingTimeInterval(-50_000)), to: home.store.alertsFile)
        try web.answer("POST", path, fixture: "pushover-sent")
        web.noAnswer("POST", path)
        send(client())
        XCTAssertEqual(unsent(), [2])
        XCTAssertEqual(notSentSince(), now)
    }

    /// With nothing that waits there is nothing to count: after seven days, and without Pushover.
    func testTheCountEndsWhenNothingWaits() throws {
        for (client, messages) in [(client(), [message(1, minutesAgo: 8 * 24 * 60)]), (nil, [message(1)])] as [(PushoverClient?, [OwnerMessage])] {
            try home.store.write(AlertsState(unsent: messages, notSentSince: now.addingTimeInterval(-8 * 86400)), to: home.store.alertsFile)
            send(client)
            XCTAssertEqual(unsent(), [])
            XCTAssertNil(notSentSince())
        }
        XCTAssertTrue(web.requests.isEmpty)
    }

    func testARefusedMessageStaysAndNothingIsSentUntilAKeyIsSavedAnew() throws {
        key(.pushoverToken, savedAt: now.addingTimeInterval(-3600))
        key(.pushoverUser, savedAt: now.addingTimeInterval(-3600))
        try wait([message(1, set: "home"), message(2, set: "containers", minutesAgo: 5)])
        try web.answer("POST", path, fixture: "pushover-refused")
        XCTAssertEqual(send(client()), 0)
        XCTAssertEqual(web.requests.count, 1)
        XCTAssertEqual(unsent(), [1, 2])
        XCTAssertEqual(refused(), now)
        XCTAssertEqual(said, ["phone: not sent, Pushover answered 400: application token is invalid. Not tried again until one of Pushover's keys is saved anew, or for a day"])

        // Pushover says the same request won't work a second time. So the next rounds ask nothing.
        try web.answer("POST", path, fixture: "pushover-sent")
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(3600)), 0)
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(86399)), 0)
        XCTAssertEqual(web.requests.count, 1)
        XCTAssertEqual(unsent(), [1, 2])

        // The token is saved anew: both go out, and the refusal is forgotten.
        key(.pushoverToken, savedAt: now.addingTimeInterval(86000))
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(86100)), 2)
        XCTAssertEqual(unsent(), [])
        XCTAssertNil(refused())
        XCTAssertFalse(said.joined().contains("made-up-token-123"))
        XCTAssertFalse(said.joined().contains("made-up-user-456"))
    }

    func testADayAfterARefusalItIsTriedOnceMore() throws {
        key(.pushoverToken, savedAt: now.addingTimeInterval(-3600))
        key(.pushoverUser, savedAt: now.addingTimeInterval(-3600))
        try wait([message(1, minutesAgo: 0)])
        try web.answer("POST", path, fixture: "pushover-refused")
        try web.answer("POST", path, fixture: "pushover-refused")
        XCTAssertEqual(send(client()), 0)
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(86400)), 0)
        XCTAssertEqual(web.requests.count, 2)
        XCTAssertEqual(refused(), now.addingTimeInterval(86400))
    }

    func testOnlyPushoversOwnRefusalIsOne() throws {
        key(.pushoverToken, savedAt: now.addingTimeInterval(-3600))
        key(.pushoverUser, savedAt: now.addingTimeInterval(-3600))
        try wait([message(1)])
        // A 403 from something in between, without Pushover's "status": 0, says nothing about the keys.
        web.answer("POST", path, status: 403, body: "<html>blocked</html>")
        XCTAssertEqual(send(client()), 0)
        XCTAssertNil(refused())
        XCTAssertEqual(said, ["phone: not sent, Pushover answered 403"])
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(60)), 1)
    }

    func testARefusalIsKeptToTheNextWholeSecond() throws {
        // The file keeps whole seconds. A key saved in the same second, before the refusal, must not look newer.
        let moment = now.addingTimeInterval(0.4)
        key(.pushoverToken, savedAt: now.addingTimeInterval(0.2))
        key(.pushoverUser, savedAt: now.addingTimeInterval(0.2))
        try wait([message(1)])
        try web.answer("POST", path, fixture: "pushover-refused")
        XCTAssertEqual(send(client(), at: moment), 0)
        XCTAssertEqual(refused(), now.addingTimeInterval(1))
        // The next start, in the same second and the one after: nothing is asked.
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(0.8)), 0)
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(1.5)), 0)
        XCTAssertEqual(web.requests.count, 1)
    }

    func testARefusalDatedAheadOfTheClockHoldsNothingBack() throws {
        key(.pushoverToken, savedAt: now.addingTimeInterval(-3600))
        key(.pushoverUser, savedAt: now.addingTimeInterval(-3600))
        try home.store.write(AlertsState(unsent: [message(1)], refused: now.addingTimeInterval(30 * 86400)), to: home.store.alertsFile)
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client()), 1)
        XCTAssertNil(refused())
    }

    /// While the keychain doesn't give the keys, the message waits, and it goes out once it does.
    func testWithoutItsKeysAMessageWaits() throws {
        try wait([message(1)])
        home.secrets.build = 2
        XCTAssertEqual(send(client()), 0)
        XCTAssertEqual(unsent(), [1])
        XCTAssertNil(refused())
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(said, ["phone: not sent, no key for Pushover: the keychain refused it (error -25293)"])
        home.secrets.build = 1
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client()), 1)
        XCTAssertEqual(unsent(), [])
    }

    func testNoAnswerIsNotARefusal() throws {
        try wait([message(1)])
        web.noAnswer("POST", path)
        XCTAssertEqual(send(client()), 0)
        XCTAssertNil(refused())
        XCTAssertEqual(said, ["phone: not sent, Pushover wasn't reached: no answer in time"])
        // So the next round tries again at once.
        try web.answer("POST", path, fixture: "pushover-sent")
        XCTAssertEqual(send(client(), at: now.addingTimeInterval(60)), 1)
    }

    func testWhileAnotherHelperSendsNothingIsSent() throws {
        try wait([message(1)])
        let held = try XCTUnwrap(FileLock.tryLock(at: home.store.phoneLockFile))
        XCTAssertEqual(send(client()), 0)
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(unsent(), [1])
        held.unlock()
    }

    func testAMessageAddedDuringARoundIsSentInTheSameRound() throws {
        try wait([message(1, set: "home")])
        try web.answer("POST", path, fixture: "pushover-sent")
        try web.answer("POST", path, fixture: "pushover-sent")
        var added = false
        web.onRequest = { _ in
            guard !added else { return }
            added = true
            // Another helper's run ends meanwhile and adds its message.
            var alerts = self.home.store.read(AlertsState.self, from: self.home.store.alertsFile) ?? AlertsState()
            alerts.unsent.append(self.message(2, set: "containers", minutesAgo: 0))
            try? self.home.store.write(alerts, to: self.home.store.alertsFile)
        }
        XCTAssertEqual(send(client()), 2)
        XCTAssertEqual(titlesSent(), ["Backup failed: home", "Backup failed: containers"])
        XCTAssertEqual(unsent(), [])
    }

    func testAMessageThatANewerOneReplacedDuringTheRoundIsNotSent() throws {
        try wait([message(1, set: "containers", minutesAgo: 30), message(2, set: "home", minutesAgo: 20)])
        try web.answer("POST", path, fixture: "pushover-sent")
        try web.answer("POST", path, fixture: "pushover-sent")
        var added = false
        web.onRequest = { _ in
            guard !added else { return }
            added = true
            // While the first is on its way, home is good again: its failure's message is replaced.
            var alerts = self.home.store.read(AlertsState.self, from: self.home.store.alertsFile) ?? AlertsState()
            alerts.unsent.append(self.message(3, set: "home", kind: .goodAgain, minutesAgo: 0))
            try? self.home.store.write(alerts, to: self.home.store.alertsFile)
        }
        XCTAssertEqual(send(client()), 2)
        XCTAssertEqual(titlesSent(), ["Backup failed: containers", "Backup succeeded: home"])
        XCTAssertEqual(unsent(), [])
    }

    func testWithoutPushoverInTheSettingsTheListIsEmptied() throws {
        try wait([message(1), message(2, set: "containers")])
        XCTAssertEqual(send(nil), 0)
        XCTAssertEqual(unsent(), [])
        XCTAssertEqual(said, ["phone: no Pushover in the settings, 2 unsent dropped"])
        XCTAssertTrue(web.requests.isEmpty)
        XCTAssertEqual(send(nil), 0)
        XCTAssertEqual(said.count, 1)
    }
}
