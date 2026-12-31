import UIKit
#if KEYBOARD_RENDERING_TESTS
@testable import WhispletIOS
#endif

@MainActor
protocol InlineTranscriber: AnyObject {
    func prepare() async throws
    func transcribe(_ pcm: Data) async throws -> String
    func cancel()
}

@available(iOS 26, *)
extension InlineSpeech: InlineTranscriber {}

/// Dictation that stays in the current app: WebKit audio in, on-device speech out, one insertion.
@MainActor
final class InlineDictation {
    static let meetingMessage = "A meeting is being recorded. Stop it in Whisplet before dictating."
    private(set) var state = InlineDictationState()
    /// What a closed keyboard still has to say. iOS may bring the keyboard back as a new controller in this process.
    private static var parked: InlineDictationState?
    private weak var view: UIView?
    /// Nil whenever the app should handle dictation instead.
    private let makeSpeech: () -> InlineTranscriber?
    private let field: () -> UUID?
    private let insert: (String) -> Void
    private let changed: () -> Void
    /// Whisplet is recording a meeting or has one paused. Opening a microphone here would end it.
    private let meetingActive: () -> Bool
    private var visible = false
    private(set) var microphone: WebMicrophone?
    private var speech: InlineTranscriber?
    private var preparing: Task<Void, Error>?
    private var transcribing: Task<Void, Never>?
    private let idleLimit: Duration
    private lazy var idle = IdleRelease(limit: idleLimit) { [weak self] in self?.releaseIdle() ?? true }

    init(view: UIView, makeSpeech: @escaping () -> InlineTranscriber?, field: @escaping () -> UUID?,
         idleLimit: Duration = IdleRelease.standardLimit, meetingActive: @escaping () -> Bool = { MeetingActivity.isRecording() },
         insert: @escaping (String) -> Void, changed: @escaping () -> Void) {
        self.view = view
        self.makeSpeech = makeSpeech
        self.field = field
        self.idleLimit = idleLimit
        self.insert = insert
        self.changed = changed
        self.meetingActive = meetingActive
    }

    func show() {
        visible = true
        unpark()
        state.show()
        if state.message == Self.meetingMessage { state.reset() }
        warm()
        changed()
    }

    func hide() {
        visible = false
        state.hide()
        if state.isCapturing, !state.finish(explicit: false, now: Date()) {
            fail("Dictation stopped because the keyboard closed. Tap the microphone to start again.")
        }
        // Words already spoken wait for Insert.
        if let microphone, state.phase == .processing { transcribe(from: microphone) }
        else if !state.isBusy { close() }
        if state.phase == .ready { park() }
    }

    private func park() {
        guard !visible else { return }
        Self.parked = state
        state.reset()
    }

    private func unpark() {
        guard visible, !state.isBusy, let parked = Self.parked else { return }
        Self.parked = nil
        state = parked
    }

    /// Loads speech and the silent page for the next tap. Never opens the microphone.
    private func warm() {
        guard visible, !state.isBusy, !meetingActive(), let view else { return }
        if speech == nil {
            guard let next = makeSpeech() else { return }
            speech = next
            preparing = Task { [weak self] in
                do { try await next.prepare() } catch {
                    self?.speechUnavailable(next)
                    throw error
                }
            }
        }
        if microphone == nil {
            microphone = WebMicrophone(in: view, mayOpen: { [meetingActive] in !meetingActive() }) { [weak self] source, event in self?.receive(event, from: source) }
        }
        idle.rearm()
    }

    /// The keyboard may stay open unused. Nothing loads again until the next tap or appearance.
    private func releaseIdle() -> Bool {
        guard !state.isBusy else { return false }
        close()
        return true
    }

    /// Answers a tap during a meeting, whichever route would have recorded. False when nothing is in the way.
    func waitsForMeeting() -> Bool {
        guard !state.isBusy, meetingActive() else { return false }
        fail(Self.meetingMessage)
        return true
    }

    /// Call only from the person's tap.
    func start() -> Bool {
        warm()
        guard let microphone, speech != nil, state.begin(field: field(), now: Date()) else { return false }
        microphone.start()
        return true
    }

