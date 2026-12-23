import SwiftUI
import UniformTypeIdentifiers

/// The user's sources: add by typing, pasting or importing, remove, and export.
struct SourcesView: View {
    let catalog: Catalog

    @Environment(\.dismiss) private var dismiss
    @Environment(\.sharedFiles) private var sharedFiles
    @State private var address = ""
    @State private var adding = false
    @State private var importing = false
    @State private var outcome: Outcome?

    private enum Outcome: Equatable {
        case added(Int), failed(String)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Source URL", text: $address)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { add(address) }
                        // Apple's own button: it reads the clipboard without asking each time.
                        PasteButton(supportedContentTypes: [.plainText, .url]) { items in
                            Task { add(await Self.text(from: items)) }
                        }
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(adding)
                    }
                    Button { add(address) } label: {
                        HStack {
                            Text("Add Source")
                            if adding { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(address.isEmpty || adding)
                } footer: {
                    switch outcome {
                    case .added(let count):
                        Label("Added ^[\(count) source](inflect: true).", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    case .failed(let reason):
                        Text(reason).foregroundStyle(.red)
                    case nil:
                        Text("Paste adds a link straight away, or several at once.")
                    }
                }
                if !catalog.sources.isEmpty {
                    Section("Added") {
                        ForEach(catalog.sources) { source in
                            VStack(alignment: .leading) {
                                Text(source.name)
                                Text(source.error ?? source.url)
                                    .font(.caption)
                                    .foregroundStyle(source.error == nil ? Color.secondary : Color.red)
                                    .lineLimit(1)
                            }
                        }
                        .onDelete {
                            catalog.remove($0)
                            outcome = nil
                        }
                    }
                }
            }
            .animation(.default, value: catalog.sources.map(\.id))
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Import from File", systemImage: "square.and.arrow.down") { importing = true }
                        if !catalog.sources.isEmpty {
                            let list = SourceList(links: catalog.sources.map(\.url))
                            ShareLink("Export Sources", item: list, preview: SharePreview("Blitz Sources"))
                            Button("Copy All Links", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = list.text
                            }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .json]) { result in
                if case .success(let file) = result { report { try catalog.restore(file) } }
            }
            .onChange(of: sharedFiles) { importing = false }
            .sensoryFeedback(trigger: outcome) { _, new in
                switch new {
                case .added: .success
                case .failed: .error
                case nil: nil
                }
            }
        }
    }

    private func add(_ text: String) {
        guard !adding else { return }
        adding = true
        outcome = nil
        Task {
            await report {
                let count = try await catalog.add(text)
                address = ""
                return count
            }
            adding = false
        }
    }

    private func report(_ work: () throws -> Int) {
        do { outcome = .added(try work()) } catch { outcome = .failed(error.localizedDescription) }
    }

    private func report(_ work: () async throws -> Int) async {
        do { outcome = .added(try await work()) } catch { outcome = .failed(error.localizedDescription) }
    }

    /// Whatever was copied, as text. Some apps copy a link only as a URL.
    private static func text(from items: [NSItemProvider]) async -> String {
        var found: [String] = []
        for item in items {
            if let text = await load(String.self, from: item) {
                found.append(text)
            } else if let url = await load(URL.self, from: item) {
                found.append(url.absoluteString)
            }
        }
        return found.joined(separator: "\n")
    }

    private static func load<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from item: NSItemProvider) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        guard item.canLoadObject(ofClass: type) else { return nil }
        return await withCheckedContinuation { done in
            _ = item.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }
}

/// The source links as a text file, one per line, which Import from File reads back.
private struct SourceList: Transferable {
    let links: [String]
    var text: String { links.joined(separator: "\n") }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { list in
            let file = URL.temporaryDirectory.appending(path: "Blitz Sources.txt")
            try Data(list.text.utf8).write(to: file)
            return SentTransferredFile(file)
        }
    }
}
