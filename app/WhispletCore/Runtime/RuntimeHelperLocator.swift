import Foundation

/// Finds the inference helper the runtime packaging step stages inside the app
/// bundle at `Contents/Helpers/llama-server`.
///
/// `Bundle.url(forResource:subdirectory:)` searches under `Contents/Resources`
/// and will never find it there, so the path is derived from the bundle URL
/// directly. Injectable so a fixture directory can stand in for a real bundle
/// in a headless test — nothing here launches or executes anything.
enum RuntimeHelperLocator {
    static let helperName = "llama-server"
    static let helpersDirectoryName = "Helpers"

    /// Where the packaging step puts the helper, whether or not it has run.
    static func expectedURL(inBundleAt bundleURL: URL) -> URL {
        bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent(helpersDirectoryName, isDirectory: true)
            .appendingPathComponent(helperName, isDirectory: false)
    }

    /// The staged helper, or nil when the packaging step has not run.
    static func helperURL(inBundleAt bundleURL: URL,
                          fileManager: FileManager = .default) -> URL? {
        let candidate = expectedURL(inBundleAt: bundleURL)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }
        return candidate
    }

    /// What to tell the user when it is not there. The packaging step is owned
    /// by the runtime lane, so this never tries to find a copy elsewhere on the
    /// Mac — a Homebrew binary is not what would ship.
    static let missingHelperExplanation =
        "Whisplet's inference helper is not in this build yet, so the cleanup and summary models cannot start. Speech recognition does not need it."
}
