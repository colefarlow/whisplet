import Foundation

/// The Mac's pinned speaker model, with the same files, hashes and explicit download.
enum PhoneSpeakerModel {
    static var directory: URL { MeetingSpeakerModel.directory }
    static var modelURL: URL { MeetingSpeakerModel.modelURL }
    static var ready: Bool { MeetingSpeakerModel.isInstalled }

    static func install(progress: @escaping @Sendable (String) async -> Void) async throws {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try await MeetingSpeakerModel.install(progress: progress)
    }
}

extension AppPaths {
    static var models: URL { root.appendingPathComponent("Models", isDirectory: true) }
}
