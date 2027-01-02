import Foundation

/// A list of what is left out of a backup: a file that restic reads, one pattern on each line. What a line means is
/// restic's to say; this is what the settings window has to know of it.
public enum LeftOut {
    /// The lines of a list that say something, without comments and empty lines.
    public static func entries(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    // MARK: - a line and what the window shows

    /// With "~" for the home folder.
    public static func shown(_ line: String, home: String) -> String {
        if line == home { return "~" }
        return line.hasPrefix(home + "/") ? "~" + line.dropFirst(home.count) : line
    }

    /// What was typed, as restic reads it: restic doesn't know "~".
    public static func line(typed: String, home: String) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "~" { return home }
        return text.hasPrefix("~/") ? home + text.dropFirst(1) : text
    }

    /// A path with each name as the disk has it. A name can come back with its accents stored another way, or in other letters,
    /// and restic would find nothing under that. A link stays a link. What isn't there stays as it is.
    static func onDisk(_ path: String) -> String {
        var found = ""
        for name in path.split(separator: "/").map(String.init) {
            let real = nameOnDisk(found + "/" + name)
            found += "/" + (real.map { $0.compare(name, options: .caseInsensitive) == .orderedSame ? $0 : name } ?? name)
        }
        return found.isEmpty ? "/" : found
    }

    private static func nameOnDisk(_ path: String) -> String? {
        let descriptor = open(path, O_EVTONLY | O_SYMLINK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return String(cString: buffer).split(separator: "/").last.map(String.init)
    }

    /// A file or folder that was chosen: a pattern that means it and what is in it, and nothing else. Two kinds of names need more than
    /// that, since restic cuts space off a line's ends: a space at the end is put in brackets, and "?", which is any one character, stands
    /// for a line break, as in the name of the file that holds a folder's own icon.
    public static func line(chosen path: String) -> String {
        let line = ResticCommand.literalPattern(path).replacingOccurrences(of: "$", with: "$$")
        var scalars = String.UnicodeScalarView()
        for scalar in line.unicodeScalars { scalars.append(CharacterSet.newlines.contains(scalar) ? "?" : scalar) }
        if let last = scalars.last, CharacterSet.whitespaces.contains(last) {
            scalars.removeLast()
            scalars.append(contentsOf: ["[", last, "]"])
        }
        return String(scalars)
    }

    // MARK: - what can't be in a list

    /// Why this line can't be in a list that these sets use, or nil. One that restic can't read would fail every backup,
    /// and one that leaves everything out would empty them without a word.
    public static func problem(_ line: String, sets: [Settings.BackupSet]) -> String? {
        if line.isEmpty { return "Enter a pattern." }
        if line.contains(where: { $0.isNewline }) || line != line.trimmingCharacters(in: .whitespaces) {
            return "Patterns can’t contain line breaks, or start or end with a space."
        }
        if line.hasPrefix("#") { return "Patterns can’t start with #." }
        if line.hasPrefix("!") { return "Patterns can’t start with !." }
        if line.replacingOccurrences(of: "$$", with: "").contains("$") {
            return "Use $$ for a dollar sign."
        }
        let parts = Pattern(line)
        guard parts.isValid else { return "Invalid pattern: [ without ], or \\ at the end." }
        if parts.hasBackwardRange { return "Invalid pattern: the range is reversed." }
        for set in sets where set.paths.contains(where: { leavesOutAll(of: $0, line) }) {
            return "This excludes everything in \(set.title)."
        }
        return nil
    }

    /// Whether nothing in that folder is left in the backup. restic takes the folder itself in any case.
    static func leavesOutAll(of folder: String, _ line: String) -> Bool {
        // Names that no entry means by themselves, each with another first letter: "??" and "[^a-s]*" leave out a part.
        return ["a", "z", "A", "Z", "0", "9", ".", "_", "\u{E000}"].allSatisfy {
            matches(line, path: (folder == "/" ? "" : folder) + "/" + $0 + String(repeating: "\u{E001}", count: 40))
        }
    }

    /// Whether restic leaves this file or folder out for this line, itself or with a folder above it.
    static func matches(_ line: String, path: String) -> Bool {
        Pattern(line).matches(path)
    }

    /// The entries of a backup's lists, each read once, to ask of many files whether the backup leaves them out.
    struct Entries {
        private var leavingOut: [Pattern] = [], puttingBack: [Pattern] = []

        init(_ lines: [String]) {
            for line in lines {
                if line.hasPrefix("!") { puttingBack.append(Pattern(String(line.dropFirst()))) } else { leavingOut.append(Pattern(line)) }
            }
        }

        /// A file that a line with "!" names isn't counted, whatever the others say: whether restic puts it back goes by the line's place
        /// and by the folders above the file.
        func cover(_ path: String) -> Bool {
            let names = Pattern.names(of: path)
            return leavingOut.contains { $0.matches(names) } && !puttingBack.contains { $0.matches(names) }
        }
    }

    // MARK: - changing a list

    /// The text of a list without some of its lines and with others at its end. Comments and the order stay.
    static func changed(_ text: String, removing: [String], adding: [String]) -> String {
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        lines.removeAll { removing.hasSame($0.trimmingCharacters(in: .whitespaces)) }
        for line in adding where !lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).isSame(line) }) { lines.append(line) }
        return lines.map { $0 + "\n" }.joined()
    }

    /// Puts a new text in a list's place, readable by the user alone. It is written into the state folder first, which no
    /// backup reads: a file beside the list that is there and gone again could fail a backup that is running.
    static func write(_ text: String, to list: URL, stateFolder: URL) -> Bool {
        let manager = FileManager.default
        try? manager.createDirectory(at: stateFolder, withIntermediateDirectories: true)
        let new = stateFolder.appendingPathComponent("list-\(UUID().uuidString)")
        guard manager.createFile(atPath: new.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
        if rename(new.path, list.path) == 0 { return true }
        try? manager.removeItem(at: new)
        return false
    }
}

