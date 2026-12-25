import CryptoKit
import Foundation

/// The App Store Connect steps signing needs.
struct AppleAPI {
    let keys: SigningKeys
    private let base = "https://api.appstoreconnect.apple.com/v1"

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func token() throws -> String {
        let now = Int(Date().timeIntervalSince1970)
        let header: [String: Any] = ["alg": "ES256", "kid": keys.key_id, "typ": "JWT"]
        let claims: [String: Any] = ["iss": keys.issuer_id, "iat": now, "exp": now + 600,
                                     "aud": "appstoreconnect-v1"]
        let message = try base64URL(JSONSerialization.data(withJSONObject: header)) + "."
            + base64URL(JSONSerialization.data(withJSONObject: claims))
        let key = try P256.Signing.PrivateKey(pemRepresentation: keys.p8)
        let signature = try key.signature(for: Data(message.utf8))
        return message + "." + base64URL(signature.rawRepresentation)
    }

    @discardableResult
    private func call(_ method: String, _ url: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let target = URL(string: url.hasPrefix("https://") ? url : base + url) else {
            throw APIError(errorDescription: "Bad URL \(url)")
        }
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.setValue("Bearer \(try token())", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            let detail = (json["errors"] as? [[String: Any]])?.first?["detail"] as? String
            throw APIError(errorDescription: "Apple \(code): \(detail ?? "request failed")")
        }
        return json
    }

    private func list(_ path: String) async throws -> [[String: Any]] {
        var items: [[String: Any]] = []
        var next: String? = path + (path.contains("?") ? "&" : "?") + "limit=200"
        while let url = next {
            let page = try await call("GET", url)
            items += page["data"] as? [[String: Any]] ?? []
            next = (page["links"] as? [String: Any])?["next"] as? String
        }
        return items
    }

    private func create(_ type: String, _ attributes: [String: Any],
                        _ relationships: [String: Any]? = nil) async throws -> [String: Any] {
        var data: [String: Any] = ["type": type, "attributes": attributes]
        if let relationships { data["relationships"] = relationships }
        let result = try await call("POST", "/\(type)", body: ["data": data])
        return result["data"] as? [String: Any] ?? [:]
    }

    private func attribute(_ item: [String: Any], _ name: String) -> String {
        (item["attributes"] as? [String: Any])?[name] as? String ?? ""
    }

    private func id(_ item: [String: Any]) -> String {
        item["id"] as? String ?? ""
    }

    /// The iPhones and iPads registered on the account.
    func devices() async throws -> [(name: String, udid: String)] {
        try await list("/devices?filter%5Bplatform%5D=IOS").map {
            (attribute($0, "name"), attribute($0, "udid"))
        }
    }

    /// Whether a certificate (base64 DER) is still current on the account.
    func hasCertificate(_ certificate: String) async throws -> Bool {
        let wanted = Data(base64Encoded: certificate)
        return try await list("/certificates").contains {
            Data(base64Encoded: attribute($0, "certificateContent")) == wanted
        }
    }

    /// A new development certificate (DER) for a certificate request.
    func makeCertificate(csr: String) async throws -> Data {
        let made = try await create("certificates", ["certificateType": "DEVELOPMENT", "csrContent": csr])
        guard let der = Data(base64Encoded: attribute(made, "certificateContent")) else {
            throw APIError(errorDescription: "Apple returned no certificate.")
        }
        return der
    }

    /// Whether Increased Memory Limit is on for an app, and the page to turn it on. Apple shows
    /// it to an API key but refuses to let one change it.
    func memoryLimit(bundleID: String) async throws -> (raised: Bool, page: URL) {
        guard let appID = try await appID(bundleID) else {
            throw APIError(errorDescription: "This app has no App ID on your account. Sign it again first.")
        }
        // Not list(): Apple refuses a page size here.
        let on = try await call("GET", "/bundleIds/\(id(appID))/bundleIdCapabilities")["data"] as? [[String: Any]] ?? []
        let raised = on.contains { attribute($0, "capabilityType") == "INCREASED_MEMORY_LIMIT" }
        return (raised, Links.appID(id(appID)))
    }

