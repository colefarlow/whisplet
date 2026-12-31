import Foundation
import Observation

/// Where a dictation is in its life. The HUD renders this directly.
enum SessionPhase: Equatable {
    case idle
    case listening(elapsed: TimeInterval)
    case transcribing
    case cleaning
    case delivered(message: String)
    case needsAttention(Recovery)

    var isBusy: Bool {
        switch self {
        case .listening, .transcribing, .cleaning: return true
        default: return false
        }
    }
}

/// Something went wrong, the text is safe, and there is a specific thing the
/// user can do next.
struct Recovery: Equatable {
    var headline: String
    var detail: String
    /// The text Whisplet is holding. Never discarded on failure.
    var text: String
    /// Present when cleanup failed and the raw transcript is the fallback the
    /// user can choose deliberately.
    var rawAlternative: String?
    var recordID: UUID?
    var actions: [Action]
    /// Transcription succeeded and the text is available, but no paste was sent.
    var isTranscriptionReady = false
    /// Transcribing failed, with or without a recording left to try again.
    var isTranscriptionFailure = false

    enum Action: String, Equatable {
        case copy, retryInsert, retryCleanup, retryTranscribe, useRaw, openSettings, dismiss

        var title: String {
            switch self {
            case .copy: return "Copy"
            case .retryInsert: return "Send to an app"
            case .retryCleanup: return "Clean up again"
            case .retryTranscribe: return "Transcribe again"
            case .useRaw: return "Use the raw text"
            case .openSettings: return "Open Settings"
            case .dismiss: return "Dismiss"
            }
        }
    }
}

/// One dictation at a time. Owns the state machine and the cancellation rule
/// that stops a late result from being published or inserted.
///
/// Everything it touches is behind a protocol, so the whole machine is testable
/// without a microphone, a model or another app.
@MainActor
@Observable
final class SessionCoordinator {
    private(set) var phase: SessionPhase = .idle {
        didSet {
            guard phase != oldValue else { return }
            onPhaseChange?(phase)
        }
    }

    /// Told about every phase change, by the coordinator itself. This is what
    /// drives the HUD. It deliberately does not depend on a SwiftUI window or a
    /// menu popover being on screen: a menu-bar-only dictation has neither, and
    /// still has to finish, dismiss and lay out correctly.
    var onPhaseChange: ((SessionPhase) -> Void)?
    private(set) var level: Float = 0
    /// Bumped by every start and every cancel. A result carrying a stale
    /// generation is dropped rather than inserted.
    private(set) var generation: Int = 0

