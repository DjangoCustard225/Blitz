import Foundation
import Security

/// Everything needed to sign without the server. Kept in the Keychain, this device only.
struct SigningKeys: Codable {
    let key_id: String
    let issuer_id: String
    let p8: String
    let p12: String
    let p12_password: String
    let cert: String
    let team: String
    let udid: String

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "blitz",
        kSecAttrAccount as String: "signing-keys",
    ]

    static func load() -> SigningKeys? {
        var q = query
        q[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SigningKeys.self, from: data)
    }

    func save() throws {
        SecItemDelete(Self.query as CFDictionary)
        var q = Self.query
        q[kSecValueData as String] = try JSONEncoder().encode(self)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw APIError(errorDescription: "Keychain error \(status)") }
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// The signing certificate and its private key. Kept when the other keys are removed: Apple
/// won't issue another certificate to an API key while one is current, so losing the private
/// key would block setting up again until the certificate is revoked.
struct SigningIdentity: Codable {
    let p12: String
    let p12_password: String
    let cert: String
    let team: String

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "blitz",
        kSecAttrAccount as String: "signing-identity",
    ]

    static func load() -> SigningIdentity? {
        var q = query
        q[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SigningIdentity.self, from: data)
    }

    func save() throws {
        SecItemDelete(Self.query as CFDictionary)
        var q = Self.query
        q[kSecValueData as String] = try JSONEncoder().encode(self)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw APIError(errorDescription: "Keychain error \(status)") }
    }
}
