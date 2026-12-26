import Foundation

public enum FullDiskAccess {
    /// Tries to list a folder that macOS protects. Refused means the process has no Full Disk Access.
    /// A folder that isn't there says nothing, and counts as not refused.
    public static func isRefused(folder: URL) -> Bool {
        guard let handle = opendir(folder.path) else {
            return errno == EPERM || errno == EACCES
        }
        closedir(handle)
        return false
    }
}