    private let recorder: AudioRecording
    private let insertion: InsertionService
    private let discarder: AudioDiscarding
    private let clock: () -> Date
    /// Monotonic seconds, for measuring how long a dictation actually took.
    /// Injectable so tests can advance it without waiting.
    private let monotonic: () -> Double
    /// When the user stopped speaking, on the monotonic clock.
    private var finishedSpeakingAt: Double?
    private var runtime: LocalRuntime
    private var capturedTarget: InsertionTarget?
    /// Set while this session's editor is still being looked up. The stream
    /// ends when the search answers or the session does, whichever is first.
    private var targetSearch: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation,
                               lookup: Task<InsertionTarget?, Never>)?
    private var startedAt: Date?
    private var activeGeneration: Int?
    /// The recording this session owns from `stop()` until it is either
    /// referenced by a saved record or deleted. Nothing else may remove it, and
    /// no path may forget it.
    private var ownedAudio: RecordedAudio?
    /// The entry for `ownedAudio` as far as it has got, so quitting can save it.
    private var draft: DictationRecord?
    /// The recorder call under way, and everything queued behind it.
    private var recorderCalls: Task<Void, Never>?
    private var isStartingRecorder = false
    /// True when the shortcut press that is still being judged opened this
    /// session. A press during somebody else's session never owns it.
    private var startedByPress = false
    /// Settings are read once, when the session starts. Reading them again after
    /// the model finishes would pick up whatever app the user has since moved
    /// to, and clean the text for the wrong one.
    private var sessionSettings = SessionSettings()

    /// Called with a finished record so the app can persist it.
    var onFinished: ((DictationRecord) -> Void)?
    /// Called when a retry changed an existing record.
    var onUpdated: ((DictationRecord) -> Void)?
    /// Supplies the settings the session needs at the moment it starts.
    var settings: () -> SessionSettings

    struct SessionSettings {
        var cleanUpByDefault = false
        var postProcessor = TextPostProcessor()
        var keepAudio = true
        var microphoneID: String?
        /// Whether to pick the style from the app being dictated into.
        var matchAppStyle = true
        /// Looks up the profile for a category. Called once, with the category
        /// derived from the target captured at the start of the session, so
        /// switching apps while the model works cannot change the style.
        var controlsForCategory: (StyleProfile.Category) -> StyleControls = { _ in StyleControls() }
    }

    /// The style category for this session, from the target captured at begin.
    private var sessionCategory: StyleProfile.Category = .everythingElse

    init(recorder: AudioRecording,
         insertion: InsertionService,
         runtime: LocalRuntime,
         settings: @escaping () -> SessionSettings,
         discarder: AudioDiscarding = AudioLibraryDiscarder(),
         clock: @escaping () -> Date = Date.init,
         monotonic: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.recorder = recorder
        self.insertion = insertion
        self.runtime = runtime
        self.settings = settings
        self.discarder = discarder
        self.clock = clock
        self.monotonic = monotonic
    }

    func replaceRuntime(_ runtime: LocalRuntime) { self.runtime = runtime }

    var isRecording: Bool {
        if case .listening = phase { return true }
        return false
    }

    // MARK: - Lifecycle

    /// Begins recording. Captures the target now, because by the time the text
    /// exists the user may be somewhere else. `search` finishes a lookup that
    /// would otherwise keep the microphone waiting.
    func begin(target: InsertionTarget?, search: TargetSearch? = nil, byPress: Bool = false) async {
        guard !phase.isBusy else { return }
        startedByPress = byPress
        draft = nil
        generation += 1
        let mine = generation
        activeGeneration = mine
        capturedTarget = target
        targetSearch = nil
        if let search {
            // Detached, so it starts now rather than once this actor is free.
            let lookup = Task.detached { await search.find() }
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            targetSearch = (stream, continuation, lookup)
            Task {
                let found = await lookup.value
                if isCurrent(mine) {
                    capturedTarget = found
                    endTargetSearch()
                } else if let token = found?.token, token != capturedTarget?.token, targetSearch == nil {
                    // This session ended first, and no newer one uses the field
                    // or is about to: a search in the same field shares its token.
                    targetsRelease?(token)
                }
            }
        }
        startedAt = clock()
        // Read the settings once, here. Everything downstream uses this copy.
        sessionSettings = settings()
        // The style follows the editor the user is actually dictating into,
        // decided now from the target already in hand. No second AX probe.
        sessionCategory = sessionSettings.matchAppStyle
            ? StyleRouter.category(for: target?.bundleIdentifier ?? search?.bundleIdentifier)
            : .everythingElse
        phase = .listening(elapsed: 0)

        do {
            try await onRecorder { [self] in
                // Cancelled while waiting for its turn: the microphone never opens.
                guard isCurrent(mine) else { return }
                isStartingRecorder = true
                defer { isStartingRecorder = false }
                try await recorder.start(deviceID: sessionSettings.microphoneID)
                // A cancel that arrived while `start` was awaiting must still win.
                if !isCurrent(mine) { await recorder.cancel() }
            }
        } catch {
            // A start that fails while a newer session is already under way must
            // not clobber it.
            guard isCurrent(mine) else { return }
            activeGeneration = nil
            capturedTarget = nil
            fail(headline: "Could not start recording",
                 detail: error.localizedDescription,
                 text: "",
                 actions: [.openSettings, .dismiss])
        }
    }

    /// Runs recorder calls one at a time, in the order they were asked for, so a
    /// slow start or stop left over from one session can never hit the next.
    private func onRecorder<T>(_ call: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = recorderCalls
        let next = Task { @MainActor in
            await previous?.value
            return try await call()
        }
        recorderCalls = Task { _ = await next.result }
        return try await next.value
    }

    func updateLevel(_ value: Float, elapsed: TimeInterval) {
        guard case .listening = phase else { return }
        level = value
        phase = .listening(elapsed: elapsed)
    }

    /// Escape, or any explicit cancel. Bumping the generation is what guarantees
    /// a result already in flight is never inserted.
    func cancel(stoppingModel: Bool = true) async {
        generation += 1
        activeGeneration = nil
        releaseTarget()
        // Taken now, so nothing recorded later can be mistaken for it.
        let audio = ownedAudio
        ownedAudio = nil
        level = 0
        // Straight away, so a dictation begun while the microphone is still
        // closing is accepted. It waits its turn for the recorder.
        phase = .idle
        // A start in progress closes the microphone itself once it returns.
        if !isStartingRecorder { try? await onRecorder { [self] in await recorder.cancel() } }
        // Stop the model too, not just the microphone. Without this the runtime
        // keeps working on a session nobody will ever see.
        if stoppingModel { await runtime.cancel() }
        // A cancel after `stop()` has already produced a file must remove it;
        // the recorder no longer knows about it by then.
        if let audio { discarder.discard(fileNamed: audio.fileName) }
    }

    /// A press too short to be speech. It drops the recording it opened itself;
    /// during a session started some other way it is the user saying stop.
    func endShortTap() async {
        guard isRecording else { return }
        // Nothing has reached the model yet, and other text work may be using it.
        if startedByPress { await cancel(stoppingModel: false) } else { await finish() }
    }

    /// Whisplet is quitting, so the transcript will never arrive. Saves what was
    /// said as an entry History can transcribe again.
    func saveForQuit() async {
        guard phase.isBusy else { return }
        if isRecording, let mine = activeGeneration {
            phase = .transcribing
            _ = try? await stopRecorder(for: mine)
        } else {
            await recorderCalls?.value
        }
        // A retry of a saved entry owns nothing: History already has it.
        guard let audio = ownedAudio else { return }
        generation += 1
        activeGeneration = nil
        var record = draft ?? newRecord(for: audio)
        record.reviewWarnings = (record.reviewWarnings ?? []) + [Self.quitWarning]
        settleAudio(on: &record, keep: sessionSettings.keepAudio)
        if !record.rawText.isEmpty || record.audioFile != nil { onFinished?(record) }
        releaseTarget()
        phase = .idle
    }

    /// Called by the app to release whatever the target provider retained.
    var targetsRelease: ((String) -> Void)?

    /// Discards `audio` only while the coordinator still owns that recording. A
    /// late exit from an old session must not delete a newer one's.
    private func discardOwnedAudio(_ audio: RecordedAudio) {
        guard ownedAudio?.fileName == audio.fileName else { return }
        ownedAudio = nil
        discarder.discard(fileNamed: audio.fileName)
    }

    /// The user let go of the key, or hands-free timed out.
    func finish() async {
        guard case .listening = phase, let mine = activeGeneration else { return }
        // The clock the user cares about starts here, when they stop speaking.
        finishedSpeakingAt = monotonic()
        phase = .transcribing
        let audio: RecordedAudio
        do {
            audio = try await stopRecorder(for: mine)
        } catch {
            guard isCurrent(mine) else { return }
            activeGeneration = nil
            fail(headline: "The recording did not finish",
                 detail: "\(error.localizedDescription) Nothing was captured, so there is nothing to transcribe.",
                 text: "",
                 actions: [.dismiss])
            return
        }
        guard isCurrent(mine) else { return }
        await process(audio, generation: mine)
    }

    /// Stops the microphone. From then on the session owns the file, and every
    /// exit either saves a record that references it or deletes it.
    private func stopRecorder(for mine: Int) async throws -> RecordedAudio {
        try await onRecorder { [self] in
            let audio = try await recorder.stop()
            if isCurrent(mine) { ownedAudio = audio } else { discarder.discard(fileNamed: audio.fileName) }
            return audio
        }
    }

    // MARK: - The pipeline

    private func newRecord(for audio: RecordedAudio) -> DictationRecord {
        DictationRecord(
            startedAt: startedAt ?? clock(),
            duration: audio.duration,
            rawText: "",
            cleanedText: nil,
            insertedText: nil,
            targetApp: capturedTarget.map { TargetApp(bundleIdentifier: $0.bundleIdentifier, name: $0.appName) },
            models: ModelsUsed(),
            timings: StageTimings(),
            outcome: .heldForRecovery,
            // The reference is set now and only cleared once the file is really
            // deleted, so a recording can never be stranded without a pointer.
            audioFile: audio.fileName,
            reviewWarnings: audio.endedEarly.map { ["\(Self.earlyWarning) \($0)"] }
        )
    }

    private func process(_ audio: RecordedAudio, generation mine: Int) async {
        let config = sessionSettings
        var record = newRecord(for: audio)

        // 1. Transcribe.
        let transcription: TranscriptionResult
        do {
            transcription = try await runtime.transcribe(audioAt: audio.fileURL, vocabulary: config.postProcessor.applyDictionary ? config.postProcessor.dictionary : [])
        } catch {
            guard isCurrent(mine) else {
                discardOwnedAudio(audio)
                return
            }
            // A failed transcription still leaves a real recording. Keep it, so
            // the user can try again once the model is sorted out — unless they
            // have asked Whisplet not to keep audio at all.
            finishWithFailure(record: record, error: error,
                              headline: "Could not transcribe that",
                              text: "", actions: [.retryTranscribe, .openSettings, .dismiss])
            return
        }
        // A very short dictation can get here before its editor was found.
        if isCurrent(mine), let targetSearch { for await _ in targetSearch.stream {} }
        guard isCurrent(mine) else {
            discardOwnedAudio(audio)
            return
        }
        record.targetApp = capturedTarget.map { TargetApp(bundleIdentifier: $0.bundleIdentifier, name: $0.appName) }

        record.rawText = transcription.text
        record.models.recogniser = transcription.modelName
        record.timings.transcribeSeconds = transcription.seconds
        note(load: transcription.loadSeconds, warm: transcription.wasWarm, on: &record)

        record.recoveredPassages = transcription.recoveredPassages.isEmpty ? nil : transcription.recoveredPassages
        if !transcription.warnings.isEmpty { record.reviewWarnings = (record.reviewWarnings ?? []) + transcription.warnings }
        record.dictionaryHitsApplied = transcription.dictionaryHits
        record.cleanedText = transcription.vocabularyText
        // Coverage and optional vocabulary warnings are advisory for live
        // dictation. Keep their evidence in History without blocking delivery
        // of the main transcript. Separate recovered passages are never pasted.
        if !transcription.warnings.isEmpty && record.bestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            record.timings.totalSeconds = total(record)
            record.timings.endToEndSeconds = elapsedSinceSpeaking()
            settleAudio(on: &record, keep: config.keepAudio)
            onFinished?(record)
            releaseTarget()
            activeGeneration = nil
            phase = .needsAttention(Recovery(headline: "Review this transcript",
                detail: (record.reviewWarnings ?? []).joined(separator: " "), text: record.bestText,
                rawAlternative: nil, recordID: record.id,
                actions: record.audioFile == nil ? [.copy, .dismiss] : [.retryTranscribe, .copy, .dismiss]))
            return
        }

        // 2. Dictionary and snippets. App-owned post-processing on the text the
        //    recogniser produced; it does not bias decoding.
        let processed = config.postProcessor.run(on: transcription.vocabularyText ?? transcription.text)
        var text = processed.text
        if text != transcription.text { record.cleanedText = text }
        draft = record

        // 3. Cleanup, if the user wants it. When it fails, the transcript goes
        //    to the editor through the same checks, and the result says so.
        //    Advisory warnings stay in History; they must not disable the
        //    constrained cleaner or cause raw hesitation to be pasted.
        var cleanupProblem: String?
        if config.cleanUpByDefault {
            phase = .cleaning
            do {
                let cleaned = try await runtime.cleanUp(text,
                                                        controls: config.controlsForCategory(sessionCategory),
                                                        category: sessionCategory)
                guard isCurrent(mine) else {
                    discardOwnedAudio(audio)
                    return
                }
                record.cleanedText = cleaned.text
                record.models.cleanup = cleaned.modelName
                record.timings.cleanupSeconds = cleaned.seconds
                note(load: cleaned.loadSeconds, warm: cleaned.wasWarm, on: &record)
                text = cleaned.text
            } catch {
                guard isCurrent(mine) else {
                    discardOwnedAudio(audio)
                    return
                }
                let message = (error as? RuntimeError)?.errorDescription ?? error.localizedDescription
                let problem = "\(Self.cleanupWarning) \(message)"
                cleanupProblem = problem
                record.reviewWarnings = (record.reviewWarnings ?? []) + [problem]
            }
        }

        record.timings.totalSeconds = total(record)
        draft = record
        guard isCurrent(mine) else {
            discardOwnedAudio(audio)
            return
        }

        // A hesitation-only recording cleans to nothing. Keep its original
        // for recovery, but do not paste the filler back into the editor.
        if text.isEmpty {
            record.timings.endToEndSeconds = elapsedSinceSpeaking()
            settleAudio(on: &record, keep: config.keepAudio)
            onFinished?(record)
            releaseTarget()
            activeGeneration = nil
            if let early = audio.endedEarly {
                report(headline: Self.earlyWarning, detail: "\(early) No words were heard before that.")
            } else {
                phase = .idle
            }
            return
        }

        // 4. Insert, revalidating the target first.
        let outcome = await insertion.insert(text, capturedTarget: capturedTarget) { [weak self] in
            guard let self else { return true }
            return self.activeGeneration != mine
        }
        guard isCurrent(mine) else {
            discardOwnedAudio(audio)
            return
        }
        // Measured after the paste, so the figure includes model loading, the
        // queueing and the paste-consumption wait: what the dictation felt like.
        record.timings.endToEndSeconds = elapsedSinceSpeaking()
        settleAudio(on: &record, keep: config.keepAudio)

        record.dictionaryHitsApplied = transcription.dictionaryHits.merging(processed.dictionaryHits, uniquingKeysWith: +)
        record.snippetUsesApplied = processed.snippetUses

        if outcome.didPost {
            record.insertedText = text
            record.outcome = .pastePosted
            onFinished?(record)
            phase = .delivered(message: [outcome.message, audio.endedEarly.map { _ in Self.earlyWarning },
                                         cleanupProblem.map { _ in Self.cleanupWarning }].compactMap { $0 }.joined(separator: " "))
        } else if outcome == .cancelled {
            return
        } else {
            record.outcome = .heldForRecovery
            onFinished?(record)
            var actions: [Recovery.Action] = outcome == .refusedNoAccessibilityPermission
                ? [.openSettings, .copy, .dismiss] : [.retryInsert, .copy, .dismiss]
            if cleanupProblem != nil { actions.insert(.retryCleanup, at: 1) }
            phase = .needsAttention(Recovery(
                headline: "Transcription ready",
                detail: [outcome.message, audio.endedEarly.map { "\(Self.earlyWarning) \($0)" }, cleanupProblem].compactMap { $0 }.joined(separator: " "),
                text: text,
                rawAlternative: record.cleanedText == nil ? nil : transcription.text,
                recordID: record.id,
                actions: actions,
                isTranscriptionReady: true))
        }
        releaseTarget()
        activeGeneration = nil
    }

    /// Decides the fate of the session's recording exactly once. Either the
    /// record keeps its reference, or the file is deleted and the reference
    /// cleared — never one without the other.
    private func settleAudio(on record: inout DictationRecord, keep: Bool) {
        guard let audio = ownedAudio else {
            record.audioFile = nil
            return
        }
        ownedAudio = nil
        if keep {
            record.audioFile = audio.fileName
        } else {
            discarder.discard(fileNamed: audio.fileName)
            record.audioFile = nil
        }
    }

    private static let cleanupWarning = "Cleanup did not run."
    private static let earlyWarning = "The recording ended early."
    private static let quitWarning = "Whisplet quit before this dictation was finished."

    /// Also stops the lookup, so an ended session does not keep asking the app.
    private func endTargetSearch() {
        targetSearch?.lookup.cancel()
        targetSearch?.continuation.finish()
        targetSearch = nil
    }

    private func releaseTarget() {
        endTargetSearch()
        if let token = capturedTarget?.token { targetsRelease?(token) }
        capturedTarget = nil
    }

    private func finishWithFailure(record: DictationRecord, error: Error,
                                   headline: String, text: String,
                                   actions: [Recovery.Action]) {
        var record = record
        record.outcome = .failed
        record.timings.endToEndSeconds = elapsedSinceSpeaking()
        settleAudio(on: &record, keep: sessionSettings.keepAudio)
        // Save the record whenever there is anything to come back to: either
        // some text, or a recording the user can retry. Otherwise the audio
        // would exist with nothing pointing at it.
        if !record.rawText.isEmpty || record.audioFile != nil { onFinished?(record) }
        releaseTarget()
        let message = (error as? RuntimeError)?.errorDescription ?? error.localizedDescription
        let advice = (error as? RuntimeError)?.recoverySuggestion
        fail(headline: headline,
             detail: ((record.reviewWarnings ?? []) + [message, advice].compactMap { $0 }).joined(separator: " "),
             text: text,
             // Without a recording there is nothing to transcribe again.
             actions: actions.filter { $0 != .retryTranscribe || record.audioFile != nil },
             recordID: record.audioFile == nil ? nil : record.id,
             isTranscriptionFailure: true)
    }

    private func fail(headline: String, detail: String, text: String, actions: [Recovery.Action],
                      recordID: UUID? = nil, isTranscriptionFailure: Bool = false) {
        activeGeneration = nil
        releaseTarget()
        phase = .needsAttention(Recovery(headline: headline, detail: detail, text: text,
                                         rawAlternative: nil, recordID: recordID, actions: actions,
                                         isTranscriptionFailure: isTranscriptionFailure))
    }

    private func isCurrent(_ mine: Int) -> Bool { activeGeneration == mine }

    /// Accumulates model-load time across the stages of one dictation and
    /// records whether anything had to be loaded.
    private func note(load seconds: Double?, warm: Bool, on record: inout DictationRecord) {
        if let seconds {
            record.timings.modelLoadSeconds = (record.timings.modelLoadSeconds ?? 0) + seconds
        }
        record.timings.wasWarm = (record.timings.wasWarm ?? true) && warm
    }

    private func elapsedSinceSpeaking() -> Double? {
        guard let start = finishedSpeakingAt else { return nil }
        return monotonic() - start
    }

    private func total(_ record: DictationRecord) -> Double {
        (record.timings.transcribeSeconds ?? 0) + (record.timings.cleanupSeconds ?? 0)
    }

    func dismissAttention() {
        if case .needsAttention = phase { phase = .idle }
    }

    /// Surfaces a problem raised outside the pipeline, such as the capture
    /// dying mid-recording.
    func report(headline: String, detail: String) {
        phase = .needsAttention(Recovery(headline: headline, detail: detail, text: "",
                                         rawAlternative: nil, recordID: nil, actions: [.dismiss]))
    }

    // MARK: - Recovery actions that really run again

    /// Re-runs cleanup on a held transcript and saves the result. It starts from
    /// the held text, which already has the Dictionary and snippets applied.
    func retryCleanup(for record: DictationRecord) async {
        guard case .needsAttention(let recovery) = phase else { return }
        generation += 1
        let mine = generation
        activeGeneration = mine
        defer { if activeGeneration == mine { activeGeneration = nil } }
        phase = .cleaning
        do {
            let cleaned = try await runtime.cleanUp(record.bestText,
                                                    controls: sessionSettings.controlsForCategory(sessionCategory),
                                                    category: sessionCategory)
            guard isCurrent(mine) else { return }
            var updated = record
            if !cleaned.text.isEmpty { updated.cleanedText = cleaned.text }
            updated.models.cleanup = cleaned.modelName
            updated.timings.cleanupSeconds = cleaned.seconds
            updated.reviewWarnings?.removeAll { $0.hasPrefix(Self.cleanupWarning) }
            onUpdated?(updated)
            phase = .needsAttention(Recovery(
                headline: "Cleaned up",
                detail: "Whisplet has saved the cleaned version. The raw transcript is still there too.",
                text: updated.bestText,
                rawAlternative: record.rawText,
                recordID: record.id,
                actions: [.copy, .retryInsert, .dismiss]))
        } catch {
            guard isCurrent(mine) else { return }
            let message = (error as? RuntimeError)?.errorDescription ?? error.localizedDescription
            phase = .needsAttention(Recovery(
                headline: "Cleanup did not run",
                detail: "\(message) Your transcript is safe.",
                text: recovery.text,
                rawAlternative: record.rawText,
                recordID: record.id,
                actions: [.retryCleanup, .useRaw, .copy, .dismiss]))
        }
    }

    /// Retries a saved recording locally, without recording or inserting again.
    func retryTranscription(for record: DictationRecord, audioURL: URL) async {
        guard !phase.isBusy else { return }
        generation += 1
        let mine = generation
        activeGeneration = mine
        defer { if activeGeneration == mine { activeGeneration = nil } }
        let config = settings()
        sessionSettings = config
        sessionCategory = config.matchAppStyle ? StyleRouter.category(for: record.targetApp?.bundleIdentifier) : .everythingElse
        phase = .transcribing
        do {
            let transcription = try await runtime.transcribe(audioAt: audioURL, vocabulary: config.postProcessor.applyDictionary ? config.postProcessor.dictionary : [])
            guard isCurrent(mine) else { return }
            guard !transcription.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if !transcription.recoveredPassages.isEmpty {
                    var updated = record
                    updated.recoveredPassages = transcription.recoveredPassages
                    updated.reviewWarnings = transcription.warnings.isEmpty ? ["Review recovered passages for overlap before using them."] : transcription.warnings
                    onUpdated?(updated)
                    phase = .needsAttention(Recovery(headline: "Recovered passages need review",
                        detail: "Your previous transcript is unchanged. Local retries recovered separate passages in History.",
                        text: record.bestText, rawAlternative: nil, recordID: record.id,
                        actions: [.retryTranscribe, .copy, .dismiss]))
                    return
                }
                phase = .needsAttention(Recovery(headline: "No speech found",
                    detail: "The retry returned no text. Your previous transcript and recording are unchanged.",
                    text: record.bestText, rawAlternative: nil, recordID: record.id,
                    actions: [.retryTranscribe, .copy, .dismiss]))
                return
            }
            var updated = record
            updated.recoveredPassages = transcription.recoveredPassages.isEmpty ? nil : transcription.recoveredPassages
            updated.reviewWarnings = transcription.warnings.isEmpty ? nil : transcription.warnings
            updated.rawText = transcription.text
            updated.cleanedText = nil
            updated.models.cleanup = nil
            updated.models.recogniser = transcription.modelName
            updated.timings = StageTimings(transcribeSeconds: transcription.seconds,
                                           modelLoadSeconds: transcription.loadSeconds, wasWarm: transcription.wasWarm)
            let processed = config.postProcessor.run(on: transcription.vocabularyText ?? transcription.text)
            updated.dictionaryHitsApplied = transcription.dictionaryHits.merging(processed.dictionaryHits, uniquingKeysWith: +)
            updated.snippetUsesApplied = processed.snippetUses
            if processed.text != transcription.text { updated.cleanedText = processed.text }
            var cleanupProblem: String? = transcription.warnings.isEmpty ? nil : transcription.warnings.joined(separator: " ")
            if config.cleanUpByDefault {
                phase = .cleaning
                do {
                    let cleaned = try await runtime.cleanUp(processed.text,
                        controls: config.controlsForCategory(sessionCategory), category: sessionCategory)
                    guard isCurrent(mine) else { return }
                    updated.cleanedText = cleaned.text
                    updated.models.cleanup = cleaned.modelName
                    updated.timings.cleanupSeconds = cleaned.seconds
                    note(load: cleaned.loadSeconds, warm: cleaned.wasWarm, on: &updated)
                } catch {
                    guard isCurrent(mine) else { return }
                    cleanupProblem = error.localizedDescription
                }
            }
            guard isCurrent(mine) else { return }
            updated.timings.totalSeconds = total(updated)
            updated.outcome = .heldForRecovery
            onUpdated?(updated)
            phase = .needsAttention(Recovery(
                headline: !transcription.warnings.isEmpty ? "Review this transcript" : (cleanupProblem == nil ? "Transcript updated" : "Cleanup did not run"),
                detail: cleanupProblem.map { "\($0) The new original transcript is saved." }
                    ?? "The new transcript is saved here. Nothing was sent to another app.",
                text: updated.bestText,
                rawAlternative: updated.cleanedText == nil ? nil : updated.rawText,
                recordID: record.id,
                actions: !transcription.warnings.isEmpty ? [.retryTranscribe, .copy, .dismiss] : (cleanupProblem == nil ? [.copy, .dismiss] : [.retryCleanup, .copy, .dismiss]),
                isTranscriptionReady: true))
        } catch {
            guard isCurrent(mine) else { return }
            let message = (error as? RuntimeError)?.errorDescription ?? error.localizedDescription
            phase = .needsAttention(Recovery(
                headline: "Could not transcribe that",
                detail: "\(message) Your previous transcript and recording are unchanged.",
                text: record.bestText,
                rawAlternative: nil,
                recordID: record.id,
                actions: [.retryTranscribe, .openSettings, .dismiss]))
        }
    }

    /// Tries the paste again, against wherever the cursor is now. The target is
    /// captured fresh, because the point of retrying is that the user has since
    /// clicked back into the right place.
    func retryInsert(text: String, target: InsertionTarget?) async {
        let outcome = await insertion.insert(text, capturedTarget: target)
        if outcome.didPost {
            phase = .delivered(message: outcome.message)
        } else {
            phase = .needsAttention(Recovery(
                headline: "Still could not paste",
                detail: outcome.message,
                text: text,
                rawAlternative: nil,
                recordID: nil,
                actions: [.retryInsert, .copy, .dismiss]))
        }
    }

    /// Accepts the raw transcript as the answer, deliberately.
    func useRaw(for record: DictationRecord) {
        var updated = record
        updated.cleanedText = nil
        onUpdated?(updated)
        phase = .needsAttention(Recovery(
            headline: "Keeping the raw text",
            detail: "The cleaned version has been dropped for this dictation.",
            text: record.rawText,
            rawAlternative: nil,
            recordID: record.id,
            actions: [.copy, .retryInsert, .dismiss]))
    }

    func returnToIdle() {
        if case .delivered = phase { phase = .idle }
    }
}

/// What the recorder hands back. `fileURL` is inside the app's own audio folder.
struct RecordedAudio: Equatable {
    var fileURL: URL
    var fileName: String
    var duration: TimeInterval
    var sampleRate: Double = 16_000
    /// Why the capture stopped on its own, when it did. What was said before
    /// that is all here.
    var endedEarly: String?
}

protocol AudioRecording: AnyObject {
    func start(deviceID: String?) async throws
    /// Stops and returns what was captured, saying so when the capture ended
    /// early. Throws only if nothing was captured.
    func stop() async throws -> RecordedAudio
    /// Stops and discards. Nothing is left on disk.
    func cancel() async
}

/// Removing a recording Whisplet owns. Behind a protocol so the session's audio
/// lifecycle can be tested without a file system.
protocol AudioDiscarding: AnyObject {
    func discard(fileNamed name: String)
}

final class AudioLibraryDiscarder: AudioDiscarding {
    func discard(fileNamed name: String) { _ = AudioLibrary.delete(fileNamed: name) }
}
