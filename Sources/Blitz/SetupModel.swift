import CZsign
import SwiftUI

/// What signing setup collects, and the steps that use it. Shared by the first-launch setup
/// and Settings, so both behave the same.
@MainActor @Observable
final class SetupModel {
    var issuer = UserDefaults.standard.string(forKey: "setup.issuer") ?? "" {
        didSet { UserDefaults.standard.set(issuer, forKey: "setup.issuer"); verified = false }
    }
    var keyID = UserDefaults.standard.string(forKey: "setup.keyID") ?? "" {
        didSet { UserDefaults.standard.set(keyID, forKey: "setup.keyID"); verified = false }
    }
    var udid = UserDefaults.standard.string(forKey: "setup.udid") ?? "" {
        didSet { UserDefaults.standard.set(udid, forKey: "setup.udid") }
    }
    /// The .p8 contents. Kept in memory only until setup saves it to the Keychain.
    var p8 = "" { didSet { verified = false } }
    var p8Name = ""
    private(set) var devices: [(name: String, udid: String)] = []
    /// Apple accepted the key.
    private(set) var verified = false
    private(set) var busy = false
    var error: String?

    var hasAPIKey: Bool { !issuer.trimmed.isEmpty && !keyID.trimmed.isEmpty && !p8.isEmpty }
    var hasUDID: Bool { udid.trimmed.count >= 24 }

    func readKey(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            error = "Couldn't read that file."
            return
        }
        guard text.contains("BEGIN PRIVATE KEY") else {
            error = "That isn't a .p8 private key."
            return
        }
        p8 = text
        p8Name = url.lastPathComponent
        error = nil
        // Apple names the download AuthKey_<Key ID>.p8.
        let stem = url.deletingPathExtension().lastPathComponent
        if stem.hasPrefix("AuthKey_") { keyID = String(stem.dropFirst(8)) }
    }

    private var partial: SigningKeys {
        SigningKeys(key_id: keyID.trimmed, issuer_id: issuer.trimmed, p8: p8,
                    p12: "", p12_password: "", cert: "", team: "", udid: udid.trimmed)
    }

    @discardableResult
    private func run(_ work: () async throws -> Void) async -> Bool {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await work()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    /// Checks the key with Apple, and learns the account's devices on the way.
    @discardableResult
    func verify() async -> Bool {
        await run {
            do {
                devices = try await AppleAPI(keys: partial).devices()
            } catch {
                throw APIError(errorDescription: Self.explain(error))
            }
            verified = true
            // One iPhone on the account is almost certainly this one.
            if udid.isEmpty, devices.count == 1 { udid = devices[0].udid }
        }
    }

    private static func explain(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.hasPrefix("Apple 401") { return "Apple didn't accept the key. Check the Issuer ID and Key ID match the .p8 file." }
        if text.hasPrefix("Apple 403") { return "That key can't manage certificates. Make a Team Key with the Admin role." }
        if text.contains("PEM") || text.contains("CryptoKit") { return "The .p8 file couldn't be read as a key." }
        return text
    }

    /// Makes or reuses this phone's certificate and saves everything to the Keychain.
    func finish() async -> SigningKeys? {
        var ready: SigningKeys?
        await run {
            // Reuse this phone's certificate if the account still has it.
            var identity = SigningIdentity.stored.load()
            if let saved = identity, try await !AppleAPI(keys: partial).hasCertificate(saved.cert) {
                identity = nil
            }
            if identity == nil {
                let made = try await newIdentity()
                try SigningIdentity.stored.save(made)
                identity = made
            }
            guard let identity else { return }
            let keys = SigningKeys(
                key_id: keyID.trimmed, issuer_id: issuer.trimmed, p8: p8,
                p12: identity.p12, p12_password: identity.p12_password,
                cert: identity.cert, team: identity.team, udid: udid.trimmed)
            try SigningKeys.stored.save(keys)
            ready = keys
        }
        return ready
    }

    private func newIdentity() async throws -> SigningIdentity {
        var keyPEM: UnsafeMutablePointer<CChar>?, csrPEM: UnsafeMutablePointer<CChar>?
        let made = czsign_make_csr(&keyPEM, &csrPEM)
        defer { free(keyPEM); free(csrPEM) }
        guard made == 0, let keyPEM, let csrPEM else {
            throw APIError(errorDescription: "Could not make a signing key.")
        }
        let certificate: Data
        do {
            certificate = try await AppleAPI(keys: partial).makeCertificate(csr: String(cString: csrPEM))
        } catch let failure as APIError where failure.errorDescription?.hasPrefix("Apple 409") == true {
            throw APIError(errorDescription: "Apple already has a development certificate made with an API key, and its private key isn't on this iPhone. Revoke it under Certificates below, then try again. Apps signed with it may stop opening.")
        }

        let password = UUID().uuidString
        var p12: UnsafeMutablePointer<UInt8>?
        var size = 0
        var team = [CChar](repeating: 0, count: 64)
        let packed = certificate.withUnsafeBytes { bytes in
            czsign_make_p12(keyPEM, bytes.bindMemory(to: UInt8.self).baseAddress, certificate.count,
                            password, &p12, &size, &team, Int32(team.count))
        }
        defer { free(p12) }
        guard packed == 0, let p12 else {
            throw APIError(errorDescription: "Apple's certificate didn't match the new key.")
        }
        return SigningIdentity(
            p12: Data(bytes: p12, count: size).base64EncodedString(), p12_password: password,
            cert: certificate.base64EncodedString(),
            team: String(decoding: team.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
