import AVFoundation
import Foundation
import Speech
#if DEBUG && os(iOS)
import os
#endif

enum InlineSpeechError: LocalizedError {
    case notReady, noSpeech, audio
    var errorDescription: String? {
        switch self {
        case .notReady: "Open Whisplet once to finish setting up dictation in the keyboard."
        case .noSpeech: "No speech was recognized. Try again closer to the microphone."
        case .audio: "That recording could not be read. Try again."
        }
    }
}

/// The one switch the keyboard trusts. Off means use the app route.
enum InlineReadiness {
    static let key = "inline.ready"
    static let store = UserDefaults(suiteName: SessionExchangeStore.appGroupIdentifier)
    static var isOn: Bool {
        get { store?.bool(forKey: key) ?? false }
        set { store?.set(newValue, forKey: key) }
    }
}

/// Dictionary and snippets, written by the app and only read by the keyboard. Never holds dictated text.
struct InlineVocabulary: Codable, Equatable {
    struct Term: Codable, Equatable { let term: String; let soundsLike: String }
    var terms: [Term] = []
    var snippets: [String: String] = [:]

    private static func file() throws -> URL {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SessionExchangeStore.appGroupIdentifier) else { throw SessionExchangeError.unavailable }
        return group.appendingPathComponent("InlineSpeech", isDirectory: true).appendingPathComponent("vocabulary.json")
    }

    /// Empty when the snapshot is missing, unreadable or being replaced: plain words, never old replacements.
    static func load() -> InlineVocabulary {
        guard InlineReadiness.isOn else { return InlineVocabulary() }
        return (try? JSONDecoder().decode(InlineVocabulary.self, from: Data(contentsOf: file()))) ?? InlineVocabulary()
    }

    /// The saved words alone, for typing, whether or not keyboard speech is ready. Nil when the snapshot is missing or
    /// unreadable. The app saves one every time it opens, so an empty dictionary reads as empty, not nil.
    static func savedTerms() -> [String]? {
        guard let data = try? Data(contentsOf: file()),
              let saved = try? JSONDecoder().decode(InlineVocabulary.self, from: data) else { return nil }
        return saved.terms.map(\.term)
    }

    static func remove() { if let file = try? file() { try? FileManager.default.removeItem(at: file) } }

    func save() throws {
        let file = try Self.file()
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtection])
    }

    /// The same dictionary and whole-utterance snippet rules as dictation in the app.
    func apply(to raw: String) -> String {
        let text = DictionaryReplacement.apply(raw, entries: terms.map { .init(term: $0.term, soundsLike: $0.soundsLike.isEmpty ? $0.term : $0.soundsLike) })
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: .punctuationCharacters)
        return snippets.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value ?? text
    }
}

/// Apple's on-device speech model, light enough for the keyboard. Never opens a microphone,
/// downloads anything, stores audio or text, or falls back to a server.
@available(iOS 26, macOS 26, *)
@MainActor
final class InlineSpeech {
    private struct Engine { let transcriber: SpeechTranscriber; let analyzer: SpeechAnalyzer; let format: AVAudioFormat }
    private var preparation: Task<Engine, Error>?
    private var work: Task<String, Error>?

    init() {}

    /// The app sets this once the US English model is installed, it holds microphone permission and the vocabulary is current.
    static var enabled: Bool {
        get { InlineReadiness.isOn }
        set { InlineReadiness.isOn = newValue }
    }

