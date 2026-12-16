import AVFoundation

/// Keeps the app running while the user is over in Settings, by playing silence. Stopped as
/// soon as the answer arrives, and after five minutes at the latest.
@MainActor
final class Silence {
    private var player: AVAudioPlayer?
    private var timeout: Task<Void, Never>?

    func start() {
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: Self.wav)
        player?.numberOfLoops = -1
        player?.play()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        timeout?.cancel()
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// One second of 8 kHz, 8-bit mono silence.
    private static let wav: Data = {
        var data = Data("RIFF".utf8)
        func add(_ value: UInt32, _ bytes: Int) {
            for i in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        add(36 + 8000, 4)
        data.append(contentsOf: "WAVEfmt ".utf8)
        add(16, 4); add(1, 2); add(1, 2); add(8000, 4); add(8000, 4); add(1, 2); add(8, 2)
        data.append(contentsOf: "data".utf8)
        add(8000, 4)
        data.append(contentsOf: [UInt8](repeating: 128, count: 8000))
        return data
    }()
}
