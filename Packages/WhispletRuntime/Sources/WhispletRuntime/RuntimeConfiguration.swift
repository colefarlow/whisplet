import FluidAudio
import Foundation

/// How the runtime is pointed at models and at its bundled server.
///
/// The models folder is chosen by the user and is treated as read-only. The
/// staging folder is app-owned and is the only place the runtime writes.
public struct RuntimeConfiguration: Sendable, Equatable {
    /// User-selected folder holding the model files. Never modified.
    public var modelsBaseDirectory: URL
    /// App-owned scratch folder. The only path the runtime writes to.
    public var stagingDirectory: URL
    /// The `llama-server` binary bundled inside the app.
    public var serverExecutableURL: URL
    /// Candidate loopback ports. Use a separate range for each local runtime.
    public var portRange: ClosedRange<Int>
    /// How long to wait for a server to answer /health before giving up.
    public var startupTimeout: Duration
    /// Per-request ceiling.
    public var requestTimeout: Duration
    /// Recommended maximum input tokens per S1-mini cleanup request.
    public var cleanupInputTokenLimit: Int
    /// Split oversized cleanup input on paragraph/sentence boundaries instead of
    /// rejecting it outright.
    public var chunkOversizedCleanup: Bool

    public init(
        modelsBaseDirectory: URL,
        stagingDirectory: URL,
        serverExecutableURL: URL,
        portRange: ClosedRange<Int> = 18790...18829,
        startupTimeout: Duration = .seconds(180),
        requestTimeout: Duration = .seconds(300),
        cleanupInputTokenLimit: Int = 1000,
        chunkOversizedCleanup: Bool = true
    ) {
        self.modelsBaseDirectory = modelsBaseDirectory
        self.stagingDirectory = stagingDirectory
        self.serverExecutableURL = serverExecutableURL
        self.portRange = portRange
        self.startupTimeout = startupTimeout
        self.requestTimeout = requestTimeout
        self.cleanupInputTokenLimit = cleanupInputTokenLimit
        self.chunkOversizedCleanup = chunkOversizedCleanup
    }

    /// Context window per model.
    func contextSize(for role: TextModelRole) -> Int {
        switch role {
        case .cleanup: return 4096
        case .summary: return 16384
        }
    }
}

/// Resolved on-disk locations for the three models.
public struct ModelLocations: Sendable, Equatable {
    /// Staged directory whose name ends `parakeet-tdt-0.6b-v3`, as the v3 loader
    /// requires. Usually a read-only symlink to the user's real folder.
    public let parakeetDirectory: URL
    /// The real folder the staged path points at. Never written to.
    public let parakeetSourceDirectory: URL
    /// The text models are optional. When one is not installed this is where it
    /// was expected, so `status()` reports it missing and only text work fails.
    public let cleanupModelFile: URL
    public let summaryModelFile: URL

    public init(
        parakeetDirectory: URL,
        parakeetSourceDirectory: URL,
        cleanupModelFile: URL,
        summaryModelFile: URL
    ) {
        self.parakeetDirectory = parakeetDirectory
        self.parakeetSourceDirectory = parakeetSourceDirectory
        self.cleanupModelFile = cleanupModelFile
        self.summaryModelFile = summaryModelFile
    }

    /// FluidAudio's v3 loader rebuilds the path as *parent* plus exactly this
    /// name, so the staged folder must be named this and nothing else. A folder
    /// merely ending in it — `old-parakeet-tdt-0.6b-v3` — is rebuilt to a
    /// sibling that does not exist, and the load fails.
    static let requiredParakeetFolderName = "parakeet-tdt-0.6b-v3"

    /// Whether the pinned v3 loader will actually accept this folder.
    ///
    /// Asks FluidAudio itself rather than keeping a hand-written list beside it:
    /// v3 needs `JointDecisionv3.mlmodelc` and `parakeet_vocab.json` on top of
    /// the encoder/decoder/preprocessor, and a v2-shaped folder that satisfied a
    /// looser check would report ready and then fail on first use.
    static func loaderAcceptsParakeet(at directory: URL) -> Bool {
        AsrModels.modelsExist(at: directory, version: .v3)
    }

    /// The pieces a v3 folder must contain, for reporting which one is missing.
    /// The authoritative check is `loaderAcceptsParakeet(at:)`.
    static let parakeetRequiredEntries = [
        "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
        "JointDecisionv3.mlmodelc", "parakeet_vocab.json",
    ]

    /// Find the models under `modelsBaseDirectory` and stage the Parakeet folder
    /// under the app-owned staging directory. Throws only when speech is
    /// unusable: dictation must not depend on either text model.
    ///
    /// Staging is a symlink, not a copy: the weights are gigabytes the user
    /// already has on disk, and a link gives the loader the folder name it needs
    /// without touching the original.
    public static func resolve(
        modelsBaseDirectory: URL,
        stagingDirectory: URL
    ) throws -> ModelLocations {
        let fm = FileManager.default

        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: modelsBaseDirectory.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw RuntimeError.modelFolderUnreadable(
                modelsBaseDirectory, "no such folder, or it is not a folder")
        }

        let source = try findParakeetDirectory(under: modelsBaseDirectory, fileManager: fm)
        let staged = try stageParakeet(
            source: source, stagingDirectory: stagingDirectory, fileManager: fm)

        let cleanup = findModelFile(
            matching: "s1-mini", extension: "gguf", under: modelsBaseDirectory,
            expected: "s1-mini-q4_k_m.gguf", fileManager: fm)
        let summary = findModelFile(
            matching: "gemma-4-e4b", extension: "gguf", under: modelsBaseDirectory,
            expected: "gemma-4-E4B_q4_0-it.gguf", fileManager: fm)

