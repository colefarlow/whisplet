import Foundation
struct RecoveryRecording: Identifiable {
    let url: URL
    let date: Date
    var id: String { url.lastPathComponent }

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PendingRecordings", isDirectory: true)
    }
    /// The recording and the transcript kept beside it.
    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("txt"))
    }
}
