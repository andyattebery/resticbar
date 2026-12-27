import Foundation

/// Which unreadable items are Apple's own files that macOS keeps closed, and so no failure.
public enum ProtectedFiles {
    /// 1 and 2: closed to everybody at times. That was seen while the screen was locked; Apple's guide says for a Mac
    /// that it is once the last user has logged out. 6: closed to every program but the one that made the file.
    public static let closedClasses: Set<Int> = [1, 2, 6]

    /// Whether an item restic couldn't read is one of Apple's own files that macOS keeps closed.
    /// `home` is the home folder's path, and `folders` are the settings' folders that count as Apple's own.
    public static func isApplesOwnAndClosed(item: String, message: String, protectionClass: Int?, home: String, folders: [String]) -> Bool {
        guard let protectionClass, closedClasses.contains(protectionClass) else { return false }
        // restic's words for a file it was refused when it opened it. A folder that can't be listed ("openfile for
        // readdirnames failed: …"), a file without permission ("… permission denied") and a file that was deleted
        // meanwhile ("… no such file or directory", in three forms) are said in other words.
        guard message == "open \(item): operation not permitted" else { return false }
        return isApplesOwn(path: item, home: home, folders: folders)
    }

    /// Whose a file is, is told by a name: macOS doesn't say who made a file. Below the home folder's Library, a
    /// folder on the path or the file's own name starts as Apple's names do, or the file is inside a listed folder.
    static func isApplesOwn(path: String, home: String, folders: [String]) -> Bool {
        let library = home + "/Library/"
        guard path.hasPrefix(library) else { return false }
        let below = path.dropFirst(library.count).split(separator: "/")
        if below.contains(where: { $0.hasPrefix("com.apple.") || $0.hasPrefix("group.com.apple.") }) { return true }
        return folders.contains { path.hasPrefix($0 + "/") }
    }

    /// "protection class 6: only the program that made it can open it", "protection class 1: closed at times, as while the
    /// screen is locked", and the same for 2. nil for any other class, the ordinary one included: only a class that closes a file is said.
    public static func words(forClass protectionClass: Int?) -> String? {
        switch protectionClass {
        case 1, 2: return "protection class \(protectionClass ?? 0): closed at times, as while the screen is locked"
        case 6: return "protection class 6: only the program that made it can open it"
        default: return nil
        }
    }
}
