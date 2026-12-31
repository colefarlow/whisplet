import Foundation

/// Every file Whisplet owns lives under one directory in Application Support.
/// Nothing outside `root` is ever read for app data or considered for deletion.
enum AppPaths {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Whisplet Community", isDirectory: true)
    }()

    static var audio: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    static var models: URL { root.appendingPathComponent("Models", isDirectory: true) }

    static func store(_ name: String) -> URL { root.appendingPathComponent(name) }

    /// Creates the directories Whisplet writes into. Safe to call repeatedly.
    @discardableResult
    static func ensureDirectories() -> Bool {
        let manager = FileManager.default
        for directory in [root, audio, models] {
            do {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                NSLog("Whisplet: could not create \(directory.path): \(error.localizedDescription)")
                return false
            }
        }
        return true
    }
}
