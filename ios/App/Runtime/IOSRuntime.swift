import AVFoundation
import Foundation
import UIKit

@MainActor
final class IOSRuntime: WhispletRuntimeService {
    let installer = ModelInstaller()
    private let recorder: MicrophoneRecorder
    private let speech = LocalSpeech()
    private let cleaner = EmbeddedCleanup()
    private var generation = UUID()
    /// Covers recording as well as processing, so Stop never waits for the engine to load again.
    private var busy = false {
        didSet {
            if busy { idle.hold() } else if oldValue { idle.rearm(); releaseIfInBackground() }
        }
    }
    private lazy var idle = IdleRelease { [speech] in await speech.release() }
    private var processing = false
    /// The new recording being processed, which Cancel removes. Never one kept earlier that is being retried.
    private var fresh: URL?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private(set) var lastRawText = ""
    private(set) var statusDetail = "Models run only on this iPhone."

    init(recorder: MicrophoneRecorder = MicrophoneRecorder()) {
        self.recorder = recorder
        recorder.idled = { [weak self] in self?.releaseIfInBackground() }
    }

    private func releaseIfInBackground() {
        if UIApplication.shared.applicationState == .background { enteredBackground() }
    }

    /// With the microphone off, iOS suspends Whisplet in the background long before the idle wait ends, so release now.
    func enteredBackground() {
        guard !busy, !recorder.sessionIsActive else { return }
        // Holds off suspension for the moment the release takes.
        let task = UIApplication.shared.beginBackgroundTask(withName: "Release speech")
        idle.rearm(after: .zero)
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    var keyboardSessionActive: Bool { recorder.sessionIsActive }
    var modelsReady: Bool { installer.isInstalled("speech") }
    var cleanupReady: Bool { installer.isInstalled("cleanup") }
    var compactReady: Bool { installer.isReady(.compact) }
    var chosenSpeech: PhoneModelPack { installer.chosenSpeech }

    var recoveryRecordings: [RecoveryRecording] {
        ((try? FileManager.default.contentsOfDirectory(at: RecoveryRecording.directory, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "caf" }
            .map { RecoveryRecording(url: $0, date: (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.date > $1.date }
    }

    func discardRecovery(_ recording: RecoveryRecording) throws {
        guard !busy else { throw IOSRuntimeError.message("Finish the current dictation first.") }
        guard recoveryRecordings.contains(where: { $0.url == recording.url }) else { return }
        try FileManager.default.removeItem(at: recording.url)
        try? FileManager.default.removeItem(at: recording.url.deletingPathExtension().appendingPathExtension("txt"))
    }

    func retryRecording(_ recording: RecoveryRecording, dictionary: [DictionaryReplacement.Entry], snippets: [String: String], style: String, cleanup: Bool) async throws -> String {
        guard !busy else { throw IOSRuntimeError.message("Finish the current dictation first.") }
        guard recoveryRecordings.contains(where: { $0.url == recording.url }) else { throw IOSRuntimeError.message("This recording is no longer available.") }
        generation = UUID(); busy = true
        return try await process(recording.url, dictionary: dictionary, snippets: snippets, style: style, cleanup: cleanup)
    }

    func requestMicrophone() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func stagePack(_ pack: PhoneModelPack, progress: @escaping @MainActor (Double, String) -> Void) async throws {
        try await installer.stage(pack, progress: progress)
    }

    func activatePack(_ pack: PhoneModelPack) async throws {
        try await withModelsUnused(pack) { try await installer.activate(pack) }
    }

    func removePack(_ pack: PhoneModelPack) async throws {
        try await withModelsUnused(pack) { try await installer.remove(pack) }
    }

    /// Runs `change` with no dictation using the files and no engine loaded from them,
    /// so the next dictation loads whichever model is then installed.
    private func withModelsUnused(_ pack: PhoneModelPack, _ change: () async throws -> Void) async throws {
        while busy { try await Task.sleep(for: .milliseconds(200)) }
        busy = true
        defer { busy = false }
        if pack != .cleanup {
            // A canceled dictation can still be loading the engine. Its own task, because
            // `release` refuses when the task calling it was canceled.
            while !(await Task { [speech] in await speech.release() }.value) {
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        try await change()
    }

    /// The Neural Engine is usable only while Whisplet is in the foreground (iOS 27).
    private var neuralEngineAllowed: Bool { UIApplication.shared.applicationState == .active }

    func startRecording(forKeyboard: Bool) async throws {
        guard !busy else { throw IOSRuntimeError.message("Finish the current dictation first.") }
        guard modelsReady else { throw IOSRuntimeError.message("Download the speech model before recording.") }
        generation = UUID()
        let operation = generation
        busy = true
        lastRawText = ""
        do {
            guard await requestMicrophone() else { throw IOSRuntimeError.message("Allow microphone access in Settings to dictate.") }
            statusDetail = "Preparing local speech recognition…"
            // Keyboard dictation finishes after the swipe back, in the background, so
            // it prepares the CPU engine now. In-app dictation finishes in the foreground.
            try await speech.prepare(modelDirectory: installer.directory("speech"), neuralEngineAllowed: !forKeyboard && neuralEngineAllowed)
            guard operation == generation else { throw CancellationError() }
            try recorder.start()
            statusDetail = "Listening on this iPhone"
        } catch {
            // Canceled setup kept the engine in use until now, so an earlier release was refused.
            if operation == generation { busy = false } else { releaseIfInBackground() }
            throw error
        }
    }

    func stopRecording(dictionary: [DictionaryReplacement.Entry], snippets: [String: String], style: String, cleanup: Bool) async throws -> String {
        let url: URL
        do { url = try recorder.stop() } catch { busy = false; throw error }
        fresh = url
        return try await process(url, dictionary: dictionary, snippets: snippets, style: style, cleanup: cleanup)
    }

    private func process(_ url: URL, dictionary: [DictionaryReplacement.Entry], snippets: [String: String], style: String, cleanup: Bool) async throws -> String {
        let operation = generation
        processing = true
        defer { busy = false; processing = false; fresh = nil; endBackgroundTask() }
        // Out of background time, iOS suspends this work and it finishes when Whisplet reopens.
        // Not ending the task here would make iOS terminate the app instead.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Finish dictation") { [weak self] in
            self?.endBackgroundTask()
        }
        statusDetail = "Transcribing on this iPhone"
        let raw = try await speech.transcribe(url, modelDirectory: installer.directory("speech"), neuralEngineAllowed: neuralEngineAllowed)
        guard generation == operation else { throw CancellationError() }
        guard !raw.isEmpty else { throw IOSRuntimeError.message("No speech was recognized. Try again closer to the microphone.") }
        // Preserve raw text before invoking optional cleanup. Failures remain recoverable.
        try raw.write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        lastRawText = raw
        let entries = dictionary.map { DictionaryReplacement.Entry(term: $0.term, soundsLike: $0.soundsLike.isEmpty ? $0.term : $0.soundsLike) }
        let corrected = DictionaryReplacement.apply(raw, entries: entries)
        var result = corrected
        if cleanup && cleanupReady {
            statusDetail = "Cleaning up on this iPhone"
            do {
                result = try await cleaner.clean(corrected, modelURL: installer.directory("cleanup").appendingPathComponent("s1-mini-q4_k_m.gguf"), style: style)
                statusDetail = "Transcribed and cleaned up locally"
            } catch {
                statusDetail = "Cleanup was unavailable. Your original transcript was preserved."
            }
        } else {
            statusDetail = cleanup ? "Original transcript · download cleanup in Models to enable it" : "Original transcript · cleanup off"
        }
        guard generation == operation else { throw CancellationError() }
        // Expand only an exact spoken snippet, never a substring inside ordinary speech.
        let key = result.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters)
        if let match = snippets.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) { result = match.value }
        // Successful dictations keep text history, not microphone recordings.
        RecoveryRecording.remove(url)
        return result
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// The microphone stopped without the user asking. Audio already being transcribed still finishes.
    func interruptRecording() -> Bool {
        let kept = recorder.release(keepingAudio: true)
        guard !processing else { return kept }
        generation = UUID()
        busy = false
        releaseIfInBackground()
        statusDetail = "The microphone is off"
        return kept
    }

    func cancelRecording() {
        generation = UUID()
        recorder.cancel()
        if let fresh { RecoveryRecording.remove(fresh) }
        if !processing { busy = false }
        releaseIfInBackground()
        statusDetail = processing ? "Canceling local processing…" : "Dictation canceled"
    }
}
