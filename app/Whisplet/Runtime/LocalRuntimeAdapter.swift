import Foundation
import WhispletRuntime

/// Bridges `WhispletRuntime` to the protocols the app codes against.
///
/// The package owns inference and nothing else. This type owns the translation:
/// app style axes to the package's control options, package results and errors
/// to the app's, and the app's models folder to the package's configuration. It
/// adds no behaviour of its own and never fabricates a result.
final class LocalRuntimeAdapter: LocalRuntime {
    private let runtime = LocalInferenceRuntime()
    private let vocabularyRecognition = VocabularyRecognition()
    private var configureTask: Task<ModelStatus, Error>?

    /// Where the bundled `llama-server` lives once the runtime packaging step
    /// has staged it. Until it exists, the text models cannot start, and the
    /// error says exactly that rather than falling back to a binary found on
    /// PATH — a Homebrew copy is not what would ship.
    static var bundledServerURL: URL? {
        RuntimeHelperLocator.helperURL(inBundleAt: Bundle.main.bundleURL)
    }

    /// Points the runtime at Whisplet's own models folder. Safe to call again;
    /// a second call supersedes the first. Speech does not use the helper, so a
    /// build without one still configures and only text work reports it missing.
    @discardableResult
    func configure() async -> Result<Void, RuntimeError> {
        AppPaths.ensureDirectories()
        let configuration = RuntimeConfiguration(
            modelsBaseDirectory: AppPaths.models,
            stagingDirectory: AppPaths.root.appendingPathComponent("Staging", isDirectory: true),
            serverExecutableURL: RuntimeHelperLocator.expectedURL(inBundleAt: Bundle.main.bundleURL))
        do {
            _ = try await runtime.configure(configuration)
            return .success(())
        } catch {
            return .failure(Self.translate(error))
        }
    }

    // MARK: - Transcription

    func transcribe(audioAt url: URL) async throws -> TranscriptionResult {
        try await transcribe(audioAt: url, vocabulary: [])
    }

    func transcribe(audioAt url: URL, vocabulary: [DictionaryEntry]) async throws -> TranscriptionResult {
        do {
            let result = try await runtime.transcribe(fileURL: url)
            let start = Date()
            var adjusted = VocabularyRecognition.Result(text: result.text)
            if result.warnings.isEmpty {
                do {
                    adjusted = try await vocabularyRecognition.apply(text: result.text, words: result.words,
                        audioURL: url, entries: vocabulary)
                } catch is CancellationError { throw RuntimeError.cancelled }
                catch { adjusted.warnings = ["Audio dictionary could not run. Your original transcript is preserved. Check Dictionary setup."] }
            }
            return TranscriptionResult(text: result.text,
                modelName: "Parakeet TDT 0.6B v3", seconds: result.timings.operationMs / 1000 + max(0, Date().timeIntervalSince(start) - (adjusted.loadSeconds ?? 0)),
                loadSeconds: (result.timings.modelLoadMs != nil || adjusted.loadSeconds != nil) ? (result.timings.modelLoadMs ?? 0) / 1000 + (adjusted.loadSeconds ?? 0) : nil, wasWarm: result.timings.wasWarm && adjusted.loadSeconds == nil,
                warnings: result.warnings + adjusted.warnings, dictionaryHits: adjusted.hits,
                vocabularyText: adjusted.text == result.text ? nil : adjusted.text,
                recoveredPassages: result.recoverySegments.map { RecoveredPassage(text: $0.text, start: $0.start, end: $0.end) })
        } catch { throw Self.translate(error) }
    }

    // MARK: - Text

    func cleanUp(_ text: String, controls: StyleControls,
                 category: StyleProfile.Category) async throws -> TextResult {
        do {
            let result = try await runtime.clean(text: text,
                                                 options: Self.options(for: controls, category: category))
            return TextResult(text: result.text,
                              modelName: result.model.displayName,
                              seconds: result.timings.operationMs / 1000,
                              loadSeconds: result.timings.modelLoadMs.map { $0 / 1000 },
                              wasWarm: result.timings.wasWarm)
        } catch {
            throw Self.translate(error)
        }
    }

