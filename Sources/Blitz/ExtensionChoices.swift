import SwiftUI

/// What is asked about an app that contains extensions.
struct ExtensionQuestion: Sendable {
    let bundleID: String
    let title: String
    /// The extensions' names, such as "ShareExtension".
    let names: [String]
}

/// An extension that can't be kept, whatever the user would like.
struct UnkeepableExtension: LocalizedError {
    let id: String
    var errorDescription: String? {
        "The extension \(id) isn't named after the app, so it can't be kept. Install with extensions removed."
    }
}

/// Whether to keep each app's extensions, as answered the last time it was signed.
@MainActor @Observable
final class ExtensionChoices {
    struct Choice: Codable, Identifiable {
        /// The app's own bundle ID, before signing changes it.
        let id: String
        let name: String
        var keep: Bool
    }

    private static let key = "extensions"

    var all: [Choice] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key) }
    }

    init() {
        all = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([Choice].self, from: $0) } ?? []
    }

    func keep(_ id: String) -> Bool? {
        all.first { $0.id == id }?.keep
    }

    func remember(_ choice: Choice) {
        all = (all.filter { $0.id != choice.id } + [choice])
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func forget(_ id: String) {
        all.removeAll { $0.id == id }
    }
}

struct ExtensionChoicesPage: View {
    @Bindable var choices: ExtensionChoices

    var body: some View {
        List {
            Section {
                ForEach($choices.all) { $choice in
                    Toggle(choice.name, isOn: $choice.keep)
                }
                .onDelete { choices.all.remove(atOffsets: $0) }
            } header: {
                Text("Keep Extensions")
            } footer: {
                Text("Used the next time you sign the app. Swipe to delete one, and Blitz asks again.")
            }
        }
        .navigationTitle("App Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if choices.all.isEmpty {
                ContentUnavailableView("No Saved Answers", systemImage: "puzzlepiece.extension",
                                       description: Text("Blitz asks the next time you sign an app with extensions."))
            }
        }
    }
}
