import Foundation

/// What only this Mac's owner may know: where the backups are, with the login, their password, and the services' keys.
/// The raw value is the item's name in the keychain, and the name an installer hands it over under.
public enum Secret: String, CaseIterable {
    case repository
    case password
    case healthchecksKey = "healthchecks-key"
    case grafanaToken = "grafana-token"
    case pushoverToken = "pushover-token"
    case pushoverUser = "pushover-user"

    /// Without these two there is no backup.
    public static let ofTheRepository: [Secret] = [.repository, .password]

    /// What the settings need.
    static func needed(by settings: Settings) -> [Secret] {
        ofTheRepository + (settings.healthchecks == nil ? [] : [.healthchecksKey]) + (settings.grafana == nil ? [] : [.grafanaToken])
            + (settings.pushover ? [.pushoverToken, .pushoverUser] : [])
    }
}

/// Why the keychain didn't do what it was asked.
public enum SecretRefusal: Error, Equatable {
    case missing
    case locked
    /// It took too long. Nobody waits for it: a backup that hangs is one nobody hears of.
    case noAnswer
    /// macOS's own number. -25293 is what another build of the app gets.
    case refused(Int32)

    /// The reason, for a line of the helper's output and of the log.
    public var words: String {
        switch self {
        case .missing: return "it isn't in the keychain"
        case .locked: return "the keychain is locked"
        case .noAnswer: return "the keychain didn't answer in \(Int(Keychain.patience)) seconds"
        case .refused(let status): return "the keychain refused it (error \(status))"
        }
    }
}

/// The keychain. A test passes a stand-in, and nothing in the core makes the real one by itself.
public protocol SecretStore {
    var isLocked: Bool { get }
    func read(_ secret: Secret) -> Result<String, SecretRefusal>
    /// Saves it anew, whoever saved it before. nil: saved.
    func save(_ value: String, as secret: Secret) -> SecretRefusal?
    /// Whether it was there.
    func remove(_ secret: Secret) -> Result<Bool, SecretRefusal>
    /// When it was last saved. That can be read without the secret itself.
    func written(_ secret: Secret) -> Date?
}

/// What restic needs to open the repository. It goes to `ChildProcess`, never into a command's arguments.
public struct RepositoryAccess {
    let address: String
    let password: String

    /// Both, or a message for the owner that says which one the keychain didn't give, and why.
    public static func read(from secrets: SecretStore) -> Result<RepositoryAccess, SecretsMissing> {
        var values: [String] = []
        for secret in Secret.ofTheRepository {
            switch secrets.read(secret) {
            case .success(let value): values.append(value)
            case .failure(let why): return .failure(SecretsMissing(secret: secret, why: why))
            }
        }
        return .success(RepositoryAccess(address: values[0], password: values[1]))
    }
}

extension RepositoryAccess: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// So that no log and no failed test ever prints them.
    public var description: String { "the repository's address and password" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct SecretsMissing: Error, Equatable {
    public var secret: Secret
    public var why: SecretRefusal

    /// Which one, and why, with what to do about it.
    public var message: String {
        let name = secret == .repository ? "the repository's address" : "the repository's password"
        switch why {
        case .missing: return "\(name.prefix(1).uppercased() + name.dropFirst()) isn't in the Mac's keychain. It can be typed in ResticBar's Settings."
        case .locked: return "The Mac's keychain is locked, so \(name) couldn't be read. Unlock it in Keychain Access, or log out and in again."
        case .noAnswer: return "The Mac's keychain didn't answer in \(Int(Keychain.patience)) seconds, so \(name) couldn't be read."
        case .refused(let status):
            return "The Mac's keychain refused \(name) (error \(status)). That happens when ResticBar was replaced and its keys weren't "
                + "saved again. Run the installer once more, or type it anew in ResticBar's Settings."
        }
    }
}
