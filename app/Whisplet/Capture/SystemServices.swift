import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import OSLog

/// Permission state and the two user-initiated requests. Whisplet never asks
/// for anything on launch; each request happens because the user pressed a button.
enum AudioPermissions {
    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// Shows the system microphone prompt. Only call this from a button.
    static func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// Reads both permissions without prompting for either.
    static func snapshot() -> PermissionSnapshot {
        let microphone: MicrophoneAuthorization
        switch microphoneStatus {
        case .authorized: microphone = .authorized
        case .denied: microphone = .denied
        case .restricted: microphone = .restricted
        default: microphone = .notDetermined
        }
        return PermissionSnapshot(microphone: microphone, accessibility: hasAccessibility(prompt: false))
    }

    /// Read-only check. Passing `prompt: false` never shows a dialog, so it is
    /// safe to call while merely drawing a screen.
    static func hasAccessibility(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Opens the right pane of System Settings. Whisplet cannot grant itself
    /// Accessibility; the user does it, and this just saves them the hunt.
    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    static func openMicrophoneSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Supplies `PermissionState` with the real answers. Never prompts.
final class SystemPermissionReader: PermissionReading {
    func read() -> PermissionSnapshot { AudioPermissions.snapshot() }
}

/// Reads the frontmost app and its focused element through the Accessibility
/// API. Enables the app's accessibility tree, then asks what is focused and
/// whether it is a secure field. Never reads the element's value.
///
/// Identity is the real `AXUIElement`, retained against an opaque token and
/// compared with `CFEqual`. Two text fields that merely look alike — same role,
/// same position, no identifier — are different elements and compare unequal.
final class AccessibilityTargets: TargetProviding {
    /// Lookups run off the main thread while sessions end on it.
    private let lock = NSLock()
    private var retained: [String: FocusMatch<AXUIElement>] = [:]
    /// Each running app already asked for its accessibility tree, and when.
    private var primed: [pid_t: (app: NSRunningApplication, at: TimeInterval)] = [:]
    /// Electron builds its tree two seconds after the request. The rest is time to build it.
    private static let warmUpSeconds: TimeInterval = 4
    private static let manualAccessibility = "AXManualAccessibility" as CFString
    /// Codex rejects the Electron setting. It builds its tree for this one,
    /// while reporting that it is not implemented.
    private static let enhancedInterface = "AXEnhancedUserInterface" as CFString
    private static let codex = "com.openai.codex"
    private let logger = Logger(subsystem: "org.example.whisplet", category: "Insertion")

    var hasAccessibilityPermission: Bool { AudioPermissions.hasAccessibility(prompt: false) }

    /// Asks once per running app. Electron restarts its two-second countdown on
    /// every request, so asking again after a miss would keep its tree off.
    func enableAccessibility(for processIdentifier: pid_t) {
        guard hasAccessibilityPermission,
              let app = NSRunningApplication(processIdentifier: processIdentifier) else { return }
        // Claimed before asking, so two threads cannot both ask. Comparing the
        // app, not just its number, notices when macOS reuses the number.
        let isFirst = lock.withLock { () -> Bool in
            guard primed[processIdentifier]?.app != app else { return false }
            primed = primed.filter { !$0.value.app.isTerminated }
            primed[processIdentifier] = (app: app, at: ProcessInfo.processInfo.systemUptime)
            return true
        }
        guard isFirst else { return }
        let error = AXUIElementSetAttributeValue(AXUIElementCreateApplication(processIdentifier),
                                                 app.bundleIdentifier == Self.codex ? Self.enhancedInterface : Self.manualAccessibility,
                                                 kCFBooleanTrue)
        // Some apps act on the request and still report an error. Ask again
        // later only if this one may never have arrived.
        let mayBeLost = error == .cannotComplete || error == .apiDisabled || error == .invalidUIElement
        lock.withLock {
            primed[processIdentifier] = mayBeLost ? nil : (app: app, at: ProcessInfo.processInfo.systemUptime)
        }
    }

    /// Asks a second time, for an app that has lost its tree since. Does nothing
    /// until the last request has settled, so it never restarts a countdown.
    private func askAgain(_ pid: pid_t) {
        let isSettled = lock.withLock { () -> Bool in
            guard let asked = primed[pid]?.at,
                  ProcessInfo.processInfo.systemUptime >= asked + Self.warmUpSeconds else { return false }
            primed[pid] = nil
            return true
        }
        if isSettled { enableAccessibility(for: pid) }
    }

    /// Asked for its tree so recently that a missing editor may only be early.
    private func isWarmingUp(_ pid: pid_t) -> Bool {
        lock.withLock {
            guard let asked = primed[pid]?.at else { return false }
            return ProcessInfo.processInfo.systemUptime < asked + Self.warmUpSeconds
        }
    }

    /// Warming up, and an app that builds its tree on request. Being able to
    /// read the setting is the sign; its value can be false either way. Codex
    /// is known to build one and gives no sign.
    private func isBuildingTree(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        guard isWarmingUp(pid) else { return false }
        if app.bundleIdentifier == Self.codex { return true }
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), Self.manualAccessibility, &value) == .success
    }