    private func appID(_ bundleID: String) async throws -> [String: Any]? {
        let encoded = bundleID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? bundleID
        return try await list("/bundleIds?filter%5Bidentifier%5D=\(encoded)&fields%5BbundleIds%5D=identifier")
            .first { attribute($0, "identifier") == bundleID }
    }

    /// Ensure the device, App ID and certificate exist, then return a fresh profile.
    func makeProfile(bundleID: String, capabilities: Task<[String], Never>) async throws -> Data {
        do {
            return try await profile(bundleID: bundleID, capabilities: capabilities)
        } catch {
            // A remembered certificate or device ID may be stale: look them up again once.
            Self.forgetIDs()
            return try await profile(bundleID: bundleID, capabilities: capabilities)
        }
    }

    // Certificate and device IDs never change, so they are looked up once and remembered.
    private static let idStore = UserDefaults.standard
    private static func forgetIDs() {
        for key in idStore.dictionaryRepresentation().keys where key.hasPrefix("asc.id.") {
            idStore.removeObject(forKey: key)
        }
    }

    private func certificateID() async throws -> String {
        let key = "asc.id.cert." + String(keys.cert.suffix(40))
        if let saved = Self.idStore.string(forKey: key) { return saved }
        let mine = Data(base64Encoded: keys.cert)
        guard let cert = try await list("/certificates?filter%5BcertificateType%5D=DEVELOPMENT").first(where: {
            Data(base64Encoded: attribute($0, "certificateContent")) == mine
        }) else { throw APIError(errorDescription: "Your certificate is no longer on the Apple account.") }
        Self.idStore.set(id(cert), forKey: key)
        return id(cert)
    }

    private func deviceID() async throws -> String {
        let key = "asc.id.device." + keys.udid.lowercased()
        if let saved = Self.idStore.string(forKey: key) { return saved }
        let udid = keys.udid.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? keys.udid
        var device = try await list("/devices?filter%5Budid%5D=\(udid)&fields%5Bdevices%5D=udid").first {
            attribute($0, "udid").lowercased() == keys.udid.lowercased()
        }
        if device == nil {
            device = try await create("devices", ["name": "iPhone", "platform": "IOS", "udid": keys.udid])
        }
        Self.idStore.set(id(device!), forKey: key)
        return id(device!)
    }

    /// Ensure the device, App ID and certificate exist, then return a fresh profile. Every call
    /// to Apple takes about a second, so the independent ones run side by side.
    private func profile(bundleID: String, capabilities: Task<[String], Never>) async throws -> Data {
        let name = "blitz-profile \(bundleID)"
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
        async let certID = certificateID()
        async let deviceID = deviceID()
        async let known = appID(bundleID)
        // Only the profiles with our name, not every profile on the account (which can be MBs).
        async let oldProfiles = list("/profiles?filter%5Bname%5D=\(encodedName)&fields%5Bprofiles%5D=name")

        var appID = try await known
        if appID == nil {
            let label = "blitz " + bundleID.map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
            appID = try await create("bundleIds", ["identifier": bundleID, "name": label, "platform": "IOS"])
        }
        let appIDValue = id(appID!)

        // Capabilities and removing the old profile don't depend on each other.
        var chores: [Task<Void, Never>] = await capabilities.value.map { capability in
            Task {
                // Fails harmlessly when it is already on.
                _ = try? await create("bundleIdCapabilities", ["capabilityType": capability],
                                      ["bundleId": ["data": ["type": "bundleIds", "id": appIDValue]]])
            }
        }
        for old in try await oldProfiles where attribute(old, "name") == name {
            let oldID = id(old)
            chores.append(Task { _ = try? await call("DELETE", "/profiles/\(oldID)") })
        }
        for chore in chores { await chore.value }

        let (cert, device) = try await (certID, deviceID)
        let profile = try await create(
            "profiles",
            ["name": name, "profileType": "IOS_APP_DEVELOPMENT"],
            [
                "bundleId": ["data": ["type": "bundleIds", "id": appIDValue]],
                "certificates": ["data": [["type": "certificates", "id": cert]]],
                "devices": ["data": [["type": "devices", "id": device]]],
            ])
        guard let content = Data(base64Encoded: attribute(profile, "profileContent")) else {
            throw APIError(errorDescription: "Apple returned no profile.")
        }
        return content
    }
}
