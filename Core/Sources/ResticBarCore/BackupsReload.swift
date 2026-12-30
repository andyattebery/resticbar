import Foundation

/// Whether the window reads the list of the backups again.
public struct BackupsReload: Equatable {
    /// The newest backups that `repository.json` named and that the list was asked for once already.
    private var askedFor: Set<String> = []

    public init() {}

    /// The helper writes `repository.json` after every run, so a window that is left open learns of a new backup from it. The
    /// list is read again when the file names a newest backup of a set that the list doesn't have, once for each such
    /// backup: a repository that can't be reached isn't asked at every change of the state folder.
    /// `listed` are the identifiers of the list as it was last read.
    public mutating func isDue(repository: RepositoryState?, listed: [String]) -> Bool {
        let new = (repository?.sets.values.map { $0.snapshotId } ?? []).filter { id in
            !id.isEmpty && !askedFor.contains(id) && !listed.contains { $0.hasPrefix(id) || id.hasPrefix($0) }
        }
        askedFor.formUnion(new)
        return !new.isEmpty
    }
}
