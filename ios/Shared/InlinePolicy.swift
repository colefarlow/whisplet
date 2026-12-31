import Foundation

/// Rules for dictating inside the keyboard. Nothing here is written to the app mailbox or to disk.
/// Phases reuse the mailbox names so the toolbar draws both routes the same way; `.requested` is "Starting".
struct InlineDictationState {
    static let byteLimit = 120 * 16_000 * 2 // Two minutes of 16 kHz mono Int16.
    static let silenceLimit: TimeInterval = 4

    private(set) var phase: SessionPhase?
    private(set) var generation = 0
    private(set) var message: String?
    private(set) var startedAt: Date?
    private(set) var processingSeconds: Double?
    private(set) var wordCount: Int?
    /// Set when dictating here failed, so the next tap opens Whisplet instead of failing again.
    var useApp = false
    private var pcm = Data()
    private var text: String?
    private var field: UUID?
    private var mayInsert = false
    private var heardSound = false
    private var reachedLimit = false
    private var changedAt = Date.distantPast

    var isBusy: Bool { phase.map { !$0.isTerminal } ?? false }
    var isCapturing: Bool { phase == .requested || phase == .recording }
    var isFull: Bool { pcm.count >= Self.byteLimit }

    /// The app keeps priority whenever it is listening or holds unfinished work, so audio is never captured twice.
    static func staysHere(ready: Bool, useApp: Bool, session: SessionEnvelope?, appListening: Bool) -> Bool {
        ready && !useApp && !appListening && session?.phase.isTerminal != false
    }

    mutating func begin(field: UUID?, now: Date) -> Bool {
        guard !isBusy else { return false }
        reset()
        phase = .requested
        self.field = field
        mayInsert = field != nil
        changedAt = now
        return true
    }

    mutating func receive(_ chunk: Data, now: Date) {
        guard isCapturing || phase == .processing, chunk.count.isMultiple(of: 2) else { return }
        pcm.append(chunk.prefix(Self.byteLimit - pcm.count))
        if !heardSound, chunk.contains(where: { $0 != 0 }) { heardSound = true }
        if phase == .requested {
            phase = .recording
            startedAt = now
            changedAt = now
        } else if heardSound { changedAt = now }
    }

    /// No audio at all, or only digital silence since the start.
    func isSilent(now: Date) -> Bool { isCapturing && now.timeIntervalSince(changedAt) >= Self.silenceLimit }

    /// Leaving the field even once, including A to B and back to A, means the person must choose where text goes.
    mutating func observe(field current: UUID?, now: Date) {
        if current == nil || current != field { mayInsert = false }
        if phase == .ready, now.timeIntervalSince(changedAt) >= SessionExchangeStore.sessionLifetime { reset() }
    }

    /// `explicit` is the person's own Stop. Every other ending keeps the words but waits for Insert.
    /// Returns false when nothing usable was heard.
    mutating func finish(explicit: Bool, now: Date) -> Bool {
        guard phase == .recording, heardSound else { return false }
        if !explicit { mayInsert = false }
        reachedLimit = isFull
        phase = .processing
        changedAt = now
        return true
    }

    mutating func takeAudio() -> Data {
        defer { pcm = Data() }
        return pcm
    }

    mutating func complete(_ result: String, generation: Int, now: Date) {
        guard phase == .processing, generation == self.generation else { return }
        // Spaces and line breaks around a snippet are deliberate, so trim only to test for words.
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return noWords() }
        text = result
        processingSeconds = max(0, now.timeIntervalSince(changedAt))
        wordCount = result.split(whereSeparator: \.isWhitespace).count
        phase = .ready
        message = (reachedLimit ? "Dictation stopped at the two-minute limit. Your words are ready here. " : "")
            + "Check that this is the field you want, then tap Insert."
        changedAt = now
    }

    /// Hands the text over once: by itself only into the untouched starting field, otherwise on a tap.
    mutating func takeText(field current: UUID?, tapped: Bool, now: Date) -> String? {
        observe(field: current, now: now)
        guard phase == .ready, tapped || mayInsert else { return nil }
        defer { text = nil }
        phase = .inserted
        message = nil
        return text
    }

    /// A normal result, not a fault: the next tap tries here again.
    mutating func noWords() { fail("No words were heard. Tap the microphone to try again.") }

    /// Each time the keyboard appears it tries here again, so a warning that promised Whisplet goes too.
    mutating func show() {
        if useApp, phase == .failed { reset() }
        useApp = false
    }

    mutating func hide() { mayInsert = false }

    mutating func fail(_ reason: String, useApp: Bool = false) {
        reset()
        phase = .failed
        message = reason
        self.useApp = self.useApp || useApp
    }

    mutating func reset() {
        let next = generation + 1, app = useApp
        self = InlineDictationState()
        generation = next
        useApp = app
    }
}

/// Releases loaded speech after five minutes without use. A process iOS suspends catches up when it resumes.
@MainActor
final class IdleRelease {
    nonisolated static let standardLimit: Duration = .seconds(300)
    private let limit: Duration
    private let release: @MainActor () async -> Bool
    private var waiting: Task<Void, Never>?

    /// `release` returns false while speech is in use, to be asked again later. One that suspends must check
    /// for cancellation when it resumes, because use may have begun meanwhile.
    init(limit: Duration = IdleRelease.standardLimit, release: @escaping @MainActor () async -> Bool) {
        self.limit = limit
        self.release = release
    }

    deinit { waiting?.cancel() }

    func hold() {
        waiting?.cancel()
        waiting = nil
    }

    /// Starts the wait over.
    func rearm(after first: Duration? = nil) {
        hold()
        waiting = Task { [limit, release] in
            var wait = first ?? limit
            while (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled {
                if await release() { return }
                wait = limit
            }
        }
    }
}
