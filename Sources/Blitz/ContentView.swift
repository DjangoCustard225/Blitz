import SwiftUI

struct ContentView: View {
    @State private var queue = InstallQueue()
    @State private var keys = SigningKeys.stored.load()
    @State private var catalog = Catalog()
    @State private var downloader = Downloader()
    @State private var tab = Page.install
    @State private var check = DeviceCheck()
    @State private var sharedFiles = 0
    /// Setup has been completed once. Removing keys later goes through Settings instead.
    @AppStorage("setup.done") private var setupDone = false
    @Environment(\.scenePhase) private var scenePhase

    private enum Page { case discover, install, settings }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Discover", systemImage: "sparkle.magnifyingglass", value: Page.discover) {
                DiscoverView(catalog: catalog, downloader: downloader, canSign: keys != nil) { file in
                    queue.add([file])
                    // Stay while more apps are downloading.
                    if downloader.appID == nil { tab = .install }
                }
            }
            Tab("Install", systemImage: "square.and.arrow.down", value: Page.install) {
                InstallView(queue: queue, installer: queue.installer)
            }
            Tab("Settings", systemImage: "gearshape", value: Page.settings) {
                SettingsView(keys: $keys, installer: queue.installer, check: check, choices: queue.choices)
            }
        }
        .tint(.indigo)
        .environment(\.sharedFiles, sharedFiles)
        .onOpenURL(perform: open)
        .onChange(of: keys == nil, initial: true) { queue.keys = keys }
        .onChange(of: scenePhase) { if scenePhase == .active { queue.becameActive() } }
        .modifier(AsksAboutExtensions(queue: queue))
        // Not "keys == nil": iOS keeps the Keychain when an app is deleted, and a fresh install
        // should still walk through setup.
        .fullScreenCover(isPresented: .constant(!setupDone)) {
            Onboarding(installer: queue.installer, check: check) { ready in
                keys = ready
                setupDone = true
            }
            .interactiveDismissDisabled()
        }
    }

    /// An IPA from another app's share sheet; several shared together arrive one by one.
    private func open(_ file: URL) {
        guard file.isFileURL else { return }
        tab = .install
        sharedFiles += 1
        queue.add([SharedFile.claim(file)])
    }
}

/// Asked over whichever tab is open, as the queue goes on in all of them.
private struct AsksAboutExtensions: ViewModifier {
    let queue: InstallQueue

    func body(content: Content) -> some View {
        content.alert(
            "\u{201C}\(queue.question?.title ?? "")\u{201D} Contains Extensions",
            isPresented: Binding(get: { queue.question != nil }, set: { if !$0, queue.question != nil { queue.answer(nil) } }),
            presenting: queue.question
        ) { _ in
            Button("Keep App Extensions") { queue.answer(true) }
            Button("Remove App Extensions", role: .destructive) { queue.answer(false) }
            Button(queue.waiting.isEmpty ? "Cancel" : "Skip This App", role: .cancel) { queue.answer(nil) }
        } message: { question in
            Text("\(question.names.formatted()). Some apps, like browsers, don't work without their extensions. Each one kept gets its own App ID on your developer account.\n\nBlitz remembers your answer. You can change it in Settings.")
        }
    }
}
