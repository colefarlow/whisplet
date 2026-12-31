import AVFoundation
import Observation

/// One recording plays at a time, and the row returns to Play when it finishes.
@MainActor @Observable
final class DictationPlayback {
    private(set) var recordID: UUID?
    private var player: AVAudioPlayer?
    private var timer: Timer?

    func toggle(recordID id: UUID, audioURL: URL) throws {
        if recordID == id { stop(); return }
        stop()
        let player = try AVAudioPlayer(contentsOf: audioURL)
        guard player.play() else { throw PlaybackError.unavailable }
        self.player = player
        recordID = id
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.player?.isPlaying != true { self.stop() }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        recordID = nil
    }

    enum PlaybackError: LocalizedError {
        case unavailable
        var errorDescription: String? { "This recording is no longer available to play." }
    }
}
