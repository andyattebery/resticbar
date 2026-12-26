import Foundation

/// One backup, as `restic snapshots --json` lists it.
public struct SnapshotInfo: Equatable {
    public var id: String
    public var time: Date
    public var paths: [String]
    public var hostname: String
}

public enum Snapshots {
    public struct NotAList: Error {}

    /// Reads the one JSON array that `restic snapshots --json` prints.
    public static func parse(_ data: Data) throws -> [SnapshotInfo] {
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw NotAList()
        }
        return list.compactMap { entry in
            guard let id = entry["id"] as? String, let timeText = entry["time"] as? String,
                  let time = date(timeText) else { return nil }
            return SnapshotInfo(id: id, time: time, paths: entry["paths"] as? [String] ?? [],
                                hostname: entry["hostname"] as? String ?? "")
        }
    }

    /// The newest backup of each set. A backup's set is the one whose paths equal the backup's paths.
    public static func newest(in snapshots: [SnapshotInfo], settings: Settings) -> [String: RepositoryState.SetState] {
        var result: [String: RepositoryState.SetState] = [:]
        for set in settings.sets {
            let wanted = normalised(set.paths)
            let own = snapshots.filter { normalised($0.paths) == wanted }
            if let newest = own.max(by: { $0.time < $1.time }) {
                result[set.name] = RepositoryState.SetState(time: newest.time, snapshotId: newest.id)
            }
        }
        return result
    }

    /// Writes repository.json from restic's answer, or notes that the asking failed and keeps what the file had.
    /// The file is shared by the helpers of all sets, so it is changed under the lock on `state/.lock`.
    public static func record(output: Data?, settings: Settings, store: StateStore, now: Date) {
        let lock = FileLock.lock(at: store.sharedLockFile)
        defer { lock?.unlock() }
        var state = store.read(RepositoryState.self, from: store.repositoryFile) ?? RepositoryState()
        if let output, let snapshots = try? parse(output) {
            state.asked = now
            state.askFailed = nil
            state.sets = newest(in: snapshots, settings: settings)
        } else {
            state.askFailed = now
        }
        try? store.write(state, to: store.repositoryFile)
    }

    /// restic writes times like 2026-01-05T15:00:02.123456789-06:00. The fraction is dropped.
    static func date(_ text: String) -> Date? {
        var plain = text
        if let dot = plain.firstIndex(of: ".") {
            let rest = plain[plain.index(after: dot)...]
            let digits = rest.prefix { $0.isNumber }
            plain.removeSubrange(dot..<plain.index(dot, offsetBy: digits.count + 1))
        }
        return ISO8601DateFormatter().date(from: plain)
    }

    private static func normalised(_ paths: [String]) -> [String] {
        paths.map { path in
            var trimmed = path
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed
        }.sorted()
    }
}
