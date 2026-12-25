import SwiftUI

/// Walks through turning on Increased Memory Limit, the one step Apple keeps for its own site.
/// It stays open meanwhile, and closes by itself once the app is being signed again.
struct MemorySheet: View {
    let queue: InstallQueue

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StepRow(1, "Open the app's page", "Sign in with your developer account if Apple asks.")
                    StepRow(2, "Tick Increased Memory Limit", "It's in the list of capabilities. Scroll down to find it.")
                    StepRow(3, "Tap Save", "Then Confirm, if Apple asks.")
                    StepRow(4, "Come back to Blitz", "It signs and installs the app again for you.")
                } header: {
                    Text("Apple only lets you turn this on yourself. You do it once for each app.")
                        .textCase(nil)
                } footer: {
                    if let note = queue.memoryNote {
                        Label(note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
                Section {
                    Button(action: queue.openMemoryPage) {
                        Group {
                            if queue.memoryStep == .checking {
                                HStack(spacing: 8) { ProgressView(); Text("Checking with Apple\u{2026}") }
                            } else {
                                Text(queue.memoryStep == .visiting ? "Open Page Again" : "Open Apple's Page")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(queue.memoryStep == .checking)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle("Increased Memory Limit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", action: queue.cancelMemory)
                }
            }
        }
    }
}

/// A numbered instruction, with room for a button.
struct StepRow<Trailing: View>: View {
    let number: Int
    let title: String
    let detail: String
    let trailing: Trailing

    init(_ number: Int, _ title: String, _ detail: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.number = number
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.tint, in: .circle)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 2)
    }
}
