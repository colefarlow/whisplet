import Foundation

/// Tells the keyboard that a meeting holds Whisplet's microphone. Holds a time, whether it is paused, and nothing about the meeting.
/// The app writes it every second; a time older than five seconds means nobody is recording, so a crash never blocks the keyboard.
/// iOS suspends a paused app, which then cannot write, so a pause counts for an hour or until Whisplet opens again.
/// Self-contained, so the keyboard target can compile this file too.
enum MeetingActivity {
    static let lifetime: TimeInterval = 5, pausedLifetime: TimeInterval = 60 * 60
    private struct Beat: Codable { var updatedAt: Date; var paused: Bool? }

    /// Nil when shared storage is unavailable.
    static var file: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SessionExchangeStore.appGroupIdentifier)?
            .appendingPathComponent("SessionExchange", isDirectory: true).appendingPathComponent("meeting-recording.json")
    }

    static func beat(_ file: URL, paused: Bool = false, now: Date = Date()) throws {
        // Meetings keep recording while the phone is locked, so the file must stay writable then.
        try JSONEncoder().encode(Beat(updatedAt: now, paused: paused)).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func clear(_ file: URL) { try? FileManager.default.removeItem(at: file) }

    /// True for a paused meeting too: taking the microphone could stop it from continuing.
    static func isRecording(_ file: URL? = MeetingActivity.file, now: Date = Date()) -> Bool {
        guard let file, let data = try? Data(contentsOf: file), let beat = try? JSONDecoder().decode(Beat.self, from: data) else { return false }
        return (0..<(beat.paused == true ? pausedLifetime : lifetime)).contains(now.timeIntervalSince(beat.updatedAt))
    }
}
