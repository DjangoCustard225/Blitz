import SwiftUI

struct DiscoverView: View {
    let catalog: Catalog
    let downloader: Downloader
    let canSign: Bool
    let install: (URL) -> Void

    @Environment(\.sharedFiles) private var sharedFiles
    @State private var search = ""
    @State private var editing = false
    @State private var needsKeys = false
    @State private var selected: RepoApp?

    private struct Shown: Identifiable {
        let source: Catalog.Source
        let apps: [RepoApp]
        var id: String { source.id }
    }

    private func matches(_ app: RepoApp) -> Bool {
        search.isEmpty || app.name.localizedCaseInsensitiveContains(search)
            || (app.developer?.localizedCaseInsensitiveContains(search) ?? false)
    }

    private var shown: [Shown] {
        catalog.sources.compactMap { source in
            let apps = source.repo?.apps.filter(matches) ?? []
            return apps.isEmpty && source.error == nil ? nil : Shown(source: source, apps: apps)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if shown.isEmpty && !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                        .listRowSeparator(.hidden)
                }
                if loading {
                    ForEach(0..<8, id: \.self) { _ in PlaceholderRow() }
                        .listRowSeparator(.hidden)
                }
                // One list of apps from every source, without source headings.
                ForEach(shown) { item in
                    if let error = item.source.error {
                        errorRow(item.source, error)
                    }
                    ForEach(item.apps) { app in
                        row(app)
                            .contentShape(.rect)
                            .onTapGesture { selected = app }
                            .accessibilityAddTraits(.isButton)
                            .transition(.opacity)
                    }
                }
            }
            .listStyle(.plain)
            .animation(.easeOut(duration: 0.3), value: loading)
            .scrollDisabled(loading)
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                if catalog.sources.isEmpty {
                    ContentUnavailableView {
                        Label("No Sources", systemImage: "sparkle.magnifyingglass")
                    } description: {
                        Text("Add an AltStore or Feather source to browse its apps.")
                    } actions: {
                        Button("Add Source") { editing = true }
                            .buttonStyle(.glassProminent)
                    }
                }
            }
            .navigationTitle("Discover")
            // Hidden until the list is pulled down, as in Mail. A pinned bar makes
            // iOS open the screen with the large title collapsed.
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic),
                        prompt: "Apps and developers")
            .navigationDestination(item: $selected) { app in
                AppDetail(app: app) { getButton(app, prominent: true) }
            }
            .refreshable { await catalog.refresh() }
            .toolbar {
                Button("Sources", systemImage: "list.bullet") { editing = true }
            }
            .sheet(isPresented: $editing) { SourcesView(catalog: catalog) }
            .onChange(of: sharedFiles) {
                editing = false
                needsKeys = false
            }
            .task { await catalog.refresh() }
            .alert("Set Up Signing First", isPresented: $needsKeys) {
            } message: {
                Text("Import your signing keys under Settings → Signing.")
            }
            .alert("Download Failed", isPresented: Binding(
                get: { downloader.error != nil }, set: { if !$0 { downloader.error = nil } })) {
            } message: {
                Text(downloader.error ?? "")
            }
        }
    }

    /// Nothing to show yet, but sources are on their way.
    private var loading: Bool {
        !catalog.sources.isEmpty && search.isEmpty
            && catalog.sources.allSatisfy { $0.repo == nil && $0.error == nil }
    }

    private func errorRow(_ source: Catalog.Source, _ error: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text("Couldn't load \(source.repo?.name ?? URL(string: source.url)?.host() ?? "a source")")
                    .font(.subheadline.weight(.medium))
                Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Retry") { Task { await catalog.refresh() } }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 6)
    }

    /// Like an App Store search result.
    private func row(_ app: RepoApp) -> some View {
        HStack(spacing: 12) {
            AppIcon(url: app.icon, size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                if let line = app.subtitle ?? app.developer {
                    Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if let category = app.category {
                    Text(category.capitalized).font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            getButton(app)
        }
        .padding(.vertical, 6)
    }

    private func getButton(_ app: RepoApp, prominent: Bool = false) -> some View {
        DownloadButton(app: app, downloader: downloader, prominent: prominent) {
            if canSign {
                downloader.download(app, then: install)
            } else {
                needsKeys = true
            }
        }
    }
}

/// The Get button for one app. It reads the downloader in its own body, so it follows the
/// download wherever it is shown: the app page and its toolbar are built once when the page
/// opens and would otherwise keep showing the state from that moment.
private struct DownloadButton: View {
    let app: RepoApp
    let downloader: Downloader
    let prominent: Bool
    let get: () -> Void

    var body: some View {
        let phase: GetButton.Phase = downloader.appID != app.id ? .idle
            : downloader.started ? .downloading(downloader.fraction) : .starting
        GetButton(phase: phase, prominent: prominent,
                  disabled: downloader.appID != nil && downloader.appID != app.id,
                  get: get, cancel: downloader.cancel)
    }
}

/// A grey stand-in for an app row that gently pulses while sources load.
private struct PlaceholderRow: View {
    @State private var dim = false

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 64 * 0.225, style: .continuous).frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 140, height: 12)
                Capsule().frame(width: 200, height: 10)
                Capsule().frame(width: 70, height: 8)
            }
            Spacer(minLength: 8)
            Capsule().frame(width: 74, height: 30)
        }
        .foregroundStyle(Color(.secondarySystemFill))
        .padding(.vertical, 6)
        .opacity(dim ? 0.45 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(), value: dim)
        .onAppear { dim = true }
        .accessibilityHidden(true)
    }
}

struct AppIcon: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        // Icons fade in as they arrive instead of popping.
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFill().transition(.opacity)
            case .failure:
                Color(.secondarySystemFill)
                    .overlay { Image(systemName: "app.dashed").foregroundStyle(.secondary) }
            default:
                Color(.secondarySystemFill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

private struct SourcesView: View {
    let catalog: Catalog
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Source URL", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button(action: add) {
                        HStack {
                            Text("Add Source")
                            if adding { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(address.isEmpty || adding)
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                if !catalog.sources.isEmpty {
                    Section("Added") {
                        ForEach(catalog.sources) { source in
                            VStack(alignment: .leading) {
                                Text(source.repo?.name ?? "Source")
                                Text(source.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .onDelete(perform: catalog.remove)
                    }
                }
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func add() {
        guard !address.isEmpty, !adding else { return }
        adding = true
        error = nil
        Task {
            do {
                try await catalog.add(address)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            adding = false
        }
    }
}