extension String {
    /// Byte for byte, as restic compares. For Swift an "é" is one and the same however it is stored.
    func isSame(_ other: String) -> Bool { utf8.elementsEqual(other.utf8) }
}

extension Array where Element == String {
    func hasSame(_ text: String) -> Bool { contains { $0.isSame(text) } }
}

/// One line of a list, as restic 0.20 matches it (internal/filter): part by part of a path, each as Go's filepath.Match
/// has it, and "**" for any number of folders. A pattern without a slash at its start matches at any depth.
struct Pattern {
    let parts: [Part]

    enum Part: Equatable {
        case root
        /// "**"
        case any
        case name([Token])
        case invalid
    }

    enum Token: Equatable {
        case literal(Unicode.Scalar)
        /// "?"
        case one
        /// "*"
        case many
        case oneOf([Range], not: Bool)
    }

    struct Range: Equatable {
        var low: Unicode.Scalar
        var high: Unicode.Scalar
    }

    /// The line as it is in the file, with "$$" for a dollar sign.
    init(_ line: String) {
        let text = line.replacingOccurrences(of: "$$", with: "$")
        var parts: [Part] = text.hasPrefix("/") ? [.root] : []
        for name in Pattern.names(of: text) { parts.append(name == "**" ? .any : Pattern.tokens(name).map(Part.name) ?? .invalid) }
        self.parts = parts
    }

    var isValid: Bool { !parts.contains(.invalid) }
    /// Whether it means one place and not a name at any depth.
    var isRooted: Bool { parts.first == .root }
    /// The path it names, if it names just one.
    var place: String? {
        guard isRooted else { return nil }
        var path = ""
        for part in parts.dropFirst() {
            guard case .name(let tokens) = part else { return nil }
            var name = String.UnicodeScalarView()
            for token in tokens {
                guard case .literal(let scalar) = token else { return nil }
                name.append(scalar)
            }
            path += "/" + String(name)
        }
        return path.isEmpty ? "/" : path
    }
    var hasBackwardRange: Bool {
        parts.contains { part in
            guard case .name(let tokens) = part else { return false }
            return tokens.contains { token in
                if case .oneOf(let ranges, _) = token { return ranges.contains { $0.low > $0.high } }
                return false
            }
        }
    }

