import SwiftUI
import UniformTypeIdentifiers

/// Pick IPAs; they are signed on this phone and installed straight away, one after another.
struct InstallView: View {
    let queue: InstallQueue
    @ObservedObject var installer: Installer

    @Environment(\.sharedFiles) private var sharedFiles
    @State private var picking = false

    var body: some View {
        NavigationStack {
            Group {
                if queue.keys == nil {
                    ContentUnavailableView(
                        "Set Up Signing", systemImage: "key",
                        description: Text("Import your signing keys in Settings to install apps from this iPhone."))
                } else if let step = queue.step {
                    progress(step)
                } else if let signed = queue.signed {
                    result(signed)
                } else if queue.finished.count > 1 {
                    summary
                } else {
                    start
                }
            }
            .navigationTitle("Install")
            .toolbar {
                if queue.keys != nil, queue.current != nil {
                    Button("Add IPAs", systemImage: "plus") { picking = true }
                }
            }
            .onChange(of: sharedFiles) { picking = false }
            .sheet(isPresented: Binding(get: { queue.memoryStep != .idle }, set: { if !$0 { queue.cancelMemory() } })) {
                MemorySheet(queue: queue)
            }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data],
                          allowsMultipleSelection: true) { result in
                if case .success(let files) = result { queue.add(files) }
            }
        }
    }

    private var start: some View {
        let error: String? = if case .failed(let reason) = queue.finished.first?.outcome { reason } else { nil }
        return ContentUnavailableView {
            Label("Install Apps", systemImage: "app.badge.checkmark")
        } description: {
            Text(error ?? "Choose one or more IPA files. They're signed on this iPhone and installed right away.")
                .foregroundStyle(error == nil ? Color.secondary : Color.red)
        } actions: {
            Button("Choose IPAs") { picking = true }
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
            } header: {
                Text(queue.current?.name ?? "")
            } footer: {
                Text("You can switch apps briefly. Come back to confirm the install.")
            }
            waiting
            finished
        }
    }

    /// Shown when the last of several apps was skipped or failed.
    private var summary: some View {
        List {
            finished
            Section {
                Button { picking = true } label: {
                    Text("Choose IPAs").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
    }

    @ViewBuilder private var waiting: some View {
        if !queue.waiting.isEmpty {
            Section("Up Next") {
                ForEach(queue.waiting) { Text($0.name).lineLimit(1) }
                    .onDelete(perform: queue.remove)
            }
        }
    }

    @ViewBuilder private var finished: some View {
        if !queue.finished.isEmpty {
            Section("Done") {
                ForEach(queue.finished) { FinishedRow(app: $0) }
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
                    Button(action: queue.install) {
                        Text(installer.state == .idle || installer.state.failed ? "Install" : "Install Again")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(installer.state.busy)

                    Button {
                        if queue.waiting.isEmpty {
                            queue.clear()
                            picking = true
                        } else {
                            queue.skip()
                        }
                    } label: {
                        Text(queue.waiting.isEmpty ? "Sign More Apps" : installer.state == .delivered ? "Next App" : "Skip").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            memory(app)
            waiting
            finished

            Section {
                TimingList(total: app.seconds, timings: app.timings)
            }
        }
        .listSectionSpacing(.compact)
        .animation(.smooth, value: installer.state)
        .sensoryFeedback(.success, trigger: installer.state) { _, new in new == .delivered }
    }

    private func memory(_ app: SignedApp) -> some View {
        Section {
            if app.moreMemory {
                LabeledContent("Increased Memory Limit", value: "On")
            } else {
                Button(action: queue.explainMemory) {
                    LabeledContent {
                        Text("Turn On").foregroundStyle(.tint)
                    } label: {
                        Text("Increased Memory Limit").foregroundStyle(Color.primary)
                    }
                }
            }
        } footer: {
            if !app.moreMemory { Text("For emulators, big games and other apps that run out of memory.") }
        }
    }

    /// One line saying where the install is, with a matching symbol.
    private var status: some View {
        HStack(spacing: 8) {
            switch installer.state {
            case .waiting, .sending:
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
        case .sending: "Installing\u{2026}"
        case .delivered: "Installing. You can leave the app now."
        case .failed(let reason): reason
        }
    }
}

private extension Installer.State {
    var failed: Bool { if case .failed = self { true } else { false } }
}

/// An app the queue is done with, and how it went.
private struct FinishedRow: View {
    let app: InstallQueue.Finished

    var body: some View {
        HStack(spacing: 12) {
            switch app.outcome {
            case .installed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String? {
        switch app.outcome {
        case .installed: nil
        case .skipped: "Skipped"
        case .failed(let reason): reason
        }
    }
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