    func transform(_ text: String, kind: TransformKind) async throws -> TextResult {
        do {
            let result: TextGenerationResult
            switch kind {
            case .cleanUp:
                result = try await runtime.clean(text: text, options: .default)
            case .summary:
                result = try await runtime.summarize(text: text)
            default:
                guard let packaged = Self.packagedKind(kind) else {
                    throw RuntimeError.failed("\(kind.title) is not something the local runtime can do.")
                }
                result = try await runtime.transform(text: text, kind: packaged)
            }
            return TextResult(text: result.text,
                              modelName: result.model.displayName,
                              seconds: result.timings.operationMs / 1000,
                              loadSeconds: result.timings.modelLoadMs.map { $0 / 1000 },
                              wasWarm: result.timings.wasWarm)
        } catch {
            throw Self.translate(error)
        }
    }

    // MARK: - Status and lifecycle

    func models() async -> [RuntimeModel] {
        let status = await runtime.status()
        let onDisk = ModelInventory.scan()
        return RuntimeModel.Role.allCases.map { role in
            var inventory = onDisk.first { $0.role == role }
            // The inventory matches on name alone. Only the runtime knows whether
            // a folder is a complete speech model, and which one it will load.
            if role == .recogniser {
                if case .missing = status.speech {
                    inventory = nil
                } else if let folder = status.locations?.parakeetSourceDirectory {
                    inventory = RuntimeModel(role: role, name: folder.lastPathComponent,
                                             state: .installed(bytes: ModelInventory.size(of: folder)),
                                             location: folder)
                }
            }
            let availability: ModelStatus.Availability
            switch role {
            case .recogniser: availability = status.speech
            case .cleanup: availability = status.cleanup
            case .summaries: availability = status.summary
            }
            return RuntimeModel(role: role,
                                name: inventory?.name ?? role.title,
                                state: Self.state(for: availability, inventory: inventory),
                                location: inventory?.location)
        }
    }

    func cancel() async { await runtime.cancel() }
    func shutdown() async { await runtime.shutdown() }

    /// Drops loaded weights so a replaced file at the same path is read again
    /// rather than the stale copy already in memory.
    func reset() async {
        await runtime.shutdown()
    }

    /// Loads a model now, so the first dictation does not pay for it. Returns
    /// the measured load time rather than a guess.
    func warm(_ role: RuntimeModel.Role) async -> Result<Double, RuntimeError> {
        do {
            let timings: WhispletRuntime.RuntimeTimings
            switch role {
            case .recogniser: timings = try await runtime.warmSpeech()
            case .cleanup: timings = try await runtime.warmText(.cleanup)
            case .summaries: timings = try await runtime.warmText(.summary)
            }
            return .success(timings.totalMs / 1000)
        } catch {
            return .failure(Self.translate(error))
        }
    }

    /// Whether the inference helper is staged in this build. The Models screen
    /// says so plainly rather than letting the text models fail later.
    var hasInferenceHelper: Bool { Self.bundledServerURL != nil }

    // MARK: - Translation

    /// The app's two style axes map onto the package's three control options.
    /// Capitalisation and punctuation together describe how formal the output
    /// looks; structure and context come from where the text is going.
    static func options(for controls: StyleControls) -> CleanupOptions {
        let styling: CleanupOptions.Styling
        switch (controls.capitalisation, controls.punctuation) {
        case (.asSpoken, _), (.lower, .none): styling = .casual
        case (.lower, _): styling = .semiCasual
        case (.sentence, .none), (.sentence, .light): styling = .semiFormal
        case (.sentence, .full): styling = .formal
        }
        return CleanupOptions(styling: styling, structure: .prose, context: .general)
    }

    static func options(for controls: StyleControls, category: StyleProfile.Category) -> CleanupOptions {
        var options = Self.options(for: controls)
        if category == .email { options.context = .email }
        return options
    }

