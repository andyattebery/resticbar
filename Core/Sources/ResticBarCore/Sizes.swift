import Foundation

/// How much space an entry of a list of what is left out takes: what the next backup would get without it.
public struct EntrySize: Codable, Equatable {
    public enum Kind: String, Codable {
        case measured
        /// Nothing is there.
        case missing
        /// A name that can be at any depth.
        case anywhere
        /// On another disk or a network.
        case elsewhere
    }

    public var entry: String
    public var kind: Kind
    /// The space taken on the disk, in bytes.
    public var used: Int = 0
    /// The size that the files say they have, which is what restic reads. A disk image can claim much more than it takes.
    public var claimed: Int = 0
    /// Files and folders that this user can't read. In a backup each makes the run fail.
    public var unreadable: Int = 0
    /// Files that macOS closes to everybody while the screen is locked. A backup at that time fails on them.
    public var closedAtTimes: Int = 0

    public init(entry: String, kind: Kind, used: Int = 0, claimed: Int = 0, unreadable: Int = 0, closedAtTimes: Int = 0) {
        self.entry = entry
        self.kind = kind
        self.used = used
        self.claimed = claimed
        self.unreadable = unreadable
        self.closedAtTimes = closedAtTimes
    }

    /// Whether the claimed size is so much more that it has to be said.
    public var claimsMore: Bool { claimed > 2 * max(used, 1_000_000) }

    /// For the row: "84.7 GB", or why there is no size.
    public var words: String {
        switch kind {
        case .measured: return TimeText.size(used) + (claimsMore ? ", reads as \(TimeText.size(claimed))" : "")
        case .missing: return "Not there"
        case .anywhere: return "Anywhere"
        case .elsewhere: return "Not on this disk"
        }
    }

    /// What taking these entries off the list means for the next backup. `waiting`: some aren't measured yet.
    public static func afterRemoval(_ sizes: [EntrySize], waiting: Bool) -> String {
        func sum(_ value: (EntrySize) -> Int) -> Int { sizes.reduce(0) { $0 + value($1) } }
        func items(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }
        let used = sum { $0.used }, unreadable = sum { $0.unreadable }, closed = sum { $0.closedAtTimes }
        let elsewhere = sizes.contains { $0.kind == .elsewhere }
        let more = waiting || elsewhere || sizes.contains { $0.kind == .anywhere }
        var text = used == 0 && more ? "How much more the next backup gets isn't known." : "The next backup gets \(more ? "at least" : "about") \(TimeText.size(used)) more."
        // restic reads all that a disk image claims, and that can take hours.
        if sizes.contains(where: { $0.claimsMore }) { text += " restic has to read \(TimeText.size(sum { max($0.used, $0.claimed) })) for it." }
        if elsewhere { text += " What is on another disk or a network there is read as a whole." }
        if unreadable > 0 { text += " \(items(unreadable)) in there can't be read, which makes the backup fail." }
        if closed > 0 { text += " \(items(closed)) in there \(closed == 1 ? "is" : "are") closed while the screen is locked, and a backup at that time fails." }
        return text
    }
}

/// Measures entries. It reads folders and no file, stays on the disk of the home folder, and has macOS download nothing.
public enum Sizes {
    /// How many entries are measured at the same time: a few big folders take most of the time, and the others don't wait for them.
    static let atOnce = 6

    /// `resticbar-helper sizes`: a JSON list of entries comes in, and a line of JSON goes out for each as it is measured.
    public static func measure(json: Data, home: String, say: @escaping (String) -> Void) -> Int32 {
        guard let entries = try? JSONDecoder().decode([String].self, from: json) else {
            say("this isn't a list of entries")
            return Outcome.exitUsage
        }
        // A folder that is only in iCloud is passed by, not fetched, and a backup that runs meanwhile goes first.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_PROCESS, IOPOL_UTILITY)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lock = NSLock()
        each(entries) { entry in
            let size = measure(entry, home: home)
            // One whole line after the other.
            lock.withLock { if let line = try? encoder.encode(size) { say(String(decoding: line, as: UTF8.self)) } }
        }
        return 0
    }

    /// Starts them in their order, so many at once, and waits for all.
    static func each(_ entries: [String], atOnce: Int = Sizes.atOnce, _ body: @escaping (String) -> Void) {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = atOnce
        queue.qualityOfService = .userInitiated
        for entry in entries { queue.addOperation { body(entry) } }
        queue.waitUntilAllOperationsAreFinished()
    }

