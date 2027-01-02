import Foundation

/// What only this Mac's owner may know: where the backups are, with the login, their password, and Pushover's keys.
/// The raw value is the item's name in the keychain, and the name an installer hands it over under.
public enum Secret: String, CaseIterable, Codable {
    case repository
    case password
    case pushoverToken = "pushover-token"
    case pushoverUser = "pushover-user"

    /// Without these two there is no backup.
    public static let ofTheRepository: [Secret] = [.repository, .password]
    /// Without these two no message reaches the phone. In the order the window asks for them.
    public static let ofPushover: [Secret] = [.pushoverToken, .pushoverUser]
    /// Items of versions before 0.7.0. `secrets write` removes them.
    static let retired = ["healthchecks-key", "grafana-token"]

    /// What the settings need.
    static func needed(by settings: Settings) -> [Secret] {
        ofTheRepository + (settings.pushover ? ofPushover : [])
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
        case .noAnswer: return "the keychain didn’t respond within \(Int(Keychain.patience)) seconds"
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
    /// The same for an item that this version has no use for, by its name.
    func remove(named name: String) -> Result<Bool, SecretRefusal>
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

    /// Which one, and why.
    public var reason: String {
        let what = secret == .repository ? "address" : "password"
        switch why {
        case .missing: return "The repository \(what) can’t be found in the keychain."
        case .locked: return "The keychain is locked. Unlock it in Keychain Access, or log out and back in."
        case .noAnswer: return "The keychain didn’t respond within \(Int(Keychain.patience)) seconds."
        case .refused(let status): return "ResticBar can’t access the repository \(what) in the keychain (error \(status))."
        }
    }

    /// The same with what to do about it, for a place that has no button for that.
    public var message: String {
        switch why {
        case .missing: return reason + " Enter it in ResticBar’s settings."
        case .refused: return reason + " Run the installer again, or enter it in ResticBar’s settings."
        case .locked, .noAnswer: return reason
        }
    }
}

/// As the record of a run has it: `{"secret": "password", "why": "refused", "status": -25293}`.
extension SecretsMissing: Codable {
    private enum Key: CodingKey {
        case secret, why, status
    }

    private enum Word: String, Codable {
        case missing, locked, noAnswer = "no-answer", refused
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Key.self)
        secret = try container.decode(Secret.self, forKey: .secret)
        switch try container.decode(Word.self, forKey: .why) {
        case .missing: why = .missing
        case .locked: why = .locked
        case .noAnswer: why = .noAnswer
        case .refused: why = .refused(try container.decode(Int32.self, forKey: .status))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        try container.encode(secret, forKey: .secret)
        switch why {
        case .missing: try container.encode(Word.missing, forKey: .why)
        case .locked: try container.encode(Word.locked, forKey: .why)
        case .noAnswer: try container.encode(Word.noAnswer, forKey: .why)
        case .refused(let status):
            try container.encode(Word.refused, forKey: .why)
            try container.encode(status, forKey: .status)
        }
    }
}
