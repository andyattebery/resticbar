import XCTest
@testable import ResticBarCore

final class ChildProcessTests: XCTestCase {
    /// What a child finds on its stdin, also when it is more than a pipe holds, and when the child doesn't read it.
    func testAnInput() {
        for size in [0, 5, 300_000] {
            let text = String(repeating: "x", count: size)
            var out: [String] = []
            XCTAssertEqual(ChildProcess(executable: "/usr/bin/wc", arguments: ["-c"]).run(input: text, onStdout: { out.append($0) }, onStderr: { _ in }), .exit(0))
            XCTAssertEqual(out.map { $0.trimmingCharacters(in: .whitespaces) }, ["\(size)"])
        }
        XCTAssertEqual(ChildProcess(executable: "/usr/bin/true", arguments: []).run(input: String(repeating: "x", count: 300_000), onStdout: { _ in }, onStderr: { _ in }), .exit(0))
        XCTAssertEqual(ChildProcess(executable: "/no/such/program", arguments: []).run(input: "x", onStdout: { _ in }, onStderr: { _ in }), .notStarted("No such file or directory"))
        // Neither the pipe nor the thread that fills it is left behind.
        func open() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        XCTAssertTrue(eventually { open() < 60 })
        let before = open()
        for _ in 0..<5 { _ = ChildProcess(executable: "/usr/bin/true", arguments: []).run(input: String(repeating: "x", count: 300_000), onStdout: { _ in }, onStderr: { _ in }) }
        XCTAssertTrue(eventually { open() <= before }, "\(before), then \(open())")
        // Without one there is nothing to read.
        var out: [String] = []
        _ = ChildProcess(executable: "/usr/bin/wc", arguments: ["-c"]).run(onStdout: { out.append($0) }, onStderr: { _ in })
        XCTAssertEqual(out.map { $0.trimmingCharacters(in: .whitespaces) }, ["0"])
    }

    private let access = RepositoryAccess(address: "made-up-address-1", password: "made-up-password-2")

    private func shell(_ script: String, access: RepositoryAccess? = nil) -> ChildProcess {
        guard let access else { return ChildProcess(executable: "/bin/sh", arguments: ["-c", script]) }
        return ChildProcess(command: ResticCommand(executable: "/bin/sh", arguments: ["-c", script]), access: access)
    }

    private func run(_ process: ChildProcess) -> (end: ChildProcess.End, out: [String], err: [String]) {
        var out: [String] = [], err: [String] = []
        let end = process.run(onStdout: { out.append($0) }, onStderr: { err.append($0) })
        return (end, out, err)
    }

    func testOutputErrorsAndTheExitCode() {
        let result = run(shell("echo one; echo two >&2; printf three; exit 7"))
        XCTAssertEqual(result.end, .exit(7))
        XCTAssertEqual(result.out, ["one", "three"])
        XCTAssertEqual(result.err, ["two"])
    }

    /// What the program took at most is how a search knows how many fit at once.
    func testThePeakOfItsMemory() {
        func peak(_ command: String) -> Int {
            let child = ChildProcess(executable: "/bin/bash", arguments: ["-c", command])
            XCTAssertEqual(child.peakMemory, 0, "nothing is known before the end")
            XCTAssertEqual(child.run(onStdout: { _ in }, onStderr: { _ in }), .exit(0))
            return child.peakMemory
        }
        let small = peak("true"), big = peak("printf -v text '%50000000s' ''")
        XCTAssertGreaterThan(small, 100_000)
        XCTAssertLessThan(small, 30_000_000)
        XCTAssertGreaterThan(big, small + 40_000_000)
    }

    /// Each secret comes whole, and then the end: the program that reads it doesn't wait for more.
    func testTheTwoSecretsComeInDescriptors3And4() {
        let result = run(shell("cat /dev/fd/3; echo; cat /dev/fd/4; echo; cat", access: access))
        XCTAssertEqual(result.end, .exit(0))
        XCTAssertEqual(result.out, ["made-up-address-1", "made-up-password-2"])
    }

    /// A new pipe takes the lowest free numbers, which are 3 and 4 in a helper that has nothing else open.
    func testTheSecretsArriveAlsoWhen3And4AreFreeInTheStarter() throws {
        // A test's process has the low numbers in use. They are put aside, so that the next pipe gets them.
        var aside: [(low: Int32, high: Int32)] = []
        for low in Int32(3)...12 where fcntl(low, F_GETFD) != -1 {
            aside.append((low, fcntl(low, F_DUPFD_CLOEXEC, 200)))
            close(low)
        }
        let result = run(shell("cat /dev/fd/3; echo; cat /dev/fd/4; echo; echo word >&2", access: access))
        for (low, high) in aside {
            dup2(high, low)
            close(high)
        }
        XCTAssertFalse(aside.isEmpty)
        XCTAssertEqual(result.end, .exit(0))
        XCTAssertEqual(result.out, ["made-up-address-1", "made-up-password-2"])
        XCTAssertEqual(result.err, ["word"])
    }

