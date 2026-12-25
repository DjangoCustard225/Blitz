import CZsign
import Foundation

enum SigningStep: Int, CaseIterable {
    case unpack, profile, sign

    var title: String {
        switch self {
        case .unpack: "Unpack"
        case .profile: "Get profile"
        case .sign: "Sign"
        }
    }
}

/// What is asked about an app that contains extensions.
struct ExtensionQuestion: Sendable {
    let title: String
    /// The extensions' names, such as "ShareExtension".
    let names: [String]
}

enum Signer {
    private static let capabilityKeys = [
        "aps-environment": "PUSH_NOTIFICATIONS",
        "com.apple.security.application-groups": "APP_GROUPS",
        "com.apple.developer.icloud-services": "ICLOUD",
        "com.apple.developer.healthkit": "HEALTHKIT",
        "com.apple.developer.associated-domains": "ASSOCIATED_DOMAINS",
    ]

    private static var workFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "signing")
    }

    private static var trashFolder: URL {
        FileManager.default.temporaryDirectory.appending(path: "signing-trash")
    }

    /// Thousands of files take a while to delete: move them aside now, delete them later.
    static func discard(_ folder: URL) {
        let files = FileManager.default
        let trash = trashFolder.appending(path: UUID().uuidString)
        try? files.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        if (try? files.moveItem(at: folder, to: trash)) != nil {
            Task.detached(priority: .background) { try? FileManager.default.removeItem(at: trash) }
        }
    }

    private static func contains(_ data: Data, _ text: String) -> Bool {
        let needle = Array(text.utf8)
        // memmem is far faster than Data.range(of:) on large executables.
        return data.withUnsafeBytes { memmem($0.baseAddress, $0.count, needle, needle.count) != nil }
    }

    /// The app extensions in an IPA ("PlugIns/Name.appex"), read without unpacking it.
    private static func extensions(in ipa: URL) -> [String] {
        var buffer: UnsafeMutablePointer<CChar>?
        let count = czsign_list_extensions(ipa.path, &buffer)
        defer { free(buffer) }
        guard count > 0, let buffer else { return [] }
        return String(cString: buffer).split(separator: "\n").map(String.init)
    }

    /// A profile for one bundle: reused while it still suits, otherwise made through Apple.
    private static func bundleProfile(for bundleID: String, binary: @escaping @Sendable () async -> Data,
                                      keys: SigningKeys) async throws -> Data {
        if let cached = ProfileCache.load(bundleID, keys: keys) { return cached }
        // Worked out while the first calls to Apple are under way, which don't need it.
        let capabilities = Task.detached(priority: .userInitiated) {
            let code = await binary()
            return capabilityKeys.filter { contains(code, "<key>\($0.key)</key>") }.map(\.value)
        }
        let fresh = try await AppleAPI(keys: keys).makeProfile(bundleID: bundleID, capabilities: capabilities)
        ProfileCache.save(fresh, for: bundleID)
        return fresh
    }

    /// The app's largest loose icon file, read straight from the IPA.
    private static func icon(in ipa: URL, info: [String: Any]) -> Data? {
        let icons = (info["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = (icons?["CFBundleIconFiles"] as? [String] ?? []) + (info["CFBundleIconFiles"] as? [String] ?? [])
            + [icons?["CFBundleIconName"] as? String].compactMap { $0 }
        // Later names are usually the larger sizes; try @3x first.
        for name in names.reversed() {
            for suffix in ["@3x.png", "@2x.png", ".png", "60x60@3x.png", "60x60@2x.png"] {
                if let data = readFromIPA(ipa, name + suffix), data.count > 1000 { return data }
            }
        }
        return nil
    }

    /// Reads one file from the app inside the IPA without unpacking it.
    private static func readFromIPA(_ ipa: URL, _ name: String) -> Data? {
        var buffer: UnsafeMutableRawPointer?
        let length = czsign_read_app_file(ipa.path, name, &buffer)
        guard length >= 0, let buffer else { return nil }
        return Data(bytesNoCopy: buffer, count: length, deallocator: .free)
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// The app's folder among the unpacked files.
    private static func appFolder(in unpacked: URL) -> URL? {
        (try? FileManager.default.contentsOfDirectory(at: unpacked.appending(path: "Payload"),
                                                      includingPropertiesForKeys: nil))?
            .first { $0.pathExtension == "app" }
    }

    /// Where the last unpack's time went.
    private static func unpackDetails() -> [(step: String, seconds: Double)] {
        var folders = 0.0, files = 0.0, read = 0.0, inflate = 0.0, wait = 0.0
        czsign_unpack_phases(&folders, &files)
        let apple = czsign_biggest_file_timing(&read, &inflate, &wait) == 1
        return [("folders", folders), ("files", files), ("biggest file: read", read),
                (apple ? "inflate" : "inflate (zlib)", inflate), ("check, hash, write", wait)]
    }

    /// Kept extensions each need a profile of their own, under the ID zsign will give them
    /// (the app's new ID in place of its old one, as in com.app.TEAM.Widget).
    private static func requestProfiles(for paths: [String], in app: URL, renaming original: String,
                                          to bundleID: String, keys: SigningKeys) throws -> [Task<Data, Error>] {
        // Check every name before asking Apple for anything.
        let found: [(id: String, binary: URL)] = try paths.compactMap { path in
            let folder = app.appending(path: path)
            guard let data = try? Data(contentsOf: folder.appending(path: "Info.plist")),
                  let info = PropertyList.dictionary(data),
                  let id = info["CFBundleIdentifier"] as? String
            else { return nil }
            let newID = id.replacingOccurrences(of: original, with: bundleID)
            guard newID.hasPrefix(bundleID + ".") else {
                throw APIError(errorDescription: "The extension \(id) isn't named after the app, so it can't be kept. Turn off Always Keep Extensions in Settings if it's on, then choose Remove when Blitz asks.")
            }
            return (newID, folder.appending(path: info["CFBundleExecutable"] as? String ?? ""))
        }
        return found.map { item in
            Task.detached(priority: .userInitiated) {
                try await bundleProfile(for: item.id, binary: { (try? Data(contentsOf: item.binary)) ?? Data() }, keys: keys)
            }
        }
    }

    /// Signs an IPA. If it has extensions, `keepExtensions` is asked whether to keep them, while
    /// the rest is already being unpacked; an answer of nil cancels, and so returns nil.
    static func sign(_ ipa: URL, keys: SigningKeys, keepExtensions: @escaping (ExtensionQuestion) async -> Bool?,
                     progress: @escaping @MainActor (SigningStep) -> Void) async throws -> SignedApp? {
        let files = FileManager.default
        let clock = ContinuousClock()
        let began = clock.now
        var timings: [(step: String, seconds: Double)] = []
        var mark = clock.now
        func lap(_ step: String) {
            let now = clock.now
            timings.append((step, seconds(now - mark)))
            mark = now
        }
        // Each sign gets its own folder; earlier ones go unless a signed app still uses them.
        for old in (try? files.contentsOfDirectory(at: workFolder, includingPropertiesForKeys: nil)) ?? []
        where !SignedPackage.inUse(old) {
            discard(old)
        }
        lap("Clear last sign")
        let folder = workFolder.appending(path: UUID().uuidString)
        let unpacked = folder.appending(path: "unpacked")
        try files.createDirectory(at: unpacked, withIntermediateDirectories: true)
        var kept = false
        defer { if !kept { discard(folder) } }

        await progress(.unpack)
        // Unpack on all cores while the profile is worked out alongside. Extensions wait for the
        // answer about them: most are removed, so unpacking them would be wasted.
        let main = Task.detached(priority: .userInitiated) {
            czsign_extract(ipa.path, unpacked.path, Int32(CZSIGN_WITHOUT_EXTENSIONS))
        }

        guard let plist = readFromIPA(ipa, "Info.plist"),
              let info = PropertyList.dictionary(plist),
              let original = info["CFBundleIdentifier"] as? String,
              let executable = info["CFBundleExecutable"] as? String
        else {
            _ = await main.value
            throw APIError(errorDescription: "That IPA has no readable app inside.")
        }

        let bundleID = original.hasSuffix(".\(keys.team)") ? original : "\(original).\(keys.team)"
        if bundleID == Bundle.main.bundleIdentifier {
            _ = await main.value
            throw APIError(errorDescription: "Blitz can't install over itself. Update it with the tool you installed it with.")
        }

        let title = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundleID
        let extensionPaths = extensions(in: ipa)
        var keep = false
        var waited = Duration.zero
        if !extensionPaths.isEmpty {
            let asked = clock.now
            let names = extensionPaths.map {
                URL(filePath: $0).deletingPathExtension().lastPathComponent
            }
            guard let answer = await keepExtensions(.init(title: title, names: names)) else {
                _ = await main.value
                return nil
            }
            keep = answer
            waited = clock.now - asked
            mark += waited
        }
        let extraction = Task.detached(priority: .userInitiated) { [keep] in
            let status = await main.value
            guard status == 0, keep else { return status }
            return czsign_extract(ipa.path, unpacked.path, Int32(CZSIGN_ONLY_EXTENSIONS))
        }

        // Not before the answer: this can add an App ID to the account.
        let profileTask = Task.detached(priority: .userInitiated) { () async throws -> Data in
            try await bundleProfile(for: bundleID, binary: {
                guard await main.value == 0, let app = appFolder(in: unpacked) else { return Data() }
                return (try? Data(contentsOf: app.appending(path: executable), options: .mappedIfSafe)) ?? Data()
            }, keys: keys)
        }

        let extracted = await extraction.value
        lap("Unpack")
        timings += unpackDetails()
        guard extracted == 0 else {
            profileTask.cancel()
            throw APIError(errorDescription: "Could not unpack that IPA.")
        }
        await progress(.profile)
        var extensionTasks: [Task<Data, Error>] = []
        if keep, let app = appFolder(in: unpacked) {
            do {
                extensionTasks = try requestProfiles(for: extensionPaths, in: app, renaming: original,
                                                     to: bundleID, keys: keys)
            } catch {
                profileTask.cancel()
                throw error
            }
        }
        let profile = try await profileTask.value
        var extensionProfiles: [Data] = []
        for task in extensionTasks { extensionProfiles.append(try await task.value) }
        lap("Profile")

        await progress(.sign)
        let profileFile = folder.appending(path: "app.mobileprovision")
        let p12File = folder.appending(path: "cert.p12")
        let output = folder.appending(path: "signed.ipa")
        try profile.write(to: profileFile)
        var profilePaths = [profileFile.path]
        for (index, data) in extensionProfiles.enumerated() {
            let file = folder.appending(path: "extension-\(index).mobileprovision")
            try data.write(to: file)
            profilePaths.append(file.path)
        }
        guard let p12 = Data(base64Encoded: keys.p12) else {
            throw APIError(errorDescription: "Stored certificate is damaged. Import the keys again.")
        }
        try p12.write(to: p12File, options: .completeFileProtection)
        defer { try? files.removeItem(at: p12File) }
        let password = keys.p12_password
        lap("Write keys")
        // The plan pointer crosses threads as a bit pattern.
        let (result, planBits, signing, packing) = await Task.detached(priority: .userInitiated) { [keep] in
            var signing = 0.0, packing = 0.0
            var plan: UnsafeMutableRawPointer?
            let result = withCStrings(profilePaths) { profiles in
                czsign_sign(ipa.path, unpacked.path, p12File.path, password, profiles, Int32(profilePaths.count),
                            keep ? 1 : 0, bundleID, output.path, &plan, &signing, &packing)
            }
            return (result, UInt(bitPattern: plan), signing, packing)
        }.value
        guard result == 0 else { throw APIError(errorDescription: "Signing failed (code \(result)).") }
        let package: SignedPackage
        if let plan = UnsafeMutableRawPointer(bitPattern: planBits) {
            package = SignedPackage(plan: plan, folder: folder)
            timings += [("Sign", signing), ("Plan IPA", packing)]
        } else {
            package = try SignedPackage(file: output, folder: folder)
            timings += [("Sign", signing), ("Pack", packing)]
        }
        kept = true
        let entitlements = PropertyList.embedded(in: profile)?["Entitlements"] as? [String: Any]

        return SignedApp(
            package: package,
            bundleID: bundleID,
            version: info["CFBundleShortVersionString"] as? String ?? "1.0",
            title: title,
            moreMemory: entitlements?["com.apple.developer.kernel.increased-memory-limit"] as? Bool ?? false,
            icon: icon(in: ipa, info: info),
            timings: timings,
            seconds: seconds(clock.now - began - waited))
    }
}

/// Calls `body` with the strings as a C array of C strings.
private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
    let copies = strings.map { strdup($0) }
    defer { copies.forEach { free($0) } }
    let pointers = copies.map { UnsafePointer($0) }
    return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}
