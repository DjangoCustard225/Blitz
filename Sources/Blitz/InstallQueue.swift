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

    /// Nothing is signed until there are keys.
    var keys: SigningKeys? { didSet { next() } }

    let installer = Installer()
    let choices = ExtensionChoices()
    /// Signed while Blitz wasn't on screen, so the install starts when it is.
    @ObservationIgnored private var installWhenActive = false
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

    /// Goes on without installing the signed app.
    func skip() {
        guard signed != nil else { return }
        finish(.skipped)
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
            guard let self, !waiting.isEmpty else { return }
            finish(.installed)
        }
    }

    func becameActive() {
        if installWhenActive { install() } else { installer.promptClosed() }
    }

    func answer(_ keep: Bool?) {
        question = nil
        answered?.resume(returning: keep)
        answered = nil
    }

    // MARK: Steps

    private func next() {
        guard current == nil, let keys, !waiting.isEmpty else { return }
        let item = waiting.removeFirst()
        current = item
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
        var choice: ExtensionChoices.Choice?
        do {
            let app = try await Signer.sign(item.file, keys: keys, keepExtensions: { question in
                let keep = await self.ask(question)
                choice = keep.map { .init(id: question.bundleID, name: question.title, keep: $0) }
                return keep
            }, progress: { self.step = $0 })
            // Only now: an answer that didn't work isn't worth repeating.
            if app != nil, let choice { choices.remember(choice) }
            return .success(app)
        } catch {
            if error is UnkeepableExtension, let choice { choices.forget(choice.id) }
            return .failure(error)
        }
    }

    /// Whether to keep an app's extensions: the last answer for this app, or a new one.
    private func ask(_ question: ExtensionQuestion) async -> Bool? {
        if let keep = choices.keep(question.bundleID) { return keep }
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
        installWhenActive = false
        installer.reset()
        background.end()
    }
}
