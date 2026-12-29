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
