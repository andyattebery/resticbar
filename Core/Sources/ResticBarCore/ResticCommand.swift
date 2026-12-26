import Foundation

/// One call of restic. This is the only place that builds restic's arguments.
public struct ResticCommand: Equatable {
    public let executable: String
    public let arguments: [String]

    /// The backup of one set.
    public static func backup(settings: Settings, set: Settings.BackupSet) -> ResticCommand {
        var arguments = ["backup", "--json"] + repositoryArguments(settings)
        arguments += ["--host", settings.repository.host]
        if settings.repository.lockWaitMinutes > 0 {
            arguments += ["--retry-lock", "\(settings.repository.lockWaitMinutes)m"]
        }
        for file in set.excludeFiles {
            arguments += ["--exclude-file", file]
        }
        if set.skipCloudOnlyFiles {
            arguments.append("--exclude-cloud-files")
        }
        arguments += set.paths
        return ResticCommand(executable: settings.restic, arguments: arguments)
    }

    /// Removes the locks that restic itself counts as stale.
    public static func unlock(settings: Settings) -> ResticCommand {
        ResticCommand(executable: settings.restic, arguments: ["unlock"] + repositoryArguments(settings))
    }

    /// The backups the repository has under the settings' host name: all of them, or the newest of each set of paths.
    public static func snapshots(settings: Settings, latestOnly: Bool) -> ResticCommand {
        var arguments = ["snapshots", "--json"]
        if latestOnly {
            arguments += ["--latest", "1"]
        }
        arguments += repositoryArguments(settings)
        arguments += ["--host", settings.repository.host]
        return ResticCommand(executable: settings.restic, arguments: arguments)
    }

    /// Any restic command of the owner's, with the repository and the password from the settings in front.
    public static func passthrough(settings: Settings, arguments: [String]) -> ResticCommand {
        ResticCommand(executable: settings.restic, arguments: repositoryArguments(settings) + arguments)
    }

    /// restic's environment: the caller's own, with about one status line a second asked for.
    public static func environment(base: [String: String]) -> [String: String] {
        var environment = base
        environment["RESTIC_PROGRESS_FPS"] = "1"
        return environment
    }

    private static func repositoryArguments(_ settings: Settings) -> [String] {
        ["--repository-file", settings.repository.addressFile, "--password-file", settings.repository.passwordFile]
    }
}
