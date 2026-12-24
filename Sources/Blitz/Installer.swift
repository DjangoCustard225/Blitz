import SwiftUI
import UIKit

/// Installs a signed IPA by serving it to this same phone and opening an itms-services link.
@MainActor
final class Installer: ObservableObject {
    enum State: Equatable {
        case idle
        case waiting      // iOS is showing its Install prompt
        case sending      // iOS is fetching the app
        case delivered    // iOS has the whole file
        case failed(String)

        var busy: Bool { self == .waiting || self == .sending }
    }

    @Published var state = State.idle
    private let secure = LocalServer()
    private let plain = LocalServer()
    private let background = BackgroundTime()
    /// The install under way. An earlier one may still be sending its file.
    private var serving: UUID?
    // A public DNS name for 127.0.0.1. iOS's installer refused the bare address and "localhost".
    nonisolated static let host = "127.0.0.1.sslip.io"

    /// Looks up the install address ahead of time, so neither this app nor iOS waits for DNS once
    /// the app is signed: the system remembers the answer.
    static func warmUp() {
        Task.detached(priority: .utility) {
            var found: UnsafeMutablePointer<addrinfo>?
            if getaddrinfo(host, nil, nil, &found) == 0 { freeaddrinfo(found) }
        }
    }

    static func identity() throws -> SecIdentity {
        var items: CFArray?
        let options = [kSecImportExportPassphrase as String: LocalCertificate.password] as CFDictionary
        let status = SecPKCS12Import(try LocalCertificate.current(host: Self.host).p12 as CFData, options, &items)
        guard status == errSecSuccess,
              let first = (items as? [[String: Any]])?.first,
              let value = first[kSecImportItemIdentity as String]
        else { throw APIError(errorDescription: "Could not load certificate (\(status))") }
        return value as! SecIdentity
    }

    func downloadCertificate() {
        do {
            plain.stop()
            let cert = LocalServer.File(type: "application/x-x509-ca-cert", data: try LocalCertificate.current(host: Self.host).ca)
            try plain.start(port: 8480, identity: nil, files: ["/ca.cer": cert])
            background.begin()
            UIApplication.shared.open(URL(string: "http://127.0.0.1:8480/ca.cer")!)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func reset() {
        secure.stop()
        serving = nil
        state = .idle
    }

    /// The prompt has closed. After Install, iOS soon asks for the app; if not, it was Cancel.
    func promptClosed() {
        guard state == .waiting else { return }
        let id = serving
        Task {
            try? await Task.sleep(for: .seconds(5))
            if serving == id, state == .waiting, UIApplication.shared.applicationState == .active { state = .idle }
        }
    }

    /// Calls `delivered` once iOS has the whole app.
    func install(_ app: SignedApp, delivered: @escaping @MainActor () -> Void) {
        do {
            secure.stop()
            state = .waiting
            // An address of its own, so iOS never gets one app's file for another.
            let id = UUID()
            serving = id
            let base = "https://\(Self.host):8444/\(id)"
            let manifest: [String: Any] = ["items": [[
                "assets": [["kind": "software-package", "url": "\(base)/app.ipa"]],
                "metadata": ["bundle-identifier": app.bundleID, "bundle-version": app.version,
                             "kind": "software", "title": app.title],
            ]]]
            let files = [
                "/\(id)/manifest.plist": LocalServer.File(
                    type: "application/xml",
                    data: try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)),
                "/\(id)/app.ipa": LocalServer.File(type: "application/octet-stream", size: app.package.size) {
                    [weak self, package = app.package] offset, count in
                    Task { @MainActor in self?.sending(id) }
                    return package.read(at: offset, count: count)
                },
            ]
            try secure.start(port: 8444, identity: try Self.identity(), files: files, sent: { [weak self] path in
                guard path == "/\(id)/app.ipa" else { return }
                Task { @MainActor in
                    guard let self, self.serving == id else { return }
                    self.state = .delivered
                    delivered()
                }
            })
            background.begin()
            Task { await checkThenOpen(base, id) }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func sending(_ id: UUID) {
        // Also after .idle: the prompt was closed, but iOS took a while to ask.
        if serving == id, state == .waiting || state == .idle { state = .sending }
    }

    /// Fetch our own manifest first: this fails if the certificate is not trusted.
    private func checkThenOpen(_ base: String, _ id: UUID) async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var failure = ""
        // Retry quickly while the listener starts, instead of waiting a fixed time.
        for _ in 0..<20 {
            guard serving == id else { return }
            do {
                _ = try await session.data(from: URL(string: "\(base)/manifest.plist")!)
                guard serving == id else { return }
                let link = URL(string: "itms-services://?action=download-manifest&url=\(base)/manifest.plist")!
                if await !UIApplication.shared.open(link), serving == id {
                    state = .failed("iOS refused the install link.")
                }
                return
            } catch {
                failure = error.localizedDescription
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard serving == id else { return }
        state = .failed("\(failure) Check the install certificate in Settings.")
    }
}
