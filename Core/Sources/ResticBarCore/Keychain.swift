import Foundation
import Security

/// The login keychain, the one kept in a file. The newer kind refuses an app that isn't signed with a certificate of
/// Apple's. macOS lets only the exact build that saved an item read it, so this is for the helper alone, and an installer
/// has each new build save the secrets again.
///
/// No test reaches it. It holds no decision beyond which of macOS's numbers means what.
public struct Keychain: SecretStore {
    /// How long one call may take.
    public static let patience: TimeInterval = 20

    /// macOS asks nobody from here on, in this whole process: a backup at night would wait for the answer. Apple calls the
    /// functions for this kind of keychain deprecated. There is no other way for an app without a certificate of Apple's.
    public init() {
        SecKeychainSetUserInteractionAllowed(false)
    }

    public var isLocked: Bool {
        // No answer counts as locked: whoever asks is about to change something.
        limited { Keychain.saysLocked() } ?? true
    }

    public func read(_ secret: Secret) -> Result<String, SecretRefusal> {
        limited { () -> Result<String, SecretRefusal> in
            var query = Keychain.item(secret)
            query[kSecReturnData as String] = true
            var found: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &found)
            guard status == errSecSuccess else { return .failure(Keychain.refusal(status)) }
            guard let data = found as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return .failure(.missing) }
            return .success(text)
        } ?? .failure(.noAnswer)
    }

    public func save(_ value: String, as secret: Secret) -> SecretRefusal? {
        let refusal: SecretRefusal?? = limited {
            // An item of an older build can't be changed, only deleted.
            let deleted = SecItemDelete(Keychain.item(secret) as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return Keychain.refusal(deleted) }
            var new = Keychain.item(secret)
            new[kSecValueData as String] = Data(value.utf8)
            new[kSecAttrLabel as String] = "ResticBar: \(secret.rawValue)"
            let added = SecItemAdd(new as CFDictionary, nil)
            return added == errSecSuccess ? nil : Keychain.refusal(added)
        }
        return refusal ?? .noAnswer
    }

    public func remove(_ secret: Secret) -> Result<Bool, SecretRefusal> { remove(named: secret.rawValue) }

    public func remove(named name: String) -> Result<Bool, SecretRefusal> {
        limited { () -> Result<Bool, SecretRefusal> in
            switch SecItemDelete(Keychain.item(named: name) as CFDictionary) {
            case errSecSuccess: return .success(true)
            case errSecItemNotFound: return .success(false)
            case let status: return .failure(Keychain.refusal(status))
            }
        } ?? .failure(.noAnswer)
    }

    public func written(_ secret: Secret) -> Date? {
        let date: Date?? = limited {
            var query = Keychain.item(secret)
            query[kSecReturnAttributes as String] = true
            var found: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
            return (found as? [String: Any])?[kSecAttrModificationDate as String] as? Date
        }
        return date ?? nil
    }

    private static func item(_ secret: Secret) -> [String: Any] { item(named: secret.rawValue) }

    private static func item(named name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Locations.bundleIdentifier,
         kSecAttrAccount as String: name, kSecUseDataProtectionKeychain as String: false]
    }

    /// macOS gives the same number for a locked keychain and for another build's item.
    private static func refusal(_ status: OSStatus) -> SecretRefusal {
        status == errSecItemNotFound ? .missing : saysLocked() ? .locked : .refused(status)
    }

    private static func saysLocked() -> Bool {
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(nil, &status) == errSecSuccess && status & SecKeychainStatus(kSecUnlockStateStatus) == 0
    }

    /// Runs a call on a thread of its own and gives up on it after `patience`. nil: no answer. The thread stays behind then,
    /// and ends with the helper.
    private func limited<T>(_ call: @escaping () -> T) -> T? {
        limitedCall(patience: Keychain.patience, call)
    }
}

private final class Box<T> {
    var value: T?
}

/// What came back within that time, or nil.
func limitedCall<T>(patience: TimeInterval, _ call: @escaping () -> T) -> T? {
    let box = Box<T>(), lock = NSLock(), done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        let value = call()
        lock.lock()
        box.value = value
        lock.unlock()
        done.signal()
    }
    guard done.wait(timeout: .now() + patience) == .success else { return nil }
    lock.lock()
    defer { lock.unlock() }
    return box.value
}
