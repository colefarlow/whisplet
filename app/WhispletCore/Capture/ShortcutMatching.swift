import AppKit

/// Device-independent input shared by the recorder, live monitor, and tests.
enum ShortcutInput {
    case key(code: UInt16, modifiers: UInt, down: Bool, label: String? = nil, repeated: Bool = false)
    case modifiers(code: UInt16, flags: UInt)
    case mouse(button: Int, modifiers: UInt, down: Bool)
}

extension ShortcutBinding {
    static let modifierMask: NSEvent.ModifierFlags = [.control, .option, .shift, .command, .function]

    static func normalizedModifiers(_ raw: UInt, keyCode: UInt16? = nil) -> UInt {
        var flags = NSEvent.ModifierFlags(rawValue: raw).intersection(modifierMask)
        // AppKit sets the Function flag for F-keys and navigation keys even
        // when the physical Fn key was not held.
        if let keyCode, functionKeyCodes.contains(keyCode) || [115, 116, 117, 119, 121, 123, 124, 125, 126].contains(keyCode) {
            flags.remove(.function)
        }
        return flags.rawValue
    }

    var requiredModifiers: UInt {
        isFunctionKey ? NSEvent.ModifierFlags.function.rawValue : Self.normalizedModifiers(modifiers, keyCode: keyCode)
    }

    var isModifierCombination: Bool { keyCode == nil && mouseButton == nil && !isFunctionKey }

    var validationProblem: String? {
        if let mouseButton {
            return mouseButton >= 2 ? nil : "Use a middle or side mouse button. Left and right click stay available for normal use."
        }
        if isFunctionKey || self == .rightOption { return nil }
        guard let keyCode else {
            return requiredModifiers == 0 ? "Press a key combination or a mouse side button." : nil
        }
        if keyCode == 53 { return "Escape is reserved for canceling dictation." }
        return nil
    }

    func hasSameTrigger(as other: ShortcutBinding) -> Bool {
        keyCode == other.keyCode && mouseButton == other.mouseButton &&
        isFunctionKey == other.isFunctionKey && requiredModifiers == other.requiredModifiers
    }
}

/// Captures a candidate without changing the saved shortcut. Modifier releases
/// retain the largest chord; releasing Control from Control+Shift cannot turn
/// the saved candidate into Shift alone.
struct ShortcutCapture {
    private(set) var candidate: ShortcutBinding?
    private(set) var problem: String?
    private var chordModifiers: UInt = 0
    private var chordHasButton = false

    /// Returns true only for Escape, which cancels recording.
    mutating func handle(_ input: ShortcutInput) -> Bool {
        switch input {
        case .key(let code, let flags, let down, let label, let repeated):
            guard !repeated else { return false }
            guard down else {
                if ShortcutBinding.normalizedModifiers(flags, keyCode: code) == 0 { chordHasButton = false }
                return false
            }
            if code == 53 { return true }
            chordHasButton = true
            let modifiers = ShortcutBinding.normalizedModifiers(flags, keyCode: code)
            let knownName = ShortcutBinding.keyName(code)
            let display = knownName.hasPrefix("Key ") ? label?.uppercased() : nil
            propose(ShortcutBinding(keyCode: code, modifiers: modifiers, isFunctionKey: false,
                                    keyLabel: display))
        case .mouse(let button, let flags, let down):
            guard down else {
                if ShortcutBinding.normalizedModifiers(flags) == 0 { chordHasButton = false }
                return false
            }
            guard button >= 2 else { return false }
            chordHasButton = true
            propose(ShortcutBinding(keyCode: nil, modifiers: ShortcutBinding.normalizedModifiers(flags),
                                    isFunctionKey: false, mouseButton: button))
        case .modifiers(_, let raw):
            let flags = ShortcutBinding.normalizedModifiers(raw)
            if flags == 0 { chordModifiers = 0; chordHasButton = false; return false }
            guard !chordHasButton else { return false }
            guard flags.nonzeroBitCount >= chordModifiers.nonzeroBitCount else { return false }
            chordModifiers = flags
            if chordModifiers == NSEvent.ModifierFlags.function.rawValue {
                propose(.default)
            } else {
                propose(ShortcutBinding(keyCode: nil, modifiers: chordModifiers, isFunctionKey: false))
            }
        }
        return false
    }

