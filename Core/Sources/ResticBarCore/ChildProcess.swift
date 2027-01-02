import Foundation

/// A program the helper starts and waits for. The helper never replaces itself with it:
/// macOS keeps checking the helper, and the child inherits its access, unless it is started without.
///
/// It is started with posix_spawn: Foundation's `Process` can hand over no descriptors beside input and output, and restic
/// gets the repository's address and password in two more.
public final class ChildProcess {
    public enum End: Equatable {
        case exit(Int32)
        /// A signal ended it.
        case signal(Int32)
        /// It could not be started.
        case notStarted(String)
    }

    private let executable: String
    private let arguments: [String]
    private let environment: [String: String]
    private let access: RepositoryAccess?
    /// The call of macOS that makes the child responsible for itself, so that it has no Full Disk Access of the app's.
    private let disclaim: String?
    private let ownGroup: Bool

    private let lock = NSLock()
    /// 0 before the start, and again once the end was collected: macOS may give the number to another program then.
    private var pid: pid_t = 0
    private var interruptWanted = false
    private var wasTerminated = false
    private var peak = 0

    /// The most memory that the program took, in bytes. 0 until its end was collected.
    public var peakMemory: Int { lock.withLock { peak } }

    /// restic, with the repository's address and password.
    public convenience init(command: ResticCommand, access: RepositoryAccess, environment: [String: String]? = nil) {
        self.init(executable: command.executable, arguments: command.arguments, environment: environment, access: access)
    }

    /// Any program with its arguments. The menu bar item starts the helper this way.
    /// Without `inheritsAccess` it doesn't get the app's Full Disk Access, and isn't started where macOS has no way to do that.
    /// With `ownGroup` a signal reaches whatever it has started too.
    public convenience init(executable: String, arguments: [String], environment: [String: String]? = nil, inheritsAccess: Bool = true, ownGroup: Bool = false) {
        self.init(executable: executable, arguments: arguments, environment: environment, access: nil,
                  disclaim: inheritsAccess ? nil : ChildProcess.disclaimCall, ownGroup: ownGroup)
    }

