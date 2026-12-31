import Foundation

/// The editor Whisplet captured when the user started speaking.
///
/// `token` is an opaque handle minted by whoever produced this target. Only the
/// producer knows what it refers to; the policy never interprets it, and asks
/// the producer whether it still points at the same element.
struct InsertionTarget: Equatable {
    var token: String
    var processIdentifier: pid_t
    var bundleIdentifier: String
    var appName: String
    var isEditable: Bool
    var isSecure: Bool
}

/// The rest of a target lookup that was too slow to finish before recording.
struct TargetSearch {
    var bundleIdentifier: String
    var find: () async -> InsertionTarget?
}

/// What happened when Whisplet tried to put text somewhere.
///
/// The best case is `pastePosted`, not "inserted": Whisplet requested Paste from
/// a revalidated target and allowed time for it to read the clipboard. That is still
/// not a receipt, and nothing in the app claims otherwise.
enum InsertionOutcome: Equatable {
    case pastePosted(appName: String)
    case refusedNoAccessibilityPermission
    case refusedPaste
    case refusedNoTarget
    case refusedTargetChanged(captured: String, current: String?)
    case refusedSecureField(appName: String)
    case refusedSecureInput
    case refusedNotEditable(appName: String)
    case cancelled

    var didPost: Bool {
        if case .pastePosted = self { return true }
        return false
    }

    /// One line the user can act on. Every refusal keeps the text, so every
    /// message says so.
    var message: String {
        switch self {
        case .pastePosted(let app): return "Sent to \(app)."
        case .refusedPaste:
            return "Whisplet could not confirm the paste command. Your text is saved. Check the editor before trying again."
        case .refusedNoAccessibilityPermission:
            return "Whisplet needs Accessibility access to put text into other apps. Your text is saved."
        case .refusedNoTarget:
            return "No text field was focused, so nothing was pasted. Your text is saved."
        case .refusedTargetChanged(let captured, let current):
            let now = current.map { "You are now in \($0)." } ?? "The editor has gone."
            return "You started dictating in \(captured). \(now) Nothing was pasted, and your text is saved."
        case .refusedSecureField(let app):
            return "\(app) has a password field focused. Whisplet will not type into it. Your text is saved."
        case .refusedSecureInput:
            return "Something on this Mac has secure keyboard entry switched on, so Whisplet will not send keystrokes. Your text is saved."
        case .refusedNotEditable(let app):
            return "Nothing editable is focused in \(app). Your text is saved."
        case .cancelled:
            return "Cancelled."
        }
    }
}

// MARK: - The system edges, behind protocols so they can be faked in tests

protocol TargetProviding: AnyObject {
    var hasAccessibilityPermission: Bool { get }
    /// True when macOS secure keyboard entry is active anywhere. Independent of
    /// the focused element's Accessibility role, because a password prompt can
    /// enable it without exposing a secure subrole.
    var isSecureInputActive: Bool { get }
    /// The focused editable element right now, if any. Minting a target may
    /// retain whatever the producer needs to answer `stillMatches` later.
    func currentTarget() -> InsertionTarget?
    /// Whether the element behind `captured` is still the focused one. The real
    /// implementation compares the actual `AXUIElement` rather than a
    /// description of it, so two fields that merely look alike never match.
    func stillMatches(_ captured: InsertionTarget) -> Bool
    /// Releases anything held for `token`.
    func release(_ token: String)
}

/// A whole-pasteboard snapshot: every item, every type, as raw bytes. Restoring
/// plain text alone would destroy a copied image, file or styled text.
struct PasteboardSnapshot: Equatable {
    /// One dictionary per pasteboard item, keyed by type identifier.
    var items: [[String: Data]]

    static let empty = PasteboardSnapshot(items: [])
    var isEmpty: Bool { items.isEmpty }
}

protocol PasteboardServicing: AnyObject {
    var changeCount: Int { get }
    func snapshot() -> PasteboardSnapshot
    /// Replaces the contents with plain text. Returns the resulting change count.
    @discardableResult func writePlainText(_ string: String) -> Int
    func restore(_ snapshot: PasteboardSnapshot)
}

protocol KeystrokeSending: AnyObject {
    /// Requests Paste from the validated process, using its own command when
    /// available and a process-targeted key event otherwise. Never posts globally.
    /// Calls `confirm` last, right before either route, and throws without
    /// sending anything if it says no.
    func sendPaste(to processIdentifier: pid_t, confirm: @escaping () -> Bool) throws
}