    static func packagedKind(_ kind: TransformKind) -> WhispletRuntime.TransformKind? {
        switch kind {
        case .summary: return .summary
        case .bulletPoints: return .bulletPoints
        case .actionItems: return .actionItems
        case .email: return .email
        case .commitMessage: return .commitMessage
        case .plainEnglish: return .plainEnglish
        case .cleanUp: return nil
        }
    }

    private static func state(for availability: ModelStatus.Availability,
                              inventory: RuntimeModel?) -> RuntimeModel.State {
        let bytes: Int64
        switch inventory?.state {
        case .installed(let size): bytes = size
        case .loaded(let size, _): bytes = size
        default: bytes = 0
        }
        switch availability {
        case .missing: return inventory?.state.isInstalled == true ? .installed(bytes: bytes) : .missing
        case .available: return .installed(bytes: bytes)
        case .loaded: return .loaded(bytes: bytes, coldLoadSeconds: nil)
        }
    }

    /// Package errors become app errors that each carry a real next step. No
    /// case is swallowed and none becomes a generic failure without its detail.
    static func translate(_ error: Error) -> RuntimeError {
        guard let runtimeError = error as? WhispletRuntime.RuntimeError else {
            return .failed(error.localizedDescription)
        }
        switch runtimeError {
        case .cancelled: return .cancelled
        case .notConfigured: return .notConfigured
        case .audioTooShort: return .audioTooShort
        case .speechModelLoadFailed, .modelMissing(role: "speech", _, _):
            return .modelMissing(.recogniser)
        case .serverExecutableMissing:
            return .failed(RuntimeHelperLocator.missingHelperExplanation)
        case .modelMissing(let role, _, _):
            return .modelMissing(role == "summary" ? .summaries : .cleanup)
        case .inputTooLong(_, let limit), .sentenceTooLong(_, let limit):
            return .inputTooLong(limit: limit)
        case .emptyOutput, .outputTruncated:
            return .emptyResult
        default:
            return .failed(String(describing: runtimeError))
        }
    }
}

/// Only package errors are translated here. Cancellation and the app's own
/// errors pass through unchanged, because the meeting controller reads them.
extension LocalRuntimeAdapter: MeetingProcessing {
    func transcribeMeeting(files: [URL], speakerModel: URL, moreSpeakers: Bool,
                           progress: @escaping @Sendable (String) async -> Void) async throws -> MeetingTranscription {
        guard !moreSpeakers || MeetingSpeakerModel.moreSpeakersReady else {
            throw RuntimeError.failed("Download the extra speaker files, then try again. The recording is saved.")
        }
        do {
            let result = try await runtime.transcribeMeeting(files: files, speakerModel: speakerModel,
                                                             moreSpeakers: moreSpeakers, progress: progress)
            return MeetingTranscription(passages: result.segments.enumerated().map {
                MeetingPassage(id: $0.offset + 1, start: $0.element.start, end: $0.element.end, speaker: $0.element.speaker, text: $0.element.text)
            }, loadSeconds: result.loadSeconds, operationSeconds: result.operationSeconds)
        } catch let error as WhispletRuntime.RuntimeError { throw Self.translate(error) }
    }
    func summaryGap() async -> MeetingSummaryGap? {
        let status = await runtime.status()
        guard status.isConfigured else { return nil } // Not an optional model: let the summary report it.
        guard let server = Self.bundledServerURL, FileManager.default.isExecutableFile(atPath: server.path) else { return .helper }
        if case .missing = status.summary { return .model }
        return nil
    }
    func summarizeMeeting(_ passages: [MeetingPassage]) async throws -> [MeetingClaim] {
        var result: [MeetingClaim] = []
        for section in MeetingClaim.Section.allCases {
            try Task.checkCancellation()
            let response: String
            do {
                response = try await runtime.meetingSummary(source: MeetingSummary.source(passages),
                    passages: Dictionary(uniqueKeysWithValues: passages.map { ($0.id, $0.text) }), section: section.rawValue)
            } catch let error as WhispletRuntime.RuntimeError { throw Self.translate(error) }
            result += try MeetingSummary.decodeSelections(response, section: section, passages: passages)
        }
        return result
    }
}
