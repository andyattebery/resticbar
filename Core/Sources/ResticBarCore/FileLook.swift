import Foundation

/// What is at a place on the Mac, without following a link.
struct FileLook: Equatable {
    var kind: ItemKind
    var size: Int
    var modified: FileTime
    var inode: UInt64
    var device: Int32
    /// How many names the file has.
    var links: Int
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
        inode = status.st_ino
        device = status.st_dev
        links = Int(status.st_nlink)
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

    deinit { close(descriptor) }
}