/// Lets tests drive the paste-consumption wait without real time passing.
protocol PasteDelaying: AnyObject {
    func wait(_ duration: Duration) async
}

final class RealPasteDelay: PasteDelaying {
    func wait(_ duration: Duration) async {
        try? await Task.sleep(for: duration)
    }
}

/// Decides whether text may be pasted, does the clipboard dance safely, and
/// never claims more than it knows.
struct InsertionService {
    let targets: TargetProviding
    let pasteboard: PasteboardServicing
    let keystrokes: KeystrokeSending
    var delay: PasteDelaying = RealPasteDelay()
    /// Whether to put the clipboard back afterwards.
    var restoreClipboard = true
    /// How long to leave the dictated text on the clipboard so the target can
    /// read it. `CGEvent` delivery is asynchronous, so restoring immediately
    /// would hand the target the *old* clipboard. This is a bounded wait, not a
    /// confirmation: the outcome stays "posted" either way.
    var pasteConsumptionDelay: Duration = .milliseconds(150)

    func insert(_ text: String,
                capturedTarget: InsertionTarget?,
                isCancelled: @escaping () -> Bool = { false }) async -> InsertionOutcome {
        guard !isCancelled() else { return .cancelled }
        guard targets.hasAccessibilityPermission else { return .refusedNoAccessibilityPermission }
        guard let captured = capturedTarget else { return .refusedNoTarget }

        // Revalidate immediately before posting. The user may have clicked away
        // while the model was working.
        guard let current = targets.currentTarget() else {
            return .refusedTargetChanged(captured: captured.appName, current: nil)
        }
        guard !current.isSecure else { return .refusedSecureField(appName: current.appName) }
        guard current.processIdentifier == captured.processIdentifier,
              current.bundleIdentifier == captured.bundleIdentifier,
              targets.stillMatches(captured)
        else {
            return .refusedTargetChanged(captured: captured.appName, current: current.appName)
        }
        guard !targets.isSecureInputActive else { return .refusedSecureInput }
        guard current.isEditable else { return .refusedNotEditable(appName: current.appName) }
        guard !isCancelled() else { return .cancelled }

        let previous = restoreClipboard ? pasteboard.snapshot() : PasteboardSnapshot.empty
        let countAfterWrite = pasteboard.writePlainText(text)

        var refusal: InsertionOutcome?
        do {
            try keystrokes.sendPaste(to: captured.processIdentifier) {
                refusal = finalRefusal(captured, clipboardCount: countAfterWrite, isCancelled: isCancelled)
                return refusal == nil
            }
        } catch {
            if let refusal {
                // Nothing was sent, so nothing is still reading the clipboard.
                await restoreIfUntouched(previous, expecting: countAfterWrite)
                return refusal
            }
            // An app command may time out after it was accepted. Give any
            // pending read the same clipboard window; never send a second paste.
            await delay.wait(pasteConsumptionDelay)
            await restoreIfUntouched(previous, expecting: countAfterWrite)
            return targets.hasAccessibilityPermission ? .refusedPaste : .refusedNoAccessibilityPermission
        }

        // Give the target time to actually read the clipboard before putting the
        // old contents back.
        await delay.wait(pasteConsumptionDelay)
        await restoreIfUntouched(previous, expecting: countAfterWrite)
        return .pastePosted(appName: current.appName)
    }

    /// The last look before the paste leaves. Finding the app's Paste command
    /// takes long enough for the user to move, or to copy something else.
    private func finalRefusal(_ captured: InsertionTarget, clipboardCount: Int,
                              isCancelled: () -> Bool) -> InsertionOutcome? {
        if isCancelled() { return .cancelled }
        guard targets.hasAccessibilityPermission else { return .refusedNoAccessibilityPermission }
        guard targets.stillMatches(captured) else {
            return .refusedTargetChanged(captured: captured.appName, current: nil)
        }
        guard !targets.isSecureInputActive else { return .refusedSecureInput }
        return pasteboard.changeCount == clipboardCount ? nil : .refusedPaste
    }

    /// Puts the old clipboard back only if nothing has written to it since
    /// Whisplet did. If the user or another app copied something in between,
    /// that newer content wins and is left alone.
    private func restoreIfUntouched(_ previous: PasteboardSnapshot, expecting expectedCount: Int) async {
        guard restoreClipboard else { return }
        guard pasteboard.changeCount == expectedCount else { return }
        pasteboard.restore(previous)
    }
}
