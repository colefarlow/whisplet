import Foundation
struct RecoveryRecording: Identifiable {
    let url: URL
    let date: Date
    var id: String { url.lastPathComponent }
}
