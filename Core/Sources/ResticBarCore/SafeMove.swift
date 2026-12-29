import Foundation

/// What is at a place on the Mac, without following a link.
struct FileLook: Equatable {
    var kind: ItemKind
    var size: Int
    var modified: FileTime
    /// Any change to it counts, to its tags and permissions too. No program can set this one back.
    var changed: FileTime
    var inode: UInt64
    var device: Int32
    /// How many names the file has.
    var links: Int
    var isLocked: Bool
    var mode: mode_t

    init(_ status: stat) {
        switch status.st_mode & S_IFMT {
        case S_IFREG: kind = .file
        case S_IFDIR: kind = .folder
        case S_IFLNK: kind = .link
        default: kind = .other
        }
        size = Int(status.st_size)
        modified = FileTime(status.st_mtimespec)
        changed = FileTime(status.st_ctimespec)
        inode = status.st_ino
        device = status.st_dev
        links = Int(status.st_nlink)
        isLocked = status.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) != 0
        mode = status.st_mode & 0o7777
    }

    enum Answer: Equatable {
        case there(FileLook)
        case missing
        /// It couldn't be looked at, with macOS's number for why.
        case unknown(Int32)

        var look: FileLook? {
            if case .there(let look) = self { return look }
            return nil
        }
    }

    static func at(_ path: String) -> Answer {
        var status = stat()
        return answer(lstat(path, &status), status)
    }

    static func at(_ name: String, in folder: Int32) -> Answer {
        var status = stat()
        return answer(fstatat(folder, name, &status, AT_SYMLINK_NOFOLLOW), status)
    }

    private static func answer(_ result: Int32, _ status: stat) -> Answer {
        if result == 0 { return .there(FileLook(status)) }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown(errno)
    }
}

/// An open folder.
final class OpenFolder {
    let descriptor: Int32

    init?(path: String) {
        descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if descriptor < 0 { return nil }
    }

    private init?(name: String, in folder: Int32) {
        descriptor = openat(folder, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        if descriptor < 0 { return nil }
    }

    deinit { close(descriptor) }

    /// The folder below this one, opened one part at a time, so that no part of the way can be a link. `path` starts with "/".
    func below(_ path: String) -> OpenFolder? {
        var folder = self
        for part in PathText.parts(path) {
            guard let next = OpenFolder(name: part, in: folder.descriptor) else { return nil }
            folder = next
        }
        return folder
    }

    var look: FileLook? {
        var status = stat()
        return fstat(descriptor, &status) == 0 ? FileLook(status) : nil
    }

    /// The folder's whole path as macOS has it, whatever spelling it was opened by.
    var truePath: String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) + 1)
        return fcntl(descriptor, F_GETPATH, &buffer) == 0 ? String(cString: buffer) : nil
    }

    /// The names in it, or nil when it can't be read.
    var names: [String]? {
        let copy = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0, let stream = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return nil
        }
        defer { closedir(stream) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
            errno = 0
        }
        return errno == 0 ? names : nil
    }

    /// The name that the folder's own listing gives this file, whatever spelling it was asked for by.
    /// `names` is that listing.
    func trueName(of name: String, inode: UInt64, names: [String]) -> String? {
        if names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) { return name }
        return names.first { PathText.folded($0) == PathText.folded(name) && FileLook.at($0, in: descriptor).look?.inode == inode }
    }
}

/// What a restore into a folder that exists sets aside: restic restores into a folder of its own, and each thing is then
/// moved to its place in one step. macOS refuses that step when something is there already, and a file that is replaced
/// changes places with the new one. So no file of the owner's is ever half written, or written over.
///
/// Before the first move a list of them is on disk. It is what tells the owner's files from restic's when the folder is
/// removed, also after this process was killed in the middle.
final class SetAside {
    /// A file on the Mac that is to be replaced, as it was when the backup was compared with it.
    struct Replacement: Codable, Equatable {
        /// Below the place and below the folder set aside, as the backup spells it. It starts with "/".
        var item: String
        /// The file's whole path as the Mac spells it, which is its path in the backup `before`.
        var path: String
        var size: Int
        var modified: FileTime
        var changed: FileTime
        var inode: UInt64
        /// The new file, which restic made.
        var own: Own?
    }

    struct Own: Codable, Equatable {
        var size: Int
        var modified: FileTime
        var inode: UInt64
    }

    private struct List: Codable {
        var folder: String
        /// The backup that holds the files to be replaced.
        var before: String?
        var replacements: [Replacement]
        /// Something was kept in the folder, and its owner was told. From then on it is theirs: they may have put more into it.
        var isTold: Bool?
    }

    enum Trouble: Error, Equatable {
        /// The disk can't move a file without overwriting, or can't exchange two.
        case diskCannotMove
        case notMade(String)
    }