    private mutating func propose(_ binding: ShortcutBinding) {
        problem = binding.validationProblem
        candidate = problem == nil ? binding : nil
    }
}

/// Filters a physical shortcut separately from the existing session state
/// machine. Tracks consumed presses through modifier release so the matching
/// key/mouse up is also consumed, even after hold-to-talk has already ended.
struct ShortcutMatcher {
    struct Match: Equatable {
        var pressed: Bool? = nil
        var consume = false
    }
    var binding: ShortcutBinding
    private(set) var isPressed = false
    private var consumedKey: UInt16?
    private var consumedMouse: Int?
    private var modifierMustRelease = false

    init(binding: ShortcutBinding) { self.binding = binding }

    mutating func reset() {
        isPressed = false
        consumedKey = nil
        consumedMouse = nil
        modifierMustRelease = false
    }

    /// End the logical session without forgetting a swallowed physical press.
    /// Its repeats and eventual release still belong to this shortcut.
    mutating func endSession() {
        if isPressed && (binding.modifierWatch != nil || binding.isModifierCombination) {
            modifierMustRelease = true
        }
        isPressed = false
    }

    mutating func handle(_ input: ShortcutInput) -> Match {
        switch input {
        case .key(let code, let flags, let down, _, let repeated):
            if !down {
                guard consumedKey == code else { return Match() }
                consumedKey = nil
                return transition(false, consume: true)
            }
            if repeated { return Match(consume: consumedKey == code) }
            // A genuine new down can recover if an earlier up was lost.
            if consumedKey == code && !isPressed { consumedKey = nil }
            if consumedKey == code { return Match(consume: true) }
            guard binding.mouseButton == nil, binding.modifierWatch == nil,
                  binding.keyCode == code,
                  ShortcutBinding.normalizedModifiers(flags, keyCode: code) == binding.requiredModifiers
            else { return Match() }
            consumedKey = code
            return transition(true, consume: true)
        case .mouse(let button, let flags, let down):
            if !down {
                guard consumedMouse == button else { return Match() }
                consumedMouse = nil
                return transition(false, consume: true)
            }
            guard button >= 2, binding.mouseButton == button,
                  ShortcutBinding.normalizedModifiers(flags) == binding.requiredModifiers
            else { return Match() }
            consumedMouse = button
            return transition(true, consume: true)
        case .modifiers(let code, let raw):
            let flags = ShortcutBinding.normalizedModifiers(raw)
            if modifierMustRelease {
                if flags & binding.requiredModifiers != binding.requiredModifiers { modifierMustRelease = false }
                return Match()
            }
            if let watch = binding.modifierWatch {
                guard code == watch.keyCode || (isPressed && flags & binding.requiredModifiers == 0)
                else { return Match() }
                return transition(isPressed ? flags & binding.requiredModifiers == binding.requiredModifiers
                                            : flags == binding.requiredModifiers)
            }
            if binding.isModifierCombination {
                return transition(binding.requiredModifiers != 0 &&
                                  (isPressed ? flags & binding.requiredModifiers == binding.requiredModifiers
                                             : flags == binding.requiredModifiers))
            }
            if isPressed && flags & binding.requiredModifiers != binding.requiredModifiers {
                return transition(false)
            }
            return Match()
        }
    }

    private mutating func transition(_ down: Bool, consume: Bool = false) -> Match {
        guard down != isPressed else { return Match(consume: consume) }
        isPressed = down
        return Match(pressed: down, consume: consume)
    }
}

/// All shortcuts control the same dictation session. Overlapping presses must
/// not start twice or finish while another registered trigger is still held.
struct ShortcutMatcherGroup {
    private var matchers: [ShortcutMatcher]
    init(bindings: [ShortcutBinding]) { matchers = bindings.map { ShortcutMatcher(binding: $0) } }

    mutating func handle(_ input: ShortcutInput) -> ShortcutMatcher.Match {
        let wasPressed = matchers.contains { $0.isPressed }
        var consume = false
        for index in matchers.indices {
            let result = matchers[index].handle(input)
            consume = consume || result.consume
        }
        let isPressed = matchers.contains { $0.isPressed }
        return .init(pressed: isPressed == wasPressed ? nil : isPressed, consume: consume)
    }

    mutating func endSession() {
        for index in matchers.indices { matchers[index].endSession() }
    }

    mutating func reset() {
        for index in matchers.indices { matchers[index].reset() }
    }
}
