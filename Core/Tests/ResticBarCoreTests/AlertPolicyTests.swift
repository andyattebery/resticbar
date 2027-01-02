import XCTest
@testable import ResticBarCore

final class AlertPolicyTests: XCTestCase {
    private var home: TestHome!
    private let utc = TimeZone(identifier: "UTC")!
    /// Fixed, so that a message's text doesn't depend on the Mac that runs the tests.
    private let british = Locale(identifier: "en_GB")
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        home = try TestHome()
        try home.store.makeFolder()
    }

    override func tearDown() {
        home.remove()
    }

    /// Records a run that ended a minute after the one before, and returns the message it made.
    @discardableResult
    private func record(_ outcome: Outcome, set: String = "home", title: String = "Home", unreadable: Int = 0) -> OwnerMessage? {
        clock.addTimeInterval(60)
        let result = madeUpResult(set: set, outcome: outcome, ended: clock, unreadable: outcome == .unreadable ? max(unreadable, 1) : 0)
        return AlertPolicy.record(result: result, title: title, store: home.store, now: clock, zone: utc, locale: british)
    }

    private func alerts() -> AlertsState {
        home.store.read(AlertsState.self, from: home.store.alertsFile) ?? AlertsState()
    }

    private func messages() -> [OwnerMessage] {
        OwnerMessages(store: home.store).all()
    }

    func testAFailureWithNoneOnIsNews() throws {
        let message = try XCTUnwrap(record(.locked))
        XCTAssertEqual(message, OwnerMessage(number: 1, time: clock, set: "home", kind: .failure, title: "Backup failed: Home",
                                             text: "Timed out waiting for the locked repository. Nothing was backed up."))
        XCTAssertEqual(messages(), [message])
        let on = try XCTUnwrap(alerts().sets["home"])
        XCTAssertEqual(on.since, clock)
        XCTAssertEqual(on.reported, .nothingStored)
        XCTAssertEqual(on.result.outcome, .locked)
    }

    func testAFailureThatLastsIsNotNewsAgainAndItsRecordIsTheNewest() throws {
        record(.locked)
        let since = clock
        XCTAssertNil(record(.wrongPassword))
        XCTAssertNil(record(.locked))
        XCTAssertEqual(messages().count, 1)
        let on = try XCTUnwrap(alerts().sets["home"])
        XCTAssertEqual(on.since, since)
        XCTAssertEqual(on.result.outcome, .locked)
        XCTAssertEqual(on.result.ended, clock)
    }

    func testUnreadableThatLastsIsNotNewsAgain() {
        XCTAssertNotNil(record(.unreadable, unreadable: 2))
        XCTAssertEqual(alerts().sets["home"]?.reported, .unreadable)
        XCTAssertNil(record(.unreadable, unreadable: 3))
        XCTAssertEqual(alerts().sets["home"]?.result.unreadable.count, 3)
        XCTAssertEqual(messages().count, 1)
    }

    /// From "a backup was stored without some files" to "nothing was stored": news once more, and only once.
    func testAFailureThatGetsWorseIsNewsOnce() {
        record(.unreadable)
        let worse = record(.failed)
        XCTAssertEqual(worse?.kind, .failure)
        XCTAssertEqual(alerts().sets["home"]?.reported, .nothingStored)
        XCTAssertNil(record(.unreadable))
        XCTAssertNil(record(.failed))
        XCTAssertNil(record(.locked))
        XCTAssertEqual(messages().count, 2)
    }

    func testFromNothingStoredToUnreadableIsNotNews() {
        record(.locked)
        XCTAssertNil(record(.unreadable))
        XCTAssertEqual(alerts().sets["home"]?.reported, .nothingStored)
        XCTAssertEqual(messages().count, 1)
    }

    func testAGoodRunAfterAFailureIsNewsAndClearsIt() throws {
        record(.failed)
        let since = clock
        let message = try XCTUnwrap(record(.ok))
        XCTAssertEqual(message.kind, .goodAgain)
        XCTAssertEqual(message.number, 2)
        XCTAssertEqual(message.title, "Backup succeeded: Home")
        XCTAssertEqual(message.text, ProblemText.goodAgainText(since: since, zone: utc, locale: british))
        XCTAssertEqual(message.text, "Backups had been failing since 15 Jan 2027 at 08:01.")
        XCTAssertEqual(alerts().sets, [:])
    }

    func testAGoodRunWithNoFailureOnChangesNothing() {
        XCTAssertNil(record(.ok))
        XCTAssertTrue(messages().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.store.alertsFile.path))
    }

    func testCancelledAndInterruptedChangeNothing() {
        XCTAssertNil(record(.cancelled))
        XCTAssertNil(record(.interrupted))
        XCTAssertTrue(messages().isEmpty)
        record(.failed)
        let before = alerts()
        XCTAssertNil(record(.cancelled))
        XCTAssertNil(record(.interrupted))
        XCTAssertEqual(alerts(), before)
        XCTAssertEqual(messages().count, 1)
    }

    func testTwoSetsAreKeptApart() {
        record(.failed, set: "home", title: "Home")
        record(.locked, set: "containers", title: "Containers")
        XCTAssertEqual(Set(alerts().sets.keys), ["home", "containers"])
        XCTAssertEqual(record(.ok, set: "home", title: "Home")?.kind, .goodAgain)
        XCTAssertEqual(Set(alerts().sets.keys), ["containers"])
        XCTAssertEqual(messages().map { $0.set }, ["home", "containers", "home"])
        XCTAssertEqual(messages().map { $0.number }, [1, 2, 3])
    }

    func testOnlyTheLastFiftyMessagesAreKeptAndTheNumbersGoOn() {
        for _ in 0..<26 {
            record(.failed)
            record(.ok)
        }
        let kept = messages()
        XCTAssertEqual(kept.count, 50)
        XCTAssertEqual(kept.first?.number, 3)
        XCTAssertEqual(kept.last?.number, 52)
        XCTAssertEqual(record(.failed)?.number, 53)
    }

    /// The files are shared with the other sets' runs: nothing is written while another holds the lock.
    func testItWaitsForTheLockOnTheStateFolder() throws {
        let other = try XCTUnwrap(FileLock.tryLock(at: home.store.sharedLockFile))
        let done = expectation(description: "recorded")
        let result = madeUpResult(outcome: .locked, ended: clock)
        Thread.detachNewThread {
            AlertPolicy.record(result: result, title: "Home", store: self.home.store, now: self.clock, zone: self.utc, locale: self.british)
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.store.alertsFile.path))
        XCTAssertTrue(messages().isEmpty)
        other.unlock()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(messages().count, 1)
        XCTAssertNotNil(alerts().sets["home"])
    }

    /// A lock that never comes free doesn't keep the helper for good: it says so and goes on.
    func testALockThatStaysIsGivenUpOn() throws {
        let other = try XCTUnwrap(FileLock.tryLock(at: home.store.sharedLockFile))
        var said: [String] = []
        let began = Date()
        let message = AlertPolicy.record(result: madeUpResult(outcome: .locked, ended: clock), title: "Home", store: home.store,
                                         now: clock, zone: utc, locale: british, lockPatience: 0.4, complain: { said.append($0) })
        other.unlock()
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.3)
        XCTAssertNotNil(message)
        XCTAssertEqual(said, ["the lock on the state folder couldn't be had; going on without it"])
    }

    func testAFileThatCannotBeWrittenIsSaid() throws {
        try FileManager.default.removeItem(at: home.locations.stateFolder)
        var said: [String] = []
        let message = AlertPolicy.record(result: madeUpResult(outcome: .locked, ended: clock), title: "Home", store: home.store,
                                         now: clock, zone: utc, locale: british, lockPatience: 0.2, complain: { said.append($0) })
        XCTAssertNil(message)
        XCTAssertEqual(said.count, 2)
        XCTAssertTrue(said.last?.hasPrefix("what the owner is told couldn't be written: ") ?? false)
    }

    func testWrongSettingsAreNews() {
        clock.addTimeInterval(60)
        let result = madeUpResult(outcome: .badSettings, ended: clock, message: "first\nsecond")
        let message = AlertPolicy.record(result: result, title: "home", store: home.store, now: clock, zone: utc, locale: british)
        XCTAssertEqual(message?.title, "Backup failed: home")
        XCTAssertEqual(message?.text, "Settings error: first (and 1 more)")
        XCTAssertEqual(alerts().sets["home"]?.reported, .nothingStored)
    }

    // MARK: - the phone

    func testNewsWaitsForThePhoneOnlyWhenAskedTo() throws {
        clock.addTimeInterval(60)
        let failed = madeUpResult(outcome: .locked, ended: clock)
        let first = try XCTUnwrap(AlertPolicy.record(result: failed, title: "Home", store: home.store, now: clock, zone: utc, locale: british, forThePhone: true))
        XCTAssertEqual(alerts().unsent, [first])
        XCTAssertEqual(messages(), [first])
        // The failure lasts: no news, so nothing more for the phone.
        clock.addTimeInterval(60)
        XCTAssertNil(AlertPolicy.record(result: madeUpResult(outcome: .locked, ended: clock), title: "Home", store: home.store,
                                        now: clock, zone: utc, locale: british, forThePhone: true))
        XCTAssertEqual(alerts().unsent, [first])
        // Good again, with the phone asked for: both wait, in order.
        clock.addTimeInterval(60)
        let second = try XCTUnwrap(AlertPolicy.record(result: madeUpResult(outcome: .ok, ended: clock), title: "Home", store: home.store,
                                                      now: clock, zone: utc, locale: british, forThePhone: true))
        XCTAssertEqual(alerts().unsent, [first, second])
        XCTAssertEqual(alerts().sets, [:])
        // Another set's failure without the phone: a message for the owner, none for the phone.
        XCTAssertNotNil(record(.locked, set: "containers", title: "Containers"))
        XCTAssertEqual(alerts().unsent, [first, second])
        XCTAssertEqual(messages().count, 3)
    }

    func testAnAlertsFileFromBeforeThePhoneIsRead() throws {
        let old = #"{"sets": {"home": {"since": "2026-01-05T15:04:10Z", "reported": "nothing-stored", "result": {"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "locked", "resticExitCode": 11, "message": "", "unreadable": {"count": 0, "items": []}}}}}"#
        try Data(old.utf8).write(to: home.store.alertsFile)
        XCTAssertEqual(alerts().sets["home"]?.reported, .nothingStored)
        XCTAssertEqual(alerts().unsent, [])
    }

    func testThePhonesCopyHasNoneOfResticsOwnWords() throws {
        clock.addTimeInterval(60)
        let words = "Fatal: unable to open config file: http://alex:***@backup.example.com:8000/config at 192.0.2.10: unexpected HTTP response (502): 502 Bad Gateway"
        let failed = madeUpResult(outcome: .failed, ended: clock, message: words, exitCode: 1)
        let message = try XCTUnwrap(AlertPolicy.record(result: failed, title: "Home", store: home.store, now: clock, zone: utc, locale: british, forThePhone: true))
        // The Mac's own notification has restic's words. What leaves the Mac doesn't.
        XCTAssertEqual(message.text, words)
        XCTAssertEqual(messages().first?.text, words)
        let phone = try XCTUnwrap(alerts().unsent.first)
        XCTAssertEqual(phone.text, "The backup failed. See ResticBar on your Mac for details.")
        XCTAssertEqual(phone.title, "Backup failed: Home")
        XCTAssertEqual(phone.number, message.number)
        for part in ["backup.example.com", "192.0.2.10", "alex", "http"] {
            XCTAssertFalse(phone.text.contains(part) || phone.title.contains(part), part)
        }
        // For a server that isn't reached the Mac says why, and the phone the same as for any other failure of restic's.
        clock.addTimeInterval(60)
        let gone = madeUpResult(set: "music", outcome: .failed, ended: clock, message: "Fatal: unable to open config file: Head \"http://alex:***@backup.example.com:8000/config\": "
                                + "dial tcp 192.0.2.10:8000: connect: connection refused", exitCode: 1)
        XCTAssertEqual(AlertPolicy.record(result: gone, title: "Music", store: home.store, now: clock, zone: utc, locale: british, forThePhone: true)?.text,
                       "The repository can’t be reached: connection refused.")
        XCTAssertEqual(alerts().unsent.last?.text, phone.text)
        // Every other failure's text is fixed words and a count, the same for both.
        clock.addTimeInterval(60)
        let unreadable = madeUpResult(set: "containers", outcome: .unreadable, ended: clock, unreadable: 2)
        _ = AlertPolicy.record(result: unreadable, title: "Containers", store: home.store, now: clock, zone: utc, locale: british, forThePhone: true)
        XCTAssertEqual(alerts().unsent.last?.text, "2 files couldn’t be read. Everything else was backed up.")
        XCTAssertEqual(ProblemText.phoneMessage(for: madeUpResult(outcome: .locked)), ProblemText.message(for: madeUpResult(outcome: .locked)))
    }

    func testAfterWrongSettingsAFailureOfAnotherKindIsNews() throws {
        // Wrong settings can't reach the phone.
        clock.addTimeInterval(60)
        XCTAssertNotNil(AlertPolicy.record(result: madeUpResult(outcome: .badSettings, ended: clock, message: "x"), title: "home",
                                           store: home.store, now: clock, zone: utc, locale: british, forThePhone: false))
        XCTAssertEqual(alerts().unsent, [])
        let since = try XCTUnwrap(alerts().sets["home"]?.since)
        // The settings are fixed, and the repository isn't reached: that is told, and to the phone for the first time.
        clock.addTimeInterval(60)
        let second = try XCTUnwrap(AlertPolicy.record(result: madeUpResult(outcome: .locked, ended: clock), title: "Home", store: home.store,
                                                      now: clock, zone: utc, locale: british, forThePhone: true))
        XCTAssertEqual(second.kind, .failure)
        XCTAssertEqual(alerts().unsent.map { $0.number }, [second.number])
        XCTAssertEqual(alerts().sets["home"]?.since, since)
        XCTAssertEqual(alerts().sets["home"]?.result.outcome, .locked)
        // It lasts: not again.
        clock.addTimeInterval(60)
        XCTAssertNil(AlertPolicy.record(result: madeUpResult(outcome: .locked, ended: clock), title: "Home", store: home.store,
                                        now: clock, zone: utc, locale: british, forThePhone: true))
        XCTAssertEqual(messages().count, 2)
    }

    func testNoTextForThePhoneHoldsAPath() {
        // After wrong settings nothing is sent today. Should that change, the phone still gets no path.
        let wrong = madeUpResult(outcome: .badSettings, message: "\"restic\" names a path that can’t be found: ~/bin/restic\nsecond")
        XCTAssertEqual(ProblemText.phoneMessage(for: wrong), "ResticBar has a settings error. Nothing was backed up. See ResticBar on your Mac for details.")
        for outcome in [Outcome.unreadable, .locked, .wrongPassword, .noRepository, .noFullDiskAccess, .keychainRefused, .failed, .badSettings] {
            let text = ProblemText.phoneMessage(for: madeUpResult(outcome: outcome, message: "open /data/secret-name.txt: refused", unreadable: 3))
            XCTAssertFalse(text.contains("/data") || text.contains("secret-name"), outcome.rawValue)
        }
    }
}
