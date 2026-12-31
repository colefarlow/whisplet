import Foundation

/// The iPhone's versions of two types the shared Mac meeting files expect.
enum RuntimeError: LocalizedError, Equatable {
    case failed(String)
    var errorDescription: String? { if case .failed(let message) = self { return message }; return nil }
}

enum AppPaths {
    /// Holds meeting audio, notes and transcripts. They stay on this iPhone, out of device backups.
    static let root: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Whisplet", isDirectory: true)
        try? keepOffBackups(folder)
        return folder
    }()

    /// Creates the folder if needed. Everything inside an excluded folder is excluded too.
    static func keepOffBackups(_ folder: URL) throws {
        var folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }
}
