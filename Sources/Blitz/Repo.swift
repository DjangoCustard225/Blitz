import Foundation

/// An AltStore-style source, the JSON format Feather reads too.
struct Repo: Decodable {
    let name: String
    let apps: [RepoApp]

    private enum Key: String, CodingKey { case name, apps }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        name = (try? c.decode(String.self, forKey: .name)) ?? "Untitled Source"
        // One malformed entry shouldn't hide the whole source.
        apps = try c.decode([Lossy<RepoApp>].self, forKey: .apps).compactMap(\.value)
    }
}

private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct RepoApp: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let developer: String?
    let subtitle: String?
    let summary: String?
    let icon: URL?
    let version: String?
    let size: Int?
    let download: URL
    let screenshots: [URL]
    let releaseNotes: String?
    let updated: String?
    let minOS: String?
    let category: String?
    let bundleID: String?
    let tint: String?
    let permissions: [Permission]
    let releases: [Release]

    struct Release: Hashable, Identifiable {
        let version: String
        let date: String?
        let notes: String?
        var id: String { version + (date ?? "") }
    }

    struct Permission: Decodable, Hashable {
        let name: String
        let usageDescription: String
    }

    private enum Key: String, CodingKey {
        case name, bundleIdentifier, developerName, subtitle, localizedDescription
        case iconURL, version, size, downloadURL, versions
        case screenshots, screenshotURLs, versionDescription, versionDate, minOSVersion
        case category, tintColor, appPermissions, permissions
    }

    private struct Version: Decodable {
        let version: String?
        let marketingVersion: String?
        let downloadURL: String?
        let size: Int?
        let localizedDescription: String?
        let date: String?
        let minOSVersion: String?
    }

    /// A screenshot is either a link or an object holding one.
    private struct Shot: Decodable {
        let url: URL?

        private enum Key: String, CodingKey { case imageURL }

        init(from decoder: Decoder) throws {
            let text: String?
            if let plain = try? decoder.singleValueContainer().decode(String.self) {
                text = plain
            } else {
                text = try? decoder.container(keyedBy: Key.self).decode(String.self, forKey: .imageURL)
            }
            url = text.flatMap(URL.init(string:))
        }
    }

    private struct ShotsByDevice: Decodable {
        let iphone: [Shot]?
        let ipad: [Shot]?
    }

    private struct Permissions: Decodable {
        let privacy: [Permission]?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func text(_ key: Key) -> String? {
            guard let value = try? c.decode(String.self, forKey: key), !value.isEmpty else { return nil }
            return value
        }
        name = try c.decode(String.self, forKey: .name)
        // Newer sources list versions, newest first; older ones put the fields on the app.
        let all = (try? c.decode([Version].self, forKey: .versions)) ?? []
        let latest = all.first
        guard let link = latest?.downloadURL ?? text(.downloadURL),
              let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased())
        else {
            throw DecodingError.dataCorruptedError(forKey: .downloadURL, in: c, debugDescription: "no download link")
        }
        download = url
        version = latest?.version ?? text(.version)
        size = latest?.size ?? (try? c.decode(Int.self, forKey: .size))
        developer = text(.developerName)
        subtitle = text(.subtitle)
        summary = text(.localizedDescription)
        icon = text(.iconURL).flatMap(URL.init(string:))
        bundleID = text(.bundleIdentifier)
        id = "\(bundleID ?? name)|\(url.absoluteString)"

        var shots = try? c.decode([Shot].self, forKey: .screenshots)
        if shots == nil, let byDevice = try? c.decode(ShotsByDevice.self, forKey: .screenshots) {
            shots = byDevice.iphone ?? byDevice.ipad
        }
        shots = shots ?? (try? c.decode([Shot].self, forKey: .screenshotURLs))
        screenshots = (shots ?? []).compactMap(\.url)

        releaseNotes = latest?.localizedDescription ?? text(.versionDescription)
        updated = latest?.date ?? text(.versionDate)
        minOS = latest?.minOSVersion ?? text(.minOSVersion)
        category = text(.category)
        tint = text(.tintColor)
        releases = all.compactMap { v in
            (v.marketingVersion ?? v.version).map { Release(version: $0, date: v.date, notes: v.localizedDescription) }
        }
        permissions = (try? c.decode(Permissions.self, forKey: .appPermissions))?.privacy
            ?? (try? c.decode([Permission].self, forKey: .permissions)) ?? []
    }
}
