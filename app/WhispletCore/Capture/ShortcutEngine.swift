import Foundation

/// Decides what a sequence of key events means. Pure logic: it never installs a
/// monitor, never posts an event and never touches a system setting. The AppKit
/// layer feeds it real events; tests feed it synthetic ones.
struct ShortcutEngine {
    /// What the app should do next.
    enum Action: Equatable {
        case start
        case finish
        case cancel
        /// A press too short to be speech. Ignored so a stray tap does not
        /// record a fraction of a second.
        case ignoredShortTap
        case none
    }

    /// The events the engine understands, already filtered to the bound key.
    /// A modifier-only binding such as Right Option produces `flagsChanged`
    /// only; it never produces `keyDown` or `keyUp`.
    enum Event: Equatable {
        case keyDown(at: TimeInterval)
        case keyUp(at: TimeInterval)
        /// Fn and the other modifiers arrive as a flags change, not a key press.
        case flagsChanged(isDown: Bool, at: TimeInterval)
        case escape
        /// The window server told us the key state was lost — app deactivated,
        /// display slept, a modal grabbed the keyboard. Treated as a release so
        /// recording can never stick on.
        case focusLost(at: TimeInterval)
    }

    var mode: ActivationMode = .holdToTalk
    /// Presses shorter than this are treated as a tap, not speech.
    var minimumHold: TimeInterval = 0.25
    /// Two taps within this window start a hands-free session.
    var doubleTapWindow: TimeInterval = 0.4

    private(set) var isDown = false
    private(set) var isRecording = false
    private var downAt: TimeInterval = 0
    private var lastTapAt: TimeInterval?

    mutating func handle(_ event: Event) -> Action {
        switch event {
        case .escape:
            // Escape always reports the cancel. Whether there is anything to
            // cancel is the app's business: a session may have been started
            // from a button or the menu bar, which this engine never saw.
            isRecording = false
            isDown = false
            return .cancel

        case .keyDown(let at), .flagsChanged(isDown: true, let at):
            // A repeat while already down is not a new press.
            guard !isDown else { return .none }
            isDown = true
            downAt = at
            // Hands-free toggles on press; a running session ends here.
            if mode == .handsFree {
                if isRecording { isRecording = false; return .finish }
                isRecording = true
                return .start
            }
            isRecording = true
            return .start

        case .keyUp(let at), .flagsChanged(isDown: false, let at):
            return release(at: at)

        case .focusLost(let at):
            // Never leave the key stuck down because the release went somewhere
            // else. This is the case that would otherwise record forever.
            guard isDown || isRecording else { return .none }
            return release(at: at)
        }
    }

    private mutating func release(at: TimeInterval) -> Action {
        guard isDown else { return .none }
        isDown = false
        let held = at - downAt

        guard mode == .holdToTalk else {
            // In hands-free the release means nothing; the session keeps going.
            return .none
        }
        guard isRecording else { return .none }

        if held < minimumHold {
            isRecording = false
            // Two quick taps are the hands-free gesture from the reference
            // interaction: start a session that keeps running after the release.
            if let previous = lastTapAt, at - previous <= doubleTapWindow {
                lastTapAt = nil
                isRecording = true
                return .start
            }
            lastTapAt = at
            return .ignoredShortTap
        }

        lastTapAt = nil
        isRecording = false
        return .finish
    }

    /// The app tells the engine when a session ended by another route — the
    /// hands-free silence timeout, a menu item, or a failure — so the next key
    /// press is interpreted correctly.
    mutating func sessionEndedExternally() {
        isRecording = false
        lastTapAt = nil
        // Also clear the key state. If the release event never reached us the
        // key would otherwise look held forever and the next press would be
        // ignored. A real release arriving afterwards is a harmless no-op.
        isDown = false
    }

    /// True when a double tap has started a session that outlives the key.
    var isHandsFreeSessionRunning: Bool { isRecording && !isDown }
}
