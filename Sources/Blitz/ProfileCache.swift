import Foundation

/// Profiles last about a year, so reusing one skips every call to Apple.
enum ProfileCache {
    private static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "profiles")
    }

    static func load(_ bundleID: String, keys: SigningKeys) -> Data? {
        guard let data = try? Data(contentsOf: folder.appending(path: bundleID)),
              let plist = PropertyList.embedded(in: data),
              let expires = plist["ExpirationDate"] as? Date,
              expires.timeIntervalSinceNow > 30 * 86400,
              let certificates = plist["DeveloperCertificates"] as? [Data],
              let mine = Data(base64Encoded: keys.cert), certificates.contains(mine),
              let devices = plist["ProvisionedDevices"] as? [String],
              devices.contains(where: { $0.caseInsensitiveCompare(keys.udid) == .orderedSame })
        else { return nil }
        return data
    }

    static func save(_ data: Data, for bundleID: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: bundleID))
    }

    static func remove(_ bundleID: String) {
        try? FileManager.default.removeItem(at: folder.appending(path: bundleID))
    }

    static func clear() {
        try? FileManager.default.removeItem(at: folder)
    }
}