        return ModelLocations(
            parakeetDirectory: staged,
            parakeetSourceDirectory: source,
            cleanupModelFile: cleanup,
            summaryModelFile: summary
        )
    }

    /// A folder is the Parakeet model if it holds the compiled Core ML pieces.
    /// Its name does not matter here — staging fixes the name.
    private static func findParakeetDirectory(
        under base: URL, fileManager fm: FileManager
    ) throws -> URL {
        // The loader rebuilds the path as parent + the exact v3 folder name, so
        // a candidate is only usable when it already carries that name. Anything
        // else is staged under the right name first and validated there.
        func looksLikeParakeet(_ url: URL) -> Bool {
            parakeetRequiredEntries.allSatisfy {
                fm.fileExists(atPath: url.appendingPathComponent($0).path)
            }
        }

        if looksLikeParakeet(base) { return base }

        let children =
            (try? fm.contentsOfDirectory(
                at: base, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []

        // Prefer an exactly-named folder when there is one, so a user who already
        // staged it the FluidAudio way gets their own layout back. Exact, not
        // suffix: see `requiredParakeetFolderName`. Then by path, so repeat
        // configures agree on the folder and keep warm models loaded.
        let sorted = children.sorted { a, b in
            let an = a.lastPathComponent == requiredParakeetFolderName
            let bn = b.lastPathComponent == requiredParakeetFolderName
            return an == bn ? a.path < b.path : an
        }
        for child in sorted where looksLikeParakeet(child) { return child }

        throw RuntimeError.modelMissing(
            role: "speech",
            expected:
                "a Parakeet v3 folder containing " + parakeetRequiredEntries.joined(separator: ", "),
            searched: base)
    }

    /// Give the loader a path ending `parakeet-tdt-0.6b-v3` without renaming or
    /// copying the user's folder.
    private static func stageParakeet(
        source: URL, stagingDirectory: URL, fileManager fm: FileManager
    ) throws -> URL {
        // Already named exactly right: use it where it sits, no staging needed.
        // A folder that merely ends in the name is NOT usable, because the loader
        // rebuilds parent + the exact name and would miss it.
        if source.lastPathComponent == requiredParakeetFolderName { return source }

        do {
            try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        } catch {
            throw RuntimeError.stagingFailed(stagingDirectory, error.localizedDescription)
        }

        let link = stagingDirectory.appendingPathComponent(requiredParakeetFolderName)

        // Reuse a correct existing link untouched.
        if let existing = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            if existing == source.path { return link }
            // Stale link. Removing a symlink removes the link, never the target,
            // so the user's model files are not at risk here.
            do { try fm.removeItem(at: link) } catch {
                throw RuntimeError.stagingFailed(link, error.localizedDescription)
            }
        } else if fm.fileExists(atPath: link.path) {
            // A real directory sits where the link belongs. Do not delete it —
            // it might be a user's own staged copy. Use it if it is valid.
            if loaderAcceptsParakeet(at: link) { return link }
            throw RuntimeError.stagingFailed(
                link, "a folder already exists here and does not contain the model")
        }

        do {
            try fm.createSymbolicLink(at: link, withDestinationURL: source)
        } catch {
            throw RuntimeError.stagingFailed(link, error.localizedDescription)
        }
        return link
    }

    /// The installed file, or the path it was expected at when there is none.
    private static func findModelFile(
        matching needle: String,
        extension ext: String,
        under base: URL,
        expected: String,
        fileManager fm: FileManager
    ) -> URL {
        // Two levels is enough for both the flat layout and the
        // models/<name>/<file>.gguf layout. Deeper than that is a wrong folder,
        // not a layout to guess at.
        var candidates: [URL] = []
        let roots =
            [base]
            + ((try? fm.contentsOfDirectory(
                at: base, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? [])

        for root in roots {
            let entries =
                (try? fm.contentsOfDirectory(
                    at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for entry in entries
            where entry.pathExtension.lowercased() == ext
                && entry.lastPathComponent.lowercased().contains(needle.lowercased()) {
                candidates.append(entry)
            }
        }

        return candidates.min { $0.path < $1.path } ?? base.appendingPathComponent(expected)
    }
}

/// What the runtime currently has.
public struct ModelStatus: Sendable, Equatable {
    public enum Availability: Sendable, Equatable {
        /// Not usable, with the reason spelled out for the user.
        case missing(String)
        /// On disk and validated, not yet loaded into memory.
        case available
        /// Loaded and warm.
        case loaded
    }

    public let speech: Availability
    public let cleanup: Availability
    public let summary: Availability
    public let locations: ModelLocations?

    public init(
        speech: Availability, cleanup: Availability, summary: Availability,
        locations: ModelLocations?
    ) {
        self.speech = speech
        self.cleanup = cleanup
        self.summary = summary
        self.locations = locations
    }

    public static let unconfigured = ModelStatus(
        speech: .missing("no models folder chosen"),
        cleanup: .missing("no models folder chosen"),
        summary: .missing("no models folder chosen"),
        locations: nil)

    public var isConfigured: Bool { locations != nil }

    /// Every model is at least present and validated.
    public var isReady: Bool {
        [speech, cleanup, summary].allSatisfy(Self.isPresent)
    }

    private static func isPresent(_ availability: Availability) -> Bool {
        switch availability {
        case .missing: return false
        case .available, .loaded: return true
        }
    }
}