    enum Moved: Equatable {
        case moved
        /// Something is there by now.
        case appeared
        /// The file isn't the one any more that the backup holds.
        case changedMeanwhile
        case failed(String)
    }

    struct KeptAside: Equatable {
        /// Where the file belongs.
        var path: String
        /// Where it is.
        var now: String
    }

    /// Where a test steps in: after each of these the disk is as it would be for any other program.
    enum Step: Equatable { case looked, exchanged, lookedAgain, exchangedBack }

    let folder: String
    private let listFile: URL
    private let place: OpenFolder
    private let placePath: String
    private let aside: OpenFolder
    private var list: List
    private var noted: [String: Replacement] = [:]
    /// The files that were exchanged, by inode, each with the time of any change that the exchange gave it.
    private var exchanged: [UInt64: FileTime] = [:]
    private var hasExchanged = false
    var onStep: ((Step) throws -> Void)?
    /// Has the disk write what is still in its memory. A power cut could leave a moved file without its content otherwise.
    var flush: (String) -> Bool = { sync_volume_np($0, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 }

    static let hiddenPrefix = ".ResticBar restoring "

    static func diskCanMove(_ path: String) -> Bool {
        let keys: Set<URLResourceKey> = [.volumeSupportsExclusiveRenamingKey, .volumeSupportsSwapRenamingKey]
        guard let values = try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: keys) else { return false }
        return values.volumeSupportsExclusiveRenaming == true && values.volumeSupportsSwapRenaming == true
    }