    /// Whether anything on this Mac has secure keyboard entry on. A password
    /// prompt can turn this on without exposing a secure Accessibility subrole,
    /// so it is checked separately rather than inferred from the element.
    var isSecureInputActive: Bool { IsSecureEventInputEnabled() }

    func stillMatches(_ captured: InsertionTarget) -> Bool {
        let pid = captured.processIdentifier
        guard let match = lock.withLock({ retained[captured.token] }), hasAccessibilityPermission,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { return false }
        let reader = SystemFocusReader(processIdentifier: pid, attempts: match.namedByApplication ? 4 : 1)
        // The same field can become a password field, so ask again. Those
        // answers take time, so look at the frontmost app once more, last.
        return FocusFinder(reader: reader, processIdentifier: pid).isStillFocused(match)
            && isSecure(match.element) == false
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func release(_ token: String) {
        _ = lock.withLock { retained.removeValue(forKey: token) }
    }

    /// What the shortcut can learn without holding up the microphone: a few short
    /// questions. If that is not enough, the rest of the lookup comes
    /// back as a search to run while recording, tied to this app.
    func captureNow() -> (target: InsertionTarget?, search: TargetSearch?) {
        guard hasAccessibilityPermission, let app = NSWorkspace.shared.frontmostApplication,
              let bundleIdentifier = app.bundleIdentifier
        else { return (nil, nil) }
        let reader = SystemFocusReader(processIdentifier: app.processIdentifier, attempts: 1, timeout: 0.25)
        if case .value(let element) = reader.applicationFocus() {
            // The field can be slower than its app. Do not wait for that either.
            AXUIElementSetMessagingTimeout(element, 0.25)
            defer { AXUIElementSetMessagingTimeout(element, 0) }
            // A half-built tree can name the page before the field inside it.
            if !isWarmingUp(app.processIdentifier) || isEditable(element),
               let target = target(for: FocusMatch(element: element, namedByApplication: true), in: app) {
                return (target, nil)
            }
        }
        return (nil, TargetSearch(bundleIdentifier: bundleIdentifier) { await self.lookUp(in: app) })
    }

    /// The full lookup, off the main thread. Nil if `app` is no longer frontmost.
    /// Looks again only while a newly asked app builds its tree, and only in the
    /// window that was focused at the start. Never moves focus.
    func lookUp(in app: NSRunningApplication) async -> InsertionTarget? {
        let pid = app.processIdentifier
        let start = SystemFocusReader(processIdentifier: pid).focusedWindow()
        var target = resolve(in: app)
        if target == nil, app.bundleIdentifier == Self.codex { askAgain(pid) }
        while target == nil, case .value(let window) = start, isBuildingTree(app),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, isFocused(window, in: pid) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
            target = resolve(in: app, window: window)
        }
        return target
    }

    func currentTarget() -> InsertionTarget? {
        NSWorkspace.shared.frontmostApplication.flatMap { resolve(in: $0) }
    }

    private func isFocused(_ window: AXUIElement, in pid: pid_t) -> Bool {
        guard case .value(let current) = SystemFocusReader(processIdentifier: pid).focusedWindow() else { return false }
        return CFEqual(current, window)
    }

    /// `window`, when given, must still be the focused one once a field is found.
    private func resolve(in app: NSRunningApplication, window: AXUIElement? = nil) -> InsertionTarget? {
        let pid = app.processIdentifier
        do {
            guard hasAccessibilityPermission else { throw FocusFailure.application(AXError.apiDisabled.rawValue) }
            let reader = SystemFocusReader(processIdentifier: pid, enableAccessibility: { self.enableAccessibility(for: pid) })
            let match = try FocusFinder(reader: reader, processIdentifier: pid).find()
            if let window, !isFocused(window, in: pid) { throw FocusFailure.windowChanged }
            if isWarmingUp(pid), !isEditable(match.element), isBuildingTree(app) { throw FocusFailure.nothingFocused }
            return target(for: match, in: app)
        } catch {
            logger.notice("Focus refused: bundle=\(app.bundleIdentifier ?? "unknown", privacy: .public) pid=\(pid) reason=\(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func target(for match: FocusMatch<AXUIElement>, in app: NSRunningApplication) -> InsertionTarget? {
        guard let bundleIdentifier = app.bundleIdentifier else { return nil }
        let element = match.element
        // Looking can take a moment. The user may have left, or the app may have
        // stopped answering before it said whether this is a password field.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let isSecure = isSecure(element)
        else {
            logger.notice("Focus refused: bundle=\(bundleIdentifier, privacy: .public) pid=\(app.processIdentifier) reason=changedOrUnreadable")
            return nil
        }

        // Reuse the token when the focused element has not changed, so probing
        // the target twice in a row does not mint a second entry.
        let token = lock.withLock {
            let token = retained.first(where: { CFEqual($0.value.element, element) })?.key ?? UUID().uuidString
            retained[token] = match
            return token
        }
        return InsertionTarget(
            token: token,
            processIdentifier: app.processIdentifier,
            bundleIdentifier: bundleIdentifier,
            appName: app.localizedName ?? bundleIdentifier,
            isEditable: isSecure || isEditable(element),
            isSecure: isSecure)
    }

    /// Nil when the app gave no usable answer. Most native fields have no subrole at
    /// all, which is an answer: not secure.
    private func isSecure(_ element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) {
        case .success: return value as? String == (kAXSecureTextFieldSubrole as String)
        case .noValue, .attributeUnsupported: return false
        default: return nil
        }
    }

    private func isEditable(_ element: AXUIElement) -> Bool {
        let role = string(of: element, kAXRoleAttribute) ?? ""
        return role == (kAXTextFieldRole as String)
            || role == (kAXTextAreaRole as String)
            || role == (kAXComboBoxRole as String)
            || settable(element, kAXValueAttribute)
    }

    private func string(of element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }
}

/// `FocusReading` over the real Accessibility API, for one app.
private struct SystemFocusReader: FocusReading {
    let processIdentifier: pid_t
    /// Chromium needs a moment to build its tree after it is switched on.
    var attempts = 4
    /// Seconds to wait for each answer. Zero is the system default.
    var timeout: Float = 0
    var enableAccessibility: () -> Void = {}

