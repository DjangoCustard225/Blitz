import SwiftUI

/// The App Store's Get button: a capsule, then a spinner while the download starts, then a
/// progress ring with a stop square. It keeps one size throughout, so rows never shift.
struct GetButton: View {
    enum Phase: Equatable {
        case idle, starting, downloading(Double)
    }

    let phase: Phase
    /// Filled blue with white text (the app page), rather than grey with blue text (lists).
    var prominent = false
    var disabled = false
    let get: () -> Void
    let cancel: () -> Void

    var body: some View {
        ZStack {
            switch phase {
            case .idle:
                Button(action: get) {
                    Text("Get")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                        .frame(width: 74, height: 30)
                        .background(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.tertiarySystemFill)),
                                    in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(PressStyle())
                .disabled(disabled)
                .opacity(disabled ? 0.45 : 1)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            case .starting, .downloading:
                Button(action: cancel) {
                    Ring(fraction: phase.fraction)
                        .frame(width: 28, height: 28)
                        .frame(width: 74, height: 30)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Stop download")
                .accessibilityValue(phase.fraction.map { "\(Int($0 * 100)) percent" } ?? "Starting")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35, bounce: 0.25), value: phase.isIdle)
        .sensoryFeedback(.impact(weight: .light), trigger: phase.isIdle) { _, idle in !idle }
    }
}

private extension GetButton.Phase {
    var isIdle: Bool { self == .idle }
    var fraction: Double? {
        if case .downloading(let value) = self { value } else { nil }
    }
}

/// A grey track with the tint filling it clockwise, and a stop square in the middle. With no
/// fraction yet (connecting, or a server that won't say the size) a short arc spins instead.
private struct Ring: View {
    let fraction: Double?
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 2.5)
            if let fraction {
                Circle()
                    .trim(from: 0, to: max(fraction, 0.02))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.25), value: fraction)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(.tint)
                    .frame(width: 9, height: 9)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: fraction == nil)
    }
}

/// Shrinks slightly while pressed, as system buttons do.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.spring(duration: 0.2), value: configuration.isPressed)
    }
}