    static func measure(_ entry: String, home: String) -> EntrySize {
        let pattern = Pattern(entry)
        guard pattern.isValid, pattern.isRooted, !pattern.parts.contains(.any) else { return EntrySize(entry: entry, kind: .anywhere) }
        let places = places(pattern.parts.dropFirst())
        guard !places.isEmpty else { return EntrySize(entry: entry, kind: .missing) }
        let disk = device(of: home)
        let here = places.filter { device(of: $0) == disk }
        guard !here.isEmpty else { return EntrySize(entry: entry, kind: .elsewhere) }
        var size = EntrySize(entry: entry, kind: .measured)
        var links = Set<UInt64>()
        for place in here { walk(place, home, &size, &links) }
        return size
    }

    /// Every path that the pattern names.
    private static func places(_ parts: ArraySlice<Pattern.Part>) -> [String] {
        var found = [""]
        for part in parts {
            guard case .name(let tokens) = part else { return [] }
            var literal: String.UnicodeScalarView? = String.UnicodeScalarView()
            for token in tokens {
                if case .literal(let scalar) = token { literal?.append(scalar) } else { literal = nil }
            }
            if let literal {
                found = found.filter { has(literal, in: $0.isEmpty ? "/" : $0) }.map { $0 + "/" + String(literal) }
            } else {
                found = found.flatMap { folder in
                    names(in: folder.isEmpty ? "/" : folder).filter { Pattern.matches(tokens[...], Array($0.unicodeScalars)[...]) }.map { folder + "/" + $0 }
                }
            }
        }
        return found.filter { status(of: $0) != nil }
    }

    /// Whether the folder has this name, letter for letter. The disk also finds one in other letters or with its accents stored
    /// another way, and restic doesn't: such an entry leaves nothing out.
    private static func has(_ name: String.UnicodeScalarView, in folder: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            return status(of: folder + "/" + String(name)) != nil
        }
        return names.contains { $0.unicodeScalars.elementsEqual(name) }
    }

    private static func names(in folder: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    private static func status(of path: String) -> stat? {
        var status = stat()
        return lstat(path, &status) == 0 ? status : nil
    }

    private static func device(of path: String) -> dev_t? { status(of: path)?.st_dev }

    /// Adds up what is at this place, and below it.
    private static func walk(_ place: String, _ home: String, _ size: inout EntrySize, _ links: inout Set<UInt64>) {
        guard let status = status(of: place), status.st_flags & Sizes.dataless == 0 else { return }
        guard status.st_mode & S_IFMT != S_IFDIR else {
            var folders = [place]
            while let folder = folders.popLast() {
                if let below = Folder.read(folder, disk: status.st_dev, { count($0, home, &size, &links) }) { folders += below } else { size.unreadable += 1 }
            }
            return
        }
        size.used += Int(status.st_blocks) * 512
        guard status.st_mode & S_IFMT == S_IFREG else { return }
        size.claimed += Int(status.st_size)
        judge(place, isReadable: access(place, R_OK) == 0, protection: FileProtection.protectionClass(ofFileAt: place), home, &size)
    }

    private static func count(_ file: Folder.File, _ home: String, _ size: inout EntrySize, _ links: inout Set<UInt64>) {
        if file.links > 1, !links.insert(file.id).inserted { return }
        size.used += file.used
        size.claimed += file.claimed
        judge(file.path, isReadable: file.isReadable, protection: file.protection, home, &size)
    }

    /// Whether a backup could read the file.
    private static func judge(_ path: @autoclosure () -> String, isReadable: Bool, protection: Int?, _ home: String, _ size: inout EntrySize) {
        if !isReadable {
            size.unreadable += 1
        } else if let protection, ProtectedFiles.closedClasses.contains(protection), !ProtectedFiles.isApplesOwn(path: path(), home: home, folders: []) {
            // The permissions say nothing of these. Apple's own don't make a backup fail.
            if protection == 6 { size.unreadable += 1 } else { size.closedAtTimes += 1 }
        }
    }

    /// SF_DATALESS: macOS has the file elsewhere and would fetch it.
    static let dataless: UInt32 = 0x4000_0000
}
