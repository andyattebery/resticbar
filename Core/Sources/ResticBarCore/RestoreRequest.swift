import Foundation

/// What a restore is asked to do, as the menu bar item hands it to the helper.
public struct RestoreRequest: Codable, Equatable {
    /// The backup's identifier.
    public var backup: String
    /// Paths in the backup.
    public var items: [String]
    /// The new folder on the Mac, which takes the place of the deepest folder that holds all items. It must not exist, but for
    /// a `finish`.
    public var place: String
    /// True for a restore that didn't finish, and is done again over its folder.
    public var finish: Bool?

    public init(backup: String, items: [String], place: String, finish: Bool? = nil) {
        self.backup = backup
        self.items = items
        self.place = place
        self.finish = finish
    }

    /// Whether this finishes an earlier restore.
    var isFinish: Bool { finish == true }

    struct Wrong: Error, Equatable {
        var why: String
    }

    /// The deepest folder that holds all items.
    var folder: String {
        var parts = PathText.parts(PathText.parent(items[0]))
        for item in items.dropFirst() {
            let others = PathText.parts(PathText.parent(item))
            parts = zip(parts, others).prefix { $0.utf8.elementsEqual($1.utf8) }.map { $0.0 }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// Reads and checks what was handed over. An item inside another one is dropped.
    static func read(_ data: Data) throws -> RestoreRequest {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Wrong(why: "the request isn't a JSON object") }
        let known: Set = ["backup", "items", "place", "finish"]
        // A key that isn't known must not be passed over: the request asks for another restore then, as with a misspelt "finish".
        if let unknown = json.keys.sorted().first(where: { !known.contains($0) }) { throw Wrong(why: "\"\(unknown)\" isn't known") }
        guard var request = try? JSONDecoder().decode(RestoreRequest.self, from: data) else {
            throw Wrong(why: "the request needs \"backup\", \"items\" and \"place\", each of its kind")
        }
        // One that is false says nothing.
        if request.finish == false { request.finish = nil }
        guard isBackup(request.backup) else { throw Wrong(why: "\"backup\" isn't a backup's identifier") }
        let items = request.items.compactMap(PathText.clean)
        guard !items.isEmpty, items.count == request.items.count, !items.contains("/") else { throw Wrong(why: "\"items\" has to name whole paths below /") }
        guard let place = PathText.clean(request.place), place != "/" else { throw Wrong(why: "\"place\" has to be a whole path below /") }
        request.place = place
        // Sorted, a folder comes before what is in it.
        request.items = items.sorted { $0.utf8.count < $1.utf8.count }.reduce(into: []) { kept, item in
            if !kept.contains(where: { PathText.isWithin(item, $0) }) { kept.append(item) }
        }
        return request
    }

    /// 8 to 64 hexadecimal digits. `latest` isn't one: it can be a backup of another folder.
    static func isBackup(_ text: String) -> Bool {
        (8...64).contains(text.utf8.count) && text.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }
}

/// Apps keep the files in `~/Library` open, and an old one beside newer ones does harm there. So nothing is restored into it,
/// nor over a folder that holds it.
enum LibraryRule {
    /// Whether restoring to this path would write into the folder. By what the folders are on the disk, not by their names.
    static func forbids(_ path: String, library: String) -> Bool {
        guard let own = identity(library) else { return false }
        // The path itself, if it is there, and the folders above it.
        var above = path
        while identity(above) == nil, above != "/" { above = PathText.parent(above) }
        if chain(above).contains(own) { return true }
        guard let target = identity(path) else { return false }
        return chain(library).contains(target)
    }

    private struct Identity: Hashable {
        var device: Int32
        var inode: UInt64
    }

    private static func identity(_ path: String) -> Identity? {
        var status = stat()
        return stat(path, &status) == 0 ? Identity(device: status.st_dev, inode: status.st_ino) : nil
    }

    /// What the path is, and every folder above it, by the way that leads there without links.
    private static func chain(_ path: String) -> Set<Identity> {
        var resolved = path
        if let real = realpath(path, nil) {
            resolved = String(cString: real)
            free(real)
        }
        var found: Set<Identity> = []
        while true {
            if let one = identity(resolved) { found.insert(one) }
            if resolved == "/" { return found }
            resolved = PathText.parent(resolved)
        }
    }
}
