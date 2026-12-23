import SwiftUI

/// Laid out like an App Store product page.
struct AppDetail<Action: View>: View {
    let app: RepoApp
    @ViewBuilder let action: Action

    @Environment(\.sharedFiles) private var sharedFiles
    @State private var viewing: Screenshot?
    @State private var headerVisible = true

    private struct Screenshot: Identifiable {
        let id: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                    .onScrollVisibilityChange(threshold: 0.3) { headerVisible = $0 }
                Divider()
                facts
                Divider()
                if let notes = app.releaseNotes {
                    whatsNew(notes)
                    Divider()
                }
                if !app.screenshots.isEmpty {
                    preview
                    Divider()
                }
                if let summary = app.summary {
                    ExpandableText(text: summary)
                }
                if let developer = app.developer {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(developer).foregroundStyle(.tint)
                        Text("Developer").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Divider()
                if !app.permissions.isEmpty { privacy }
                information
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .tint(.blue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Once the header scrolls away, the icon and Get move into the bar, as in the App Store.
            ToolbarItem(placement: .principal) {
                AppIcon(url: app.icon, size: 30)
                    .opacity(headerVisible ? 0 : 1)
            }
            if headerVisible {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: app.download)
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    action
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: headerVisible)
        .fullScreenCover(item: $viewing) { start in
            ScreenshotViewer(urls: app.screenshots, selection: start.id)
        }
        .onChange(of: sharedFiles) { viewing = nil }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            AppIcon(url: app.icon, size: 118)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name).font(.title2.bold()).lineLimit(2)
                if let line = app.subtitle ?? app.developer {
                    Text(line).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                action
            }
            .frame(height: 118, alignment: .top)
        }
    }

    // MARK: Stats strip

    private struct Fact: Identifiable {
        let id: String
        var big: String?
        var symbol: String?
        let caption: String
    }

    private var factItems: [Fact] {
        var items: [Fact] = []
        if let size = app.size, size > 0 {
            let parts = Int64(size).formatted(.byteCount(style: .file)).split(separator: " ")
            items.append(Fact(id: "Size", big: parts.first.map(String.init),
                              caption: parts.dropFirst().joined(separator: " ")))
        }
        if let version = app.version {
            items.append(Fact(id: "Version", big: version, caption: "Latest"))
        }
        if let minOS = app.minOS {
            items.append(Fact(id: "Requires", big: "\(minOS)+", caption: "iOS"))
        }
        if let category = app.category {
            items.append(Fact(id: "Category", symbol: "square.grid.2x2", caption: category.capitalized))
        }
        if let developer = app.developer {
            items.append(Fact(id: "Developer", symbol: "person.crop.square", caption: developer))
        }
        return items
    }

    private var facts: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(factItems.enumerated()), id: \.element.id) { index, fact in
                    if index > 0 { Divider().frame(height: 40) }
                    VStack(spacing: 6) {
                        Text(fact.id.uppercased()).font(.caption2.weight(.semibold))
                        Group {
                            if let symbol = fact.symbol {
                                Image(systemName: symbol)
                            } else {
                                Text(fact.big ?? "")
                            }
                        }
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .frame(height: 28)
                        Text(fact.caption).font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 108)
                }
            }
        }
        .scrollIndicators(.hidden)
        .edgeToEdge()
    }

    // MARK: Sections

    private func heading(_ title: String) -> some View {
        Text(title).font(.title2.bold())
    }

    private func linkedHeading(_ title: String) -> some View {
        HStack(spacing: 6) {
            heading(title)
            Image(systemName: "chevron.forward").font(.title3.bold()).foregroundStyle(.secondary)
        }
    }

    private func whatsNew(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if app.releases.count > 1 {
                NavigationLink {
                    VersionHistory(releases: app.releases)
                } label: {
                    linkedHeading("What\u{2019}s New")
                }
                .buttonStyle(.plain)
            } else {
                heading("What\u{2019}s New")
            }
            HStack {
                if let version = app.version { Text("Version \(version)") }
                Spacer()
                if let date = parseDate(app.updated) {
                    Text(date, format: .relative(presentation: .named))
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            ExpandableText(text: notes)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Preview")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(app.screenshots.enumerated()), id: \.offset) { index, url in
                        Button { viewing = Screenshot(id: index) } label: {
                            AsyncImage(url: url) { image in
                                image.resizable().scaledToFit()
                                    .clipShape(.rect(cornerRadius: 22, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                                            .strokeBorder(.separator, lineWidth: 0.5)
                                    }
                            } placeholder: {
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Color(.secondarySystemFill))
                                    .frame(width: 230)
                                    .overlay { ProgressView() }
                            }
                            .frame(height: 500)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Screenshot \(index + 1)")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .edgeToEdge()
            .frame(height: 500)
            Label("iPhone", systemImage: "iphone")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("App Privacy")
            VStack(alignment: .leading, spacing: 14) {
                ForEach(app.permissions, id: \.self) { permission in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(permission.name).font(.subheadline.bold())
                        Text(permission.usageDescription).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16, style: .continuous))
        }
    }

    private var information: some View {
        let rows: [(String, String?)] = [
            ("Provider", app.developer),
            ("Size", app.size.map { Int64($0).formatted(.byteCount(style: .file)) }),
            ("Category", app.category?.capitalized),
            ("Compatibility", app.minOS.map { "Requires iOS \($0) or later" }),
            ("Version", app.version),
            ("Bundle ID", app.bundleID),
            ("Source", app.download.host()),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            heading("Information")
            ForEach(rows.compactMap { row in row.1.map { (row.0, $0) } }, id: \.0) { title, value in
                HStack(alignment: .top) {
                    Text(title).foregroundStyle(.secondary)
                    Spacer(minLength: 16)
                    Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .font(.subheadline)
                Divider()
            }
        }
    }
}

private func parseDate(_ text: String?) -> Date? {
    guard let text else { return nil }
    return try? Date(String(text.prefix(10)), strategy: .iso8601.year().month().day())
}

/// A plain scrolling stack, as in the App Store. (A List fades whole rows when their height changes.)
private struct VersionHistory: View {
    let releases: [RepoApp.Release]
    private let dates: [String: Date]

    init(releases: [RepoApp.Release]) {
        self.releases = releases
        // Parse each date once, not on every redraw of every row.
        dates = releases.reduce(into: [:]) { $0[$1.id] = parseDate($1.date) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(releases) { release in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(release.version).font(.headline)
                            Spacer()
                            if let date = dates[release.id] {
                                Text(date, format: .relative(presentation: .named))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let notes = release.notes {
                            ExpandableText(text: notes)
                        }
                    }
                    .padding(.vertical, 14)
                    Divider()
                }
            }
            .padding(.horizontal, 20)
        }
        .tint(.blue)
        .navigationTitle("Version History")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Three lines with "more", as in the App Store. Tapping expands it for good:
/// the visible lines stay put, the space opens and only the new lines fade in.
struct ExpandableText: View {
    let text: String
    var lines = 3

    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var collapsedHeight: CGFloat = 0

    private var measured: Bool { collapsedHeight > 0 && fullHeight > 0 }
    private var canExpand: Bool { !expanded && measured && fullHeight > collapsedHeight + 1 }

    var body: some View {
        Text(text)
            // Until both heights are known, draw only the first lines, so the text never
            // shows at full height and then shrinks (that jump made long lists stutter).
            .lineLimit(measured || expanded ? nil : lines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Lines past the first few start invisible and fade in on expand.
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    Rectangle().frame(height: measured ? collapsedHeight : nil)
                    Rectangle().opacity(expanded ? 1 : 0)
                }
            }
            .frame(height: canExpand ? collapsedHeight : nil, alignment: .top)
            .clipped()
            .background(alignment: .top) {
                // Both heights come from hidden copies, so the shown text can wait for them.
                ZStack(alignment: .top) {
                    Text(text)
                        .lineLimit(lines)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { collapsedHeight = $0 }
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
            }
            .overlay(alignment: .bottomTrailing) {
                if canExpand {
                    Text("more")
                        .foregroundStyle(.tint)
                        .padding(.leading, 36)
                        .background(
                            LinearGradient(stops: [.init(color: Color(.systemBackground).opacity(0), location: 0),
                                                   .init(color: Color(.systemBackground), location: 0.4)],
                                           startPoint: .leading, endPoint: .trailing))
                        .transition(.opacity)
                }
            }
            .contentShape(.rect)
            .onTapGesture {
                guard canExpand else { return }
                withAnimation(.easeInOut(duration: 0.3)) { expanded = true }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(canExpand ? .isButton : [])
            .accessibilityHint(canExpand ? "Shows the full text" : "")
    }
}

private struct ScreenshotViewer: View {
    let urls: [URL]
    @State var selection: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFit()
                            .clipShape(.rect(cornerRadius: 22, style: .continuous))
                    } placeholder: {
                        ProgressView()
                    }
                    .padding(.horizontal)
                    .tag(index)
                }
            }
            .tabViewStyle(.page)
            .background(.black)
            .toolbar { Button("Done") { dismiss() } }
        }
        .preferredColorScheme(.dark)
    }
}

private extension View {
    /// A horizontal scroller inside the page's 20-point margins that still runs to the screen
    /// edges: it widens past the margins, and its content starts and ends at them.
    func edgeToEdge() -> some View {
        contentMargins(.horizontal, 20, for: .scrollContent)
            .padding(.horizontal, -20)
    }
}
