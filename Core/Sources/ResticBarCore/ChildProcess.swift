import Foundation

/// A program the helper starts and waits for. The helper never replaces itself with it:
/// macOS keeps checking the helper, and the child inherits its access.
public final class ChildProcess {
    public enum End: Equatable {
        case exit(Int32)
        /// A signal ended it.
        case signal(Int32)
        /// It could not be started.
        case notStarted(String)
    }

    private let process = Process()
    private let lock = NSLock()
    private var started = false
    private var interruptWanted = false

    public convenience init(command: ResticCommand, environment: [String: String]? = nil) {
        self.init(executable: command.executable, arguments: command.arguments, environment: environment)
    }

    /// Any program with its arguments. The menu bar item starts the helper this way.
    public init(executable: String, arguments: [String], environment: [String: String]? = nil) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
    }

    /// Runs the program to its end, and hands each line of its stdout and stderr to the caller as it comes.
    /// The two handlers are called from two threads, never at the same time as each other.
    public func run(onStdout: @escaping (String) -> Void, onStderr: @escaping (String) -> Void) -> End {
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe
        let handlerLock = NSLock()
        let readers = DispatchGroup()
        for (pipe, handler) in [(outPipe, onStdout), (errPipe, onStderr)] {
            readers.enter()
            Thread.detachNewThread {
                ChildProcess.readLines(from: pipe.fileHandleForReading) { line in
                    handlerLock.lock()
                    handler(line)
                    handlerLock.unlock()
                }
                readers.leave()
            }
        }
        if let failure = start() {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            readers.wait()
            return failure
        }
        // The helper's own ends of the pipes have to be closed, or the readers never see the end.
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        readers.wait()
        return end()
    }

    /// Runs the program with the caller's own input and output, as in a terminal.
    public func runInherited() -> End {
        if let failure = start() { return failure }
        process.waitUntilExit()
        return end()
    }

    /// Sends SIGINT. If the program hasn't started yet, it gets the signal as soon as it has.
    public func interrupt() {
        lock.lock()
        defer { lock.unlock() }
        interruptWanted = true
        if started, process.isRunning {
            process.interrupt()
        }
    }

    private func start() -> End? {
        lock.lock()
        defer { lock.unlock() }
        do {
            try process.run()
        } catch {
            return .notStarted(error.localizedDescription)
        }
        started = true
        if interruptWanted {
            process.interrupt()
        }
        return nil
    }

    private func end() -> End {
        process.terminationReason == .uncaughtSignal ? .signal(process.terminationStatus) : .exit(process.terminationStatus)
    }

    private static func readLines(from handle: FileHandle, _ body: (String) -> Void) {
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                body(String(decoding: line, as: UTF8.self))
            }
        }
        if !buffer.isEmpty {
            body(String(decoding: buffer, as: UTF8.self))
        }
    }
}
