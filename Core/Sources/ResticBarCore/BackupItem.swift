import Foundation

/// A time to the nanosecond, as restic writes it and as the Mac keeps it for a file. `Date` is a floating-point number and
/// can't hold that, and whether a file is still the one in a backup is decided by it.
public struct FileTime: Codable, Equatable, Hashable, Comparable {
    public var seconds: Int
    public var nanoseconds: Int

    public init(seconds: Int, nanoseconds: Int) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    init(_ time: timespec) {
        self.init(seconds: time.tv_sec, nanoseconds: time.tv_nsec)
    }

    /// From restic's form: 2026-01-05T15:00:02.123456789-06:00, with a fraction of any length or none, or a Z at the end.
    /// Read by hand: a big listing has a million of them, and a date formatter is slow.
    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        func number(_ from: Int, _ count: Int) -> Int? {
            guard from + count <= bytes.count else { return nil }
            var value = 0
            for byte in bytes[from..<from + count] {
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard bytes.count >= 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
              let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
              let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2), (1...12).contains(month) else { return nil }
        var at = 19
        var nanoseconds = 0
        if bytes[at] == 46 {
            at += 1
            var digits = 0
            while at < bytes.count, bytes[at] >= 48, bytes[at] <= 57 {
                if digits < 9 { nanoseconds = nanoseconds * 10 + Int(bytes[at] - 48) }
                digits += 1
                at += 1
            }
            guard digits > 0 else { return nil }
            while digits < 9 { nanoseconds *= 10; digits += 1 }
        }
        var offset = 0
        guard at < bytes.count else { return nil }
        if bytes[at] == 90 {
            guard at + 1 == bytes.count else { return nil }
        } else {
            guard bytes[at] == 43 || bytes[at] == 45, at + 6 == bytes.count, bytes[at + 3] == 58,
                  let hours = number(at + 1, 2), let minutes = number(at + 4, 2) else { return nil }
            offset = (hours * 60 + minutes) * 60 * (bytes[at] == 45 ? -1 : 1)
        }
        // The days since 1970, with a year that begins in March, so that a leap day is its last.
        let shifted = month <= 2 ? year - 1 : year
        let era = shifted / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
        self.init(seconds: days * 86_400 + hour * 3600 + minute * 60 + second - offset, nanoseconds: nanoseconds)
    }

    public static func < (one: FileTime, other: FileTime) -> Bool {
        (one.seconds, one.nanoseconds) < (other.seconds, other.nanoseconds)
    }

    public var date: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1e9) }
}

/// What something in a backup, or on the Mac, is.
public enum ItemKind: String, Codable {
    case file
    case folder
    case link
    case other
}

/// One thing in a backup, as `restic ls` and `restic find` print it.
public struct BackupItem: Equatable {
    public var path: String
    public var kind: ItemKind
    /// Only a file has one.
    public var size: Int?
    /// When its content last changed, as restic wrote it.
    public var modified: String?
    /// When anything about it last changed, its tags and permissions included, as restic wrote it.
    public var changed: String?
    /// Where a link points. Only `find` says it.
    public var linkTarget: String?
    /// restic stores that there was a socket, and can't make one.
    public var isSocket = false

    init(path: String, kind: ItemKind, size: Int? = nil, modified: String? = nil, changed: String? = nil, linkTarget: String? = nil) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.changed = changed
        self.linkTarget = linkTarget
    }

    /// One line of `restic ls --json`. nil for the line about the backup itself, and for whatever isn't an item.
    init?(line: String) {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              json["message_type"] as? String == "node" else { return nil }
        self.init(json: json)
    }

    /// The fields, which `ls` and `find` have in common.
    init?(json: [String: Any]) {
        guard let path = json["path"] as? String, PathText.isAbsolute(path), let type = json["type"] as? String else { return nil }
        let kind: ItemKind
        switch type {
        case "file": kind = .file
        case "dir": kind = .folder
        case "symlink": kind = .link
        default: kind = .other
        }
        // restic leaves a size of 0 out of a match of `find`.
        self.init(path: path, kind: kind, size: kind == .file ? (json["size"] as? NSNumber)?.intValue ?? 0 : nil,
                  modified: json["mtime"] as? String, changed: json["ctime"] as? String, linkTarget: json["linktarget"] as? String)
        isSocket = type == "socket"
    }
}

/// Paths as text. Nothing here asks the disk, and nothing changes a name's letters: `URL` would take the accents of a name
/// apart, and restic compares bytes.
///
/// Everything goes by bytes. In Swift a "/" and an accent after it are one character, and no "/" any more.
enum PathText {
    static func isAbsolute(_ path: String) -> Bool { path.utf8.first == 47 }

    static func parent(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 47) else { return path }
        return slash == path.utf8.startIndex ? "/" : String(path[..<slash])
    }

    static func name(_ path: String) -> String {
        guard let slash = path.utf8.lastIndex(of: 47) else { return path }
        return String(path[path.utf8.index(after: slash)...])
    }

    /// `child` is a name or a path that starts with "/".
    static func join(_ folder: String, _ child: String) -> String {
        let base = folder == "/" ? "" : folder
        return isAbsolute(child) ? base + child : base + "/" + child
    }

    /// Whether the path is the folder itself or below it.
    static func isWithin(_ path: String, _ folder: String) -> Bool {
        folder == "/" || path.utf8.elementsEqual(folder.utf8) || path.utf8.starts(with: (folder + "/").utf8)
    }

    /// The path from the folder on, with "/" in front.
    static func relative(_ path: String, to folder: String) -> String? {
        guard isWithin(path, folder), !path.utf8.elementsEqual(folder.utf8) else { return nil }
        return folder == "/" ? path : String(decoding: path.utf8.dropFirst(folder.utf8.count), as: UTF8.self)
    }

    static func parts(_ path: String) -> [String] {
        path.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
    }

    /// An absolute path without `.`, `..` or an empty part. A slash at the end is taken away. nil for anything else.
    static func clean(_ path: String) -> String? {
        guard isAbsolute(path), !path.utf8.contains(0) else { return nil }
        if path == "/" { return path }
        let bytes = path.utf8.last == 47 ? path.utf8.dropLast() : path.utf8[...]
        let parts = bytes.dropFirst().split(separator: 47, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// For comparing names as the Mac's file system does: without regard to case, or to how an accent is written.
    static func folded(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The names in lists that each fit into one start of a program: macOS allows about a million bytes of arguments.
    static func batches(_ names: [String], bytes limit: Int = 200_000) -> [[String]] {
        var batches: [[String]] = []
        var size = 0
        for name in names {
            // Each letter may need a "\" in front, and "--include" stands before each name.
            let cost = name.utf8.count * 2 + 12
            if batches.isEmpty || size + cost > limit {
                batches.append([])
                size = 0
            }
            batches[batches.count - 1].append(name)
            size += cost
        }
        return batches
    }
}
