import CryptoKit
import SwiftUI

/// The user's sources and what they currently offer.
@MainActor @Observable
final class Catalog {
    struct Source: Identifiable {
        let url: String
        var repo: Repo?
        var error: String?
        var id: String { url }
    }

    private(set) var sources: [Source]
    @ObservationIgnored private let key = "sources"

    init() {
        // Show the last copy of each source right away; refresh() updates it.
        sources = (UserDefaults.standard.stringArray(forKey: key) ?? []).map { url in
            let saved = try? Data(contentsOf: Self.cacheFile(url))
            return Source(url: url, repo: saved.flatMap { try? JSONDecoder().decode(Repo.self, from: $0) })
        }
    }

    nonisolated private static func cacheFile(_ address: String) -> URL {
        let name = Data(SHA256.hash(data: Data(address.utf8))).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appending(path: "source-\(name).json")
    }

    private func save() {
        UserDefaults.standard.set(sources.map(\.url), forKey: key)
    }

    /// Runs off the main actor, so downloading and decoding never hold up the interface.
    @concurrent nonisolated private static func fetch(_ address: String) async throws -> Repo {
        guard let url = URL(string: address) else { throw APIError(errorDescription: "That isn't a valid address.") }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw APIError(errorDescription: "The source returned error \(code).") }
        do {
            let repo = try JSONDecoder().decode(Repo.self, from: data)
            try? data.write(to: cacheFile(address))
            return repo
        } catch {
            throw APIError(errorDescription: "That isn't an AltStore or Feather source.")
        }
    }

    func add(_ text: String) async throws {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.contains("://") { address = "https://" + address }
        guard !sources.contains(where: { $0.url == address }) else {
            throw APIError(errorDescription: "You already added that source.")
        }
        let repo = try await Self.fetch(address)
        sources.append(Source(url: address, repo: repo))
        save()
    }

    func remove(_ offsets: IndexSet) {
        sources.remove(atOffsets: offsets)
        save()
    }

    func refresh() async {
        // Plain tasks rather than a task group: a group crashed in the concurrency runtime
        // on iOS 27 once a refresh finished. The downloads still run side by side.
        let tasks = sources.map { source in (source.url, Task { try await Self.fetch(source.url) }) }
        for (url, task) in tasks {
            let result = await task.result
            guard let i = sources.firstIndex(where: { $0.url == url }) else { continue }
            switch result {
            case .success(let repo):
                sources[i].repo = repo
                sources[i].error = nil
            case .failure(let error):
                sources[i].error = error.localizedDescription
            }
        }
    }
}

/// Downloads one IPA at a time, reporting progress.
@MainActor @Observable
final class Downloader {
    private(set) var appID: String?
    private(set) var fraction = 0.0
    /// The server has answered and said how big the file is, so there is progress to show.
    private(set) var started = false
    var error: String?

    @ObservationIgnored private var task: URLSessionDownloadTask?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private let background = BackgroundTime()

    func cancel() {
        task?.cancel()
    }

    func download(_ app: RepoApp, then finish: @escaping @MainActor (URL) -> Void) {
        guard appID == nil else { return }
        appID = app.id
        fraction = 0
        started = false
        error = nil
        background.begin()

        var name = app.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "downloads")
        let destination = folder.appending(path: "\(name.isEmpty ? "app" : name).ipa")

        let task = URLSession.shared.downloadTask(with: app.download) { temp, response, failure in
            // The temporary file disappears when this closure returns, so move it now.
            let result = Result<URL, Error> {
                if let failure { throw failure }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let temp, (200..<300).contains(code) else {
                    throw APIError(errorDescription: "Download failed (error \(code)).")
                }
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: temp, to: destination)
                return destination
            }
            Task { @MainActor in
                self.appID = nil
                self.started = false
                self.task = nil
                self.observation = nil
                self.background.end()
                switch result {
                case .success(let url): finish(url)
                case .failure(let e):
                    if (e as? URLError)?.code != .cancelled { self.error = e.localizedDescription }
                }
            }
        }
        // Report whole percents only: one main-actor hop per percent, not per network packet.
        var reported = -1
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            // Without a size from the server the fraction stays 0; keep the spinner then.
            guard progress.totalUnitCount > 0 else { return }
            let percent = Int(progress.fractionCompleted * 100)
            guard percent != reported else { return }
            reported = percent
            Task { @MainActor in
                guard self.appID == app.id else { return }
                self.started = true
                self.fraction = Double(percent) / 100
            }
        }
        self.task = task
        task.resume()
    }
}
