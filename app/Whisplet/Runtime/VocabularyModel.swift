import Foundation
import CryptoKit

enum VocabularyModel {
    // Preserve the upstream model card verbatim, including its license declarations.
    // Only explicit setup fetches model data.
    static let revision = "accdafd8cf8a2ff1cabe3c11e54416b405d409aa"
    static var directory: URL { AppPaths.models.appendingPathComponent("Vocabulary", isDirectory: true) }
    static var isInstalled: Bool { entries.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.local).path) } }
    static let entries: [(remote: String, local: String, sha256: String)] = [
        ("AudioEncoder.mlmodelc/analytics/coremldata.bin", "AudioEncoder.mlmodelc/analytics/coremldata.bin", "8906c823e9bb3bf6b16d9f0308f98cd70573526333ad85dd767dc3f9ae6b25fa"),
        ("AudioEncoder.mlmodelc/coremldata.bin", "AudioEncoder.mlmodelc/coremldata.bin", "a88b002b58193b4c31211754cdfdf220a85f9651dc61caf336ab84400cbc191a"),
        ("AudioEncoder.mlmodelc/metadata.json", "AudioEncoder.mlmodelc/metadata.json", "4f288bfe5cbe867ef1e592cdae33578b2fe59ada69182fc12209879558f985c2"),
        ("AudioEncoder.mlmodelc/model.mil", "AudioEncoder.mlmodelc/model.mil", "2f84ef93a69115e55f3b5d8ce695b3c937de1833d4d229620634fae967cd587e"),
        ("AudioEncoder.mlmodelc/weights/weight.bin", "AudioEncoder.mlmodelc/weights/weight.bin", "af0734b4a5d7465ad9e8bb170f0c53c5e6b91ebb75a9bdf88d3f59ae4ad6aebd"),
        ("MelSpectrogram.mlmodelc/analytics/coremldata.bin", "MelSpectrogram.mlmodelc/analytics/coremldata.bin", "22f2a8cba1de25c984050566b534a1d8caf22a82f9fe6c1c6f3149a0dd7e8ae3"),
        ("MelSpectrogram.mlmodelc/coremldata.bin", "MelSpectrogram.mlmodelc/coremldata.bin", "3a32ec67c76aa0aa2faef518413c311493e89aeb7fa11289fa4b8653ab8a160c"),
        ("MelSpectrogram.mlmodelc/metadata.json", "MelSpectrogram.mlmodelc/metadata.json", "5e11d21a65c02bcfc37db43e941978e5d60d59e0efeadfda08e41f33b4f835d3"),
        ("MelSpectrogram.mlmodelc/model.mil", "MelSpectrogram.mlmodelc/model.mil", "0a7cb5693b39667295218bac5c7c09053f6bcd4b32699a83d06ac35d14ac6b79"),
        ("MelSpectrogram.mlmodelc/weights/weight.bin", "MelSpectrogram.mlmodelc/weights/weight.bin", "0a89c055bfde9022029d3cc59a23e949385e063974460d8eaec3a7614c3eaaa8"),
        ("README.md", "MODEL-CARD.md", "1aa99e33e37d4d36f01f15b7d81f878a43a85210c184aebebf1f27d5a4c3b189"),
        ("tokenizer.json", "tokenizer.json", "9f7c517c0bf644b1b690ab037bab4d4c53aecd38e047e7154d011013ab9160db"),
        ("vocab.json", "vocab.json", "319d386eead79aadc80df9c3ecc8340d1a727efb7c02a8847eb940380dd61e1f"),
    ]
}

extension VocabularyModel {
    /// Only this explicit setup action uses the network. Inference loads a
    /// pinned local Core ML bundle and never enables ModelHub downloads.
    static func install(progress: @escaping @Sendable (String) async -> Void) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 900
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            await progress("Checking vocabulary model · file \(index + 1)/\(entries.count)")
            let target = directory.appendingPathComponent(entry.local)
            if FileManager.default.fileExists(atPath: target.path) {
                guard try digest(target) == entry.sha256 else {
                    throw RuntimeError.failed("A vocabulary model file failed its integrity check. Existing files were preserved.")
                }
                continue
            }
            await progress("Downloading vocabulary model · file \(index + 1)/\(entries.count)")
            let source = URL(string: "https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml/resolve/\(revision)/\(entry.remote)")!
            let (temporary, response) = try await session.download(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200, try digest(temporary) == entry.sha256 else {
                throw RuntimeError.failed("The vocabulary model download failed its integrity check. Try setup again.")
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: temporary, to: target)
        }
    }
    private static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
