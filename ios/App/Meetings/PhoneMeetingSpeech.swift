import CoreML
import FluidAudio
import Foundation

/// The phone's side of `MeetingSpeechEngine`: Parakeet with word times, made for
/// one meeting and freed with it. Unlike dictation's `LocalSpeech`, it takes
/// samples, so an hour-long recording is never in memory at once.
actor SpeechEngine {
    private var units: MLComputeUnits
    private var manager: AsrManager?

    init(units: MLComputeUnits) { self.units = units }

    func load(from directory: URL) async throws {
        guard manager == nil else { return }
        do {
            manager = try await Self.manager(from: directory, units: units)
        } catch let failure as SpeechFailure where canUseCPU(after: failure) {
            units = .cpuOnly
            manager = try await Self.manager(from: directory, units: units)
        }
    }

    /// Repeats the same audio on CPU when Core ML refuses it, so leaving the app
    /// mid-meeting costs time, not words. Any other failure stops the meeting.
    func transcribe(samples: [Float], modelsDirectory: URL) async throws -> TranscriptionResult {
        try await load(from: modelsDirectory)
        do {
            return try await predict(samples)
        } catch let failure as SpeechFailure where canUseCPU(after: failure) {
            units = .cpuOnly
            manager = nil // Never hold two engines.
            try await load(from: modelsDirectory)
            return try await predict(samples)
        }
    }

    private func canUseCPU(after failure: SpeechFailure) -> Bool {
        failure.isCoreMLError && units != .cpuOnly && !Task.isCancelled
    }

    private static func manager(from directory: URL, units: MLComputeUnits) async throws -> AsrManager {
        ModelHub.offlineMode = true
        do {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            let models = try await AsrModels.load(from: directory, configuration: configuration, version: .v3, encoderPrecision: .int8)
            let manager = AsrManager()
            try await manager.loadModels(models)
            return manager
        } catch is CancellationError { throw CancellationError() }
        catch { throw SpeechFailure(stage: "meeting-model-load", error: error) }
    }

    private func predict(_ samples: [Float]) async throws -> TranscriptionResult {
        guard let manager else { throw RuntimeError.failed("The speech model could not start.") }
        do {
            var state = try TdtDecoderState()
            let result = try await manager.transcribe(SpeechCoverage.padded(samples), decoderState: &state)
            return TranscriptionResult(
                text: result.text, confidence: result.confidence, audioSeconds: Double(samples.count) / 16000,
                timings: RuntimeTimings(modelLoadMs: nil, operationMs: result.processingTime * 1000, wasWarm: true),
                words: buildWordTimings(from: result.tokenTimings ?? []).map {
                    SpeechWord(text: $0.word, start: $0.startTime, end: $0.endTime)
                })
        } catch is CancellationError { throw CancellationError() }
        catch { throw SpeechFailure(stage: units == .cpuOnly ? "meeting-prediction-cpu" : "meeting-prediction", error: error) }
    }
}

extension RuntimeError {
    /// The package error `MeetingSpeechEngine` throws, in the app's terms.
    static func audioInvalid(_ detail: String) -> RuntimeError { .failed(detail) }
}
