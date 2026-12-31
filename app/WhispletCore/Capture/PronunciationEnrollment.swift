import Foundation
import Observation

/// Explicit, short capture with its own ownership; never inserts or creates a
/// dictation. Only derived templates persist. Raw enrollment audio is removed.
@MainActor @Observable
final class PronunciationEnrollment {
    private let recorder: AudioRecording
    private let discarder: AudioDiscarding
    private let readSamples: (URL) throws -> [Float]
    private let store: Store
    private var timeout: Task<Void, Never>?
    private var generation = 0
    private(set) var entryID: UUID?
    private(set) var isContrast = false
    private(set) var recording = false
    private(set) var busy = false
    var message: String?

    init(store: Store, recorder: AudioRecording, discarder: AudioDiscarding = AudioLibraryDiscarder(),
         readSamples: @escaping (URL) throws -> [Float]) {
        self.store = store
        self.recorder = recorder
        self.discarder = discarder
        self.readSamples = readSamples
    }

    func start(entry: DictionaryEntry, contrast: Bool, deviceID: String?) async {
        guard !busy else { return }
        generation += 1
        let mine = generation
        busy = true; entryID = entry.id; isContrast = contrast; message = nil
        do {
            try await recorder.start(deviceID: deviceID)
            guard generation == mine else { await recorder.cancel(); return }
            recording = true
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await self?.finish()
            }
        } catch {
            guard generation == mine else { return }
            busy = false; entryID = nil; message = error.localizedDescription
        }
    }

    func finish() async {
        guard busy, recording, let id = entryID else { return }
        recording = false; timeout?.cancel(); timeout = nil
        let mine = generation
        do {
            let audio = try await recorder.stop()
            defer { discarder.discard(fileNamed: audio.fileName) }
            if let early = audio.endedEarly { throw RuntimeError.failed(early) }
            let samples = try readSamples(audio.fileURL)
            let frames = await Task.detached { PronunciationFingerprint.extract(samples) }.value
            guard generation == mine else { return }
            guard !frames.isEmpty else { throw RuntimeError.failed("No clear word was captured. Say just the word and try again.") }
            guard var entry = store.dictionary.first(where: { $0.id == id }) else { return }
            var examples = entry.examples ?? []
            // Bounded personal examples; replace oldest of this class only after
            // a new valid example exists.
            if examples.filter({ $0.isContrast == isContrast }).count >= 2,
               let index = examples.firstIndex(where: { $0.isContrast == isContrast }) { examples.remove(at: index) }
            examples.append(PronunciationExample(isContrast: isContrast, frames: frames))
            entry.examples = examples; entry.usesAudio = true
            store.updateDictionaryEntry(entry)
            store.flush()
            message = entry.canDistinguish ? "Examples are distinguishable. Audio matching is ready." :
                "Example saved. Record at least two of each word. Similar-sounding examples will leave the transcript unchanged."
        } catch { if generation == mine { message = error.localizedDescription } }
        if generation == mine { busy = false; entryID = nil }
    }

    func cancel() async {
        generation += 1
        timeout?.cancel(); timeout = nil
        await recorder.cancel()
        busy = false; recording = false; entryID = nil
    }
}
