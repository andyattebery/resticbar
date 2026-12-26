import Foundation

/// One row of the window that lists the backups.
public struct BackupRow: Equatable, Identifiable {
    public var id: String
    public var time: Date
    /// The title of the set the backup belongs to, or the backup's paths when no set of the settings has them.
    public var backup: String
    public var files: Int?
    public var size: Int?
    public var added: Int?
    public var shortId: String
}

public enum BackupList {
    /// The repository's backups, newest first.
    public static func rows(snapshots: [SnapshotInfo], settings: Settings) -> [BackupRow] {
        snapshots.sorted { $0.time > $1.time }.map { snapshot in
            let paths = Snapshots.normalised(snapshot.paths)
            let set = settings.sets.first { Snapshots.normalised($0.paths) == paths }
            return BackupRow(id: snapshot.id, time: snapshot.time, backup: set?.title ?? snapshot.paths.joined(separator: ", "),
                             files: snapshot.totalFilesProcessed, size: snapshot.totalBytesProcessed, added: snapshot.dataAdded,
                             shortId: snapshot.shortId ?? String(snapshot.id.prefix(8)))
        }
    }
}
