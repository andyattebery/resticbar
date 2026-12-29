/// How a run of one set ended.
public enum Outcome: String, Codable, Equatable {
    case ok
    case unreadable
    case noRepository = "no-repository"
    case locked
    case wrongPassword = "wrong-password"
    case cancelled
    case failed
    case noFullDiskAccess = "no-full-disk-access"
    /// The keychain didn't give the repository's address or its password.
    case keychainRefused = "keychain-refused"
    case badSettings = "bad-settings"
    /// There was nothing to back up: a folder of the set isn't there, or no file is left in the backup.
    case noFiles = "no-files"
    case interrupted

    /// restic's exit code as an outcome. An exit code that isn't known is a failure, as restic's documentation asks.
    public init(resticExitCode code: Int32) {
        switch code {
        case 0: self = .ok
        case 3: self = .unreadable
        case 10: self = .noRepository
        case 11: self = .locked
        case 12: self = .wrongPassword
        case 130: self = .cancelled
        default: self = .failed
        }
    }

    /// restic's exit code as an outcome, with what it couldn't read. Exit code 3 is a good run when every item that
    /// couldn't be read is one of Apple's own that macOS keeps closed.
    public init(resticExitCode code: Int32, unreadable: Int, applesOwn: Int) {
        self.init(resticExitCode: code)
        if self == .unreadable, unreadable == 0, applesOwn > 0 { self = .ok }
    }

    public var isFailure: Bool {
        switch self {
        case .ok, .cancelled, .interrupted: return false
        case .unreadable, .noRepository, .locked, .wrongPassword, .failed, .noFullDiskAccess, .keychainRefused, .badSettings, .noFiles: return true
        }
    }

    public static let exitNoFullDiskAccess: Int32 = 40
    public static let exitBadSettings: Int32 = 41
    public static let exitKeychain: Int32 = 42
    /// A restore, or a file that was asked for, that wouldn't be safe or right.
    public static let exitRefused: Int32 = 43
    public static let exitNoFiles: Int32 = 44
    /// The settings are saved, and launchd didn't load a job.
    public static let exitJobNotLoaded: Int32 = 45
    /// The repository opens, and has no backups under this Mac's name. Nothing was saved.
    public static let exitNoBackupsThere: Int32 = 46
    public static let exitUsage: Int32 = 64
    /// restic's own for a run that was stopped with SIGINT, and of any command that was stopped before it saved or wrote anything.
    public static let exitCancelled: Int32 = 130
    /// A backup is running or about to, so nothing was changed.
    public static let exitBusy: Int32 = 75

    /// What `resticbar-helper run` exits with. `resticExitCode` is nil when restic didn't run or a signal ended it.
    public func helperExitCode(resticExitCode: Int32?) -> Int32 {
        switch self {
        case .ok, .cancelled, .interrupted: return 0
        case .noFullDiskAccess: return Outcome.exitNoFullDiskAccess
        case .badSettings: return Outcome.exitBadSettings
        case .keychainRefused: return Outcome.exitKeychain
        case .noFiles: return Outcome.exitNoFiles
        case .unreadable, .noRepository, .locked, .wrongPassword, .failed:
            if let code = resticExitCode, code != 0 { return code }
            return 1
        }
    }
}
