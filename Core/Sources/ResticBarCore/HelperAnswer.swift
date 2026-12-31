import Foundation

/// What the window makes of the end of a helper that it started to read a backup or to restore.
public enum HelperAnswer: Equatable {
    case done
    /// restic's exit code 11.
    case locked
    /// restic's exit code 10: nothing is at the repository's address.
    case noRepository
    /// restic's exit code 12.
    case wrongPassword
    case badSettings
    /// The keychain didn't give the repository's address or password.
    case keychain(String)
    /// It wouldn't be safe or right, with the helper's reason.
    case refused(String)
    /// Stopped by the window, or by the app's end.
    case stopped
    /// Anything else, with restic's or the helper's own words.
    case failed(String)

    /// `lines` are the helper's own, `said` the lines of its stderr.
    public init(end: ChildProcess.End, lines: [HelperLine] = [], said: [String] = []) {
        let last = said.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(ResticOutput.readable)
        switch end {
        case .exit(0): self = .done
        case .exit(11): self = .locked
        case .exit(10): self = .noRepository
        case .exit(12): self = .wrongPassword
        case .exit(Outcome.exitBadSettings): self = .badSettings
        case .exit(Outcome.exitKeychain): self = .keychain(last ?? "")
        case .exit(Outcome.exitRefused): self = .refused(lines.last { $0.type == .refused }?.why ?? last ?? "")
        case .exit(Outcome.exitCancelled): self = .stopped
        case .exit(let code): self = .failed(last ?? "resticbar-helper ended with exit code \(code)")
        // A stop that reaches the helper at its very start ends it before it has set itself up to pass the signal on.
        case .signal(SIGINT): self = .stopped
        case .signal(let signal): self = .failed("resticbar-helper was ended by signal \(signal)")
        case .notStarted(let why): self = .failed("resticbar-helper could not be started: \(why)")
        }
    }

    /// A line for the window: what happened in plain words, restic's own words for beneath it, and whether asking again can help.
    public struct Problem: Equatable {
        public var title: String
        /// Empty where the title says it all.
        public var words: String
        public var canTryAgain: Bool
    }

    /// nil after a good end, and after a stop: whoever stopped it knows.
    public var problem: Problem? {
        switch self {
        case .done, .stopped: return nil
        case .locked: return Problem(title: "The repository is locked right now. Try again in a while.", words: "", canTryAgain: true)
        case .noRepository: return Problem(title: "There is no repository at the address in the settings.", words: "", canTryAgain: true)
        case .wrongPassword: return Problem(title: "The repository's password is wrong.", words: "", canTryAgain: true)
        case .badSettings: return Problem(title: MenuState.settingsText + ".", words: "", canTryAgain: true)
        case .keychain(let words): return Problem(title: "The Mac's keychain didn't give the repository's address or password.", words: words, canTryAgain: true)
        case .refused(let why): return Problem(title: "This can't be done.", words: why, canTryAgain: false)
        case .failed(let words): return Problem(title: "The repository couldn't be read.", words: words, canTryAgain: true)
        }
    }

    // MARK: - what the helper is started with

    public static func list(backup: String, paths: [String]) -> [String] { ["list", backup] + paths }
    public static func search(text: String, backups: [String]) -> [String] { ["search", text] + backups }
    /// `size` is what the backup's listing says. `target` is a new file.
    public static func fetch(backup: String, file: String, size: Int, target: String) -> [String] { ["fetch", backup, file, String(size), target] }
    public static let restoreCheck = ["restore", "check"]
    public static let restoreWrite = ["restore", "write"]
    public static let restoreLook = ["restore", "look"]

    /// A restore's request as the helper reads it on its input.
    public static func input(_ request: RestoreRequest) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(request)) ?? Data(), as: UTF8.self)
    }
}
