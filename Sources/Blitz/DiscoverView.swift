import ImageIO
import SwiftUI

/// How Discover lays out its apps.
private enum DiscoverLayout: String, CaseIterable {
    case list, compact, previews

    var title: String {
        switch self {
        case .list: "List"
        case .compact: "Compact"
        case .previews: "Previews"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .compact: "text.justify"
        case .previews: "rectangle.stack"
        }
    }
}

struct DiscoverView: View {
    let catalog: Catalog
    let downloader: Downloader
    let canSign: Bool
    let install: (URL) -> Void

    @Environment(\.sharedFiles) private var sharedFiles
    @AppStorage("discover.layout") private var layout = DiscoverLayout.list
    @AppStorage("discover.grouped") private var grouped = false
    @State private var search = ""
    @State private var editing = false
    @State private var needsKeys = false
    @State private var selected: RepoApp?

    private struct Shown: Identifiable {
        let source: Catalog.Source
        let apps: [RepoApp]
        var id: String { source.id }
        var name: String { source.name }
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
            list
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
                    Menu("View", systemImage: layout.symbol) {
                        Picker("Layout", selection: $layout) {
                            ForEach(DiscoverLayout.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol) }
                        }
                        .pickerStyle(.inline)
                        Toggle("Group by Source", systemImage: "folder", isOn: $grouped)
                    }
                    Button("Sources", systemImage: "link") { editing = true }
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

    private var nothingFound: Bool { shown.isEmpty && !search.isEmpty }

    /// Rows, with screenshots under each one in the Previews layout.
    private var list: some View {
        List {
            if nothingFound {
                ContentUnavailableView.search(text: search)
                    .listRowSeparator(.hidden)
            }
            if loading {
                ForEach(0..<(layout == .compact ? 14 : 8), id: \.self) { _ in PlaceholderRow(iconSize: iconSize) }
                    .listRowSeparator(.hidden)
            }
            if grouped {
                ForEach(shown) { source in
                    Section(source.name) { rows(source) }
                }
            } else {
                ForEach(shown, content: rows)
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .animation(.easeOut(duration: 0.3), value: loading)
    }

    @ViewBuilder private func rows(_ source: Shown) -> some View {
        if let error = source.source.error {
            errorRow(source.source, error)
        }
        ForEach(source.apps, content: item)
    }

    private func item(_ app: RepoApp) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row(app)
            if layout == .previews, !app.screenshots.isEmpty { previews(app) }
        }
        .modifier(Opens { selected = app })
        .listRowInsets(.vertical, layout == .compact ? 6 : nil)
        .transition(.opacity)
    }

    /// The first three screenshots, as in App Store search results.
    private func previews(_ app: RepoApp) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(app.screenshots.prefix(3).enumerated()), id: \.offset) { _, url in
                Thumbnail(url: url)
            }
            // Keep a lone screenshot from filling the row.
            ForEach(min(app.screenshots.count, 3)..<3, id: \.self) { _ in Color.clear }
        }
        .aspectRatio(3 * 9 / 19.5, contentMode: .fit)
        .padding(.bottom, 8)
        .accessibilityHidden(true)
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
                Text("Couldn't load \(source.name)")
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

    private var iconSize: CGFloat { layout == .compact ? 40 : 64 }

    /// Like an App Store search result, or a single line of details in the Compact layout.
    private func row(_ app: RepoApp) -> some View {
        let compact = layout == .compact
        return HStack(spacing: 12) {
            AppIcon(url: app.icon, size: iconSize)
            VStack(alignment: .leading, spacing: compact ? 0 : 2) {
                Text(app.name).font(compact ? .subheadline.weight(.medium) : .body.weight(.medium)).lineLimit(1)
                if let line = app.subtitle ?? app.developer {
                    Text(line)
                        .font(compact ? .caption : .subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(compact ? 1 : 2)
                }
                if let category = app.category, !compact {
                    Text(category.capitalized).font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            getButton(app)
        }
        .padding(.vertical, compact ? 0 : 6)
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

/// Makes a whole row open its app's page. (A Button would also swallow the Get button.)
private struct Opens: ViewModifier {
    let open: () -> Void

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .onTapGesture(perform: open)
            .accessibilityAddTraits(.isButton)
    }
}

/// A small screenshot. It is decoded at the size shown, and dropped once off screen: at full size,
/// a long list of screenshots would use up the app's memory.
private struct Thumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Color(.secondarySystemFill)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            .task(id: url) {
                let loaded = await Self.load(url)
                withAnimation(.easeOut(duration: 0.25)) { image = loaded }
            }
            .onDisappear { image = nil }
    }

    @concurrent private static func load(_ url: URL) async -> UIImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 800,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: small)
    }
}

/// Grey stand-ins that gently pulse while sources load.
private struct Pulsing: ViewModifier {
    @State private var dim = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color(.secondarySystemFill))
            .opacity(dim ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(), value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }
}

private struct PlaceholderRow: View {
    let iconSize: CGFloat

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: iconSize * 0.225, style: .continuous).frame(width: iconSize, height: iconSize)
            VStack(alignment: .leading, spacing: 8) {
                Capsule().frame(width: 140, height: 12)
                Capsule().frame(width: 200, height: 10)
                if iconSize > 40 { Capsule().frame(width: 70, height: 8) }
            }
            Spacer(minLength: 8)
            Capsule().frame(width: 74, height: 30)
        }
        .padding(.vertical, 6)
        .modifier(Pulsing())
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
