import Foundation

/// A repository's address with the login that can be in it as parts of their own. Only restic's `rest:` has one inside its
/// address: every other kind stays as it is.
public struct RepositoryAddress: Equatable {
    /// Without a login.
    public var address: String
    public var user = ""
    public var password = ""

    public init(_ text: String) {
        address = text
        guard text.hasPrefix("rest:"), let scheme = text.range(of: "://") else { return }
        let end = text[scheme.upperBound...].firstIndex(of: "/") ?? text.endIndex
        guard let at = text[scheme.upperBound..<end].lastIndex(of: "@") else { return }
        let login = text[scheme.upperBound..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        address = String(text[..<scheme.upperBound] + text[text.index(after: at)...])
        user = login[0].removingPercentEncoding ?? login[0]
        password = login.count > 1 ? login[1].removingPercentEncoding ?? login[1] : ""
    }

    /// Whether a login belongs into this address.
    public var takesLogin: Bool { address.hasPrefix("rest:") }

    /// In one piece, as restic takes it.
    public var text: String {
        guard takesLogin, !(user.isEmpty && password.isEmpty), let scheme = address.range(of: "://") else { return address }
        func safe(_ part: String) -> String {
            part.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? part
        }
        let login = safe(user) + (password.isEmpty ? "" : ":" + safe(password)) + "@"
        return String(address[..<scheme.upperBound] + login + address[scheme.upperBound...])
    }

    /// Takes a login out of an address that was typed or pasted with one.
    public mutating func split() {
        let parts = RepositoryAddress(address.trimmingCharacters(in: .whitespacesAndNewlines))
        address = parts.address
        if !parts.user.isEmpty || !parts.password.isEmpty { (user, password) = (parts.user, parts.password) }
    }
}

/// What the settings window has in its fields for the repository, until it is saved as one.
public struct RepositoryDraft: Equatable {
    /// nil: the keychain didn't give it. Its field is empty then, and leaves the saved one alone as long as it is.
    let savedAddress: RepositoryAddress?
    let savedPassword: String?
    public let savedHost: String

    public var address: RepositoryAddress
    public var password: String
    public var host: String

    public init(address: String?, password: String?, host: String) {
        savedAddress = address.map(RepositoryAddress.init)
        savedPassword = password
        savedHost = host
        self.address = savedAddress ?? RepositoryAddress("")
        self.password = password ?? ""
        self.host = host
    }

    private var typedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var addressChanged: Bool { address != savedAddress ?? RepositoryAddress("") }
    private var passwordChanged: Bool { password != savedPassword ?? "" }
    public var hostChanged: Bool { typedHost != savedHost }
    public var isChanged: Bool { addressChanged || passwordChanged || hostChanged }
    /// Whether the saved one could be read, and so stands in its field. Otherwise an empty field stands for it.
    public var knowsAddress: Bool { savedAddress != nil }
    public var knowsPassword: Bool { savedPassword != nil }
    /// A field that had something can't be emptied. A login can.
    public var isComplete: Bool { !typedHost.isEmpty && (!knowsAddress || !address.address.isEmpty) && (!knowsPassword || !password.isEmpty) }

    /// What the helper is handed: only what differs.
    public func new(anyway: Bool) -> Changing.NewRepository {
        Changing.NewRepository(address: addressChanged && !address.address.isEmpty ? address.text : nil, password: passwordChanged && !password.isEmpty ? password : nil,
                               host: hostChanged ? typedHost : nil, anyway: anyway)
    }
}
