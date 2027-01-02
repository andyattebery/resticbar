import XCTest
@testable import ResticBarCore

final class ActionsTests: XCTestCase {
    private let home = "io.github.andyattebery.resticbar.backup.home"
    private let containers = "io.github.andyattebery.resticbar.backup.containers"

    private func inputs(loaded: [String], live: [(String, RunState.Phase)] = []) -> StatusInputs {
        let began = at("2026-01-05T15:00:00Z")
        return StatusInputs(
            settings: .ok(madeUpSettings()),
            liveRuns: live.map { RunState(set: $0.0, started: began, phase: $0.1, since: began, progress: nil) },
            jobs: ["home", "containers"].map { JobState(set: $0, fileExists: true, loaded: loaded.contains($0), background: .enabled) })
    }

    func testBackUpNowStartsEverySetInTheSettingsOrder() {
        let launchctl = FakeLaunchctl()
        launchctl.loaded = [home, containers]
        XCTAssertEqual(Actions.startAll(inputs(loaded: ["home", "containers"]), launchctl: launchctl), [])
        XCTAssertEqual(launchctl.calls, ["kickstart \(home)", "kickstart \(containers)"])
    }

    func testBackUpNowSaysWhichSetItCouldNotStart() {
        let launchctl = FakeLaunchctl()
        launchctl.loaded = [home]
        XCTAssertEqual(Actions.startAll(inputs(loaded: ["home"]), launchctl: launchctl), ["Containers"])
        XCTAssertEqual(launchctl.calls, ["kickstart \(home)"])

        // launchd refuses a job that the menu bar item thought was loaded.
        let gone = FakeLaunchctl()
        XCTAssertEqual(Actions.startAll(inputs(loaded: ["home", "containers"]), launchctl: gone), ["Home", "Containers"])
    }

    /// Whether a set shows a sign of its start is only asked of those that launchd took. The others were said already.
    func testTheSetsThatLaunchdTook() {
        let both = inputs(loaded: ["home", "containers"])
        XCTAssertEqual(Actions.started(both, notStarted: []), ["home", "containers"])
        XCTAssertEqual(Actions.started(both, notStarted: ["Home"]), ["containers"])
        XCTAssertEqual(Actions.started(both, notStarted: ["Home", "Containers"]), [])
        XCTAssertEqual(Actions.started(inputs(loaded: ["home"]), notStarted: ["Containers"]), ["home"])
    }

    func testBackUpNowWithWrongSettingsStartsNothing() {
        let launchctl = FakeLaunchctl()
        XCTAssertEqual(Actions.startAll(StatusInputs(settings: .wrong(["x"])), launchctl: launchctl), [])
        XCTAssertTrue(launchctl.calls.isEmpty)
    }

    /// launchd took the start, and nothing came of it for one of the two sets.
    func testASetThatWasStartedAndShowsNoSignOfIt() {
        let clicked = at("2026-01-05T15:00:10Z")
        var after = inputs(loaded: ["home", "containers"])
        XCTAssertEqual(Actions.startable(after), ["home", "containers"])
        XCTAssertEqual(Actions.silent(started: ["home", "containers"], since: clicked, inputs: after), ["Home", "Containers"])

        // Home runs; Containers has already ended, after the click.
        after = inputs(loaded: ["home", "containers"], live: [("home", .running)])
        after.lastResults = ["containers": madeUpResult(set: "containers", outcome: .ok, ended: at("2026-01-05T15:00:12Z"))]
        XCTAssertEqual(Actions.silent(started: ["home", "containers"], since: clicked, inputs: after), [])

        // A result from before the click is no sign of this start. A helper that is alive is.
        after = inputs(loaded: ["home", "containers"])
        after.lastResults = ["containers": madeUpResult(set: "containers", outcome: .ok, ended: at("2026-01-05T14:00:00Z"))]
        after.finishing = ["home"]
        XCTAssertEqual(Actions.silent(started: ["home", "containers"], since: clicked, inputs: after), ["Containers"])

        // A set that wasn't started isn't asked about.
        XCTAssertEqual(Actions.silent(started: ["home"], since: clicked, inputs: inputs(loaded: ["home"])), ["Home"])
        XCTAssertEqual(Actions.startable(inputs(loaded: ["home"])), ["home"])
    }

    // MARK: - a click that did nothing

