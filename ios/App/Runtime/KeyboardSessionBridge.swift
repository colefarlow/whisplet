import AVFoundation
import Foundation
import UIKit

/// Publishes in capture completion callbacks, before the UI can start another recording.
@MainActor
final class KeyboardSessionBridge {
    private let model: AppModel
    private let store: SessionExchangeStore?
    private let isForeground: @MainActor () -> Bool
    private var activeID: UUID? { didSet { activeExpiry = .distantFuture } }
    private var activeExpiry = Date.distantFuture
    private var operation: Task<Void, Never>?
    private var synchronizing = false
    private var interruption: NSObjectProtocol?
    private let meetingSignal: URL?
    private var signaled: (at: Date, paused: Bool)?

    init(model: AppModel, exchange: SessionExchangeStore? = try? SessionExchangeStore.appGroup(), meetingSignal: URL? = MeetingActivity.file, isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }) {
        self.model = model
        self.isForeground = isForeground
        store = exchange
        self.meetingSignal = meetingSignal
        // Left by a Whisplet that was closed mid-meeting. That meeting is over.
        if let meetingSignal { MeetingActivity.clear(meetingSignal) }
        model.didStart = { [weak self] in self?.started() }
        model.didStop = { [weak self] in self?.processingStarted() }
        model.didFinish = { [weak self] text in self?.finished(text) }
        model.didCancel = { [weak self] in self?.cancelled() }
        model.didFail = { [weak self] message in self?.failed(message) }
        interruption = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  type == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.interrupted() }
        }
    }

    func run() async {
        while !Task.isCancelled {
            tick()
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The microphone or its mailbox is gone. Keep the audio and stop claiming to listen.
    private func interrupted(atLimit: Bool = false) {
        if model.phase == .starting { operation?.cancel() }
        model.interrupt(atLimit: atLimit)
    }

    private func started() {
        guard let store else { return }
        do {
            // The keyboard trusts "recording" only with a fresh sign of life.
            model.refreshSessionStatus()
            try store.publishAvailability(active: model.keyboardSessionActive)
            if activeID == nil {
                if let old = try store.snapshot(), !old.phase.isTerminal { try store.cancel(sessionID: old.id) }
                activeID = try store.requestStart(inApp: true).id
            }
            if let id = activeID { try store.transition(sessionID: id, to: .recording) }
        } catch {
            discardActiveWork()
            model.errorMessage = "The keyboard session changed while starting. Start a new dictation."
        }
    }

    private func processingStarted() {
        guard let store, let id = activeID else { return }
        do {
            if try store.snapshot()?.phase == .recording { try store.transition(sessionID: id, to: .processing) }
        } catch { /* Locked or expired: the words still finish into History. */ }
    }

    private func finished(_ text: String) {
        guard let store, let id = activeID else { return }
        defer { activeID = nil }
        do {
            if let current = try store.snapshot(), current.id == id, current.phase == .recording {
                try store.transition(sessionID: id, to: .processing)
            }
            try store.publishResult(sessionID: id, text: text)
        } catch {
            model.runtimeDetail = "Text saved in History. The keyboard session ended before insertion."
        }
    }

    private func cancelled() {
        if let id = activeID { try? store?.cancel(sessionID: id) }
        // Withdraw a request not picked up yet, unless this cancel is making way for it.
        else if !synchronizing, let waiting = try? store?.snapshot(), waiting.phase == .requested { try? store?.cancel(sessionID: waiting.id) }
        activeID = nil
    }

    private func failed(_ message: String) {
        if let id = activeID { try? store?.transition(sessionID: id, to: .failed, message: message) }
        activeID = nil
    }

    private func discardActiveWork() {
        activeID = nil
        synchronizing = true
        operation?.cancel()
        operation = Task {
            await model.cancel()
            synchronizing = false
        }
    }

    /// Keeps the keyboard off the microphone while a meeting records or is paused.
    private func signalMeeting(now: Date = Date()) {
        guard let meetingSignal else { return }
        if model.meetings.ownsCapture {
            let paused = model.meetings.isPaused
            if let signaled, signaled.paused == paused, abs(now.timeIntervalSince(signaled.at)) < 1 { return }
            signaled = (now, paused)
            try? MeetingActivity.beat(meetingSignal, paused: paused, now: now)
        } else if signaled != nil {
            signaled = nil
            MeetingActivity.clear(meetingSignal)
        }
    }

    func tick() {
        signalMeeting()
        guard !synchronizing else { return }
        model.refreshSessionStatus()
        // A route change or media reset stops the engine without an interruption notice.
        if model.phase == .recording, !model.keyboardSessionActive { interrupted() }
        guard let store else { return }
        do {
            if store.endSessionRequested() {
                if model.phase == .processing { // Only the microphone goes off. The words still finish.
                    try store.publishAvailability(active: false)
                    return interrupted()
                }
                if let envelope = try store.snapshot(), !envelope.phase.isTerminal { try store.cancel(sessionID: envelope.id) }
                try store.publishAvailability(active: false)
                discardActiveWork()
                return
            }
            try store.publishAvailability(active: model.keyboardSessionActive)
            let envelope = try store.snapshot()
            model.keyboardStartPending = envelope?.phase == .requested
            if let id = activeID, envelope?.id != id {
                if Date() >= activeExpiry { // It ran out before it was replaced. Nobody canceled it.
                    activeID = nil
                    return interrupted(atLimit: true)
                }
                // A fast Cancel -> Dictate can replace the file between polls.
                // End the old microphone before accepting the replacement UUID.
                discardActiveWork()
                return
            }
            guard let session = envelope else { return }
            activeExpiry = session.expiresAt
            if session.phase == .cancelled {
                if activeID == session.id { discardActiveWork() }
                return
            }
            if session.phase == .expired {
                if activeID == session.id, model.phase != .processing { interrupted(atLimit: true) }
                return
            }
            if activeID == nil, session.isStaleRequest() {
                try store.transition(sessionID: session.id, to: .failed, message: "That request timed out. Tap the microphone to start again.")
                return
            }
            if session.phase == .requested, activeID == nil, let hold = model.meetingHold {
                try store.transition(sessionID: session.id, to: .failed, message: hold)
                return
            }
            if session.phase == .requested, activeID == nil,
               (isForeground() || model.keyboardSessionActive) {
                guard model.phase == .idle else {
                    try store.transition(sessionID: session.id, to: .failed, message: "Finish the current dictation first.")
                    return
                }
                activeID = session.id
                // Without a warm session Whisplet is on screen, whether by link or opened by hand.
                if !model.keyboardSessionActive { model.showsKeyboardHandoff = true }
                operation = Task {
                    guard activeID == session.id else { return }
                    await model.start(forKeyboard: true)
                }
                return
            }
            guard activeID == session.id else {
                if [.recording, .processing].contains(session.phase), model.phase == .idle {
                    try store.transition(sessionID: session.id, to: .failed, message: "The last dictation ended early. Open Whisplet to find your text or retry the recording.")
                }
                return
            }
            let stopped = session.command == .stop
            if session.phase == .recording, model.phase == .recording, stopped || Date() >= session.expiresAt {
                try store.transition(sessionID: session.id, to: .processing, message: stopped ? nil : "Dictation stopped at the ten-minute limit.")
                operation = Task { await model.stop() }
            }
        } catch {
            // Locking the phone makes the protected mailbox unreadable.
            if activeID != nil, model.phase != .processing { interrupted() }
            model.runtimeDetail = "Keyboard session unavailable. You can still dictate and copy from Whisplet."
        }
    }
}
