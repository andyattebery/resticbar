import Foundation

/// What is at a path on the Mac, as far as the window compares it.
public struct DiskItem: Equatable {
    public var kind: ItemKind
    public var size: Int
    public var modified: FileTime

    public init(kind: ItemKind, size: Int, modified: FileTime) {
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

public enum DiskAnswer: Equatable {
    case there(DiskItem)
    case missing
    /// It couldn't be looked at, as in a folder that may not be read.
    case unknown
}

/// The look at the disk. A test has one that looks into a temporary folder.
public protocol DiskLook {
    func look(_ path: String) -> DiskAnswer
}

/// The Mac's own disk. A link is looked at itself, never what it points to.
public struct SystemDisk: DiskLook {
    public init() {}

    public func look(_ path: String) -> DiskAnswer {
        switch FileLook.at(path) {
        case .there(let look): return .there(DiskItem(kind: look.kind, size: look.size, modified: look.modified))
        case .missing: return .missing
        case .unknown: return .unknown
        }
    }
}

/// The column "On This Mac": an item of a backup against the Mac as it is now, by its path.
public enum OnThisMac {
    public enum Status: String, Equatable {
        case missing = "Missing"
        case different = "Different"

        /// Against what, for the tooltip.
        public var explanation: String {
            switch self {
            case .missing: return "Nothing is at this path on this Mac now."
            case .different: return "What is at this path on this Mac now has another size or date of last change, or is a different kind of item."
            }
        }
    }

    /// `Missing` when nothing is at the path. `Different` for a file whose size or date of last change differs, and for a
    /// file or a link where the Mac has something of another kind. A folder is only ever `Missing`. Where the Mac can't be
    /// looked at, nothing is said.
    public static func status(path: String, kind: ItemKind, size: Int?, modified: FileTime?, disk: DiskLook) -> Status? {
        switch disk.look(path) {
        case .unknown: return nil
        case .missing: return .missing
        case .there(let there):
            if kind == .folder { return nil }
            if there.kind != kind { return .different }
            guard kind == .file else { return nil }
            return there.size != (size ?? 0) || there.modified != modified ? .different : nil
        }
    }
}
