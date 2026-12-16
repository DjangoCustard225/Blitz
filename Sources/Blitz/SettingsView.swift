import SwiftUI

/// A short setup checklist, then links and housekeeping.
struct SettingsView: View {
    @Binding var keys: SigningKeys?
    let installer: Installer
    let check: DeviceCheck

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                Section("Setup") {
                    NavigationLink {
                        CertificatePage(installer: installer, check: check)
                    } label: {
                        step("Install Certificate", done: check.trusted == true,
                             status: check.trusted == nil ? "Checking…" : check.trusted! ? "Trusted" : "Not Trusted")
                    }
                    NavigationLink {
                        SigningPage(keys: $keys, check: check)
                    } label: {
                        step("Signing", done: keys != nil, status: keys?.team ?? "Not Set Up")
                    }
                }

                Section("Apple Developer") {
                    LinkRow(title: "API Keys", symbol: "key", url: Links.apiKeys)
                    LinkRow(title: "Devices", symbol: "iphone", url: Links.devices)
                    LinkRow(title: "Certificates", symbol: "checkmark.seal", url: Links.certificates)
                }

                Section {
                    NavigationLink { Acknowledgements() } label: {
                        Label("Acknowledgements", systemImage: "doc.text")
                    }
                }
            }
            .navigationTitle("Settings")
            .task { await check.checkTrust() }
            .onChange(of: scenePhase) {
                if scenePhase == .active { Task { await check.checkTrust() } }
            }
        }
    }

    private func step(_ title: String, done: Bool, status: String) -> some View {
        LabeledContent {
            Text(status)
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(done ? Color.green : Color.secondary)
            }
        }
    }
}

private struct CertificatePage: View {
    let installer: Installer
    let check: DeviceCheck
    @Environment(\.scenePhase) private var scenePhase
    @State private var certificate: LocalCertificate?
    @State private var showSteps = false

    private var trusted: Bool { check.trusted == true }

    var body: some View {
        Form {
            Section { status }

            if trusted && !showSteps {
                Section {
                    if let certificate {
                        LabeledContent("Name", value: certificate.name)
                        LabeledContent("Renews", value: certificate.expires.formatted(date: .abbreviated, time: .omitted))
                    }
                    Button("Install Again") { withAnimation { showSteps = true } }
                } footer: {
                    Text("Made on this iPhone. Nothing else can be signed with it.")
                }
            } else {
                Section {
                    step(1, "Download the certificate", "Tap Allow when asked.") {
                        Button("Download") { installer.downloadCertificate() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                    step(2, "Install it", "Settings → Profile Downloaded → Install.")
                    step(3, "Trust it", "Settings → General → About → Certificate Trust Settings → turn on \(certificate?.name ?? "Blitz Install CA").")
                } header: {
                    Text("Steps")
                } footer: {
                    Text("This iPhone made the certificate itself. Blitz checks it each time you come back.")
                }
            }
        }
        .navigationTitle("Certificate")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.default, value: check.trusted)
        .task {
            certificate = try? LocalCertificate.current(host: Installer.host)
            await check.checkTrust()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { await check.checkTrust() } }
        }
        .onChange(of: check.trusted) { if trusted { showSteps = false } }
    }

    /// A large badge with the current state; tap to check again.
    private var status: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(tint.opacity(0.15)).frame(width: 52, height: 52)
                if check.trusted == nil {
                    ProgressView()
                } else {
                    Image(systemName: trusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(check.trusted == nil ? "Checking…" : trusted ? "Trusted" : "Not Trusted")
                    .font(.headline)
                Text(trusted ? "Apps install straight from Blitz."
                     : check.trusted == nil ? "Testing the certificate on this iPhone."
                     : "Apps can't install until the steps below are done.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { Task { await check.checkTrust() } } label: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.rotate, isActive: check.checking)
            }
            .buttonStyle(.borderless)
            .disabled(check.checking)
            .accessibilityLabel("Check Again")
        }
        .padding(.vertical, 6)
    }

    private var tint: Color {
        check.trusted == nil ? .secondary : trusted ? .green : .orange
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        step(number, title, detail) { EmptyView() }
    }

    private func step<Trailing: View>(_ number: Int, _ title: String, _ detail: String,
                                      @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.tint, in: .circle)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 2)
    }
}

private struct SigningPage: View {
    @Binding var keys: SigningKeys?
    let check: DeviceCheck

    @State private var confirmRemove = false
    @State private var cleared = false

    var body: some View {
        Form {
            if let keys {
                Section {
                    LabeledContent("Team", value: keys.team)
                    LabeledContent("UDID") {
                        Text(keys.udid).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                Section("Troubleshooting") {
                    Button(cleared ? "Profiles Cleared" : "Clear Cached Profiles") {
                        ProfileCache.clear()
                        cleared = true
                    }
                    .disabled(cleared)
                    Button("Remove Keys", role: .destructive) { confirmRemove = true }
                        .confirmationDialog("Remove signing keys from this iPhone?", isPresented: $confirmRemove,
                                            titleVisibility: .visible) {
                            Button("Remove Keys", role: .destructive) {
                                SigningKeys.delete()
                                ProfileCache.clear()
                                self.keys = nil
                            }
                        } message: {
                            Text("Removes your API key. The certificate and its private key stay on this iPhone, so setting up again reuses them.")
                        }
                }
            } else {
                KeySetup(keys: $keys, check: check)
            }
        }
        .navigationTitle("Signing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct Acknowledgements: View {
    private let text = Bundle.main.url(forResource: "Licenses.txt", withExtension: nil)
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            // One lazy row per paragraph: the Apache licence is long.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(text.components(separatedBy: "\n\n").enumerated()), id: \.offset) {
                    Text($0.element).font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}
