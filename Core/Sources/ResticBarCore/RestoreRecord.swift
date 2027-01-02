import Foundation

/// The record of a restore into a new folder: `state/restore.json`. It is there while such a restore runs, and stays after one
/// that didn't finish. A file there can be half written, and no later look can tell such a file from a whole one, so the
/// record is what says that the folder isn't to be trusted yet.
public struct RestoreRecord: Codable, Equatable {
    /// The backup's identifier.
    public var backup: String
    /// What was selected: paths in the backup, as the request had them.
    public var items: [String]
    /// The new folder.
    public var place: String
    public var started: Date
    /// How many files and links were to be restored, and their bytes.
    public var files: Int
    public var bytes: Int
    /// The folder as the helper made it. A folder of that name that is another one isn't this restore's.
    public var device: Int32
    public var inode: UInt64

    public init(backup: String, items: [String], place: String, started: Date, files: Int, bytes: Int, device: Int32, inode: UInt64) {
        self.backup = backup
        self.items = items
        self.place = place
        self.started = started
        self.files = files
        self.bytes = bytes
        self.device = device
        self.inode = inode
    }

    /// The record, when it is there and no restore runs. The lock is asked only when the file is there. A record whose folder
    /// is gone counts as none, and is removed.
    public static func unfinished(store: StateStore) -> RestoreRecord? {
        guard let record = read(store: store), !FileLock.isHeld(at: store.restoreLockFile) else { return nil }
        guard record.folderIsGone else { return record }
        // Under the lock, and read again: a restore can have begun since the look above.
        guard let own = FileLock.tryLock(at: store.restoreLockFile) else { return nil }
        defer { own.unlock() }
        if let now = read(store: store), now.folderIsGone { remove(store: store) }
        return nil
    }

    /// "Dismiss", for a restore that didn't finish: removes the record and nothing else. While a restore holds the lock it does nothing.
    /// True when no record is left.
    @discardableResult
    public static func leave(store: StateStore) -> Bool {
        guard FileManager.default.fileExists(atPath: store.restoreFile.path) else { return true }
        guard let own = FileLock.tryLock(at: store.restoreLockFile) else { return false }
        defer { own.unlock() }
        remove(store: store)
        return !FileManager.default.fileExists(atPath: store.restoreFile.path)
    }

    /// The record's file, when it is there, no restore runs, and it can't be read: damaged, or of another version. It is the
    /// only thing that says that a restore may have left a file half written, so it is never passed over in silence.
    public static func unreadable(store: StateStore) -> String? {
        let file = store.restoreFile.path
        guard isDamaged(store: store), !FileLock.isHeld(at: store.restoreLockFile) else { return nil }
        return file
    }

    /// "Put Aside": the record that can't be read gets another name in the same folder, and is kept. Where it is now, or nil
    /// when nothing was done: there is no such file, a restore holds the lock, or it can be read after all.
    @discardableResult
    public static func putAside(store: StateStore, clock: () -> Date = Date.init) -> String? {
        guard FileLook.at(store.restoreFile.path).look?.kind == .file, let own = FileLock.tryLock(at: store.restoreLockFile) else { return nil }
        defer { own.unlock() }
        return putAsideIfUnreadable(store: store, clock: clock)
    }

    // MARK: - for the helper, which holds the lock

    /// What is at the record's path, from one look at it and one reading of it: two readings could disagree.
    enum Found: Equatable {
        /// Nothing is there.
        case nothing
        /// Something that isn't a file, such as a folder or a link: it isn't the record.
        case notAFile
        case record(RestoreRecord)
        /// A file whose content was read and is no record: damaged, or of another version.
        case damaged
        /// A file that couldn't be opened just now. Nothing can be said of it: it may be whole.
        case unopened
    }

    static func find(store: StateStore) -> Found {
        let look = FileLook.at(store.restoreFile.path)
        if look == .missing { return .nothing }
        guard look.look?.kind == .file else { return .notAFile }
        guard let data = FileManager.default.contents(atPath: store.restoreFile.path) else { return .unopened }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(RestoreRecord.self, from: data)).map { .record($0) } ?? .damaged
    }

    static func isDamaged(store: StateStore) -> Bool { find(store: store) == .damaged }

    /// Renames a record that can't be read, so that a new one never takes its place. Never over anything: a name that is
    /// taken gets a number.
    @discardableResult
    static func putAsideIfUnreadable(store: StateStore, clock: () -> Date = Date.init) -> String? {
        let file = store.restoreFile.path
        guard isDamaged(store: store) else { return nil }
        let stamp = TimeText.stamp(clock(), zone: TimeZone(identifier: "UTC")!).replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: " ", with: "T")
        let base = store.folder.appendingPathComponent("restore-unreadable-\(stamp)").path
        for number in 1...99 {
            let aside = base + (number == 1 ? "" : "-\(number)") + ".json"
            if renamex_np(file, aside, UInt32(RENAME_EXCL)) == 0 { return aside }
            guard errno == EEXIST else { return nil }
        }
        return nil
    }

    static func read(store: StateStore) -> RestoreRecord? {
        if case .record(let record) = find(store: store) { return record }
        return nil
    }

    /// Nothing is at the folder's path any more.
    var folderIsGone: Bool { FileLook.at(place) == .missing }

    /// Whether the folder is still the one that the helper made: a real folder, not a link, with the same device and inode.
    var folderIsItsOwn: Bool {
        guard let look = FileLook.at(place).look else { return false }
        return look.kind == .folder && look.device == device && look.inode == inode
    }

    /// Whether the request asks for this very restore.
    func isOf(_ request: RestoreRequest) -> Bool {
        backup == request.backup && place.utf8.elementsEqual(request.place.utf8) && items.count == request.items.count
            && zip(items, request.items).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }

    /// Written beside it and renamed over it, and on the disk itself before this returns: a power cut must not leave a folder
    /// with half a file in it and no record.
    func save(store: StateStore) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard var data = try? encoder.encode(self) else { return false }
        data.append(0x0A)
        let file = store.restoreFile.path, new = file + ".new"
        let descriptor = open(new, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        let written = LineWriter.write(data, to: descriptor) && fcntl(descriptor, F_FULLFSYNC) != -1
        close(descriptor)
        guard written, rename(new, file) == 0 else {
            unlink(new)
            return false
        }
        // The folder's entry for the new name.
        guard let folder = OpenFolder(path: store.folder.path) else { return false }
        return fcntl(folder.descriptor, F_FULLFSYNC) != -1
    }

    /// The file alone: whatever else has that name isn't the record.
    static func remove(store: StateStore) {
        unlink(store.restoreFile.path)
    }
}
