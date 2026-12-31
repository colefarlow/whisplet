import Foundation
import CryptoKit

enum MeetingSpeakerModel {
    static let revision = "ae9a27ab45dc0aa3abede7d2d6bad2b7a69aa6d1"
    static var directory: URL { AppPaths.models.appendingPathComponent("MeetingSpeakers", isDirectory: true) }
    static var modelURL: URL { directory.appendingPathComponent("SortformerEfficient_v2.1.mlmodelc", isDirectory: true) }
    static var isInstalled: Bool { entries.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.local).path) } }
    static let entries: [(remote: String, local: String, sha256: String)] = [
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/analytics/coremldata.bin", "SortformerEfficient_v2.1.mlmodelc/analytics/coremldata.bin", "d9c8cdb7920a8cde325b65fe0050881e855978b9afca8d5ea0cd8966108ba294"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/coremldata.bin", "SortformerEfficient_v2.1.mlmodelc/coremldata.bin", "d0c9ea7b29262716c9d4f7394749a2137117c2de3222d734486bc6a38729a546"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model0/analytics/coremldata.bin", "SortformerEfficient_v2.1.mlmodelc/model0/analytics/coremldata.bin", "5a8281049b2a65a3be541cfd9f949e84b8fe1c5251ce90e46da1626fed54e58a"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model0/coremldata.bin", "SortformerEfficient_v2.1.mlmodelc/model0/coremldata.bin", "e086ac5d7f62a609bf99dcbcd3ea15b5556809efbed3126b7b1ccf334d423db9"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model0/model.mil", "SortformerEfficient_v2.1.mlmodelc/model0/model.mil", "25a413581ff339d7d6bd559a4a661180ab2d2de3fa403167fe0e1a6694eff65b"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model0/weights/0-weight.bin", "SortformerEfficient_v2.1.mlmodelc/model0/weights/0-weight.bin", "88a98803e35186b1dfb41d7f748f7cee5093bb6efeb117f56953c17549792fa4"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model1/analytics/coremldata.bin", "SortformerEfficient_v2.1.mlmodelc/model1/analytics/coremldata.bin", "5a8281049b2a65a3be541cfd9f949e84b8fe1c5251ce90e46da1626fed54e58a"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model1/coremldata.bin", "SortformerEfficient_v2.1.mlmodelc/model1/coremldata.bin", "9e3387e6ed75af549a6c808e58dfde703eb9fb5f1f4acfa1ce059f5f6adbf972"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model1/model.mil", "SortformerEfficient_v2.1.mlmodelc/model1/model.mil", "368569bbbde442db3659c7588050ba97456d78cd5d179d846bf045bbed8e6c34"),
        ("v3/palettized/SortformerEfficient_v2.1.mlmodelc/model1/weights/1-weight.bin", "SortformerEfficient_v2.1.mlmodelc/model1/weights/1-weight.bin", "7766269c5ef74805498d3dda004ef7e0d16ae80efd2e034e44c0dd1735672e31"),
        ("README.md", "MODEL-CARD.md", "4d5a11e00bc9c62688d9622915a10ee0b56f65f86106c186bf78b576a6e9ff02"),
    ]

    /// The offline pyannote community-1 models (CC-BY-4.0, 21.6 MB) that tell any
    /// number of voices apart. Optional: only "Separate more speakers" uses them.
    /// FluidAudio loads them from this folder by name and accepts it offline only
    /// with a marker naming the revision, written once every file is verified.
    static let voiceRevision = "df2625ac79a7ac6b65ad868fee6d80f320da4232"
    static var voiceMarker: URL { directory.appendingPathComponent("speaker-diarization/.fluidaudio-revision") }
    static var moreSpeakersReady: Bool {
        (try? String(contentsOf: voiceMarker, encoding: .utf8)) == voiceRevision
            && voiceEntries.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.local).path) }
    }
    static let voiceEntries: [(remote: String, local: String, sha256: String)] = [
        ("Embedding.mlmodelc/analytics/coremldata.bin", "speaker-diarization/Embedding.mlmodelc/analytics/coremldata.bin", "8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682"),
        ("Embedding.mlmodelc/coremldata.bin", "speaker-diarization/Embedding.mlmodelc/coremldata.bin", "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004"),
        ("Embedding.mlmodelc/metadata.json", "speaker-diarization/Embedding.mlmodelc/metadata.json", "1854371eb6b438fb8aeac96afb45c999af7902581c06afdfcd7ff3cb1ce66be5"),
        ("Embedding.mlmodelc/model.mil", "speaker-diarization/Embedding.mlmodelc/model.mil", "22fa958aef72a561c21f874a07cbdcd30fdf40ee961c0bc2fb67c119273b46d3"),
        ("Embedding.mlmodelc/weights/weight.bin", "speaker-diarization/Embedding.mlmodelc/weights/weight.bin", "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b"),
        ("FBank.mlmodelc/analytics/coremldata.bin", "speaker-diarization/FBank.mlmodelc/analytics/coremldata.bin", "0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a"),
        ("FBank.mlmodelc/coremldata.bin", "speaker-diarization/FBank.mlmodelc/coremldata.bin", "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759"),
        ("FBank.mlmodelc/metadata.json", "speaker-diarization/FBank.mlmodelc/metadata.json", "2623785f5d186893b82d01e84aa33a7704ef763c3309e02055f22dc9d871ce9a"),
        ("FBank.mlmodelc/model.mil", "speaker-diarization/FBank.mlmodelc/model.mil", "27aaeb21569e81bdbe2eef87789f50a37cfea800039bd134448a9417de2f30ed"),
        ("FBank.mlmodelc/weights/weight.bin", "speaker-diarization/FBank.mlmodelc/weights/weight.bin", "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36"),
        ("LICENSE", "speaker-diarization/LICENSE", "736763bf08829e36266b8a3bebcc041ac68575424e976490671a7e6b43a525cf"),
        ("NOTICE.md", "speaker-diarization/NOTICE.md", "0964a66893fa5c3a574758257d30d2944669f44eeed5784b30ec3bab902012b3"),
        ("PldaRho.mlmodelc/analytics/coremldata.bin", "speaker-diarization/PldaRho.mlmodelc/analytics/coremldata.bin", "8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7"),
        ("PldaRho.mlmodelc/coremldata.bin", "speaker-diarization/PldaRho.mlmodelc/coremldata.bin", "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418"),
        ("PldaRho.mlmodelc/metadata.json", "speaker-diarization/PldaRho.mlmodelc/metadata.json", "b314cf25a93e46b4076883a6f5a2f8848b73c3851bd9d36074d067f35a1c7945"),
        ("PldaRho.mlmodelc/model.mil", "speaker-diarization/PldaRho.mlmodelc/model.mil", "83aee2e5310d19b5f202aea97d07a0e12102556d1b32ef3ed08b36f7f9725041"),
        ("PldaRho.mlmodelc/weights/weight.bin", "speaker-diarization/PldaRho.mlmodelc/weights/weight.bin", "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36"),
        ("Segmentation.mlmodelc/analytics/coremldata.bin", "speaker-diarization/Segmentation.mlmodelc/analytics/coremldata.bin", "64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb"),
        ("Segmentation.mlmodelc/coremldata.bin", "speaker-diarization/Segmentation.mlmodelc/coremldata.bin", "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc"),
        ("Segmentation.mlmodelc/metadata.json", "speaker-diarization/Segmentation.mlmodelc/metadata.json", "88dbf0b07208fe142e1729c2b4c974ad3599fcb2ae5d5f18fce782b225384124"),
        ("Segmentation.mlmodelc/model.mil", "speaker-diarization/Segmentation.mlmodelc/model.mil", "d37e4ce30b406a6b34f765f769b9baed3178cc0c2b2e299c641daa43a052dd3f"),
        ("Segmentation.mlmodelc/weights/weight.bin", "speaker-diarization/Segmentation.mlmodelc/weights/weight.bin", "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2"),
        ("plda-parameters.json", "speaker-diarization/plda-parameters.json", "38ee28d4269c076cef254ee760bbd811f0738a92e0f01f9699ad372828c5de8f")
    ]
}

