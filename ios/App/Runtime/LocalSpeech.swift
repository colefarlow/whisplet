import Foundation
import CoreML
import FluidAudio

actor LocalSpeech {
    private let computeUnits: MLComputeUnits
    private let allowsCPURecovery: Bool
    init(computeUnits: MLComputeUnits = .cpuAndNeuralEngine, allowsCPURecovery: Bool = true) {
        self.computeUnits = computeUnits
        self.allowsCPURecovery = allowsCPURecovery
    }
    private var manager: AsrManager?
    /// The compute units `manager` was loaded with. One engine is held at a time.
    private var managerUnits: MLComputeUnits?
    private var busy = false
    private var cpuRecovery = false

    /// Load and run the engine a transcription in this state will use, before the
    /// microphone starts. The Neural Engine's one-time compile after an install or
    /// update must happen here, in the foreground, never at Stop in the background.
    func prepare(modelDirectory: URL, neuralEngineAllowed: Bool) async throws {
        let units = SpeechRecoveryPolicy.preferredUnits(computeUnits, neuralEngineAllowed: neuralEngineAllowed, cpuRecovery: cpuRecovery)
        // A loaded engine has already run, so it is warm.
        guard manager == nil || managerUnits != units else { return }
        let probe = try SpeechProbeAudio.make()
        defer { try? FileManager.default.removeItem(at: probe) }
        do {
            _ = try await transcribe(probe, modelDirectory: modelDirectory, units: units)
        } catch let failure as SpeechFailure {
            throw IOSRuntimeError.message("The speech engine could not get ready. Keep Whisplet open and try again. Diagnostic: \(failure.stage) [\(failure.codes)].")
        }
        try Task.checkCancellation()
    }

    /// Frees the engine; the next use loads it again. `cpuRecovery` stays, so a failed Neural Engine is not retried.
    /// False during work, or when new use cancelled the idle wait before this ran.
    func release() -> Bool {
        guard !busy, !Task.isCancelled else { return false }
        manager = nil
        managerUnits = nil
        return true
    }

    func transcribe(_ url: URL, modelDirectory: URL, neuralEngineAllowed: Bool = true) async throws -> String {
        let units = SpeechRecoveryPolicy.units(loaded: manager == nil ? nil : managerUnits, preferred: computeUnits, neuralEngineAllowed: neuralEngineAllowed, cpuRecovery: cpuRecovery)
        return try await transcribe(url, modelDirectory: modelDirectory, units: units)
    }

    private func transcribe(_ url: URL, modelDirectory: URL, units: MLComputeUnits) async throws -> String {
        guard !busy else { throw IOSRuntimeError.message("Whisplet is still processing the previous recording.") }
        busy = true
        defer { busy = false }
        try Task.checkCancellation()
        do {
            return try await predict(url, modelDirectory: modelDirectory, units: units)
        } catch {
            guard !Task.isCancelled, allowsCPURecovery, units != .cpuOnly,
                  SpeechRecoveryPolicy.isCoreMLPredictionFailure(error) else { throw error }
            // A model can load/warm successfully and still fail for a later input on ANE.
            // Retry the same audio once on CPU and retain that execution mode for later
            // utterances. No cloud or model replacement.
            cpuRecovery = true
            return try await predict(url, modelDirectory: modelDirectory, units: .cpuOnly)
        }
    }

    private func predict(_ url: URL, modelDirectory: URL, units: MLComputeUnits) async throws -> String {
        ModelHub.offlineMode = true
        if manager == nil || managerUnits != units {
            // Release the other engine first; holding both doubles model memory.
            manager = nil
            managerUnits = nil
            do {
                let configuration = MLModelConfiguration()
                configuration.computeUnits = units
                let models = try await AsrModels.load(from: modelDirectory, configuration: configuration, version: .v3, encoderPrecision: .int8)
                let loaded = AsrManager()
                try await loaded.loadModels(models)
                manager = loaded
                managerUnits = units
            } catch is CancellationError { throw CancellationError() }
            catch { throw SpeechFailure(stage: "model-load", error: error) }
        }
        try Task.checkCancellation()
        guard let manager else { throw IOSRuntimeError.message("The speech model could not start.") }
        var state = try TdtDecoderState()
        do {
            let result = try await manager.transcribe(url, decoderState: &state)
            try Task.checkCancellation()
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError { throw CancellationError() }
        catch { throw SpeechFailure(stage: units == .cpuOnly ? "prediction-cpu" : "prediction", error: error) }
    }
}

enum SpeechRecoveryPolicy {
    static func isCoreMLPredictionFailure(_ error: Error) -> Bool {
        guard let failure = error as? SpeechFailure, failure.stage == "prediction" else { return false }
        return failure.isCoreMLError
    }

    /// iOS 27 restricts background Neural Engine use to apps with the
    /// continued-processing inference entitlement, which the iOS 27.0 and 27.1 SDKs
    /// do not offer. Without it, background work runs on CPU from the start.
    static func preferredUnits(_ preferred: MLComputeUnits, neuralEngineAllowed: Bool, cpuRecovery: Bool) -> MLComputeUnits {
        neuralEngineAllowed && !cpuRecovery ? preferred : .cpuOnly
    }

    /// Keep a loaded engine the current state allows; reloading at Stop adds latency.
    static func units(loaded: MLComputeUnits?, preferred: MLComputeUnits, neuralEngineAllowed: Bool, cpuRecovery: Bool) -> MLComputeUnits {
        if let loaded, neuralEngineAllowed || loaded == .cpuOnly { return loaded }
        return preferredUnits(preferred, neuralEngineAllowed: neuralEngineAllowed, cpuRecovery: cpuRecovery)
    }
}