    func finish(explicit: Bool = true) {
        guard state.phase == .recording, let microphone else { return }
        guard state.finish(explicit: explicit, now: Date()) else {
            guard explicit else { return microphoneFailed() }
            close() // Stopped before any sound arrived.
            state.noWords()
            warm()
            return changed()
        }
        microphone.stop { [weak self, weak microphone] in
            if let microphone { self?.transcribe(from: microphone) }
        }
        Task { [weak self, weak microphone] in // A hung page never answers.
            try? await Task.sleep(for: .seconds(1))
            if let microphone { self?.transcribe(from: microphone) }
        }
        changed()
    }

    func insertReady() { deliver(tapped: true) }

    func cancel() {
        close()
        state.reset()
        warm()
        changed()
    }

    func fieldChanged() { state.observe(field: field(), now: Date()) }

    /// Runs while the keyboard is visible. If it stops, the page misses its heartbeat and closes the microphone.
    func tick(appActive: Bool) {
        unpark() // A closed keyboard may finish its words after this one appeared.
        fieldChanged()
        let meeting = meetingActive()
        if !meeting, state.message == Self.meetingMessage { state.reset() }
        if state.isCapturing {
            microphone?.beat()
            if appActive || meeting || state.isSilent(now: Date()) { interrupted() }
        } else if meeting, !state.isBusy {
            if speech != nil || microphone != nil { close() } // The next tap after the meeting loads them again.
        } else if appActive, !state.isBusy, state.phase != nil || speech != nil {
            close()
            state.reset()
        }
    }

    func receive(_ event: WebMicrophone.Event, from source: WebMicrophone) {
        guard source === microphone else { return }
        switch event {
        case .audio(let data):
            let starting = state.phase == .requested
            state.receive(data, now: Date())
            if state.isFull { finish(explicit: false) } else if starting { changed() }
        case .ended where state.isCapturing: interrupted()
        case .ended where state.phase == .processing: transcribe(from: source)
        case .ended: // An idle page was reclaimed; the next tap loads another.
            source.close()
            microphone = nil
        }
    }

    /// Keeps words already spoken, but leaves inserting them to the person.
    private func interrupted() {
        if state.phase == .recording { finish(explicit: false) } else { microphoneFailed() }
    }

    private func microphoneFailed() {
        if meetingActive() { return fail(Self.meetingMessage) }
        fail("The microphone did not work here. Tap it again to use Whisplet instead.", useApp: true)
    }

    private func speechUnavailable(_ failed: InlineTranscriber) {
        guard failed === speech, state.phase != .processing else { return }
        if state.isCapturing { return fail("Speech is not ready here. Tap the microphone to use Whisplet instead.", useApp: true) }
        state.useApp = true
        close()
        changed()
    }

    private func transcribe(from source: WebMicrophone) {
        guard source === microphone, state.phase == .processing, let speech, let preparing else { return }
        source.close()
        microphone = nil
        let audio = state.takeAudio(), generation = state.generation
        transcribing = Task { // Holds on to this object, so the words outlive a closed keyboard's controller.
            do {
                try await preparing.value
                let text = try await speech.transcribe(audio)
                completed(text, generation: generation)
            } catch InlineSpeechError.noSpeech {
                completed("", generation: generation)
            } catch {
                guard generation == state.generation else { return }
                fail("Those words could not be transcribed. Tap the microphone to use Whisplet instead.", useApp: true)
            }
        }
    }

    private func completed(_ text: String, generation: Int) {
        guard generation == state.generation else { return }
        state.complete(text, generation: generation, now: Date())
        close()
        if visible { return deliver(tapped: false) }
        park()
        changed()
    }

    private func deliver(tapped: Bool) {
        if let text = state.takeText(field: field(), tapped: tapped, now: Date()) { insert(text) }
        warm()
        changed()
    }

    private func fail(_ message: String, useApp: Bool = false) {
        close()
        state.fail(message, useApp: useApp)
        park()
        warm()
        changed()
    }

    private func close() {
        idle.hold()
        microphone?.close()
        speech?.cancel()
        preparing?.cancel()
        transcribing?.cancel()
        microphone = nil
        speech = nil
        preparing = nil
        transcribing = nil
    }
}