    /// The menu's line about it goes by itself once the sets have started after all, by their schedule or another click.
    func testTheLineAboutAClickThatDidNothingGoesOnceTheSetsHaveRun() {
        let clicked = at("2026-01-05T15:00:10Z"), now = at("2026-01-05T16:30:00Z")
        let notTaken = ActionNote.notTaken(sets: ["home", "containers"], since: clicked), silent = ActionNote.silent(sets: ["home"], since: clicked)
        var later = inputs(loaded: ["home", "containers"])
        later.lastResults = ["home": madeUpResult(set: "home", outcome: .ok, ended: at("2026-01-05T14:00:40Z"))]
        XCTAssertEqual(notTaken.text(later, now: now), "Home and Containers couldn't be started")
        XCTAssertEqual(silent.text(later, now: now), "Home didn't start. Click \"Back Up Now\" again.")

        // Home runs at the next full hour, and then it has run. Containers waits for its own time.
        var running = inputs(loaded: ["home", "containers"], live: [("home", .running)])
        XCTAssertEqual(notTaken.text(running, now: now), "Containers couldn't be started")
        XCTAssertNil(silent.text(running, now: now))
        later.lastResults["home"] = madeUpResult(set: "home", outcome: .failed, ended: at("2026-01-05T16:00:40Z"))
        XCTAssertEqual(notTaken.text(later, now: now), "Containers couldn't be started")
        XCTAssertNil(silent.text(later, now: now))
        running.lastResults["containers"] = madeUpResult(set: "containers", outcome: .ok, ended: at("2026-01-05T16:01:00Z"))
        XCTAssertNil(notTaken.text(running, now: now))
    }

    /// With wrong settings there are no sets to look at. The line doesn't show, and is there again once they are right.
    func testTheLineAboutAClickOutlastsWrongSettings() {
        let clicked = at("2026-01-05T15:00:10Z"), now = at("2026-01-05T16:30:00Z")
        let wrong = StatusInputs(settings: .wrong(["x"])), idle = inputs(loaded: ["home"]), running = inputs(loaded: ["home"], live: [("home", .running)])
        for note in [ActionNote.notTaken(sets: ["home"], since: clicked), .silent(sets: ["home"], since: clicked)] {
            XCTAssertNil(note.text(wrong, now: now))
            XCTAssertFalse(note.isOver(wrong, now: now))
            XCTAssertFalse(note.isOver(idle, now: now))
            XCTAssertTrue(note.isOver(running, now: now))
        }
        // A pause is known whatever the settings are.
        XCTAssertTrue(ActionNote.pauseNotEnded.isOver(wrong, now: now))
        XCTAssertFalse(ActionNote.pauseNotStarted.isOver(wrong, now: now))
    }

    func testTheLineAboutAPauseGoesOnceThePauseIsOnOrOver() {
        let now = at("2026-01-05T16:30:00Z")
        var inputs = inputs(loaded: ["home"])
        XCTAssertEqual(ActionNote.pauseNotStarted.text(inputs, now: now), "The pause couldn't be started")
        XCTAssertNil(ActionNote.pauseNotEnded.text(inputs, now: now))
        inputs.pause = PauseState(started: at("2026-01-05T16:00:00Z"), ends: at("2026-01-06T16:00:00Z"))
        XCTAssertNil(ActionNote.pauseNotStarted.text(inputs, now: now))
        XCTAssertEqual(ActionNote.pauseNotEnded.text(inputs, now: now), "The pause couldn't be ended")
        // It ran out by itself.
        XCTAssertNil(ActionNote.pauseNotEnded.text(inputs, now: at("2026-01-06T16:00:01Z")))
    }

    func testCancelStopsTheRunningAndTheWaitingSet() {
        let launchctl = FakeLaunchctl()
        Actions.cancel(inputs(loaded: ["home", "containers"], live: [("containers", .waiting), ("home", .running)]), launchctl: launchctl)
        XCTAssertEqual(launchctl.calls, ["kill SIGINT \(containers)", "kill SIGINT \(home)"])
    }

    func testCancelWithNothingLiveDoesNothing() {
        let launchctl = FakeLaunchctl()
        Actions.cancel(inputs(loaded: ["home", "containers"]), launchctl: launchctl)
        XCTAssertTrue(launchctl.calls.isEmpty)
    }

    /// At the end of a pause a set can be at work already, started by its own schedule.
    func testASetThatAHelperIsWorkingOnIsNotAskedFor() {
        let launchctl = FakeLaunchctl()
        launchctl.loaded = [home, containers]
        var busy = inputs(loaded: ["home", "containers"], live: [("home", .running)])
        XCTAssertEqual(Actions.startAll(busy, launchctl: launchctl), [])
        XCTAssertEqual(launchctl.calls, ["kickstart \(containers)"])
        XCTAssertEqual(Actions.startable(busy), ["containers"])

        busy = inputs(loaded: ["home", "containers"])
        busy.finishing = ["containers"]
        launchctl.calls = []
        XCTAssertEqual(Actions.startAll(busy, launchctl: launchctl), [])
        XCTAssertEqual(launchctl.calls, ["kickstart \(home)"])
    }
}
