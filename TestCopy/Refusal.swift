import Foundation
@testable import ResticBarCore

/// What the test copy refuses, so that nothing that is clicked or typed in it reaches the installed app, its backups or
/// the owner's files.
enum Refusal {
    /// Every run has its folder in here.
    static let place = "/private/tmp/resticbar-test"
    static let exitCode: Int32 = 5

    /// Why it doesn't start with these, or nil. Asked before anything is read or written.
    static func why(identifier: String?, home: String, repository: String) -> String? {
        guard let identifier, identifier.hasPrefix(Locations.bundleIdentifier + ".test") else {
            return "the identifier \(identifier ?? "that is missing") isn't a test copy's"
        }
        for (what, path) in [("home folder", home), ("repository", repository)] where !isInside(path, place) {
            return "the \(what) \(path) isn't inside \(place)"
        }
        return nil
    }

    /// Why an address that was typed isn't tried, or nil. restic would also take one of a server.
    static func why(address: String?) -> String? {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty, !isInside(address, Run.folder) else { return nil }
        return "The test copy only opens a repository in its own folder, \(Run.folder)"
    }

    /// Why folders aren't backed up, or nil.
    static func why(folders: [String], locations: Locations) -> String? {
        guard folders.contains(where: { !isInside(locations.expand($0), locations.home.path) }) else { return nil }
        return "The test copy only backs up folders in its made-up home, \(locations.home.path)"
    }

    /// Whether a path is that folder or in it, with every link followed. What isn't there yet is judged by the folder it would be in.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        guard path.hasPrefix("/"), !path.components(separatedBy: "/").contains(".."), let folder = real(folder), let path = real(path) else { return false }
        return path == folder || path.hasPrefix(folder + "/")
    }

    private static func real(_ path: String) -> String? {
        if let found = realpath(path, nil) {
            defer { free(found) }
            return String(cString: found)
        }
        let above = (path as NSString).deletingLastPathComponent
        guard above != path, let found = real(above) else { return nil }
        return (found as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }
}
