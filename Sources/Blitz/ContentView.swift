import SwiftUI

struct ContentView: View {
    @StateObject private var installer = Installer()
    @State private var keys = SigningKeys.stored.load()
    @State private var catalog = Catalog()
    @State private var downloader = Downloader()
    @State private var tab = Page.install
    @State private var downloaded: URL?
    @State private var check = DeviceCheck()
    @State private var sharedFiles = 0
    @State private var opening: Task<Void, Never>?
    /// Setup has been completed once. Removing keys later goes through Settings instead.
    @AppStorage("setup.done") private var setupDone = false

    private enum Page { case discover, install, settings }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Discover", systemImage: "sparkle.magnifyingglass", value: Page.discover) {
                DiscoverView(catalog: catalog, downloader: downloader, canSign: keys != nil) { file in
                    downloaded = file
                    tab = .install
                }
            }
            Tab("Install", systemImage: "square.and.arrow.down", value: Page.install) {
                InstallView(keys: keys, installer: installer, incoming: $downloaded)
            }
            Tab("Settings", systemImage: "gearshape", value: Page.settings) {
                SettingsView(keys: $keys, installer: installer, check: check)
            }
        }
        .tint(.indigo)
        .environment(\.sharedFiles, sharedFiles)
        .onOpenURL(perform: open)
        // Not "keys == nil": iOS keeps the Keychain when an app is deleted, and a fresh install
        // should still walk through setup.
        .fullScreenCover(isPresented: .constant(!setupDone)) {
            Onboarding(installer: installer, check: check) { ready in
                keys = ready
                setupDone = true
            }
            .interactiveDismissDisabled()
        }
    }

    /// An IPA from another app's share sheet: sign and install it, once nothing is in the way.
    private func open(_ file: URL) {
        guard file.isFileURL else { return }
        tab = .install
        sharedFiles += 1
        opening?.cancel()
        opening = Task {
            // Wait for sheets to close, for first-time setup, or for an answer about extensions.
            repeat {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
            } while !UserDefaults.standard.bool(forKey: "setup.done") || SharedFile.covered
            downloaded = file
        }
    }
}
