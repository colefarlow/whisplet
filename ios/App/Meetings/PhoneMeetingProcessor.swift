import CoreML
import UIKit

/// Runs a saved meeting through the Mac's meeting engine on this iPhone.
/// Holds no models: each is freed before the next stage starts.
final class PhoneMeetingProcessor: MeetingProcessing {
    init() {}

    func transcribeMeeting(files: [URL], speakerModel: URL, moreSpeakers: Bool,
                           progress: @escaping @Sendable (String) async -> Void) async throws -> MeetingTranscription {
        guard !moreSpeakers || MeetingSpeakerModel.moreSpeakersReady else {
            throw RuntimeError.failed("Download the extra speaker files, then try again. The recording is saved.")
        }
        let installer = ModelInstaller()
        guard installer.isInstalled("speech") else {
            throw RuntimeError.failed("Download the speech model, then process this meeting again. The recording is saved.")
        }
        guard PhoneSpeakerModel.ready else {
            throw RuntimeError.failed("Download the speaker model, then process this meeting again. The recording is saved.")
        }
        // The Neural Engine is usable only in the foreground (iOS 27).
        let foreground = await MainActor.run { UIApplication.shared.applicationState == .active }
        let units: MLComputeUnits = foreground ? .cpuAndNeuralEngine : .cpuOnly
        do {
            let result = try await MeetingSpeechEngine.process(
                files: files, speakerModel: speakerModel, speech: SpeechEngine(units: units),
                speechModels: installer.directory("speech"), computeUnits: units,
                moreSpeakers: moreSpeakers, progress: progress)
            return MeetingTranscription(passages: result.segments.enumerated().map {
                MeetingPassage(id: $0.offset + 1, start: $0.element.start, end: $0.element.end, speaker: $0.element.speaker, text: $0.element.text)
            }, loadSeconds: result.loadSeconds, operationSeconds: result.operationSeconds)
        } catch is CancellationError {
            throw RuntimeError.failed("Processing stopped. The recording is saved.")
        }
    }

    func summarizeMeeting(_ passages: [MeetingPassage]) async throws -> [MeetingClaim] {
        try await PhoneMeetingSummary.summarize(passages)
    }
}