    private var application: AXUIElement { AXUIElementCreateApplication(processIdentifier) }

    func applicationFocus() -> FocusRead<AXUIElement> {
        var result = FocusRead<AXUIElement>.absent
        let application = application
        AXUIElementSetMessagingTimeout(application, timeout)
        for attempt in 0..<attempts {
            result = element(application, kAXFocusedUIElementAttribute)
            if case .value = result { return result }
            if attempt == 0 { enableAccessibility() }
            if attempt < attempts - 1 { Thread.sleep(forTimeInterval: 0.04) }
        }
        return result
    }

    func systemWideFocus() -> FocusRead<AXUIElement> {
        element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
    }

    func focusedWindow() -> FocusRead<AXUIElement> { element(application, kAXFocusedWindowAttribute) }

    func owner(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    func same(_ first: AXUIElement, _ second: AXUIElement) -> Bool { CFEqual(first, second) }

    /// Both attributes in one round trip, because a window can hold thousands.
    func node(_ element: AXUIElement) -> FocusRead<(isFocused: Bool, children: [AXUIElement])> {
        AXUIElementSetMessagingTimeout(element, 0.25)
        defer { AXUIElementSetMessagingTimeout(element, 0) }  // back to the default
        var copied: CFArray?
        let names = [kAXFocusedAttribute, kAXChildrenAttribute] as CFArray
        let error = AXUIElementCopyMultipleAttributeValues(element, names, [], &copied)
        guard error == .success, let values = copied as? [AnyObject], values.count == 2 else { return .failed(error.rawValue) }
        for value in values where CFGetTypeID(value) == AXValueGetTypeID() {
            var problem = AXError.failure
            AXValueGetValue(value as! AXValue, .axError, &problem)
            guard Self.isAbsent(problem) else { return .failed(problem.rawValue) }
        }
        return .value((values[0] as? Bool ?? false, values[1] as? [AXUIElement] ?? []))
    }

    private static func isAbsent(_ error: AXError) -> Bool { error == .noValue || error == .attributeUnsupported }

    private func element(_ parent: AXUIElement, _ attribute: String) -> FocusRead<AXUIElement> {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(parent, attribute as CFString, &value)
        guard error == .success else { return error == .noValue ? .absent : .failed(error.rawValue) }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .absent }
        return .value(unsafeBitCast(value, to: AXUIElement.self))
    }
}

/// The real pasteboard. `changeCount` is what lets the insertion service tell
/// "nobody touched it" from "the user copied something".
///
/// The snapshot keeps every item and every type as raw bytes, so a copied image,
/// file or styled text survives a dictation. Restoring plain text alone would
/// quietly destroy it.
final class SystemPasteboard: PasteboardServicing {
    private let pasteboard = NSPasteboard.general

    var changeCount: Int { pasteboard.changeCount }

    func snapshot() -> PasteboardSnapshot {
        let items = (pasteboard.pasteboardItems ?? []).map { item -> [String: Data] in
            var stored: [String: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { stored[type.rawValue] = data }
            }
            return stored
        }
        return PasteboardSnapshot(items: items.filter { !$0.isEmpty })
    }

    @discardableResult
    func writePlainText(_ string: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
        return pasteboard.changeCount
    }

    func restore(_ snapshot: PasteboardSnapshot) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else { return }
        let items: [NSPasteboardItem] = snapshot.items.map { stored in
            let item = NSPasteboardItem()
            for (type, data) in stored {
                item.setData(data, forType: NSPasteboard.PasteboardType(type))
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
