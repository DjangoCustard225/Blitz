import CZsign
import Foundation
import Security

/// The certificate the local install server uses. Each phone makes its own the first time it
/// is needed; the authority's private key is never stored, so trusting it trusts one server.
struct LocalCertificate: Codable {
    let p12: Data
    let ca: Data
    let expires: Date

    /// The name the user sees in Settings, such as "Blitz Install CA 3F9A12".
    var name: String {
        SecCertificateCreateWithData(nil, ca as CFData)
            .flatMap { SecCertificateCopySubjectSummary($0) as String? } ?? "Blitz Install CA"
    }

    static let password = "local"  // Only the Keychain protects the file; SecPKCS12Import needs one.

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "blitz",
        kSecAttrAccount as String: "install-certificate",
    ]

    /// The saved certificate, or a new one if there is none or it is about to expire.
    static func current(host: String) throws -> LocalCertificate {
        var q = query
        q[kSecReturnData as String] = true
        var result: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let saved = try? JSONDecoder().decode(LocalCertificate.self, from: data),
           saved.expires > .now {
            return saved
        }

        var p12: UnsafeMutablePointer<UInt8>?, ca: UnsafeMutablePointer<UInt8>?
        var p12Size = 0, caSize = 0
        let status = czsign_make_install_identity(host, password, &p12, &p12Size, &ca, &caSize)
        defer { free(p12); free(ca) }
        guard status == 0, let p12, let ca else {
            throw APIError(errorDescription: "Could not make the install certificate.")
        }
        // The server certificate lasts 820 days; renew a little before that.
        let made = LocalCertificate(p12: Data(bytes: p12, count: p12Size), ca: Data(bytes: ca, count: caSize),
                                    expires: .now.addingTimeInterval(810 * 86400))
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(made)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw APIError(errorDescription: "Keychain error \(added)") }
        return made
    }
}
