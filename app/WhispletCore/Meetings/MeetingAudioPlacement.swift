import Foundation

/// Host-clock placement after resampling. Kept independent from devices so
/// delayed sources, callback jitter and pause boundaries can be verified.
enum MeetingAudioPlacement {
    enum Placement: Equatable { case append(silenceFrames: Int64), drop, invalid }
    static func placement(position: Double, written: Int64, incoming: Int64) -> Placement {
        guard position.isFinite, position >= 0, position < 24 * 3600, written >= 0, incoming > 0 else { return .invalid }
        let desired = Int64(position * 16000)
        if desired + incoming < written - 320 { return .drop }
        return .append(silenceFrames: max(0, desired - written > 320 ? desired - written : 0))
    }
}