    init(executable: String, arguments: [String], environment: [String: String]?, access: RepositoryAccess?, disclaim: String? = nil, ownGroup: Bool = false) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment ?? ProcessInfo.processInfo.environment
        self.access = access
        self.disclaim = disclaim
        self.ownGroup = ownGroup
    }

    /// In no header of macOS's. Chromium uses it for the same.
    static let disclaimCall = "responsibility_spawnattrs_setdisclaim"

    /// Runs the program to its end, and hands each line of its stdout and stderr to the caller as it comes.
    /// The two handlers are called from two threads, never at the same time as each other.
    /// `input` is what it finds on its stdin. Without it there is nothing.
    public func run(input: String? = nil, onStdout: @escaping (String) -> Void, onStderr: @escaping (String) -> Void) -> End {
        run(input: input, readStdout: { descriptor, lock in ChildProcess.readLines(from: descriptor) { line in lock.withLock { onStdout(line) } } }, onStderr: onStderr)
    }

    /// The same with stdout and stderr in one, so that the lines come in the order in which it wrote them.
    /// `patience` is how long that is read on after its end: something that it has left running can keep it open.
    public func run(onLine: @escaping (String) -> Void, patience: TimeInterval) -> End {
        run(input: nil, readStdout: { descriptor, lock in ChildProcess.readLines(from: descriptor) { line in lock.withLock { onLine(line) } } }, onStderr: { _ in },
            joined: true, patience: patience)
    }

    /// The same for a program whose stdout isn't lines: its bytes come in pieces, as they are read.
    public func run(onStdoutBytes: @escaping (UnsafeRawBufferPointer) -> Void, onStderr: @escaping (String) -> Void) -> End {
        run(input: nil, readStdout: { descriptor, lock in ChildProcess.readPieces(from: descriptor) { piece in lock.withLock { onStdoutBytes(piece) } } },
            onStderr: onStderr)
    }

    private func run(input: String?, readStdout: @escaping (Int32, NSLock) -> Void, onStderr: @escaping (String) -> Void,
                     joined: Bool = false, patience: TimeInterval? = nil) -> End {
        var given: Channel?
        if input != nil {
            guard let channel = Channel() else { return .notStarted(ChildProcess.words(errno)) }
            given = channel
        }
        guard let out = Channel() else {
            let error = errno
            given?.closeBoth()
            return .notStarted(ChildProcess.words(error))
        }
        guard let err = Channel() else {
            let error = errno
            out.closeBoth()
            given?.closeBoth()
            return .notStarted(ChildProcess.words(error))
        }
        let failure = start { actions in
            if let given {
                posix_spawn_file_actions_adddup2(&actions, given.readEnd, STDIN_FILENO)
            } else {
                posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
            }
            posix_spawn_file_actions_adddup2(&actions, out.writeEnd, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&actions, joined ? out.writeEnd : err.writeEnd, STDERR_FILENO)
        }
        // The helper's own ends for writing have to be closed, or the readers never see the end.
        close(out.writeEnd)
        close(err.writeEnd)
        if let given, let input {
            close(given.readEnd)
            // From a thread of its own: a pipe takes only so much before it is read. A child that is gone is no reason to end.
            _ = fcntl(given.writeEnd, F_SETNOSIGPIPE, 1)
            Thread.detachNewThread {
                FileHandle(fileDescriptor: given.writeEnd, closeOnDealloc: false).writeAll(input)
                close(given.writeEnd)
            }
        }
        let handlerLock = NSLock()
        let readers = DispatchGroup()
        let readStderr = { (descriptor: Int32, lock: NSLock) in
            ChildProcess.readLines(from: descriptor) { line in lock.withLock { onStderr(line) } }
        }
        for (channel, reader) in [(out, readStdout), (err, readStderr)] {
            readers.enter()
            Thread.detachNewThread {
                reader(channel.readEnd, handlerLock)
                close(channel.readEnd)
                readers.leave()
            }
        }
        let end = failure ?? collect()
        _ = readers.wait(timeout: patience.map { .now() + $0 } ?? .distantFuture)
        return end
    }

    /// Runs the program with the caller's own input and output, as in a terminal.
    public func runInherited() -> End {
        start { actions in
            for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
                posix_spawn_file_actions_addinherit_np(&actions, descriptor)
            }
        } ?? collect()
    }

    /// Sends SIGINT. If the program hasn't started yet, it gets the signal as soon as it has.
    public func interrupt() {
        lock.lock()
        defer { lock.unlock() }
        interruptWanted = true
        send(SIGINT)
    }

    /// Sends SIGTERM, the usual way to ask a program to end. What is left of its own group is ended once it has.
    public func terminate() {
        lock.withLock {
            wasTerminated = true
            send(SIGTERM)
        }
    }

    /// Sends SIGKILL, which no program can ignore. For one that doesn't stop when it is asked to.
    public func endAtOnce() { lock.withLock { send(SIGKILL) } }

    /// Under the lock.
    private func send(_ signal: Int32) {
        if pid > 0 { kill(ownGroup ? -pid : pid, signal) }
    }

    // MARK: - the start

    /// Starts the program. `standard` says what its input and output are. nil: it runs.
    private func start(standard: (inout posix_spawn_file_actions_t?) -> Void) -> End? {
        var pipes: [Int32] = []
        defer { pipes.forEach { close($0) } }
        if let access {
            for text in [access.address, access.password] {
                guard let pipe = ChildProcess.filledPipe(text) else { return .notStarted("the pipe for the repository address or password couldn’t be created") }
                pipes.append(pipe)
            }
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        standard(&actions)
        if access != nil {
            posix_spawn_file_actions_adddup2(&actions, pipes[0], ResticCommand.addressDescriptor)
            posix_spawn_file_actions_adddup2(&actions, pipes[1], ResticCommand.passwordDescriptor)
        }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // The child has the descriptors named above and no others. It also starts without what its starter does with
        // signals: the helper ignores SIGINT, and a dispatch queue's threads block nearly all of them, and a child that
        // inherits either can't be cancelled.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | (ownGroup ? POSIX_SPAWN_SETPGROUP : 0)))
        if let disclaim, !ChildProcess.makeResponsible(&attributes, call: disclaim) { return .notStarted("macOS would give it ResticBar’s Full Disk Access") }
        var signals = sigset_t()
        sigemptyset(&signals)
        posix_spawnattr_setsigmask(&attributes, &signals)
        for signal in [SIGINT, SIGTERM, SIGPIPE] { sigaddset(&signals, signal) }
        posix_spawnattr_setsigdefault(&attributes, &signals)

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        lock.lock()
        defer { lock.unlock() }
        var started: pid_t = 0
        let error = posix_spawn(&started, executable, &actions, &attributes, argv, envp)
        guard error == 0 else { return .notStarted(ChildProcess.words(error)) }
        pid = started
        if interruptWanted { send(SIGINT) }
        return nil
    }

    /// Has macOS hold the child responsible for itself. False where macOS doesn't have that call, or refuses it.
    private static func makeResponsible(_ attributes: inout posix_spawnattr_t?, call: String) -> Bool {
        // RTLD_DEFAULT, which Swift doesn't know.
        guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), call) else { return false }
        typealias Call = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        return unsafeBitCast(found, to: Call.self)(&attributes, 1) == 0
    }

    /// A pipe that holds the text and is closed for writing: whoever reads it finds the text and then the end.
    private static func filledPipe(_ text: String) -> Int32? {
        guard let channel = Channel() else { return nil }
        let bytes = Array(text.utf8)
        // A pipe takes this much at once without a reader. An address or a password is far below it.
        guard bytes.count <= 4096, write(channel.writeEnd, bytes, bytes.count) == bytes.count else {
            channel.closeBoth()
            return nil
        }
        close(channel.writeEnd)
        return channel.readEnd
    }

    /// A pipe whose two numbers are 10 or more, so that neither is one of those the child gets. No other program that is
    /// started meanwhile keeps an end open.
    private struct Channel {
        let readEnd: Int32
        let writeEnd: Int32

        init?() {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else { return nil }
            let high = ends.map { fcntl($0, F_DUPFD_CLOEXEC, 10) }
            let error = errno
            ends.forEach { close($0) }
            guard !high.contains(-1) else {
                for end in high where end != -1 { close(end) }
                errno = error
                return nil
            }
            readEnd = high[0]
            writeEnd = high[1]
        }

        func closeBoth() {
            close(readEnd)
            close(writeEnd)
        }
    }

    // MARK: - the end

    /// Waits for the end. It is looked at first and collected under the lock: until then the number is still the child's,
    /// so that `interrupt` never reaches another program.
    private func collect() -> End {
        let child = pid
        var information = siginfo_t()
        while waitid(P_PID, id_t(child), &information, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        lock.lock()
        defer { lock.unlock() }
        defer { pid = 0 }
        // Before its end is collected: until then the group's number can't be another one's.
        if ownGroup, wasTerminated { send(SIGKILL) }
        var status: Int32 = 0
        var usage = rusage()
        while wait4(child, &status, 0, &usage) == -1 {
            guard errno == EINTR else { return .notStarted("its exit status couldn’t be read: \(ChildProcess.words(errno))") }
        }
        // In bytes on a Mac.
        peak = usage.ru_maxrss
        let signal = status & 0x7f
        return signal == 0 ? .exit((status >> 8) & 0xff) : .signal(signal)
    }

    private static func words(_ error: Int32) -> String { String(cString: strerror(error)) }

    private static func readPieces(from descriptor: Int32, _ body: (UnsafeRawBufferPointer) -> Void) {
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count == -1, errno == EINTR { continue }
            if count <= 0 { break }
            chunk.withUnsafeBytes { body(UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
        }
    }

    private static func readLines(from descriptor: Int32, _ body: (String) -> Void) {
        // The line that isn't whole yet. Only a new piece is searched for its end: a line can be very long.
        var begun: [UInt8] = []
        readPieces(from: descriptor) { piece in
            var rest = piece[...]
            while let newline = rest.firstIndex(of: 0x0A) {
                begun.append(contentsOf: rest[..<newline])
                body(String(decoding: begun, as: UTF8.self))
                begun.removeAll(keepingCapacity: true)
                rest = rest[(newline + 1)...]
            }
            begun.append(contentsOf: rest)
        }
        if !begun.isEmpty {
            body(String(decoding: begun, as: UTF8.self))
        }
    }
}

private extension FileHandle {
    /// As much as the other end takes.
    func writeAll(_ text: String) {
        try? write(contentsOf: Data(text.utf8))
    }
}
