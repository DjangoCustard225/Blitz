/// Everything needed to sign.
struct SigningKeys: Codable {
    let key_id: String
    let issuer_id: String
    let p8: String
    let p12: String
    let p12_password: String
    let cert: String
    let team: String
    let udid: String

    static let stored = KeychainItem<SigningKeys>(account: "signing-keys")
}

/// The signing certificate and its private key. Kept when the other keys are removed: Apple
/// won't issue another certificate to an API key while one is current, so losing the private
/// key would block setting up again until the certificate is revoked.
struct SigningIdentity: Codable {
    let p12: String
    let p12_password: String
    let cert: String
    let team: String

    static let stored = KeychainItem<SigningIdentity>(account: "signing-identity")
}
