import AppKit
import ApplicationServices
import OSLog

/// Prefer the target app's Paste command, avoiding global shortcut handlers.
/// A targeted Command-V is used only when the app exposes no Paste command.
final class SystemKeystrokes: KeystrokeSending {
    struct CouldNotPost: LocalizedError {
        var errorDescription: String? { "Whisplet could not deliver the paste command." }
    }

    private static let logger = Logger(subsystem: "org.example.whisplet", category: "Insertion")
    /// Finds the app's Paste command without pressing it. Nil when it has none.
    private let menuCommand: (pid_t) throws -> (() throws -> Void)?
    private let postKeys: (pid_t) throws -> Void

    init(menuCommand: @escaping (pid_t) throws -> (() throws -> Void)? = SystemKeystrokes.findMenuCommand,
         postKeys: @escaping (pid_t) throws -> Void = SystemKeystrokes.postKeys) {
        self.menuCommand = menuCommand
        self.postKeys = postKeys
    }

    func sendPaste(to processIdentifier: pid_t, confirm: @escaping () -> Bool) throws {
        // Keep AppKit command lookup/delivery on the main thread even when the
        // nonisolated async insertion service resumes on a worker executor.
        let send: () throws -> Void = {
            let press = try self.menuCommand(processIdentifier)
            // Menu discovery can take time. Whichever route is next, do not send
            // into a new app or field if the user moved while we were looking.
            guard confirm() else {
                Self.logger.notice("Paste refused: target or clipboard changed pid=\(processIdentifier)")
                throw CouldNotPost()
            }
            if let press { try press() } else { try self.postKeys(processIdentifier) }
        }
        if Thread.isMainThread { try send() }
        else { try DispatchQueue.main.sync(execute: send) }
    }

    private static func findMenuCommand(in pid: pid_t) throws -> (() throws -> Void)? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { throw CouldNotPost() }
        let app = AXUIElementCreateApplication(pid)
        guard let command = element(app, kAXMenuBarAttribute).flatMap({ pasteCommand(in: $0) }) else {
            logger.notice("Paste route=keyboard-fallback reason=no-menu-command pid=\(pid)")
            return nil
        }
        guard (attribute(command, kAXEnabledAttribute) as? NSNumber)?.boolValue == true else {
            logger.notice("Paste refused: app command disabled pid=\(pid)")
            throw CouldNotPost()
        }
        return {
            let result = AXUIElementPerformAction(command, kAXPressAction as CFString)
            logger.notice("Paste route=app-command pid=\(pid) result=\(result.rawValue)")
            // A timeout does not prove nothing happened. Never fall back after an
            // attempted action: doing so could paste the same dictation twice.
            guard result == .success else { throw CouldNotPost() }
        }
    }

    private static func pasteCommand(in item: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 4 else { return nil }
        // Identify standard Command-V independently of the UI language. Zero
        // means Command with no extra modifiers in AX's menu modifier mask.
        if (attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == "v",
           (attribute(item, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue == 0 {
            return item
        }
        for child in attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let command = pasteCommand(in: child, depth: depth + 1) { return command }
        }
        return nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func postKeys(to processIdentifier: pid_t) throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier,
              let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        else { throw CouldNotPost() }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(processIdentifier)
        up.postToPid(processIdentifier)
    }
}
