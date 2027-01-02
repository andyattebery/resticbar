import XCTest
@testable import ResticBarCore

/// The owner's script, with real files and real starts of them.
final class PauseScriptTests: XCTestCase {
    private var home: TestHome!
    private let now = at("2026-01-05T15:00:00Z")
    private var said: [String] = []

    override func setUpWithError() throws {
        home = try TestHome()
        said = []
    }

    override func tearDown() {
        home.remove()
    }

    private func run(_ path: String, _ event: PauseScript.Event = .resumed, timeout: TimeInterval = 20, grace: TimeInterval = 1) -> String? {
        var script = PauseScript(path: path, locations: home.locations)
        script.timeout = timeout
        script.grace = grace
        return script.run(event, store: home.store, now: now) { said.append($0) }
    }

    /// The temporary folder is itself behind a link, and the file is started by its own path.
    private func itsOwnPath(_ path: String) -> String {
        guard let found = realpath(path, nil) else { return path }
        defer { free(found) }
        return String(cString: found)
    }

    private var state: PauseScriptState? { home.store.read(PauseScriptState.self, from: home.store.pauseScriptFile) }

    // MARK: - how it is called

    func testTheTwoCalls() throws {
        let path = try home.notingScript()
        XCTAssertNil(run(path, .paused(until: at("2026-01-08T15:00:00Z"))))
        XCTAssertNil(run(path, .resumed))
        XCTAssertEqual(home.scriptCalls(), ["paused 2026-01-08T15:00:00Z", "resumed"])
        XCTAssertEqual(said, ["pause script (start): ok", "pause script (end): ok"])
        XCTAssertNil(state)
    }

    /// The menu bar item hands the helper the same words as the helper hands the script.
    func testTheEventsArguments() {
        for event in [PauseScript.Event.paused(until: at("2026-01-08T15:00:00Z")), .resumed] { XCTAssertEqual(PauseScript.Event(arguments: event.arguments), event) }
        for wrong in [[], ["paused"], ["paused", "tomorrow"], ["paused", "2026-01-08T15:00:00Z", "x"], ["resumed", "x"], ["ended"]] { XCTAssertNil(PauseScript.Event(arguments: wrong)) }
    }

    func testItsUsage() throws {
        XCTAssertEqual(PauseScript.usage, """
        Usage:
          <script> paused <end>
          <script> resumed

        Arguments:
          paused    A pause has started
          <end>     When the pause will end, in UTC,
                    e.g. 2027-01-08T15:00:00Z
          resumed   The pause has ended
        """)
        // What the example shows is what the script gets.
        XCTAssertEqual(PauseScript.Event(arguments: ["paused", "2027-01-08T15:00:00Z"])?.arguments, ["paused", "2027-01-08T15:00:00Z"])
    }

