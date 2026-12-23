import SwiftUI
import UIKit

/// Two questions only the phone can answer: is our certificate trusted, and what is its UDID?
@MainActor @Observable
final class DeviceCheck {
    private(set) var trusted: Bool?
    private(set) var checking = false
    private(set) var waiting = false
    var error: String?

    @ObservationIgnored private let probe = LocalServer()
    @ObservationIgnored private let secure = LocalServer()
    @ObservationIgnored private let plain = LocalServer()
    @ObservationIgnored private let silence = Silence()
    private let base = "https://\(Installer.host):8445"

    @ObservationIgnored private var running: Task<Void, Never>?

    /// The certificate is trusted if we can fetch a page from our own server over it. Calls made
    /// while a check runs wait for that one, so checks never trip over each other's server.
    func checkTrust() async {
        if let running { return await running.value }
        let task = Task { await probeTrust() }
        running = task
        await task.value
        running = nil
    }

    private func probeTrust() async {
        checking = true
        defer { checking = false }
        let port: UInt16 = 8446  // its own port, apart from the UDID server's
        do {
            probe.stop()
            try probe.start(port: port, identity: try Installer.identity(),
                            files: ["/ok": LocalServer.File(type: "text/plain", data: Data("ok".utf8))])
        } catch {
            self.error = error.localizedDescription
            return
        }
        defer { probe.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let url = URL(string: "https://\(Installer.host):\(port)/ok")!
        // Only a certificate error means "not trusted". Anything else (usually the listener
        // still starting) is retried, and an answer we can't get leaves the last one in place.
        for _ in 0..<40 {
            do {
                _ = try await session.data(from: url)
                trusted = true
                return
            } catch let failure as URLError where Self.untrusted.contains(failure.code) {
                trusted = false
                return
            } catch {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private static let untrusted: Set<URLError.Code> = [
        .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate,
        .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected,
    ]

    /// Offers a "Profile Service" profile. Once the user installs it, iOS posts the UDID back.
    func readUDID(_ found: @escaping @MainActor (String) -> Void) async {
        error = nil
        await checkTrust()
        guard trusted == true else {
            error = "Install and trust the certificate first (Settings → Install Certificate)."
            return
        }
        do {
            let profile: [String: Any] = [
                "PayloadContent": ["URL": "\(base)/udid", "DeviceAttributes": ["UDID"]],
                "PayloadType": "Profile Service",
                "PayloadIdentifier": "app.blitzsign.udid",
                "PayloadUUID": UUID().uuidString,
                "PayloadVersion": 1,
                "PayloadDisplayName": "Read UDID",
                "PayloadOrganization": "Blitz",
                "PayloadDescription": "Tells Blitz this iPhone's UDID. It installs nothing.",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
            let done = Data("<meta name=viewport content='width=device-width'><h2 style='font-family:-apple-system'>Done. Go back to Blitz.</h2>".utf8)
            secure.stop()
            try secure.start(port: 8445, identity: try Installer.identity(),
                             files: ["/done": LocalServer.File(type: "text/html", data: done)],
                             posted: { [weak self, base] path, body in
                guard path == "/udid", let udid = PropertyList.embedded(in: body)?["UDID"] as? String else { return nil }
                Task { @MainActor in
                    found(udid)
                    self?.finish()
                }
                return "\(base)/done"
            })
            plain.stop()
            try plain.start(port: 8481, identity: nil, files: [
                "/udid.mobileconfig": LocalServer.File(type: "application/x-apple-aspen-config", data: data),
            ])
            waiting = true
            silence.start()
            await UIApplication.shared.open(URL(string: "http://127.0.0.1:8481/udid.mobileconfig")!)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func finish() {
        waiting = false
        silence.stop()
        plain.stop()
        // Leave the secure server up a moment for the "Done" page.
        Task {
            try? await Task.sleep(for: .seconds(20))
            if !waiting { secure.stop() }
        }
    }
}

extension View {
    /// Checks the certificate when this appears, and whenever the user comes back to Blitz.
    func checksTrust(_ check: DeviceCheck) -> some View {
        modifier(TrustChecks(check: check))
    }
}

private struct TrustChecks: ViewModifier {
    let check: DeviceCheck
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task { await check.checkTrust() }
            .onChange(of: scenePhase) {
                if scenePhase == .active { Task { await check.checkTrust() } }
            }
    }
}
