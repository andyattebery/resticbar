import Foundation

/// The helper's log: one line for each thing it does, and what restic printed that isn't JSON.
/// At `maxBytes` the full file becomes `<name>.1`, and the one before it is deleted.
public final class Log {
    public let file: URL
    private let maxBytes: Int
    private let clock: () -> Date
    private let lock = NSLock()
    private let formatter = ISO8601DateFormatter()

    public init(file: URL, maxBytes: Int = 5_000_000, clock: @escaping () -> Date = Date.init) {
        self.file = file
        self.maxBytes = maxBytes
        self.clock = clock
    }

    /// Appends `<time> <set or -> <text>`. A text of several lines becomes several lines.
    public func write(set: String?, _ text: String) {
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int, size >= maxBytes {
            let old = file.appendingPathExtension("1")
            try? manager.removeItem(at: old)
            try? manager.moveItem(at: file, to: old)
        }
        let stamp = formatter.string(from: clock())
        var lines = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            lines += "\(stamp) \(set ?? "-") \(line)\n"
        }
        guard let data = lines.data(using: .utf8), !data.isEmpty else { return }
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
