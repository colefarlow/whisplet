import CryptoKit
import Foundation
import os

/// The pinned downloads Whisplet offers. Raw values match the manifest's roles.
enum ModelPack: String, CaseIterable, Sendable {
    case speech, compact, cleanup, summary

    var role: RuntimeModel.Role {
        switch self {
        case .speech, .compact: return .recogniser
        case .cleanup: return .cleanup
        case .summary: return .summaries
        }
    }

    /// The exact download size, from the bundled manifest. Zero without one.
    var bytes: Int64 { ModelDownloads.assets(for: self).reduce(0) { $0 + $1.bytes } }
}

/// Downloads a pinned model into hidden staging, verifies every byte, and only
/// then hands it to `ModelInventory` to replace the role's current model.
/// Nothing here runs unless the user asks for it.
enum ModelDownloads {
    fileprivate struct Asset: Codable, Sendable {
        let role: String
        let path: String
        let url: URL
        let bytes: Int64
        let sha256: String
    }

    /// The runtime's v3 loader accepts this folder name and no other.
    private static let speechFolder = "parakeet-tdt-0.6b-v3"
    /// Tells the 4-bit encoder apart from the standard one once installed.
    private static let compactMarker = ".whisplet-compact"
    /// What the runtime needs before dictation can work.
    private static let speechPieces = ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
                                       "JointDecisionv3.mlmodelc", "parakeet_vocab.json"]
    private static let busy = OSAllocatedUnfairLock(initialState: false)

    private static let manifest: [Asset] = Bundle.main.url(forResource: "model-manifest", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode([Asset].self, from: $0) } ?? []

    /// Compact is the standard speech model with only its encoder swapped.
    fileprivate static func assets(for pack: ModelPack) -> [Asset] {
        let own = manifest.filter { $0.role == pack.rawValue }
        guard pack == .compact, !own.isEmpty else { return own }
        return manifest.filter { $0.role == ModelPack.speech.rawValue && !$0.path.hasPrefix("Encoder.mlmodelc/") } + own
    }

    /// Whether this pack is the role's current model. Imported models count, but
    /// a speech folder with pieces missing does not: it could not dictate.
    static func installed(_ pack: ModelPack) -> Bool {
        guard let location = ModelInventory.scan().first(where: { $0.role == pack.role })?.location else { return false }
        guard pack.role == .recogniser else { return true }
        func has(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: location.appendingPathComponent(name).path)
        }
        return speechPieces.allSatisfy(has) && has(compactMarker) == (pack == .compact)
    }

    /// Standard and Compact share one role, so never remove one for the other.
    static func remove(_ pack: ModelPack) throws {
        guard installed(pack) else { throw RuntimeError.failed("That model is not installed.") }
        try ModelInventory.remove(pack.role)
    }

    static func install(_ pack: ModelPack,
                        progress: @escaping @Sendable (Double, String) async -> Void) async throws {
        if pack == .compact {
            guard #available(macOS 15, *) else { throw RuntimeError.failed("The Compact speech model needs macOS 15 or later.") }
        }
        let assets = Self.assets(for: pack)
        let isSpeech = pack.role == .recogniser
        let complete = isSpeech
            ? speechPieces.allSatisfy { piece in assets.contains { $0.path == piece || $0.path.hasPrefix(piece + "/") } }
            : assets.contains { $0.path.hasSuffix(".gguf") }
        guard complete else { throw RuntimeError.failed("The model list is missing from this copy of Whisplet. Reinstall Whisplet.") }

        guard busy.withLock({ running in
            defer { running = true }
            return !running
        }) else { throw RuntimeError.failed("A model download is already running.") }
        defer { busy.withLock { $0 = false } }

        // Beside Models, not inside it, so no scan or import can touch a partial
        // download. Verified files stay here after a failure and are reused.
        let manager = FileManager.default
        let staging = AppPaths.root.appendingPathComponent(".ModelDownloads/\(pack.rawValue)", isDirectory: true)
        let payload = staging.appendingPathComponent(isSpeech ? speechFolder : "files", isDirectory: true)
        try manager.createDirectory(at: payload, withIntermediateDirectories: true)
        try checkSpace(for: assets, in: payload)

        let total = assets.reduce(Int64(0)) { $0 + $1.bytes }
        var completed: Int64 = 0
        for asset in assets {
            try Task.checkCancellation()
            let target = payload.appendingPathComponent(asset.path)
            if size(target) == asset.bytes {
                await progress(Double(completed) / Double(total), "Checking files already downloaded")
            }
            if try !verify(target, asset) {
                try? manager.removeItem(at: target)
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let resume = staging.appendingPathComponent("\(asset.sha256).resume")
                var lastStep = -1
                for try await received in ModelFileDownload.start(asset.url, to: target, resume: resume) {
                    let done = min(total, completed + received)
                    let step = Int(Double(done) / Double(total) * 1000)
                    guard step != lastStep else { continue }
                    lastStep = step
                    await progress(Double(done) / Double(total),
                                   "Downloading \(formattedBytes(done)) of \(formattedBytes(total))")
                }
                // A cancelled stream ends quietly, so ask before trusting it.
                try Task.checkCancellation()
                await progress(Double(completed + asset.bytes) / Double(total), "Verifying the download")
                guard try verify(target, asset) else {
                    try? manager.removeItem(at: target)
                    throw RuntimeError.failed("The download did not pass its integrity check. Your current model was not changed. Try again.")
                }
            }
            completed += asset.bytes
        }

        if pack == .compact { try Data().write(to: payload.appendingPathComponent(compactMarker)) }
        try keepNotices(assets, from: payload, for: pack)
        try Task.checkCancellation()
        await progress(1, "Installing")
        let model = isSpeech ? payload : payload.appendingPathComponent(assets.first { $0.path.hasSuffix(".gguf") }!.path)
        try ModelInventory.install(model, for: pack.role)
        try? manager.removeItem(at: staging)
        await progress(1, "Installed and verified")
    }

    /// Licences, model cards and pinned sources, kept outside the Models folder.
    private static func keepNotices(_ assets: [Asset], from payload: URL, for pack: ModelPack) throws {
        let folder = AppPaths.root.appendingPathComponent("Model Notices/\(pack.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for asset in assets where ["LICENSE", "NOTICE", "README.md"].contains(asset.path) {
            try Data(contentsOf: payload.appendingPathComponent(asset.path))
                .write(to: folder.appendingPathComponent(asset.path), options: .atomic)
        }
        try JSONEncoder().encode(assets).write(to: folder.appendingPathComponent("sources.json"), options: .atomic)
    }

    private static func checkSpace(for assets: [Asset], in payload: URL) throws {
        let missing = assets.filter { size(payload.appendingPathComponent($0.path)) != $0.bytes }.reduce(Int64(0)) { $0 + $1.bytes }
        let volume = try payload.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeSupportsFileCloningKey])
        // Activation copies the staged model, which is free only on a cloning volume.
        let copy = volume.volumeSupportsFileCloning == true ? 0 : assets.reduce(Int64(0)) { $0 + $1.bytes }
        let needed = missing + copy + 250_000_000
        if let free = volume.volumeAvailableCapacityForImportantUsage, free > 0, free < needed {
            throw RuntimeError.failed("This download needs \(formattedBytes(needed)) free, and this Mac has \(formattedBytes(free)).")
        }
    }

    private static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
    }

    private static func verify(_ url: URL, _ asset: Asset) throws -> Bool {
        guard size(url) == asset.bytes else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        // The pool keeps a 5 GB file from piling up in memory as it is read.
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1_048_576), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) { try Task.checkCancellation() }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == asset.sha256
    }
}

