import Foundation
import Observation

/// Handles text that has nowhere to go yet.
///
/// A dictation started from Whisplet's own window or menu bar captures Whisplet
/// as the target, which is useless: pasting there would put the text into
/// Whisplet. Rather than pretend, the text is kept and the user is asked to
/// click into the editor they actually want. The paste happens on that
/// deliberate switch, and is still revalidated at the moment it is posted.
///
/// Nothing here reaches for a target on its own. `editorBecameFrontmost` is
/// called by the app when the user switches to another application.
@MainActor
@Observable
final class DeliveryCoordinator {
    /// Text waiting for a destination.
    struct Pending: Equatable {
        var text: String
        var recordID: UUID?
    }

    enum State: Equatable {
        case idle
        /// Held, but not asking for anything. The user can copy it or arm it.
        case holding(Pending)
        /// Armed: the next app the user switches to becomes the destination.
        case waitingForEditor(Pending)
        case delivered(message: String)
        case failed(message: String, pending: Pending)

        var pending: Pending? {
            switch self {
            case .holding(let pending), .waitingForEditor(let pending): return pending
            case .failed(_, let pending): return pending
            default: return nil
            }
        }

        var isWaiting: Bool {
            if case .waitingForEditor = self { return true }
            return false
        }
    }

    private(set) var state: State = .idle
    private let insertion: InsertionService
    /// A paste is in flight. Another app switch must not send the text again.
    private var isDelivering = false
    /// Told when a delivery changed a record's outcome, so history stays true.
    var onDelivered: ((UUID, String) -> Void)?

    init(insertion: InsertionService) {
        self.insertion = insertion
    }

    /// Keeps text that could not be delivered.
    func hold(_ text: String, recordID: UUID?) {
        guard !text.isEmpty else { return }
        state = .holding(Pending(text: text, recordID: recordID))
    }

    /// The user asked to send it somewhere. From here the next switch to
    /// another app is treated as the choice of destination.
    func armForNextEditor() {
        guard let pending = state.pending else { return }
        state = .waitingForEditor(pending)
    }

    func cancel() {
        state = .idle
    }

    /// The user switched to another application. Only acts while armed, so an
    /// ordinary app switch never triggers a paste.
    func editorBecameFrontmost(_ target: InsertionTarget?) async {
        guard !isDelivering, case .waitingForEditor(let pending) = state else { return }
        guard let target else {
            state = .failed(message: "Nothing editable was focused there. Your text is still here.",
                            pending: pending)
            return
        }
        // The service revalidates the target again before it posts anything.
        isDelivering = true
        let outcome = await insertion.insert(pending.text, capturedTarget: target)
        isDelivering = false
        if outcome.didPost, let id = pending.recordID { onDelivered?(id, pending.text) }
        // The user may have discarded this text, or held newer text, meanwhile.
        guard state == .waitingForEditor(pending) else { return }
        state = outcome.didPost
            ? .delivered(message: outcome.message)
            : .failed(message: outcome.message, pending: pending)
    }

    /// What to tell the user right now.
    var instruction: String? {
        switch state {
        case .idle, .delivered: return nil
        case .holding:
            return "This text is saved. Choose \u{201C}Send to my editor\u{201D}, then click into the app you want it in."
        case .waitingForEditor:
            return "Now click into the editor you want this in. Whisplet will paste it there and nowhere else."
        case .failed(let message, _):
            return message
        }
    }
}