    /// A starter without an input and an output of its own, whose pipes would get those numbers.
    func testAStarterWithoutInputAndOutput() {
        let aside = (0...2).map { fcntl(Int32($0), F_DUPFD_CLOEXEC, 200) }
        for low in Int32(0)...2 { close(low) }
        let result = run(shell("cat; cat /dev/fd/3; echo; cat /dev/fd/4; echo; echo word >&2", access: access))
        for low in 0...2 {
            dup2(aside[low], Int32(low))
            close(aside[low])
        }
        XCTAssertEqual(result.end, .exit(0))
        XCTAssertEqual(result.out, ["made-up-address-1", "made-up-password-2"])
        XCTAssertEqual(result.err, ["word"])
    }

    func testAChildHasNoOtherDescriptor() throws {
        let null = open("/dev/null", O_RDONLY)
        let extra = fcntl(null, F_DUPFD, 50)
        close(null)
        defer { close(extra) }
        // What the shell was started with.
        let list = "for n in 0 1 2 3 4 5 6 7 8 9 \(extra); do if (: <&$n) 2>/dev/null; then echo $n; fi; done"
        XCTAssertEqual(run(shell(list)).out, ["0", "1", "2"])
        XCTAssertEqual(run(shell(list, access: access)).out, ["0", "1", "2", "3", "4"])
    }

    func testTheSecretsAreNotInTheArgumentsOrTheEnvironment() {
        let result = run(shell("ps -ww -o command= -p $$; env", access: access))
        XCTAssertGreaterThan(result.out.count, 3)
        XCTAssertFalse(result.out.joined().contains("made-up-"))
    }

    /// The menu bar item starts the helper from a dispatch queue, whose threads block signals.
    func testAChildOfADispatchQueueCanBeInterrupted() {
        let process = ChildProcess(executable: "/bin/sleep", arguments: ["20"])
        let done = expectation(description: "it ends")
        var end: ChildProcess.End?
        DispatchQueue(label: "starts it").async {
            var all = sigset_t()
            sigfillset(&all)
            pthread_sigmask(SIG_BLOCK, &all, nil)
            end = self.run(process).end
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.3)
        process.interrupt()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(end, .signal(SIGINT))
    }

    /// `resticbar-helper restic` ignores SIGINT itself, and restic has to get it all the same.
    func testAChildOfAProcessThatIgnoresTheSignalCanBeInterrupted() {
        let before = signal(SIGINT, SIG_IGN)
        defer { signal(SIGINT, before) }
        let process = ChildProcess(executable: "/bin/sleep", arguments: ["20"])
        let done = expectation(description: "it ends")
        var end: ChildProcess.End?
        Thread.detachNewThread {
            end = self.run(process).end
            done.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.3)
        process.interrupt()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(end, .signal(SIGINT))
    }

    func testAnInterruptBeforeTheStartIsNotLost() {
        let process = ChildProcess(executable: "/bin/sleep", arguments: ["20"])
        process.interrupt()
        XCTAssertEqual(run(process).end, .signal(SIGINT))
        // After the end there is nobody to send it to.
        process.interrupt()
    }

    func testAProgramThatIsNotThere() {
        XCTAssertEqual(run(ChildProcess(executable: "/no/such/program", arguments: [])).end, .notStarted("No such file or directory"))
        XCTAssertEqual(ChildProcess(executable: "/etc/hosts", arguments: []).runInherited(), .notStarted("Permission denied"))
    }

    func testTheEnvironmentIsTheOneGivenOrTheStartersOwn() {
        let given = ChildProcess(executable: "/usr/bin/env", arguments: [], environment: ["ONE": "a=b", "TWO": "é"])
        XCTAssertEqual(run(given).out.sorted(), ["ONE=a=b", "TWO=é"])
        XCTAssertTrue(run(ChildProcess(executable: "/usr/bin/env", arguments: [])).out.contains { $0.hasPrefix("PATH=") })
    }

    /// Nothing is lost between the pipe and the lines.
    func testMuchOutput() {
        let result = run(shell("i=0; while [ $i -lt 20000 ]; do echo \"line $i\"; i=$((i+1)); done"))
        XCTAssertEqual(result.out.count, 20000)
        XCTAssertEqual(result.out.last, "line 19999")
    }

    /// Every descriptor is closed again: a helper starts restic up to three times, the menu bar item the helper for months.
    func testNoDescriptorIsLeftOpen() {
        func open() -> Int { (0..<512).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }
        _ = run(shell("true", access: access))
        let before = open()
        for _ in 0..<20 { _ = run(shell("echo x", access: access)) }
        for _ in 0..<20 { _ = run(ChildProcess(executable: "/no/such/program", arguments: [])) }
        XCTAssertEqual(open(), before)
    }
}
