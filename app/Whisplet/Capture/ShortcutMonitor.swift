import AppKit

/// The app-owned session event tap. Created only after application launch.
/// Unrelated input and modifier flags pass through; only a matched key or
/// mouse-button gesture is consumed so it cannot also act in the target app.
@MainActor
final class ShortcutMonitor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var engine = ShortcutEngine()
    private var matcher = ShortcutMatcherGroup(bindings: [.default])

    var bindings: [ShortcutBinding] = [.default] {
        didSet { matcher = ShortcutMatcherGroup(bindings: bindings); engine = ShortcutEngine(mode: engine.mode) }
    }
    var mode: ActivationMode = .holdToTalk { didSet { engine.mode = mode } }
    var onAction: ((ShortcutEngine.Action) -> Void)?
    var isListening: Bool { tap.map { CFMachPortIsValid($0) } ?? false }
    var isHandsFreeSessionRunning: Bool { engine.isHandsFreeSessionRunning }

    @discardableResult
    func start() -> Bool {
        stop()
        // Keep Escape available for dictation begun from the screen or menu,
        // even when the user has removed every start shortcut.
        guard AudioPermissions.hasAccessibility(prompt: false),
              bindings.allSatisfy({ $0.validationProblem == nil }) else { return false }
        engine.mode = mode
        matcher = ShortcutMatcherGroup(bindings: bindings)
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .otherMouseDown, .otherMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                         options: .defaultTap, eventsOfInterest: mask,
                                         callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            return MainActor.assumeIsolated {
                let monitor = Unmanaged<ShortcutMonitor>.fromOpaque(context).takeUnretainedValue()
                return monitor.handle(type, event) ? nil : Unmanaged.passUnretained(event)
            }
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        observe(NotificationCenter.default, NSApplication.didResignActiveNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification)
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            matcher.endSession()
            deliver(.focusLost(at: ProcessInfo.processInfo.systemUptime))
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        if type == .keyDown && code == 53 {
            matcher.endSession()
            deliver(.escape)
            return false
        }
        let flags = UInt(event.flags.rawValue)
        let input: ShortcutInput
        switch type {
        case .keyDown, .keyUp:
            input = .key(code: code, modifiers: flags, down: type == .keyDown,
                         repeated: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        case .flagsChanged:
            input = .modifiers(code: code, flags: flags)
        case .otherMouseDown, .otherMouseUp:
            input = .mouse(button: Int(event.getIntegerValueField(.mouseEventButtonNumber)),
                           modifiers: flags, down: type == .otherMouseDown)
        default: return false
        }
        let match = matcher.handle(input)
        if let pressed = match.pressed {
            deliver(.flagsChanged(isDown: pressed, at: Double(event.timestamp) / 1_000_000_000))
        }
        return match.consume
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.matcher.endSession()
                self?.deliver(.focusLost(at: ProcessInfo.processInfo.systemUptime))
            }
        }
        observers.append((center, token))
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers.removeAll()
        matcher.reset()
        engine = ShortcutEngine(mode: mode)
    }

    func sessionEndedExternally() {
        engine.sessionEndedExternally()
        matcher.endSession()
    }

    private func deliver(_ event: ShortcutEngine.Event) {
        let action = engine.handle(event)
        guard action != .none else { return }
        onAction?(action)
    }
}

private extension ShortcutEngine {
    init(mode: ActivationMode) { self.init(); self.mode = mode }
}
