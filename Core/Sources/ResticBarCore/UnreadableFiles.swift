import Foundation

/// The files restic couldn't read, as a list to look through: by reason, and each file by its name and its folder.
public enum UnreadableFiles {
    public struct File: Hashable, Identifiable {
        /// Its place in the record: a file can be in it twice.
        public var id: Int
        public var name: String
        /// The folder it is in, with "~" for the home folder. Empty for a path without one.
        public var folder: String
        public var path: String
    }

    public struct Group: Equatable, Identifiable {
        /// restic's words, which are the same for all of the files.
        public var reason: String
        public var files: [File]
        public var id: String { reason }
    }

    /// In the order in which restic first met each reason.
    public static func groups(_ items: [LastResult.UnreadableItem], home: String) -> [Group] {
        var groups: [Group] = []
        var places: [String: Int] = [:]
        for (index, item) in items.enumerated() {
            let words = ProblemText.reasonBesideTheFile(for: item)
            let reason = words.prefix(1).uppercased() + words.dropFirst()
            let file = file(item.item, id: index, home: home)
            if let place = places[reason] {
                groups[place].files.append(file)
            } else {
                places[reason] = groups.count
                groups.append(Group(reason: reason, files: [file]))
            }
        }
        return groups
    }

    private static func file(_ path: String, id: Int, home: String) -> File {
        guard path != "/", let slash = path.lastIndex(of: "/") else { return File(id: id, name: path, folder: "", path: path) }
        var folder = slash == path.startIndex ? "/" : String(path[..<slash])
        if folder == home || folder.hasPrefix(home + "/") { folder = "~" + folder.dropFirst(home.count) }
        return File(id: id, name: String(path[path.index(after: slash)...]), folder: folder, path: path)
    }
}
