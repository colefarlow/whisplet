import AVFoundation
import Observation
import SwiftUI

/// Plays one stretch of a meeting's own recording. Every track shares the
/// transcript's timeline, so a remote meeting's two tracks start together.
@MainActor @Observable
final class MeetingPlayback {
    /// The first passage of the stretch being played.
    private(set) var passageID: Int?
    private var players: [AVAudioPlayer] = []
    private var watch: Task<Void, Never>?

    func toggle(_ passages: [MeetingPassage], tracks: [URL]) throws {
        guard let first = passages.first else { return }
        if passageID == first.id { stop(); return }
        stop()
        let start = max(0, first.start)
        let end = (passages.map(\.end).max() ?? start) + 0.2
        // A track that is missing or ended earlier does not silence the other one.
        let ready = tracks.compactMap { try? AVAudioPlayer(contentsOf: $0) }.filter { start < $0.duration }
        for player in ready {
            player.currentTime = start
            player.prepareToPlay()
        }
        guard let clock = ready.first?.deviceCurrentTime,
              ready.allSatisfy({ $0.play(atTime: clock + 0.05) }) else {
            ready.forEach { $0.stop() }
            throw DictationPlayback.PlaybackError.unavailable
        }
        players = ready
        passageID = first.id
        watch = Task { [weak self] in
            while !Task.isCancelled, self?.isPlaying(before: end) == true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if !Task.isCancelled { self?.stop() }
        }
    }

    func stop() {
        watch?.cancel()
        watch = nil
        players.forEach { $0.stop() }
        players = []
        passageID = nil
    }

    private func isPlaying(before end: Double) -> Bool {
        players.contains { $0.isPlaying } && !players.contains { $0.isPlaying && $0.currentTime >= end }
    }
}

/// What the document needs to offer playback. Nil when no audio is saved.
struct MeetingAudioControl {
    let playing: Int?
    let enabled: Bool
    let toggle: ([MeetingPassage]) -> Void
}

struct MeetingPlayButton: View {
    let passages: [MeetingPassage]
    let speaker: String
    let audio: MeetingAudioControl
    var body: some View {
        if let first = passages.first {
            let playing = audio.playing == first.id
            let label = playing ? "Stop" : "Play \(speaker) from \(MeetingLibrary.clock(first.start))"
            Button { audio.toggle(passages) } label: {
                Image(systemName: playing ? "stop.fill" : "play.fill").font(.system(size: 10))
                    .foregroundStyle(playing ? W.accent : W.slate)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(!audio.enabled).opacity(audio.enabled ? 1 : 0.4)
            .help(label).accessibilityLabel(label)
        }
    }
}
