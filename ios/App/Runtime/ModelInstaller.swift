import CryptoKit
import Foundation

enum IOSRuntimeError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

struct ModelAsset: Codable, Sendable {
    let role: String
    let path: String
    let url: URL
    let bytes: Int64
    let sha256: String
}

/// What a person can install. Standard (`speech`) and Compact are one speech
/// model with different encoders, so installing either replaces the other.
enum PhoneModelPack: String, CaseIterable, Sendable {
    case speech, compact, cleanup

    /// The full size of the pack, from the pinned manifest.
    var bytes: Int64 { assets.reduce(0) { $0 + $1.bytes } }

    /// Compact's 4-bit encoder uses Core ML operations added in iOS 18.
    var isSupported: Bool {
        guard self == .compact else { return true }
        if #available(iOS 18, macOS 15, *) { return !assets.isEmpty }
        return false
    }

    var assets: [ModelAsset] {
        let own = ModelInstaller.manifest.filter { $0.role == rawValue }
        guard self == .compact, !own.isEmpty else { return own }
        return ModelInstaller.manifest.filter { $0.role == "speech" && !$0.path.hasPrefix("Encoder.mlmodelc/") } + own
    }
}

actor ModelInstaller {
    static let manifest: [ModelAsset] = Bundle.main.url(forResource: "model-manifest", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode([ModelAsset].self, from: $0) } ?? []

    nonisolated let root: URL
    private var installing = false

    init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WhispletModels", isDirectory: true)
    }

    /// The folder in use for a role. Compact is used whenever it is installed.
    nonisolated func directory(_ role: String) -> URL {
        folder(role != "speech" ? .cleanup : isReady(.compact) ? .compact : .speech)
    }

    /// Whether a role can be used. Either speech pack will do.
    nonisolated func isInstalled(_ role: String) -> Bool {
        role == "speech" ? isReady(.compact) || isReady(.speech) : isReady(.cleanup)
    }

    nonisolated func isReady(_ pack: PhoneModelPack) -> Bool { Self.isComplete(folder(pack), pack) }

    /// The speech pack this person chose, even if its files now need repair.
    nonisolated var chosenSpeech: PhoneModelPack {
        FileManager.default.fileExists(atPath: folder(.compact).path) ? .compact : .speech
    }

    private nonisolated func folder(_ pack: PhoneModelPack) -> URL {
        switch pack {
        case .speech: root.appendingPathComponent("parakeet-tdt-0.6b-v3", isDirectory: true)
        // FluidAudio loads only from a folder with this exact name.
        case .compact: root.appendingPathComponent("compact/parakeet-tdt-0.6b-v3", isDirectory: true)
        case .cleanup: root.appendingPathComponent("s1-mini", isDirectory: true)
        }
    }

    private nonisolated func staging(_ pack: PhoneModelPack) -> URL {
        root.appendingPathComponent("Staging/\(pack.rawValue)", isDirectory: true)
    }

    private static func isComplete(_ folder: URL, _ pack: PhoneModelPack) -> Bool {
        let selected = pack.assets
        guard !selected.isEmpty,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("verified.json").path)
        else { return false }
        return selected.allSatisfy {
            let values = try? folder.appendingPathComponent($0.path).resourceValues(forKeys: [.fileSizeKey])
            return Int64(values?.fileSize ?? -1) == $0.bytes
        }
    }

    /// Downloads and verifies a pack beside the installed one, which stays untouched and in use.
    /// Files already verified, here or in an installed pack, are not downloaded again.
    func stage(_ pack: PhoneModelPack, progress: @escaping @MainActor (Double, String) -> Void) async throws {
        try begin()
        defer { installing = false }
        guard pack.isSupported else { throw IOSRuntimeError.message("This model is not available on this iPhone.") }
        let selected = pack.assets
        guard !selected.isEmpty else { throw IOSRuntimeError.message("The model manifest is missing. Reinstall Whisplet.") }
        let files = FileManager.default
        let staged = staging(pack)
        try files.createDirectory(at: staged, withIntermediateDirectories: true)
        var managed = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try managed.setResourceValues(values)

        let installed = pack == .cleanup ? [folder(.cleanup)] : [folder(.compact), folder(.speech)]
        var missing: [ModelAsset] = []
        for asset in selected {
            await progress(0, "Checking \(asset.path)")
            let target = staged.appendingPathComponent(asset.path)
            if try Self.verify(target, asset: asset) { continue }
            if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let copy = try installed.map({ $0.appendingPathComponent(asset.path) }).first(where: { try Self.verify($0, asset: asset) }) {
                try files.copyItem(at: copy, to: target)
            } else {
                missing.append(asset)
            }
        }

        let needed = missing.reduce(Int64(0)) { $0 + $1.bytes }
        let capacity = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if needed > 0, let free = capacity?.volumeAvailableCapacityForImportantUsage, free < needed + 100_000_000 {
            let size = ByteCountFormatter.string(fromByteCount: needed + 100_000_000, countStyle: .file)
            throw IOSRuntimeError.message("This download needs \(size) of free space. Make room on this iPhone, then try again.")
        }
        var completed = pack.bytes - needed
        for asset in missing {
            try Task.checkCancellation()
            await progress(Double(completed) / Double(max(1, pack.bytes)), "Downloading \(asset.path)")
            let (temporary, response) = try await URLSession.shared.download(from: asset.url)
            defer { try? files.removeItem(at: temporary) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw IOSRuntimeError.message("The model download failed. Try again when connected.")
            }
            guard try Self.verify(temporary, asset: asset) else {
                throw IOSRuntimeError.message("The downloaded model did not pass its integrity check. Please retry.")
            }
            try files.moveItem(at: temporary, to: staged.appendingPathComponent(asset.path))
            completed += asset.bytes
            await progress(Double(completed) / Double(max(1, pack.bytes)), "Verified \(asset.path)")
        }
        try Task.checkCancellation()
        try JSONEncoder().encode(selected).write(to: staged.appendingPathComponent("verified.json"), options: .atomic)
    }

    /// Puts a staged pack in use, then removes the speech pack it replaces.
    /// Call only while nothing is loading or using these models.
    func activate(_ pack: PhoneModelPack) throws {
        try begin()
        defer { installing = false }
        let files = FileManager.default
        let staged = staging(pack), target = folder(pack)
        guard Self.isComplete(staged, pack) else { throw IOSRuntimeError.message("The model download is not complete. Please retry.") }
        if files.fileExists(atPath: target.path) {
            _ = try files.replaceItemAt(target, withItemAt: staged)
        } else {
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: staged, to: target)
        }
        switch pack {
        // Compact is used while it is there, so removing it is what switches to Standard.
        case .speech: try retire(.compact)
        // Compact is already in use. A Standard folder that will not go only costs space.
        case .compact: try? retire(.speech)
        case .cleanup: break
        }
    }

    /// Removes one pack and any unfinished download of it.
    func remove(_ pack: PhoneModelPack) throws {
        try begin()
        defer { installing = false }
        try retire(pack)
    }

    private func begin() throws {
        guard !installing else { throw IOSRuntimeError.message("A model download is already running.") }
        installing = true
    }

    /// Renames before deleting, so a pack is never left in place half removed.
    private func retire(_ pack: PhoneModelPack) throws {
        let files = FileManager.default
        try? files.removeItem(at: staging(pack))
        let retired = root.appendingPathComponent("Retired", isDirectory: true)
        try? files.removeItem(at: retired)
        guard files.fileExists(atPath: folder(pack).path) else { return }
        try files.moveItem(at: folder(pack), to: retired)
        try? files.removeItem(at: retired)
    }

    /// False for a missing or wrong file. Throws only when cancelled or unreadable.
    private static func verify(_ url: URL, asset: ModelAsset) throws -> Bool {
        try Task.checkCancellation()
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, Int64(size) == asset.bytes else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == asset.sha256
    }
}
