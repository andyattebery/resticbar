import Foundation

/// One backup, as `restic snapshots --json` lists it.
public struct SnapshotInfo: Equatable {
    public var id: String
    public var time: Date
    public var paths: [String]
    public var hostname: String
    public var shortId: String?
    /// What the backup stored, from restic's summary. Absent when restic's entry has none.
    public var dataAdded: Int?
    public var totalFilesProcessed: Int?
    public var totalBytesProcessed: Int?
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
            let summary = entry["summary"] as? [String: Any]
            let number: (String) -> Int? = { (summary?[$0] as? NSNumber)?.intValue }
            return SnapshotInfo(id: id, time: time, paths: entry["paths"] as? [String] ?? [],
                                hostname: entry["hostname"] as? String ?? "", shortId: entry["short_id"] as? String,
                                dataAdded: number("data_added"), totalFilesProcessed: number("total_files_processed"),
                                totalBytesProcessed: number("total_bytes_processed"))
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
    /// `began` is when the repository was asked, `now` when it had answered. An answer to an asking that
    /// began before the file's own answer arrived is the older of the two, and is dropped: two helpers,
    /// or a helper and the window with the list, can ask at the same time.
    public static func record(output: Data?, settings: Settings, store: StateStore, began: Date, now: Date) {
        let lock = FileLock.lock(at: store.sharedLockFile, patience: AlertPolicy.lockPatience)
        defer { lock?.unlock() }
        var state = store.read(RepositoryState.self, from: store.repositoryFile) ?? RepositoryState()
        if let output, let snapshots = try? parse(output) {
            if let asked = state.asked, asked > began { return }
            state.asked = now
            state.askFailed = nil
            state.sets = newest(in: snapshots, settings: settings)
        } else {
            state.askFailed = now
        }
        try? store.write(state, to: store.repositoryFile)
    }

    /// Forgets what is known of these sets' backups, which are of other folders, another name or another repository now. The menu
    /// says "no backup yet" until the repository was asked again.
    static func forget(sets: [String], store: StateStore) {
        guard !sets.isEmpty else { return }
        let lock = FileLock.lock(at: store.sharedLockFile, patience: AlertPolicy.lockPatience)
        defer { lock?.unlock() }
        if var state = store.read(RepositoryState.self, from: store.repositoryFile) {
            sets.forEach { state.sets[$0] = nil }
            try? store.write(state, to: store.repositoryFile)
        }
        for set in sets {
            guard var last = store.read(LastResult.self, from: store.lastFile(set: set)), last.lastOk != nil else { continue }
            last.lastOk = nil
            try? store.write(last, to: store.lastFile(set: set))
        }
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

    static func normalised(_ paths: [String]) -> [String] {
        paths.map { path in
            var trimmed = path
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed
        }.sorted()
    }
}
