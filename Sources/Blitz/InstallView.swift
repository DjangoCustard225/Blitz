import SwiftUI
import UniformTypeIdentifiers

/// Pick an IPA; it is signed on this phone and installed straight away.
struct InstallView: View {
    let keys: SigningKeys?
    @ObservedObject var installer: Installer
    /// An IPA downloaded in Discover or shared from another app, waiting to be signed.
    @Binding var incoming: URL?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sharedFiles) private var sharedFiles
    @State private var picking = false
    @State private var step: SigningStep?
    @State private var signed: SignedApp?
    /// Signed while Blitz wasn't on screen, so the install starts when it is.
    @State private var installWhenActive = false
    /// The extensions of the IPA being signed while we ask whether to keep them.
    @State private var extensionNames: [String] = []
    @State private var extensionAnswer: CheckedContinuation<Bool?, Never>?
    @State private var error: String?
    @State private var background = BackgroundTime()

    var body: some View {
        NavigationStack {
            Group {
                if keys == nil {
                    ContentUnavailableView(
                        "Set Up Signing", systemImage: "key",
                        description: Text("Import your signing keys in Settings to install apps from this iPhone."))
                } else if let step {
                    progress(step)
                } else if let signed {
                    result(signed)
                } else {
                    start
                }
            }
            .navigationTitle("Install")
            .onChange(of: incoming, initial: true) { takeIncoming() }
            .onChange(of: step) { takeIncoming() }
            .onChange(of: keys == nil) { takeIncoming() }
            .onChange(of: sharedFiles) { picking = false }
            .onChange(of: scenePhase) {
                guard scenePhase == .active, installWhenActive, let signed else { return }
                installWhenActive = false
                installer.install(signed)
            }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
                if case .success(let url) = result { sign(url) }
            }
            .alert("App Contains Extensions", isPresented: Binding(
                get: { !extensionNames.isEmpty },
                set: { if !$0 { answerExtensions(nil) } }
            )) {
                Button("Keep App Extensions") { answerExtensions(true) }
                Button("Remove App Extensions", role: .destructive) { answerExtensions(false) }
                Button("Cancel", role: .cancel) { answerExtensions(nil) }
            } message: {
                let names = extensionNames.map {
                    ($0.split(separator: "/").last.map(String.init) ?? $0).replacingOccurrences(of: ".appex", with: "")
                }
                Text("\(names.formatted()). Some apps, like browsers, don't work without their extensions. Each one kept gets its own App ID on your developer account.")
            }
        }
    }

    private var start: some View {
        ContentUnavailableView {
            Label("Install an App", systemImage: "app.badge.checkmark")
        } description: {
            Text(error ?? "Choose an IPA file. It's signed on this iPhone and installed right away.")
                .foregroundStyle(error == nil ? Color.secondary : Color.red)
        } actions: {
            Button("Choose IPA") { picking = true }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
        }
    }

    private func progress(_ current: SigningStep) -> some View {
        List {
            Section {
                ForEach(SigningStep.allCases, id: \.self) { item in
                    HStack {
                        Text(item.title)
                            .foregroundStyle(item.rawValue > current.rawValue ? .secondary : .primary)
                        Spacer()
                        if item == current {
                            ProgressView()
                        } else if item.rawValue < current.rawValue {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }
            } footer: {
                Text("You can switch apps briefly. Come back to confirm the install.")
            }
        }
    }

    private func result(_ app: SignedApp) -> some View {
        List {
            Section {
                VStack(spacing: 14) {
                    AppIconView(data: app.icon)
                        .symbolEffect(.bounce, value: installer.state == .delivered)
                    VStack(spacing: 4) {
                        Text(app.title).font(.title2.bold()).multilineTextAlignment(.center)
                        Text("Version \(app.version) · \(app.package.size.formatted(.byteCount(style: .file)))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    status
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                VStack(spacing: 12) {
                    Button {
                        installWhenActive = false
                        installer.install(app)
                    } label: {
                        Text(installer.state == .idle || installer.state.failed ? "Install" : "Install Again")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(installer.state == .waiting)

                    Button {
                        installer.reset()
                        signed = nil
                        picking = true
                    } label: {
                        Text("Sign Another App").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                TimingList(total: app.seconds, timings: app.timings)
            }
        }
        .listSectionSpacing(.compact)
        .animation(.smooth, value: installer.state)
        .sensoryFeedback(.success, trigger: installer.state) { _, new in new == .delivered }
    }

    /// One line saying where the install is, with a matching symbol.
    private var status: some View {
        HStack(spacing: 8) {
            switch installer.state {
            case .waiting:
                ProgressView().controlSize(.small)
            case .delivered:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .idle:
                Image(systemName: "arrow.down.circle").foregroundStyle(.tint)
            }
            Text(message)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.fill.tertiary, in: .capsule)
        .multilineTextAlignment(.leading)
        .contentTransition(.opacity)
    }

    private var message: String {
        switch installer.state {
        case .idle: "Signed and ready"
        case .waiting: "Tap Install when iOS asks"
        case .delivered: "Installing. You can leave the app now."
        case .failed(let reason): reason
        }
    }

    private func takeIncoming() {
        guard step == nil, keys != nil, let url = incoming else { return }
        incoming = nil
        sign(SharedFile.claim(url))
    }

    private func sign(_ url: URL) {
        guard let keys else { return }
        error = nil
        signed = nil
        installWhenActive = false
        installer.reset()
        step = .unpack
        background.begin()
        Installer.warmUp()
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                UIApplication.shared.isIdleTimerDisabled = false
                step = nil
            }
            do {
                // Apps with extensions: ask, as some (browsers, keyboards) don't work without them.
                guard let app = try await Signer.sign(url, keys: keys, keepExtensions: askAboutExtensions,
                                                      progress: { step = $0 }) else {
                    background.end()
                    return
                }
                signed = app
                // iOS only shows its prompt for the app on screen. Ask UIKit: this task would only
                // see the scene phase from when it started.
                if UIApplication.shared.applicationState == .active {
                    installer.install(app)
                } else {
                    installWhenActive = true
                }
            } catch {
                self.error = error.localizedDescription
                background.end()
            }
        }
    }

    private func askAboutExtensions(_ names: [String]) async -> Bool? {
        await withCheckedContinuation { continuation in
            extensionAnswer = continuation
            extensionNames = names
        }
    }

    private func answerExtensions(_ keep: Bool?) {
        extensionAnswer?.resume(returning: keep)
        extensionAnswer = nil
        extensionNames = []
    }
}

private extension Installer.State {
    var failed: Bool { if case .failed = self { true } else { false } }
}

/// The signed app's own icon, or a placeholder for apps whose icon is only in Assets.car.
private struct AppIconView: View {
    let data: Data?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 96 * 0.225, style: .continuous)
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
                    .padding(22)
                    .foregroundStyle(.tint)
                    .background(Color(.secondarySystemFill))
            }
        }
        .frame(width: 96, height: 96)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        .accessibilityHidden(true)
    }
}

/// "Signed in 2.4 s", expanding into the time each step took.
private struct TimingList: View {
    let total: Double
    let timings: [(step: String, seconds: Double)]

    /// Steps shown in full; the rest are details of the step above them.
    private static let main: Set<String> = ["Clear last sign", "Unpack", "Profile", "Write keys", "Sign", "Plan IPA", "Pack"]

    var body: some View {
        DisclosureGroup {
            ForEach(Array(timings.enumerated()), id: \.offset) { _, timing in
                let main = Self.main.contains(timing.step)
                LabeledContent {
                    Text("\(timing.seconds, format: .number.precision(.fractionLength(2))) s")
                        .monospacedDigit()
                } label: {
                    Text(timing.step.capitalizedFirst)
                        .foregroundStyle(main ? .primary : .secondary)
                        .padding(.leading, main ? 0 : 16)
                }
                .font(main ? .body : .subheadline)
            }
        } label: {
            LabeledContent {
                Text("\(total, format: .number.precision(.fractionLength(1))) s")
            } label: {
                Label("Signing Time", systemImage: "bolt.fill")
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
