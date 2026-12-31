import AVFoundation
import Foundation
import FluidAudio

/// Parakeet v3 transcription, in-process via FluidAudio / Core ML.
///
/// Being an actor is not enough on its own: `load` and `transcribe` both suspend,
/// and a second caller arriving during either suspension would otherwise start a
/// second full Core ML load and then use the same `AsrManager` concurrently.
/// Two mechanisms prevent that. Loading is single-flight — the in-progress load
/// is held as a `Task` and late callers await that same task instead of starting
/// their own. Running is serialized by a FIFO gate, so the manager is used by one
/// caller at a time.
///
/// Core ML inference is not interruptible, so this engine's job is to be correct
/// and serialized; deciding whether a finished result may be published belongs to
/// `LocalInferenceRuntime`.
actor SpeechEngine {
    /// Accept short answers down to 50 ms; inference receives silence padding.
    static let minimumSamples = SpeechCoverage.minimumSamples
    static let sampleRate = 16_000.0

    private var models: AsrModels?
    private var manager: AsrManager?
    private var modelsDirectory: URL?
    /// Load cost of the current models, reported once on the first operation
    /// that paid for it.
    private var pendingLoadMs: Double?
    /// The load currently in flight, if any. Late callers await this rather than
    /// starting a duplicate. `Task` is a value type, so it is paired with a token
    /// to tell one load apart from the next.
    private var loadInFlight: (token: UInt64, task: Task<Void, Error>)?
    private var nextLoadToken: UInt64 = 0
    /// Bumped whenever the loaded model set is torn down, so a load that was
    /// suspended across an `unload()` cannot install stale models afterwards.
    private var epoch: UInt64 = 0
    /// Serializes use of the one shared `AsrManager`.
    private let runGate = OperationGate()

    var isLoaded: Bool { manager != nil }

    /// Load the model set, or return immediately if the same folder is already
    /// loaded.
    ///
    /// The load cost is recorded here and nowhere else, and is handed out by
    /// `takeLoadCost()` exactly once. Reporting it twice would make a warm
    /// transcription look like it paid for a cold load it did not.
    func load(from directory: URL) async throws {
        if manager != nil, modelsDirectory == directory { return }

        // Single-flight: if a load is already running, wait for it instead of
        // starting a second one. Without this, two dictations that overlap on a
        // cold start each pay the full Core ML load.
        if let existing = loadInFlight {
            try? await existing.task.value
            // The load we waited on may have been for a different folder.
            if manager != nil, modelsDirectory == directory { return }
        }

        nextLoadToken &+= 1
        let loadToken = nextLoadToken
        let task = Task<Void, Error> { [epochAtStart = epoch] in
            try await self.performLoad(from: directory, epoch: epochAtStart)
        }
        loadInFlight = (loadToken, task)
        defer { if loadInFlight?.token == loadToken { loadInFlight = nil } }
        try await task.value
    }

    private func performLoad(from directory: URL, epoch epochAtStart: UInt64) async throws {
        // Offline-only. Set before any FluidAudio loader is touched, per the
        // ModelHub.offlineMode contract. This also disables the
        // delete-cache-and-redownload fallback inside ModelHub.loadModels, so a
        // failed load can never wipe the user's weights.
        ModelHub.offlineMode = true

        let start = DispatchTime.now()
        let loaded: AsrModels
        let asrManager: AsrManager
        do {
            loaded = try await AsrModels.load(
                from: directory,
                configuration: AsrModels.defaultConfiguration(),
                version: .v3
            )
            asrManager = AsrManager()
            try await asrManager.loadModels(loaded)
        } catch {
            throw RuntimeError.speechModelLoadFailed("\(error)")
        }

        // Identity recheck after the awaits above. If the engine was unloaded
        // while this load was suspended — a reconfigure or a shutdown — these
        // models belong to a session that no longer exists and must not be
        // installed.
        guard epochAtStart == epoch else { throw RuntimeError.cancelled }

        self.models = loaded
        self.manager = asrManager
        self.modelsDirectory = directory
        pendingLoadMs = Self.elapsedMs(since: start)
    }

    /// The cost of the most recent real load, or nil if it has already been
    /// reported or no load happened. Consuming clears it.
    func takeLoadCost() -> Double? {
        defer { pendingLoadMs = nil }
        return pendingLoadMs
    }

    /// Transcribe 16 kHz mono samples.
    func transcribe(samples: [Float], modelsDirectory directory: URL) async throws
        -> TranscriptionResult {
        try Self.validate(samples: samples)
        return try await run(modelsDirectory: directory, audioSeconds: Double(samples.count) / Self.sampleRate, coverageSamples: samples) {
            manager, state in
            var state = state
            return (try await manager.transcribe(SpeechCoverage.padded(samples), decoderState: &state), state)
        }
    }

    /// Transcribe an audio file. Present for headless tests and re-processing a
    /// saved recording; live dictation uses the sample overload.
    func transcribe(fileURL: URL, modelsDirectory directory: URL) async throws
        -> TranscriptionResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw RuntimeError.audioInvalid("no file at \(fileURL.path)")
        }
        let seconds = Self.durationSeconds(fileURL)
        // Check saved dictation up to 15 minutes in memory (57.6 MB of 16 kHz
        // Float samples). Longer files preserve FluidAudio's disk-backed path
        // and explicitly report that coverage could not be checked.
        if seconds > 15 * 60 {
            let result = try await run(modelsDirectory: directory, audioSeconds: seconds, coverageSamples: []) { manager, state in
                var state = state
                return (try await manager.transcribe(fileURL, decoderState: &state), state)
            }
            return result
        }
        // Share validation, short-input padding and coverage checks with live audio.
        let samples = try AudioConverter().resampleAudioFile(fileURL)
        return try await transcribe(samples: samples, modelsDirectory: directory)
    }

    private func run(
        modelsDirectory directory: URL,
        audioSeconds: Double,
        coverageSamples: [Float],
        body: (AsrManager, TdtDecoderState) async throws -> (ASRResult, TdtDecoderState)
    ) async throws -> TranscriptionResult {
        try await load(from: directory)

        // One caller at a time from here on: the manager and its decoder state
        // are shared, and Core ML inference is not reentrant.
        await runGate.acquire()
        do {
            let result = try await runLocked(
                modelsDirectory: directory, audioSeconds: audioSeconds, coverageSamples: coverageSamples, body: body)
            await runGate.release()
            return result
        } catch {
            await runGate.release()
            throw error
        }
    }

    private func runLocked(
        modelsDirectory directory: URL,
        audioSeconds: Double,
        coverageSamples: [Float],
        body: (AsrManager, TdtDecoderState) async throws -> (ASRResult, TdtDecoderState)
    ) async throws -> TranscriptionResult {
        // Rechecked inside the gate: waiting for our turn is itself a suspension,
        // and the engine may have been unloaded while we waited.
        guard let manager, modelsDirectory == directory else {
            throw RuntimeError.speechModelLoadFailed("models were unloaded before this ran")
        }

        // Fresh decoder state per utterance. Each dictation is independent, not
        // a continuation of the last one — reusing state leaks the previous
        // utterance's context into this transcript.
        let state: TdtDecoderState
        do {
            state = try TdtDecoderState(decoderLayers: AsrModelVersion.v3.decoderLayers)
        } catch {
            throw RuntimeError.speechModelLoadFailed("decoder state: \(error)")
        }

        let start = DispatchTime.now()
        let result: ASRResult
        do {
            (result, _) = try await body(manager, state)
        } catch {
            // A failure here is the engine failing, not the caller handing us bad
            // audio — the audio was validated before we got this far.
            throw RuntimeError.speechModelLoadFailed("transcription failed: \(error)")
        }
        var text = result.text
        var confidence = result.confidence
        var words = buildWordTimings(from: result.tokenTimings ?? []).map {
            SpeechWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
        var warnings: [String] = []
        var recoverySegments: [SpeechRecoverySegment] = []
        let suspicious = SpeechCoverage.suspiciousRegions(samples: coverageSamples, words: words)
        if coverageSamples.isEmpty {
            warnings.append("Audio coverage was not checked for this long file. Review the transcript for missing words.")
        }
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let retries = empty && audioSeconds <= SpeechCoverage.maximumRetrySeconds
            ? [SpeechCoverage.Region(start: 0, end: audioSeconds)]
            : SpeechCoverage.retryRegions(suspicious, audioSeconds: audioSeconds)
        for region in retries {
            guard !Task.isCancelled else { throw RuntimeError.cancelled }
            let lower = max(0, Int(region.start * Self.sampleRate))
            let upper = min(coverageSamples.count, Int(region.end * Self.sampleRate))
            guard lower < upper else { continue }
            do {
                var retryState = try TdtDecoderState(decoderLayers: AsrModelVersion.v3.decoderLayers)
                let retry = try await manager.transcribe(
                    SpeechCoverage.padded(Array(coverageSamples[lower..<upper])), decoderState: &retryState)
                // Whole-utterance replacement has no overlap or ordering ambiguity.
                // Partial results cannot safely reconstruct original punctuation or
                // resolve conflicting words. Preserve the original for review.
                if empty && region.start == 0 && region.end == audioSeconds && !retry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = retry.text
                    confidence = retry.confidence
                    words = buildWordTimings(from: retry.tokenTimings ?? []).map {
                        SpeechWord(text: $0.word, start: $0.startTime, end: $0.endTime)
                    }
                } else if !retry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    recoverySegments.append(SpeechRecoverySegment(text: retry.text, start: region.start, end: region.end))
                }
            } catch {
                warnings.append("An audio coverage retry failed; review the transcript before using it.")
            }
        }
        if empty || !suspicious.isEmpty {
            warnings.append("Audio may contain words missing from this transcript. Bounded local retries cannot verify completeness; review or dictate again.")
        }
        let operationMs = Self.elapsedMs(since: start)

        // Exactly once: this is the only consumer, so a load is reported on the
        // operation that paid for it and never again.
        let reportedLoad = takeLoadCost()

        return TranscriptionResult(
            text: text,
            confidence: confidence,
            audioSeconds: audioSeconds,
            timings: RuntimeTimings(
                modelLoadMs: reportedLoad,
                operationMs: operationMs,
                wasWarm: reportedLoad == nil),
            words: words,
            warnings: warnings,
            recoverySegments: recoverySegments
        )
    }

    /// Release the models. Called on shutdown and on reconfiguration.
    func unload() {
        // Bumping the epoch first invalidates any load still suspended, so it
        // cannot install its models after this returns.
        epoch &+= 1
        loadInFlight?.task.cancel()
        loadInFlight = nil
        manager = nil
        models = nil
        modelsDirectory = nil
        pendingLoadMs = nil
    }

    static func validate(samples: [Float]) throws {
        guard !samples.isEmpty else { throw RuntimeError.audioInvalid("no samples") }
        guard samples.count >= minimumSamples else {
            throw RuntimeError.audioTooShort(seconds: Double(samples.count) / sampleRate)
        }
        guard samples.allSatisfy({ $0.isFinite }) else {
            throw RuntimeError.audioInvalid("samples contain NaN or infinity")
        }
    }

    static func durationSeconds(_ url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        let format = file.processingFormat
        guard format.sampleRate > 0 else { return 0 }
        return Double(file.length) / format.sampleRate
    }

    static func elapsedMs(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }
}
