import Foundation

/// The owner's own program that is run when a pause starts and when it ends. The helper alone runs it.
public struct PauseScript {
    public enum Event: Equatable {
        /// A pause has started, and will end then.
        case paused(until: Date)
        case resumed

        /// What the script is called with, and the helper by the menu bar item.
        public var arguments: [String] {
            switch self {
            case .paused(let end): return ["paused", ISO8601DateFormatter().string(from: end)]
            case .resumed: return ["resumed"]
            }
        }

        public init?(arguments: [String]) {
            switch (arguments.first, arguments.count) {
            case ("paused", 2):
                guard let end = ISO8601DateFormatter().date(from: arguments[1]) else { return nil }
                self = .paused(until: end)
            case ("resumed", 1): self = .resumed
            default: return nil
            }
        }

        var state: PauseScriptState.Event {
            if case .paused = self { return .paused }
            return .resumed
        }
    }

    /// Why a file can't be the pause script.
    enum Problem: Error, Equatable {
        case missing, notExecutable, othersCanChangeIt, othersCanChangeItsFolder

        /// What to do about it, beside the field in the settings window.
        var advice: String {
            switch self {
            case .missing, .notExecutable: return "Choose an executable file."
            case .othersCanChangeIt: return "Choose a file that only you can change."
            case .othersCanChangeItsFolder: return "Choose a file in a folder that only you can change."
            }
        }
    }

    public static let timeout: TimeInterval = 60
    /// How long it has to stop after that before it is ended.
    public static let grace: TimeInterval = 5
    /// How long a call waits for the one before it: as long as that one can take.
    static let lockPatience: TimeInterval = 70
    static let maxWords = 200

    let path: String
    let locations: Locations
    var timeout = PauseScript.timeout
    var grace = PauseScript.grace
    /// In the place of starting the file, and why that failed: for an app that must not start one, as the test copy.
    var standIn: ((Event) -> String?)?

    public init(path: String, locations: Locations) {
        self.path = path
        self.locations = locations
    }

    /// How the script is called, for the settings window, as a command-line tool's help says it. No file's name is in it: it would
    /// look as if the script had to be called that.
    public static let usage = """
    Usage:
      <script> paused <end>
      <script> resumed

    Arguments:
      paused    A pause has started
      <end>     When the pause will end, in UTC,
                e.g. \(Event.paused(until: Date(timeIntervalSince1970: 1_799_420_400)).arguments[1])
      resumed   The pause has ended
    """

    /// Whether the file may be run. Only one that nobody else can change: it is run as the owner, without anybody being asked.
    static func problem(at path: String) -> Problem? {
        if case .failure(let problem) = file(at: path) { return problem }
        return nil
    }

