import Foundation

/// A file of a backup that is looked at before it is restored.
public struct QuickLookFile: Equatable, Hashable {
    public let backup: String
    public let path: String
    /// What the backup's listing says: a fetch of anything else fails.
    public let size: Int

    public init(backup: String, path: String, size: Int) {
        self.backup = backup
        self.path = path
        self.size = size
    }

    public var name: String { PathText.name(path) }
}

/// A file on its way from the backup to Quick Look, or one that couldn't be fetched.
public struct QuickLookFetch: Equatable {
    public let file: QuickLookFile
    public internal(set) var bytes = 0
    public internal(set) var problem: HelperAnswer.Problem?

    public init(file: QuickLookFile) {
        self.file = file
    }

    public var title: String { "Loading “\(file.name)”…" }
    public var words: String { "\(TimeText.size(bytes)) of \(TimeText.size(file.size))" }
    public var share: Double { file.size > 0 ? min(1, Double(bytes) / Double(file.size)) : 0 }
}

/// The copies that Quick Look shows. They are in one folder, which is handed in: the Mac's own temporary folder has it, so no
/// backup reads them. They go when the window closes, and what a crash left goes at the app's next start.
public final class QuickLookCopies {
    private let folder: URL
    private var copies: [QuickLookFile: String] = [:]

    public init(folder: URL) {
        self.folder = folder
    }

    /// Where the copy of a file goes, for the helper to make it there: in a folder of its own, so that two files of one name
    /// don't meet and each keeps its name. nil when that folder can't be made.
    public func place(for file: QuickLookFile) -> String? {
        if mkdir(folder.path, 0o700) != 0 {
            guard errno == EEXIST, FileLook.at(folder.path).look?.kind == .folder else { return nil }
        }
        let own = folder.path + "/" + UUID().uuidString
        return mkdir(own, 0o700) == 0 ? own + "/" + file.name : nil
    }

    /// The helper has fetched it. It can't be written to from now on: Quick Look's window can hand it to another program, and
    /// what that one saved here would go with the window.
    public func keep(_ file: QuickLookFile, at path: String) {
        chmod(path, 0o400)
        copies[file] = path
    }

    /// Nothing was fetched: the folder made for it goes.
    public func discard(_ path: String) { rmdir(PathText.parent(path)) }

    /// The copy that is there already.
    public func copy(of file: QuickLookFile) -> String? {
        copies[file].flatMap { FileLook.at($0).look?.kind == .file ? $0 : nil }
    }

    public func removeAll() {
        // A link of that name goes itself, and not what it leads to.
        try? FileManager.default.removeItem(at: folder)
    }
}