extension MeetingSpeakerModel {
    /// Only these two explicit setup actions use the network. Inference loads
    /// pinned local Core ML bundles and never enables ModelHub downloads.
    /// Installing again checks every file and replaces only damaged or missing ones.
    static func install(progress: @escaping @Sendable (String) async -> Void) async throws {
        try await fetch(entries, from: "diar-streaming-sortformer-coreml/resolve/\(revision)", repairs: true, progress: progress)
    }

    /// Deletes only the files `install` writes, then the folders that leaves empty.
    /// The "Separate more speakers" models beside them are kept.
    static func remove() throws {
        for entry in entries {
            let file = directory.appendingPathComponent(entry.local)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        let folders = Set(entries.flatMap { entry -> [String] in
            let parts = Array(entry.local.split(separator: "/").dropLast())
            return parts.indices.map { parts[...$0].joined(separator: "/") }
        })
        // Deepest first. `rmdir` refuses a folder that still holds anything.
        for folder in folders.sorted(by: { $0.count > $1.count }) { rmdir(directory.appendingPathComponent(folder).path) }
    }

    static func installMoreSpeakers(progress: @escaping @Sendable (String) async -> Void) async throws {
        try await fetch(voiceEntries, from: "speaker-diarization-coreml/resolve/\(voiceRevision)", progress: progress)
        try Data(voiceRevision.utf8).write(to: voiceMarker, options: .atomic)
    }

    private static func fetch(_ entries: [(remote: String, local: String, sha256: String)], from repository: String,
                              repairs: Bool = false,
                              progress: @escaping @Sendable (String) async -> Void) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 900
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            await progress("Checking speaker model · file \(index + 1)/\(entries.count)")
            let target = directory.appendingPathComponent(entry.local)
            let exists = FileManager.default.fileExists(atPath: target.path)
            if exists {
                if try digest(target) == entry.sha256 { continue }
                guard repairs else {
                    throw RuntimeError.failed("A speaker model file failed its integrity check. Existing files were preserved.")
                }
            }
            await progress("Downloading speaker model · file \(index + 1)/\(entries.count)")
            let source = URL(string: "https://huggingface.co/FluidInference/\(repository)/\(entry.remote)")!
            let (temporary, response) = try await session.download(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200, try digest(temporary) == entry.sha256 else {
                throw RuntimeError.failed("The speaker model download failed its integrity check. Try setup again.")
            }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if exists { _ = try FileManager.default.replaceItemAt(target, withItemAt: temporary) }
            else { try FileManager.default.moveItem(at: temporary, to: target) }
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
