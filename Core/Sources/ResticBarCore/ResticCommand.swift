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

    // MARK: - reading a backup. None of these takes a lock, so they work while the repository is locked.

    private static func reading(_ command: String, _ settings: Settings, _ rest: [String]) -> ResticCommand {
        ResticCommand(executable: settings.restic, arguments: [command, "--json", "--no-lock"] + repositoryArguments + rest)
    }

    /// Every backup in the repository, whatever host it is of.
    public static func everyBackup(settings: Settings) -> ResticCommand { reading("snapshots", settings, []) }

    /// The backups under this Mac's name, to see whether the repository opens and has any.
    public static func count(settings: Settings) -> ResticCommand { reading("snapshots", settings, ["--host", settings.repository.host]) }

    /// The paths with what is directly in them, or with everything below. restic takes these as they are, not as patterns.
    public static func list(settings: Settings, backup: String, paths: [String], everything: Bool = false) -> ResticCommand {
        reading("ls", settings, (everything ? ["--recursive"] : []) + [backup] + paths)
    }

    /// Everything whose name, or a folder's name on its path, holds the text. Both forms of an accent are asked for: restic
    /// compares bytes, and the Mac keeps a name as it was given.
    public static func search(settings: Settings, text: String, backup: String) -> ResticCommand {
        var forms = [text.precomposedStringWithCanonicalMapping]
        let apart = text.decomposedStringWithCanonicalMapping
        if !apart.utf8.elementsEqual(forms[0].utf8) { forms.append(apart) }
        return reading("find", settings, ["--ignore-case", "--snapshot", backup] + forms.map { "*" + literalPattern($0) + "*" })
    }

    /// These paths, in each of the backups that has them, and what is below them.
    public static func find(settings: Settings, paths: [String], backups: [String]) -> ResticCommand {
        reading("find", settings, backups.flatMap { ["--snapshot", $0] } + paths.map(literalPattern))
    }

    public static func compare(settings: Settings, older: String, newer: String) -> ResticCommand {
        reading("diff", settings, [older, newer])
    }

    /// A file's content. Of a folder it would be a tar archive.
    public static func dump(settings: Settings, backup: String, file: String) -> ResticCommand {
        reading("dump", settings, [backup, file])
    }

    // MARK: - restoring

    public enum RestoreMode: Equatable {
        /// Writes nothing, and says of each file whether it is missing, the same or different. `everyFile` also reads those
        /// whose size and date are the backup's.
        case dryRun(everyFile: Bool)
        /// Writes, over nothing that is there, and reads all of it again.
        case write
        /// Writes again what a restore into a new folder had begun: every file that is there is read, one that isn't the
        /// backup's is written anew, and all of it is read again. It doesn't wait for a lock.
        case finish
    }

    /// `items` are paths below `folder` that start with "/", and so do the paths of what restic names.
    public static func restore(settings: Settings, backup: String, folder: String, items: [String], target: String, mode: RestoreMode) -> ResticCommand {
        var arguments = ["restore", "--json", "--verbose=2"]
        switch mode {
        case .dryRun(let everyFile):
            arguments += ["--no-lock"] + repositoryArguments + ["--dry-run", "--overwrite", everyFile ? "always" : "if-changed"]
        case .write:
            arguments += repositoryArguments + ["--overwrite", "never", "--verify"]
            if settings.repository.lockWaitMinutes > 0 { arguments += ["--retry-lock", "\(settings.repository.lockWaitMinutes)m"] }
        case .finish:
            arguments += repositoryArguments + ["--overwrite", "always", "--verify"]
        }
        arguments += ["--target", target]
        for item in items { arguments += ["--include", literalPattern(item)] }
        return ResticCommand(executable: settings.restic, arguments: arguments + ["\(backup):\(folder)"])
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