    /// Nil when this device cannot run the US English model.
    static func transcriber() async -> SpeechTranscriber? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")),
              locale.identifier(.bcp47) == "en-US" else { return nil }
        return SpeechTranscriber(locale: locale, preset: .transcription)
    }

    /// Loads the model. Safe to repeat; an engine that is already prepared is kept.
    func prepare() async throws {
        #if DEBUG && os(iOS)
        Self.recordKeyboardHeadroom()
        #endif
        let task = preparation ?? Task { try await Self.makeEngine() }
        preparation = task
        do { _ = try await task.value } catch {
            // Let the next attempt start fresh, unless one already has.
            if preparation == task { preparation = nil }
            throw error
        }
    }

    /// `pcm` is raw mono 16 kHz signed 16-bit little-endian audio.
    func transcribe(_ pcm: Data) async throws -> String {
        guard work == nil else { throw SessionExchangeError.busy }
        // An analyzer finishes with its audio, so each utterance consumes one.
        let ready = preparation ?? Task { try await Self.makeEngine() }
        preparation = nil
        let task = Task {
            let engine = try await ready.value
            return try await withTaskCancellationHandler {
                try await Self.run(engine, pcm: pcm)
            } onCancel: {
                Task { await engine.analyzer.cancelAndFinishNow() }
            }
        }
        work = task
        defer { if work == task { work = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func cancel() {
        work?.cancel()
        work = nil
        if let unused = preparation {
            unused.cancel()
            Task { if let engine = try? await unused.value { await engine.analyzer.cancelAndFinishNow() } }
        }
        preparation = nil
    }

    #if DEBUG && os(iOS)
    private static var recordedHeadroom = false

    /// Developer-only: how much memory iOS still allows the real keyboard, before any model loads.
    /// One number, kept on this iPhone. The latest keyboard process wins.
    private static func recordKeyboardHeadroom() {
        guard !recordedHeadroom, Bundle.main.bundleURL.pathExtension == "appex" else { return }
        recordedHeadroom = true
        UserDefaults(suiteName: SessionExchangeStore.appGroupIdentifier)?.set(Double(os_proc_available_memory()) / 1_048_576, forKey: "inline.debug.keyboardAvailableMB")
    }
    #endif

    private static func makeEngine() async throws -> Engine {
        guard let transcriber = await transcriber(), let locale = transcriber.selectedLocales.first else { enabled = false; throw InlineSpeechError.notReady }
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            // The keyboard holds its own reservation. Only claim a model already on the device.
            if await SpeechTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == "en-US" }) {
                try await AssetInventory.reserve(locale: locale)
            }
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else { enabled = false; throw InlineSpeechError.notReady }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw InlineSpeechError.notReady }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        return Engine(transcriber: transcriber, analyzer: analyzer, format: format)
    }

    private static func run(_ engine: Engine, pcm: Data) async throws -> String {
        try Task.checkCancellation()
        let frames = pcm.count / 2
        guard frames > 0 else { throw InlineSpeechError.noSpeech }
        guard let source = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.int16ChannelData?[0] else { throw InlineSpeechError.audio }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: frames * 2))

        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        for chunk in try convert(buffer, to: engine.format) { feed.yield(AnalyzerInput(buffer: chunk)) }
        feed.finish()

        let transcriber = engine.transcriber
        async let transcript = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
        do {
            if let end = try await engine.analyzer.analyzeSequence(input) { try await engine.analyzer.finalizeAndFinish(through: end) }
            else { await engine.analyzer.cancelAndFinishNow() }
        } catch {
            // Ends the results as well, so the reader above cannot wait forever.
            await engine.analyzer.cancelAndFinishNow()
            throw error
        }
        let raw = try await transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        try Task.checkCancellation()
        guard !raw.isEmpty else { throw InlineSpeechError.noSpeech }
        return InlineVocabulary.load().apply(to: raw)
    }

    /// Converts a whole recording into pieces of up to one second.
    static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> [AVAudioPCMBuffer] {
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { throw InlineSpeechError.audio }
        var chunks: [AVAudioPCMBuffer] = []
        var supplied = false
        while true {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) else { throw InlineSpeechError.audio }
            var failure: NSError?
            let status = converter.convert(to: chunk, error: &failure) { _, state in
                state.pointee = supplied ? .endOfStream : .haveData
                defer { supplied = true }
                return supplied ? nil : buffer
            }
            if status == .error { throw failure ?? InlineSpeechError.audio }
            if chunk.frameLength > 0 { chunks.append(chunk) }
            if status != .haveData || chunk.frameLength == 0 { return chunks }
        }
    }
}
