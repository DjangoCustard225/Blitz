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
        var name: String { repo?.name ?? URL(string: url)?.host() ?? "Source" }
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

    /// Adds every source linked in `text` that loads. Returns how many that was.
    func add(_ text: String) async throws -> Int {
        let links = try newLinks(in: text)
        let tasks = links.map { link in (link, Task { try await Self.fetch(link) }) }
        var added = 0
        var failures: [(link: String, error: Error)] = []
        for (link, task) in tasks {
            switch await task.result {
            case .success(let repo):
                guard !sources.contains(where: { $0.url == link }) else { continue }
                sources.append(Source(url: link, repo: repo))
                added += 1
            case .failure(let error): failures.append((link, error))
            }
        }
        save()
        if let first = failures.first {
            guard links.count > 1 else { throw first.error }
            let hosts = failures.map { URL(string: $0.link)?.host() ?? $0.link }
            throw APIError(errorDescription: "Added \(added) of \(links.count). Couldn't load \(hosts.formatted()).")
        }
        return added
    }

    /// Adds every source in an exported list, even any that can't be reached right now.
    func restore(_ file: URL) throws -> Int {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw APIError(errorDescription: "Couldn't read that file.")
        }
        let links = try newLinks(in: text)
        sources += links.map { Source(url: $0) }
        save()
        Task { await refresh() }
        return links.count
    }

    private func newLinks(in text: String) throws -> [String] {
        let links = SourceLinks.find(in: text)
        guard !links.isEmpty else { throw APIError(errorDescription: "No source link found.") }
        let new = links.filter { link in !sources.contains { $0.url == link } }
        guard !new.isEmpty else {
            throw APIError(errorDescription: "You already added \(links.count == 1 ? "that source" : "all of those").")
        }
        return new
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

/// Downloads IPAs one at a time, reporting progress.
@MainActor @Observable
final class Downloader {
    private(set) var appID: String?
    private(set) var fraction = 0.0
    /// The server has answered and said how big the file is, so there is progress to show.
    private(set) var started = false
    /// Asked for while another app was downloading.
    private(set) var waiting: [RepoApp] = []
    var error: String?

    @ObservationIgnored private var task: URLSessionDownloadTask?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private let background = BackgroundTime()

    func cancel(_ app: RepoApp) {
        if app.id == appID { task?.cancel() } else { waiting.removeAll { $0.id == app.id } }
    }

    func download(_ app: RepoApp, then finish: @escaping @MainActor (URL) -> Void) {
        guard appID == nil else {
            waiting.append(app)
            return
        }
        appID = app.id
        fraction = 0
        started = false
        background.begin()

        var name = app.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        let filename = "\(name.isEmpty ? "app" : name).ipa"

        let task = URLSession.shared.downloadTask(with: app.download) { temp, response, failure in
            // The temporary file disappears when this closure returns, so move it now.
            let result = Result<URL, Error> {
                if let failure { throw failure }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let temp, (200..<300).contains(code) else {
                    throw APIError(errorDescription: "Download failed (error \(code)).")
                }
                return try IncomingFile.move(temp, name: filename)
            }
            Task { @MainActor in
                self.appID = nil
                self.started = false
                self.task = nil
                self.observation = nil
                self.background.end()
                if !self.waiting.isEmpty { self.download(self.waiting.removeFirst(), then: finish) }
                switch result {
                case .success(let url): finish(url)
                case .failure(let e):
                    if (e as? URLError)?.code != .cancelled {
                        self.error = "\(app.name): \(e.localizedDescription)"
                    }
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