    /// Makes the folder: in the app's own state folder, which no backup reads, or in the place when that is on another disk.
    init(place path: String, store: StateStore, canMove: (String) -> Bool = SetAside.diskCanMove) throws {
        guard let place = OpenFolder(path: path), let device = place.look?.device else { throw Trouble.notMade(SetAside.words(errno)) }
        guard canMove(path) else { throw Trouble.diskCannotMove }
        do {
            try FileManager.default.createDirectory(at: store.restoringFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Trouble.notMade(error.localizedDescription)
        }
        let name = UUID().uuidString
        let own = FileLook.at(store.restoringFolder.path).look?.device == device
        folder = own ? store.restoringFolder.path + "/" + name : PathText.join(path, SetAside.hiddenPrefix + name)
        listFile = store.restoringFolder.appendingPathComponent(name + ".json")
        list = List(folder: folder, before: nil, replacements: [])
        // The list first: a folder without one is never removed.
        guard SetAside.save(list, to: listFile) else { throw Trouble.notMade("the list of moves couldn't be written") }
        guard mkdir(folder, 0o700) == 0, let aside = OpenFolder(path: folder) else {
            let words = SetAside.words(errno)
            unlink(listFile.path)
            throw Trouble.notMade(words)
        }
        self.place = place
        placePath = path
        self.aside = aside
    }

    /// What is in the folder at this path.
    func look(at item: String) -> FileLook? { FileLook.at(folder + item).look }

    /// Takes a file that restic didn't restore well out of the folder.
    func remove(_ item: String) {
        guard let parent = aside.below(PathText.parent(item)) else { return }
        SetAside.makeWritable(parent)
        unlinkat(parent.descriptor, PathText.name(item), 0)
    }

    /// Writes down what is about to be replaced. Without that nothing may be. `replacements` come without `own`.
    func note(_ replacements: [Replacement], before: String) -> Bool {
        var noted: [Replacement] = []
        for var replacement in replacements {
            guard let own = look(at: replacement.item), own.kind == .file else { return false }
            replacement.own = Own(size: own.size, modified: own.modified, inode: own.inode)
            noted.append(replacement)
        }
        let wanted = List(folder: folder, before: before, replacements: noted)
        guard SetAside.save(wanted, to: listFile) else { return false }
        list = wanted
        self.noted = Dictionary(noted.map { ($0.item, $0) }, uniquingKeysWith: { one, _ in one })
        return true
    }

    /// Has what restic restored on the disk itself. Before the first move, and without it there is none.
    func settle() -> Bool { flush(folder) }

    /// Whether the place is still the folder that was opened: it can have been moved, and another one made in its stead.
    private var placeIsThere: Bool {
        guard let now = FileLook.at(placePath).look, let own = place.look else { return false }
        return now.inode == own.inode && now.device == own.device
    }

    private static let placeIsGone = "the folder to restore to was moved or replaced meanwhile"

    /// Moves something to its place, where nothing may be. A folder goes whole.
    func moveMissing(_ item: String) -> Moved {
        guard placeIsThere else { return .failed(SetAside.placeIsGone) }
        let name = PathText.name(item), folderPath = PathText.parent(item)
        guard let target = place.below(folderPath) else { return .changedMeanwhile }
        guard let source = aside.below(folderPath), let look = FileLook.at(name, in: source.descriptor).look else { return .failed("restic didn't restore it") }
        SetAside.makeWritable(source)
        // A folder's own entry for the one above it changes with the move, which macOS counts as writing into it.
        let isClosed = look.kind == .folder && look.mode & 0o200 == 0
        if isClosed { fchmodat(source.descriptor, name, look.mode | 0o700, AT_SYMLINK_NOFOLLOW) }
        let result = renameatx_np(source.descriptor, name, target.descriptor, name, UInt32(RENAME_EXCL))
        let error = errno
        if isClosed { fchmodat(result == 0 ? target.descriptor : source.descriptor, name, look.mode, AT_SYMLINK_NOFOLLOW) }
        if result == 0 { return .moved }
        return error == EEXIST ? .appeared : .failed(SetAside.words(error))
    }

    /// Exchanges a noted file with the new one, if it still is the one that was noted.
    func replace(_ item: String) throws -> Moved {
        guard let noted = noted[item], let own = noted.own else { return .failed("it isn't in the list of moves") }
        guard placeIsThere else { return .failed(SetAside.placeIsGone) }
        let name = PathText.name(item), folderPath = PathText.parent(item)
        guard let target = place.below(folderPath) else { return .changedMeanwhile }
        guard let source = aside.below(folderPath) else { return .failed("restic didn't restore it") }
        SetAside.makeWritable(source)
        guard let now = FileLook.at(name, in: target.descriptor).look, SetAside.isSame(now, noted),
              // The exchange of a file sets the time of any change for its second name too, and to this very time.
              now.changed == noted.changed || now.changed == exchanged[noted.inode],
              let new = FileLook.at(name, in: source.descriptor).look, SetAside.isOwn(new, own) else { return .changedMeanwhile }
        try onStep?(.looked)
        guard renameatx_np(source.descriptor, name, target.descriptor, name, UInt32(RENAME_SWAP)) == 0 else {
            return errno == ENOENT ? .changedMeanwhile : .failed(SetAside.words(errno))
        }
        hasExchanged = true
        try onStep?(.exchanged)
        // Without the time of any change: the exchange itself sets that one.
        if let out = FileLook.at(name, in: source.descriptor).look, SetAside.isSame(out, noted) {
            exchanged[noted.inode] = out.changed
            return .moved
        }
        try onStep?(.lookedAgain)
        // It was changed between the look and the exchange. What comes out of the way back is looked at when the folder is removed.
        guard renameatx_np(source.descriptor, name, target.descriptor, name, UInt32(RENAME_SWAP)) == 0 else {
            // The new file isn't there any more: a program took it away. The owner's own goes back, over nothing.
            _ = renameatx_np(source.descriptor, name, target.descriptor, name, UInt32(RENAME_EXCL))
            return .changedMeanwhile
        }
        try onStep?(.exchangedBack)
        return .changedMeanwhile
    }

    /// Removes the folder, and in it the files that were replaced, if they still are the ones that were noted. Whatever else is
    /// at their places stays, and is returned.
    func clearUp() -> [KeptAside] {
        // The new files are at their places by now. That has to be so on the disk before an old one goes.
        let isWritten = !hasExchanged || flush(folder)
        return SetAside.clear(list, listFile: listFile, stillInBackup: { _, _ in isWritten })
    }

    struct Leftovers: Equatable {
        var keptAside: [KeptAside] = []
        /// Folders without a list that can be read. Nothing in them is touched.
        var unknown: [String] = []
    }

    /// Removes what a killed helper left. That can be days later, and the backup that held a replaced file can be gone by then:
    /// so such a file goes only if `stillInBackup` finds it there. Only the holder of the restore's lock may call it.
    static func clearLeftovers(store: StateStore, place: String?, stillInBackup: (Replacement, _ before: String) -> Bool) -> Leftovers {
        var found = Leftovers()
        let own = store.restoringFolder.path
        let names = OpenFolder(path: own)?.names ?? []
        var listed: Set<String> = []
        for name in names.sorted() where name.hasSuffix(".json") {
            let file = store.restoringFolder.appendingPathComponent(name)
            guard let data = FileManager.default.contents(atPath: file.path), let list = try? JSONDecoder().decode(List.self, from: data),
                  list.folder == own + "/" + name.dropLast(5) || PathText.name(list.folder) == hiddenPrefix + name.dropLast(5) else {
                found.unknown.append(file.path)
                continue
            }
            listed.insert(list.folder)
            // On another disk, which may not be there now: the list waits for it.
            if FileLook.at(list.folder) == .missing, PathText.name(list.folder).hasPrefix(hiddenPrefix) { continue }
            found.keptAside += clear(list, listFile: file, stillInBackup: stillInBackup)
        }
        var folders = names.filter { !$0.hasSuffix(".json") }.map { own + "/" + $0 }
        if let place {
            folders += (OpenFolder(path: place)?.names ?? []).filter { $0.hasPrefix(hiddenPrefix) }.map { PathText.join(place, $0) }
        }
        found.unknown += folders.filter { !listed.contains($0) }.sorted()
        return found
    }

    // MARK: - removing

    private static func clear(_ list: List, listFile: URL, stillInBackup: (Replacement, String) -> Bool) -> [KeptAside] {
        // The questions first: they can take long, and a program can save a file here meanwhile.
        let held = Set(list.replacements.filter { replacement in
            guard let look = FileLook.at(list.folder + replacement.item).look, isSame(look, replacement), let before = list.before else { return false }
            return stillInBackup(replacement, before)
        }.map { $0.path })
        for replacement in list.replacements {
            let path = list.folder + replacement.item
            guard let look = FileLook.at(path).look else { continue }
            if replacement.own.map({ isOwn(look, $0) }) == true || (held.contains(replacement.path) && isSame(look, replacement)) { unlink(path) }
        }
        // Whatever is at one of these places now is the owner's. The rest is restic's, until the owner has been told of the folder.
        if list.isTold == true {
            removeEmptyFolders(list.folder, but: Set(list.replacements.map { list.folder + $0.item }))
        } else {
            removeTree(list.folder, "", but: Set(list.replacements.map { PathText.folded($0.item) }), list.replacements)
        }
        let kept = list.replacements.filter { FileLook.at(list.folder + $0.item) != .missing }
        // With nothing kept and the folder still there, only what its owner put into it is left. Without a list it is named, and
        // never touched. So it is when the list can't be written.
        if case .missing = FileLook.at(list.folder) {
            unlink(listFile.path)
        } else if kept.isEmpty || !save(List(folder: list.folder, before: list.before, replacements: kept, isTold: true), to: listFile) {
            unlink(listFile.path)
        }
        return kept.map { KeptAside(path: $0.path, now: list.folder + $0.item) }
    }

    /// Removes what is in the folder, and it, but for whatever is at one of the noted places. No link is followed.
    private static func removeTree(_ root: String, _ relative: String, but noted: Set<String>, _ replacements: [Replacement]) {
        let path = root + relative
        guard let look = FileLook.at(path).look else { return }
        // By the name, and by what it is: a disk can take two spellings for one that look different here. A folder counts too, with
        // all that is in it: a program can have put one where the file was.
        let isNoted = noted.contains(PathText.folded(relative)) || replacements.contains { FileLook.at(root + $0.item).look?.inode == look.inode }
        if isNoted { return }
        guard look.kind == .folder else {
            unlink(path)
            return
        }
        if look.mode & 0o700 != 0o700 { chmod(path, look.mode | 0o700) }
        for name in OpenFolder(path: path)?.names ?? [] { removeTree(root, relative + "/" + name, but: noted, replacements) }
        // It fails, as it should, for a folder that isn't empty.
        rmdir(path)
    }

    private static func removeEmptyFolders(_ path: String, but noted: Set<String>) {
        guard !noted.contains(path), FileLook.at(path).look?.kind == .folder else { return }
        for name in OpenFolder(path: path)?.names ?? [] { removeEmptyFolders(path + "/" + name, but: noted) }
        rmdir(path)
    }

    // MARK: - small things

    private static func isSame(_ look: FileLook, _ noted: Replacement) -> Bool {
        look.kind == .file && look.size == noted.size && look.modified == noted.modified && look.inode == noted.inode
    }

    private static func isOwn(_ look: FileLook, _ own: Own) -> Bool {
        look.kind == .file && look.size == own.size && look.modified == own.modified && look.inode == own.inode
    }

    /// Only for a folder in what was set aside: restic gives it the permissions of the backup.
    private static func makeWritable(_ folder: OpenFolder) {
        guard let mode = folder.look?.mode, mode & 0o300 != 0o300 else { return }
        fchmod(folder.descriptor, mode | 0o700)
    }

    /// Written beside it and renamed over it, and on the disk itself before this returns, so that a power cut can't leave the
    /// moves without their list.
    private static func save(_ list: List, to file: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        let new = file.path + ".new"
        let descriptor = open(new, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        let written = LineWriter.write(data, to: descriptor) && fcntl(descriptor, F_FULLFSYNC) != -1
        close(descriptor)
        guard written, rename(new, file.path) == 0 else {
            unlink(new)
            return false
        }
        // The folder's entry for the new name.
        guard let folder = OpenFolder(path: file.deletingLastPathComponent().path) else { return false }
        return fcntl(folder.descriptor, F_FULLFSYNC) != -1
    }

    private static func words(_ error: Int32) -> String { String(cString: strerror(error)) }
}