    /// The file itself, which is what is started: a link could lead to another one a moment later.
    private static func file(at path: String) -> Result<String, Problem> {
        guard path.hasPrefix("/"), let real = realpath(path, nil).map({ found in
            defer { free(found) }
            return String(cString: found)
        }) else { return .failure(.missing) }
        var file = stat()
        guard stat(real, &file) == 0 else { return .failure(.missing) }
        guard file.st_mode & S_IFMT == S_IFREG, access(real, X_OK) == 0 else { return .failure(.notExecutable) }
        guard onlyOursToChange(file) else { return .failure(.othersCanChangeIt) }
        // Of a link both: whoever can write to either folder can put another file there.
        for folder in Set([path, real].map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }) {
            var status = stat()
            guard stat(folder, &status) == 0, onlyOursToChange(status) else { return .failure(.othersCanChangeItsFolder) }
        }
        return .success(real)
    }

    private static func onlyOursToChange(_ status: stat) -> Bool {
        (status.st_uid == getuid() || status.st_uid == 0) && status.st_mode & (S_IWGRP | S_IWOTH) == 0
    }

    /// Runs it to its end, notes how that went, and gives back why it failed, or nil. `say` gets a line for the log.
    public func run(_ event: Event, store: StateStore, now: Date, say: (String) -> Void) -> String? {
        try? store.makeFolder()
        // The call for a new pause must not overtake the one for the end of the last. This clock stands still in sleep, as the
        // one that the other call has its time from.
        let patienceEnds = DispatchTime.now() + PauseScript.lockPatience
        let lock = FileLock.lock(at: store.pauseScriptLockFile, giveUp: { DispatchTime.now() >= patienceEnds })
        defer { lock?.unlock() }
        // First: a helper that is killed meanwhile, as at a restart of the Mac, leaves this behind.
        try? store.write(PauseScriptState(event: event.state, time: now), to: store.pauseScriptFile)
        let failed = failure(event)
        if let failed {
            try? store.write(PauseScriptState(event: event.state, time: now, failed: failed), to: store.pauseScriptFile)
        } else {
            store.remove(store.pauseScriptFile)
        }
        say("pause script (\(event.state == .paused ? "start" : "end")): " + (failed.map { "failed, \($0)" } ?? "ok"))
        return failed
    }

    private func failure(_ event: Event) -> String? {
        let name = "The script “\(locations.shorten(path))”"
        let file: String
        switch PauseScript.file(at: path) {
        case .failure(.missing): return "\(name) can’t be found."
        case .failure(.notExecutable): return "\(name) isn’t executable."
        case .failure(.othersCanChangeIt): return "\(name) can be changed by other users."
        case .failure(.othersCanChangeItsFolder): return "The folder of the script “\(locations.shorten(path))” can be changed by other users."
        case .success(let real): file = real
        }
        if let standIn { return standIn(event) }
        let child = ChildProcess(executable: file, arguments: event.arguments, inheritsAccess: false, ownGroup: true)
        let words = LastLine(), clock = Deadline()
        let queue = DispatchQueue(label: "pause-script-timeout")
        queue.asyncAfter(deadline: .now() + timeout) { if clock.passes() { child.terminate() } }
        queue.asyncAfter(deadline: .now() + timeout + grace) { child.endAtOnce() }
        let end = child.run(onLine: words.take, patience: 1)
        if clock.ends() { return "The script timed out after \(Int(timeout)) seconds." }
        switch end {
        case .exit(0): return nil
        case .exit(let code): return words.line ?? "The script exited with code \(code)."
        case .signal(let signal): return words.line ?? "The script was terminated by signal \(signal)."
        case .notStarted(let why): return "The script couldn’t be started: \(why)."
        }
    }

    /// The last line with something in it.
    private final class LastLine {
        private let lock = NSLock()
        private var last: String?
        var line: String? { lock.withLock { last } }

        func take(_ text: String) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lock.withLock { last = String(text.prefix(PauseScript.maxWords)) } }
        }
    }

    /// Whether the time was up before the script ended.
    private final class Deadline {
        private let lock = NSLock()
        private var hasEnded = false, hasPassed = false

        /// The time is up. False: the script had ended already.
        func passes() -> Bool { lock.withLock { hasPassed = !hasEnded; return hasPassed } }
        /// The script has ended. True: too late.
        func ends() -> Bool { lock.withLock { hasEnded = true; return hasPassed } }
    }
}

/// pause-script.json: the last call of the pause script, while it runs and when it failed.
public struct PauseScriptState: Codable, Equatable {
    public enum Event: String, Codable {
        case paused, resumed
    }

    /// How long a failure after a pause's end is said.
    static let standsFor: TimeInterval = 86400
    static let interruptedText = "The script was interrupted."

    public var event: Event
    public var time: Date
    /// What the script printed last, or why it couldn't be run. nil: it runs, or whoever ran it is gone.
    public var failed: String?

    public init(event: Event, time: Date, failed: String? = nil) {
        self.event = event
        self.time = time
        self.failed = failed
    }

    /// Whether it still matters: for a pause's start while that pause is on, and for a pause's end for a day.
    func stands(pause: PauseState?, now: Date) -> Bool {
        switch event {
        case .paused: return pause.map { $0.isOn(now) && time >= $0.started } ?? false
        case .resumed: return now.timeIntervalSince(time) < PauseScriptState.standsFor
        }
    }
}
