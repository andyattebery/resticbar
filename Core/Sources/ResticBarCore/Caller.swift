import CryptoKit
import Foundation
import Security

/// Who started this program. macOS gives the keychain's items to the helper alone, and the helper hands them on to one program:
/// the app it is inside of, signed with the same certificate.
public enum Caller {
    public static func isTheApp() -> Bool { isSigned(as: Locations.bundleIdentifier, process: getppid()) }

    /// Whether that process has this identifier and the certificate that signed this very program. Without a certificate, as in a
    /// build that is only signed ad hoc, nobody has.
    static func isSigned(as identifier: String, process: pid_t) -> Bool {
        guard let certificate = ownCertificate() else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text(identifier: identifier, certificate: certificate) as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: process] as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    static func text(identifier: String, certificate: Data) -> String {
        "identifier \"\(identifier)\" and certificate leaf = H\"\(certificate.map { String(format: "%02x", $0) }.joined())\""
    }

    /// The SHA-1 of the certificate that signed this program, which is how a requirement names one.
    private static func ownCertificate() -> Data? {
        var own: SecCode?, still: SecStaticCode?, information: CFDictionary?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own, SecCodeCopyStaticCode(own, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let certificates = (information as? [CFString: Any])?[kSecCodeInfoCertificates] as? [SecCertificate], let first = certificates.first else { return nil }
        return Data(Insecure.SHA1.hash(data: SecCertificateCopyData(first) as Data))
    }
}
