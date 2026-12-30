import Foundation

/// One line that the helper prints about a backup or a restore, as JSON. The menu bar item reads it with the same type.
/// `type` says which of the fields are there.
public struct HelperLine: Codable, Equatable {
    public enum Kind: String, Codable {
        case item, absent, hit, searched, version, gone, read, change, compared, progress, fetched
        case refused, different, kept, leftAlone, counts, phase, result, keptAside, leftover, end
    }

    public enum Change: String, Codable { case new, changed, gone }
    public enum Phase: String, Codable { case preparing, waiting, restoring, checking, moving }
    public enum Result: String, Codable { case failed, unfinished, leftAlone, replaced, restored }

    public var type: Kind
    public var path: String?
    public var kind: ItemKind?
    public var size: Int?
    public var modified: String?
    public var backup: String?
    public var change: Change?
    public var phase: Phase?
    public var result: Result?
    public var why: String?
    /// How many things of the backup are below one that is left alone.
    public var below: Int?
    /// Where a file is now that couldn't be put back.
    public var now: String?
    /// Where a file of a `result` is in the backup. Its `path` is where it is restored to.
    public var source: String?
    public var hits: Int?
    public var more: Bool?
    public var incomplete: Bool?
    public var backups: Int?
    public var bytes: Int?
    public var totalBytes: Int?
    public var files: Int?
    public var totalFiles: Int?
    public var missing: Int?
    public var unchanged: Int?
    public var different: Int?
    public var kept: Int?
    public var leftAlone: Int?
    public var failed: Int?
    public var unfinished: Int?
    public var replaced: Int?
    public var restored: Int?

    public init(_ type: Kind, path: String? = nil, why: String? = nil) {
        self.type = type
        self.path = path
        self.why = why
    }

    init(_ type: Kind, item: BackupItem, path: String? = nil) {
        self.init(type, path: path ?? item.path)
        kind = item.kind
        size = item.size
        modified = item.modified
    }

    /// The line as it is printed, without its end.
    public var json: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data()
    }

    /// nil for a line that isn't one of the helper's.
    public init?(json: String) {
        guard let line = try? JSONDecoder().decode(HelperLine.self, from: Data(json.utf8)) else { return nil }
        self = line
    }
}

/// Prints the helper's lines, and notices when nobody reads them any more. The process has to ignore SIGPIPE.
/// It can be used from several threads.
public final class LineWriter {
    private let sink: (Data) -> Bool
    private let lock = NSLock()
    private var isGone = false
    /// Called once, when a line couldn't be written.
    public var onGone: (() -> Void)?

    /// `sink` writes all of it, or says that it couldn't.
    init(sink: @escaping (Data) -> Bool) {
        self.sink = sink
    }

    public convenience init(descriptor: Int32) {
        self.init(sink: { LineWriter.write($0, to: descriptor) })
    }

    public func write(_ line: HelperLine) {
        lock.lock()
        guard !isGone else {
            lock.unlock()
            return
        }
        var data = line.json
        data.append(0x0A)
        let written = sink(data)
        isGone = !written
        lock.unlock()
        if !written { onGone?() }
    }

    /// Writes all of it, in as many pieces as it takes.
    static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + done, bytes.count - done)
                if count == -1, errno == EINTR { continue }
                guard count > 0 else { return false }
                done += count
            }
            return true
        }
    }
}

/// The one stop for a command that starts restic several times. It can be asked for from any thread.
public final class Cancellation {
    private let lock = NSLock()
    private var wanted = false
    private var child: ChildProcess?

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wanted
    }

    /// The restic that runs now gets SIGINT, and no other is started.
    public func cancel() {
        lock.lock()
        wanted = true
        let running = child
        lock.unlock()
        running?.interrupt()
    }

    func run(_ process: ChildProcess, _ start: (ChildProcess) -> ChildProcess.End) -> ChildProcess.End {
        lock.lock()
        guard !wanted else {
            lock.unlock()
            return .exit(Outcome.exitCancelled)
        }
        child = process
        lock.unlock()
        defer {
            lock.lock()
            child = nil
            lock.unlock()
        }
        return start(process)
    }
}