    /// The names of a path, without empty ones and ".", and with ".." resolved, as Go's filepath.Clean does.
    static func names(of text: String) -> [String] {
        var names: [String] = []
        for name in text.components(separatedBy: "/") where !name.isEmpty && name != "." {
            if name == "..", let last = names.last, last != ".." {
                names.removeLast()
            } else if name != ".." || !text.hasPrefix("/") {
                // Above the disk's own folder there is nothing.
                names.append(name)
            }
        }
        return names
    }

    /// nil where filepath.Match gives an error.
    private static func tokens(_ name: String) -> [Token]? {
        var rest = Array(name.unicodeScalars)[...]
        var tokens: [Token] = []
        /// A character in brackets. Something has to follow it.
        func inBrackets() -> Unicode.Scalar? {
            guard var next = rest.popFirst(), next != "-", next != "]" else { return nil }
            if next == "\\" {
                guard let escaped = rest.popFirst() else { return nil }
                next = escaped
            }
            return rest.isEmpty ? nil : next
        }
        while let next = rest.popFirst() {
            switch next {
            case "*": tokens.append(.many)
            case "?": tokens.append(.one)
            case "\\":
                guard let escaped = rest.popFirst() else { return nil }
                tokens.append(.literal(escaped))
            case "[":
                let not = rest.first == "^"
                if not { rest.removeFirst() }
                var ranges: [Range] = []
                while true {
                    if rest.first == "]", !ranges.isEmpty { rest.removeFirst(); break }
                    guard let low = inBrackets() else { return nil }
                    var high = low
                    if rest.first == "-" {
                        rest.removeFirst()
                        guard let end = inBrackets() else { return nil }
                        high = end
                    }
                    ranges.append(Range(low: low, high: high))
                }
                tokens.append(.oneOf(ranges, not: not))
            default: tokens.append(.literal(next))
            }
        }
        return tokens
    }

    /// Whether the path, or a folder on it, is meant.
    func matches(_ path: String) -> Bool { matches(Pattern.names(of: path)) }

    /// The same for a path that was taken apart already.
    func matches(_ names: [String]) -> Bool {
        guard isValid, !parts.isEmpty else { return false }
        return Pattern.match(parts, names[...], rooted: isRooted)
    }

    private static func match(_ parts: [Part], _ names: ArraySlice<String>, rooted: Bool) -> Bool {
        let wanted = rooted ? Array(parts.dropFirst()) : parts
        if rooted { return begins(wanted[...], names) }
        return names.indices.contains { begins(wanted[...], names[$0...]) }
    }

    /// Whether the names begin with these parts. What follows is in a folder that is meant.
    private static func begins(_ parts: ArraySlice<Part>, _ names: ArraySlice<String>) -> Bool {
        guard let part = parts.first else { return true }
        let rest = parts.dropFirst()
        if part == .any {
            // Any number of folders, none too: restic leaves out the folder itself for a "**" at the end.
            return (0...names.count).contains { begins(rest, names.dropFirst($0)) }
        }
        guard let name = names.first, case .name(let tokens) = part, Pattern.matches(tokens[...], Array(name.unicodeScalars)[...]) else { return false }
        return begins(rest, names.dropFirst())
    }

    /// One name against one part.
    static func matches(_ tokens: ArraySlice<Token>, _ name: ArraySlice<Unicode.Scalar>) -> Bool {
        guard let token = tokens.first else { return name.isEmpty }
        let rest = tokens.dropFirst()
        if token == .many {
            return (0...name.count).contains { matches(rest, name.dropFirst($0)) }
        }
        guard let next = name.first else { return false }
        switch token {
        case .literal(let wanted): if next != wanted { return false }
        case .one, .many: break
        case .oneOf(let ranges, let not): if ranges.contains(where: { $0.low <= next && next <= $0.high }) == not { return false }
        }
        return matches(rest, name.dropFirst())
    }
}
