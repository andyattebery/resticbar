import Foundation

/// One call of restic. This is the only place that builds restic's arguments. It holds no secret: restic reads the
/// repository's address and its password from two pipes, which `ChildProcess` fills.
public struct ResticCommand: Equatable {
    public let executable: String
    public let arguments: [String]

    /// The backup of one set. `stateFolder` is the app's own state folder, which every backup leaves out.
    public static func backup(settings: Settings, set: Settings.BackupSet, stateFolder: String) -> ResticCommand {
        var arguments = ["backup", "--json"] + repositoryArguments
        arguments += ["--host", settings.repository.host]
        if settings.repository.lockWaitMinutes > 0 {
            arguments += ["--retry-lock", "\(settings.repository.lockWaitMinutes)m"]
        }
        for file in set.excludeFiles {
            arguments += ["--exclude-file", file]
        }
        // The app's own state folder: the helper rewrites a file there twice a second during this very run, and a
        // file that vanishes while restic reads its folder would fail the run. With --iexclude, not --exclude:
        // restic keeps it apart from the exclude files' patterns, so a line there that starts with "!" can't put
        // the folder back. It ignores the letters' case, as the Mac's own file system does.
        arguments += ["--iexclude", literalPattern(stateFolder)]
        if set.skipCloudOnlyFiles {
            arguments.append("--exclude-cloud-files")
        }
        arguments += set.paths
        return ResticCommand(executable: settings.restic, arguments: arguments)
    }

    /// An absolute path as a pattern that matches that path and what is below it, and nothing else: restic reads
    /// `\`, `*`, `?` and `[` as part of a pattern. By code point, not by character: a mark that joins the letter
    /// before it would hide one of them from a comparison of characters, and restic reads bytes.
    static func literalPattern(_ path: String) -> String {
        var text = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if "\\*?[".unicodeScalars.contains(scalar) { text.append("\\") }
            text.append(scalar)
        }
        return String(text)
    }

    /// Removes the locks that restic itself counts as stale.
    public static func unlock(settings: Settings) -> ResticCommand {
        ResticCommand(executable: settings.restic, arguments: ["unlock"] + repositoryArguments)
    }

    /// The backups the repository has under the settings' host name: all of them, or the newest of each set of paths.
    public static func snapshots(settings: Settings, latestOnly: Bool) -> ResticCommand {
        var arguments = ["snapshots", "--json"]
        if latestOnly {
            arguments += ["--latest", "1"]
        }
        arguments += repositoryArguments
        arguments += ["--host", settings.repository.host]
        return ResticCommand(executable: settings.restic, arguments: arguments)
    }

    /// Any restic command of the owner's, with the repository and the password in front.
    public static func passthrough(settings: Settings, arguments: [String]) -> ResticCommand {
        ResticCommand(executable: settings.restic, arguments: repositoryArguments + arguments)
    }

    /// restic's environment: the caller's own, with about one status line a second asked for.
    public static func environment(base: [String: String]) -> [String: String] {
        var environment = base
        environment["RESTIC_PROGRESS_FPS"] = "1"
        return environment
    }

    /// The descriptors that `ChildProcess` hands the address and the password over in.
    static let addressDescriptor: Int32 = 3
    static let passwordDescriptor: Int32 = 4
    private static let repositoryArguments = ["--repository-file", "/dev/fd/\(addressDescriptor)", "--password-file", "/dev/fd/\(passwordDescriptor)"]
}