/// One file download, reported as a stream of bytes received so far. Ending the
/// stream early cancels the transfer and keeps what is needed to resume it.
private final class ModelFileDownload: NSObject, URLSessionDownloadDelegate, Sendable {
    private let target: URL
    private let resume: URL
    private let updates: AsyncThrowingStream<Int64, Error>.Continuation

    private init(target: URL, resume: URL, updates: AsyncThrowingStream<Int64, Error>.Continuation) {
        self.target = target
        self.resume = resume
        self.updates = updates
    }

    static func start(_ url: URL, to target: URL, resume: URL) -> AsyncThrowingStream<Int64, Error> {
        let (stream, updates) = AsyncThrowingStream<Int64, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let delegate = ModelFileDownload(target: target, resume: resume, updates: updates)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        // Resume data is used once, so a stale copy cannot fail every retry.
        let saved = try? Data(contentsOf: resume)
        try? FileManager.default.removeItem(at: resume)
        let task = saved.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: url)
        updates.onTermination = { reason in
            if case .cancelled = reason { task.cancel(byProducingResumeData: { try? $0?.write(to: resume, options: .atomic) }) }
        }
        task.resume()
        session.finishTasksAndInvalidate()
        return stream
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        updates.yield(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // 206 is a resumed transfer. The hash check decides whether it is whole.
        guard let status = (downloadTask.response as? HTTPURLResponse)?.statusCode, status == 200 || status == 206 else {
            updates.finish(throwing: RuntimeError.failed("The model download failed. Your current model was not changed. Try again."))
            return
        }
        // The file is gone once this returns, so it has to move now.
        do { try FileManager.default.moveItem(at: location, to: target) } catch { updates.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let data = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? data.write(to: resume, options: .atomic)
        }
        updates.finish(throwing: error)
    }
}
