import SwiftUI

/// Signs and installs IPAs one after another. iOS asks about each app in turn, so the next one
/// starts once iOS has the last one.
@MainActor @Observable
final class InstallQueue {
    struct Item: Identifiable {
        let id = UUID()
        let file: URL
        var name: String { file.deletingPathExtension().lastPathComponent }
    }

    struct Finished: Identifiable {
        enum Outcome { case installed, skipped, failed(String) }

        let id = UUID()
        let name: String
        let outcome: Outcome
    }

    private(set) var waiting: [Item] = []
    private(set) var current: Item?
    /// How far signing the current app is; nil once it is signed.
    private(set) var step: SigningStep?
    private(set) var signed: SignedApp?
    /// The apps before the current one, since the queue was last empty.
    private(set) var finished: [Finished] = []
    /// The app being signed has extensions, and we ask whether to keep them.
    private(set) var question: ExtensionQuestion?

    /// Raising the current app's memory limit, which takes a visit to Apple's site.
    enum MemoryStep {
        case idle
        case explaining  // the steps are on screen
        case checking    // asking Apple whether it is on
        case visiting    // the user went to Apple's site
    }
    private(set) var memoryStep = MemoryStep.idle
    private(set) var memoryNote: String?

    /// The setting that keeps extensions without asking.
    static let keepExtensions = "extensions.keepAll"

    /// Nothing is signed until there are keys.
    var keys: SigningKeys? { didSet { next() } }

    let installer = Installer()
    /// Signed while Blitz wasn't on screen, so the install starts when it is.
    @ObservationIgnored private var installWhenActive = false
    /// The answer about the current app's extensions, for signing it again.
    @ObservationIgnored private var kept: Bool?
    @ObservationIgnored private var answered: CheckedContinuation<Bool?, Never>?
    @ObservationIgnored private let background = BackgroundTime()

    func add(_ files: [URL]) {
        guard !files.isEmpty else { return }
        // The last app is done with and only its result is still on show.
        if waiting.isEmpty, signed != nil, !installer.state.busy { close() }
        if waiting.isEmpty, current == nil { finished = [] }
        waiting += files.map { Item(file: $0) }
        next()
    }

    func remove(_ offsets: IndexSet) {
        for index in offsets { IncomingFile.release(waiting[index].file) }
        waiting.remove(atOffsets: offsets)
    }

    /// Goes on to the next app, whether or not this one was installed.
    func skip() {
        guard signed != nil else { return }
        finish(installer.state == .delivered ? .installed : .skipped)
    }

    /// Back to the start, once the last app is signed.
    func clear() {
        guard signed != nil, waiting.isEmpty else { return }
        close()
        finished = []
    }

    func install() {
        guard let signed else { return }
        installWhenActive = false
        installer.install(signed) { [weak self] in
            guard let self, !waiting.isEmpty, memoryStep == .idle else { return }
            finish(.installed)
        }
    }

    func becameActive() {
        if installWhenActive { install() } else { installer.promptClosed() }
        if memoryStep == .visiting { checkMemory(openPage: false) }
    }

    func explainMemory() {
        guard signed != nil else { return }
        memoryStep = .explaining
    }

    func cancelMemory() {
        guard memoryStep != .idle else { return }
        memoryStep = .idle
        memoryNote = nil
        // The queue held on to this app while its steps were on screen.
        if installer.state == .delivered, !waiting.isEmpty { finish(.installed) }
    }

    /// Opens the app's page on Apple's site, or signs it again if its limit is already raised.
    func openMemoryPage() {
        guard let signed else { return }
        // Made before the change, so the next profile has to be a new one.
        ProfileCache.remove(signed.bundleID)
        checkMemory(openPage: true)
    }

    private func checkMemory(openPage: Bool) {
        guard let signed, let current, let keys else { return }
        memoryStep = .checking
        memoryNote = nil
        Task {
            do {
                let limit = try await AppleAPI(keys: keys).memoryLimit(bundleID: signed.bundleID)
                guard self.current?.id == current.id, memoryStep == .checking else { return }
                if limit.raised {
                    memoryStep = .idle
                    self.signed = nil
                    installWhenActive = false
                    installer.reset()
                    start(current, keys)
                } else {
                    memoryStep = .visiting
                    if openPage {
                        await UIApplication.shared.open(limit.page)
                    } else {
                        memoryNote = "It's still off. Check that it's ticked and that you tapped Save."
                    }
                }
            } catch {
                guard self.current?.id == current.id, memoryStep == .checking else { return }
                memoryStep = openPage ? .explaining : .visiting
                memoryNote = error.localizedDescription
            }
        }
    }

    func answer(_ keep: Bool?) {
        question = nil
        kept = keep
        answered?.resume(returning: keep)
        answered = nil
    }

    // MARK: Steps

    private func next() {
        guard current == nil, let keys, !waiting.isEmpty else { return }
        let item = waiting.removeFirst()
        current = item
        start(item, keys)
    }

    private func start(_ item: Item, _ keys: SigningKeys) {
        step = .unpack
        background.begin()
        Installer.warmUp()
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            let result = await sign(item, keys)
            UIApplication.shared.isIdleTimerDisabled = false
            step = nil
            switch result {
            case .success(let app?):
                signed = app
                // iOS only shows its prompt for the app on screen.
                if UIApplication.shared.applicationState == .active {
                    install()
                } else {
                    installWhenActive = true
                }
            case .success(nil): finish(.skipped)
            case .failure(let error): finish(.failed(error.localizedDescription))
            }
        }
    }

    private func sign(_ item: Item, _ keys: SigningKeys) async -> Result<SignedApp?, Error> {
        let scoped = item.file.startAccessingSecurityScopedResource()
        defer { if scoped { item.file.stopAccessingSecurityScopedResource() } }
        do {
            return .success(try await Signer.sign(item.file, keys: keys, keepExtensions: ask, progress: { self.step = $0 }))
        } catch {
            return .failure(error)
        }
    }

    private func ask(_ question: ExtensionQuestion) async -> Bool? {
        if UserDefaults.standard.bool(forKey: Self.keepExtensions) { return true }
        if let kept { return kept }
        // An alert can't appear over a sheet, or while the file picker is still closing.
        while SharedFile.covered { try? await Task.sleep(for: .milliseconds(50)) }
        return await withCheckedContinuation { continuation in
            answered = continuation
            self.question = question
        }
    }

    private func finish(_ outcome: Finished.Outcome) {
        guard let current else { return }
        finished.append(Finished(name: signed?.title ?? current.name, outcome: outcome))
        close()
        next()
    }

    private func close() {
        if let current { IncomingFile.release(current.file) }
        current = nil
        signed = nil
        kept = nil
        memoryStep = .idle
        memoryNote = nil
        installWhenActive = false
        installer.reset()
        background.end()
    }
}