    func testItFindsNothingOnItsInputAndRunsWithoutAShell() throws {
        let path = try home.script(#"read x; echo "$x$#$0" > "\#(home.root.path)/calls""#, name: "a; b $HOME")
        XCTAssertNil(run(path, .resumed))
        XCTAssertEqual(home.scriptCalls(), ["1" + itsOwnPath(path)])
    }

    // MARK: - what can go wrong

    func testItsLastLineSaysWhyItFailed() throws {
        XCTAssertEqual(run(try home.script("echo one; echo '  two  ' >&2; echo; exit 7"), .paused(until: now)), "two")
        XCTAssertEqual(said, ["pause script (start): failed, two"])
        XCTAssertEqual(state, PauseScriptState(event: .paused, time: now, failed: "two"))
        XCTAssertEqual(run(try home.script("exit 7")), "The script exited with code 7.")
        XCTAssertEqual(state, PauseScriptState(event: .resumed, time: now, failed: "The script exited with code 7."))
        XCTAssertEqual(run(try home.script("kill -9 $$")), "The script was terminated by signal 9.")
        // A good one takes the record away.
        XCTAssertNil(run(try home.script("echo fine")))
        XCTAssertNil(state)
    }

    func testOneThatPrintsMuch() throws {
        let why = run(try home.script(#"i=0; while [ $i -lt 20000 ]; do echo "line $i of many"; i=$((i+1)); done; printf '%0500d' 0; exit 1"#))
        XCTAssertEqual(why, String(repeating: "0", count: 200))
    }

    func testOneThatHangs() throws {
        let began = Date()
        // What it has started ends with it.
        let hangs = try home.script("echo almost; sleep 30 & echo $! > \"\(home.root.path)/calls\"; wait")
        XCTAssertEqual(run(hangs, timeout: 1, grace: 1), "The script timed out after 1 seconds.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        let child = try XCTUnwrap(pid_t(home.scriptCalls().first ?? ""))
        XCTAssertTrue(eventually(timeout: 3) { kill(child, 0) == -1 })
        // And so does what doesn't mind being asked, though the script itself does.
        let stubborn = try home.script("(trap '' TERM; sleep 30; sleep 30) & echo $! > \"\(home.root.path)/calls\"; wait")
        XCTAssertEqual(run(stubborn, timeout: 1, grace: 1), "The script timed out after 1 seconds.")
        let left = try XCTUnwrap(pid_t(home.scriptCalls().first ?? ""))
        XCTAssertTrue(eventually(timeout: 3) { kill(left, 0) == -1 })
        // One that doesn't mind being asked.
        XCTAssertEqual(run(try home.script("trap '' TERM; while :; do sleep 0.2; done"), timeout: 1, grace: 1), "The script timed out after 1 seconds.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 15)
    }

    /// Before the file is started the call is on file, without an end: what a helper leaves behind that is killed meanwhile.
    func testACallThatIsCutOffLeavesItsRecord() throws {
        let record = home.store.pauseScriptFile.path
        XCTAssertNil(run(try home.script(#"cp "\#(record)" "\#(home.root.path)/calls""#), .paused(until: now)))
        let during = try home.store.read(PauseScriptState.self, from: XCTUnwrap(URL(string: "file://\(home.root.path)/calls")))
        XCTAssertEqual(during, PauseScriptState(event: .paused, time: now))
        XCTAssertNil(state)
    }

    /// It has ended well, whatever it left running.
    func testOneThatLeavesSomethingRunning() throws {
        let began = Date()
        XCTAssertNil(run(try home.script("sleep 6 & exit 0")))
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
    }

    func testFilesThatAreNotRun() throws {
        let noted = #"echo "$@" >> "\#(home.root.path)/calls""#
        XCTAssertEqual(run(home.root.path + "/bin/nowhere"), "The script “~/bin/nowhere” can’t be found.")
        XCTAssertEqual(run("bin/pause"), "The script “bin/pause” can’t be found.")
        XCTAssertEqual(run(try home.script(noted, mode: 0o644)), "The script “~/bin/pause” isn’t executable.")
        XCTAssertEqual(run(home.root.path + "/bin"), "The script “~/bin” isn’t executable.")
        for mode in [0o775, 0o757] { XCTAssertEqual(run(try home.script(noted, mode: mode)), "The script “~/bin/pause” can be changed by other users.", String(mode, radix: 8)) }
        for mode in [0o775, 0o757, 0o1777] {
            XCTAssertEqual(run(try home.script(noted, folder: "open", folderMode: mode)), "The folder of the script “~/open/pause” can be changed by other users.", String(mode, radix: 8))
        }
        XCTAssertEqual(home.scriptCalls(), [])
        // No first line that says what it is for: nothing takes it for a program.
        let plain = try home.script(noted)
        try Data("echo x\n".utf8).write(to: URL(fileURLWithPath: plain))
        chmod(plain, 0o755)
        XCTAssertEqual(run(plain), "The script couldn’t be started: Exec format error.")
    }

    /// Of a link both folders count, its own and that of the file it leads to.
    func testALink() throws {
        let manager = FileManager.default
        let real = try home.script(#"echo "$@" >> "\#(home.root.path)/calls""#)
        func link(in folder: String, mode: Int, to file: String) throws -> String {
            let place = home.root.appendingPathComponent(folder)
            try manager.createDirectory(at: place, withIntermediateDirectories: true)
            try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: place.path)
            try manager.createSymbolicLink(atPath: place.path + "/pause", withDestinationPath: file)
            return place.path + "/pause"
        }
        XCTAssertNil(run(try link(in: "links", mode: 0o755, to: real)))
        XCTAssertEqual(home.scriptCalls(), ["resumed"])
        // The file itself is started: the link could lead to another one by then.
        let named = try home.script(#"echo "$0" > "\#(home.root.path)/calls""#, name: "real")
        XCTAssertNil(run(try link(in: "named", mode: 0o755, to: named)))
        XCTAssertEqual(home.scriptCalls(), [itsOwnPath(named)])
        XCTAssertEqual(PauseScript.problem(at: try link(in: "open", mode: 0o777, to: real)), .othersCanChangeItsFolder)
        let theirs = try home.script("exit 0", folder: "theirs", folderMode: 0o777)
        XCTAssertEqual(PauseScript.problem(at: try link(in: "more", mode: 0o755, to: theirs)), .othersCanChangeItsFolder)
        XCTAssertEqual(PauseScript.problem(at: try link(in: "broken", mode: 0o755, to: "/no/such/file")), .missing)
        // The system's own programs belong to root.
        XCTAssertNil(PauseScript.problem(at: "/bin/sh"))
    }

    // MARK: - the app's access

    /// macOS holds the script responsible for itself, so ResticBar's Full Disk Access isn't the script's. restic has to have it.
    func testMacOSHoldsTheChildResponsibleForItself() throws {
        let responsible = try responsible()
        for inherits in [false, true] {
            var child: pid_t = 0, answer: pid_t = 0
            let process = ChildProcess(executable: "/bin/sh", arguments: ["-c", "echo $$; sleep 1"], inheritsAccess: inherits)
            let end = process.run(onStdout: { child = pid_t($0) ?? 0; answer = responsible(child) }, onStderr: { _ in })
            XCTAssertEqual(end, .exit(0))
            XCTAssertGreaterThan(child, 0)
            XCTAssertEqual(answer == child, !inherits, "\(answer) for \(child)")
            if inherits { XCTAssertEqual(answer, responsible(getpid())) }
        }
    }

    private func responsible() throws -> (pid_t) -> pid_t {
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        let call = unsafeBitCast(try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")), to: Responsible.self)
        return { call($0) }
    }

    func testTheScriptIsStartedThatWay() throws {
        let responsible = try responsible(), slow = try home.script(#"echo $$ > "\#(home.root.path)/calls"; sleep 1"#)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = PauseScript(path: slow, locations: self.home.locations).run(.resumed, store: self.home.store, now: self.now) { _ in }
            done.signal()
        }
        XCTAssertTrue(eventually { !home.scriptCalls().isEmpty })
        let child = try XCTUnwrap(pid_t(home.scriptCalls()[0]))
        XCTAssertEqual(responsible(child), child)
        done.wait()
    }

    func testWithoutThatCallNothingIsStarted() {
        let process = ChildProcess(executable: "/usr/bin/true", arguments: [], environment: nil, access: nil, disclaim: "no_such_call_in_macos")
        XCTAssertEqual(process.run(onStdout: { _ in }, onStderr: { _ in }), .notStarted("macOS would give it ResticBar’s Full Disk Access"))
    }

    // MARK: - a stand-in

    /// For an app that must start nobody's script: all but the start is as it is.
    func testWithAStandInTheFileIsNotStarted() throws {
        let path = try home.notingScript()
        var heard: [PauseScript.Event] = [], answer: String?
        func script(_ path: String, _ locations: Locations) -> PauseScript {
            var script = PauseScript(path: path, locations: locations)
            script.standIn = { heard.append($0); return answer }
            return script
        }
        home.preferences.values["pauseScript"] = path
        func command(_ arguments: [String]) -> Int32? { Commands.pauseScript(arguments: arguments, locations: home.locations, script: script) { _ in } }
        XCTAssertEqual(command(["paused", "2026-01-08T15:00:00Z"]), 0)
        answer = "no network"
        XCTAssertEqual(command(["resumed"]), 1)
        XCTAssertEqual(state?.failed, "no network")
        // A run that notices a pause's end.
        answer = nil
        try home.store.write(PauseState(started: Date().addingTimeInterval(-90000), ends: Date().addingTimeInterval(-60)), to: home.store.pauseFile)
        _ = BackupRun(setName: "home", environment: RunEnvironment(locations: home.locations, secrets: home.secrets, power: FakePower(), keepAwake: FakeKeepAwake(),
                                                                  web: FakeWeb(), launchctl: FakeLaunchctl(), pauseScript: script)).run()
        XCTAssertNil(state)
        XCTAssertEqual(heard, [.paused(until: at("2026-01-08T15:00:00Z")), .resumed, .resumed])
        XCTAssertEqual(home.scriptCalls(), [])
        // A file that is gone is said all the same.
        try FileManager.default.removeItem(atPath: path)
        XCTAssertEqual(command(["resumed"]), 1)
        XCTAssertEqual(heard.count, 3)
    }

    // MARK: - one after the other

    /// The call for a new pause must not overtake the one for the end of the last, which another helper is still making.
    func testASecondCallWaitsForTheFirst() throws {
        let slow = try home.script(#"[ "$1" = resumed ] && sleep 1; echo "$1" >> "\#(home.root.path)/calls""#)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            _ = PauseScript(path: slow, locations: self.home.locations).run(.resumed, store: self.home.store, now: self.now) { _ in }
            done.signal()
        }
        XCTAssertTrue(eventually { FileLock.isHeld(at: home.store.pauseScriptLockFile) })
        XCTAssertNil(run(slow, .paused(until: now)))
        done.wait()
        XCTAssertEqual(home.scriptCalls(), ["resumed", "paused"])
    }

    // MARK: - for how long it matters

    func testForHowLongAFailureStands() {
        let pause = PauseState(started: now, ends: now.addingTimeInterval(86400))
        let atStart = PauseScriptState(event: .paused, time: now, failed: "x")
        XCTAssertTrue(atStart.stands(pause: pause, now: now.addingTimeInterval(86399)))
        XCTAssertFalse(atStart.stands(pause: pause, now: now.addingTimeInterval(86400)))
        XCTAssertFalse(atStart.stands(pause: nil, now: now))
        // Of the pause before this one.
        XCTAssertFalse(atStart.stands(pause: PauseState(started: now.addingTimeInterval(60), ends: now.addingTimeInterval(90000)), now: now.addingTimeInterval(120)))
        let atEnd = PauseScriptState(event: .resumed, time: now, failed: "x")
        XCTAssertTrue(atEnd.stands(pause: nil, now: now.addingTimeInterval(86399)))
        XCTAssertFalse(atEnd.stands(pause: nil, now: now.addingTimeInterval(86400)))
    }
}
