import AppKit
import Observation
import SwiftUI

/// How long Whisplet keeps the audio it recorded. Transcripts are never covered
/// by this — they stay until the user deletes them.
enum AudioRetention: String, Codable, CaseIterable, Identifiable {
    case none, oneDay, sevenDays, thirtyDays, keep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Don't keep audio"
        case .oneDay: return "1 day"
        case .sevenDays: return "7 days"
        case .thirtyDays: return "30 days"
        case .keep: return "Keep until I delete it"
        }
    }

    /// Nil means never expire. Zero means discard as soon as the text is out.
    var maximumAge: TimeInterval? {
        switch self {
        case .none: return 0
        case .oneDay: return 24 * 60 * 60
        case .sevenDays: return 7 * 24 * 60 * 60
        case .thirtyDays: return 30 * 24 * 60 * 60
        case .keep: return nil
        }
    }
}

/// Whisplet's own appearance. `system` follows macOS; the other two apply to
/// this app only and never touch the system setting.
enum AppearanceChoice: String, Codable, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// Nil hands the decision back to macOS.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// How a dictation session is started.
enum ActivationMode: String, Codable, CaseIterable, Identifiable {
    case holdToTalk, handsFree
    var id: String { rawValue }
    var title: String {
        switch self {
        case .holdToTalk: return "Hold to talk"
        case .handsFree: return "Hands-free toggle"
        }
    }
}

/// Durable, typed settings. Backed by `UserDefaults`; each property reads once
/// at init and writes on change, so there is no save step to forget.
@MainActor
@Observable
final class Preferences {
    private let defaults: UserDefaults

    var appearance: AppearanceChoice { didSet { write(appearance.rawValue, .appearance); applyAppearance() } }
    var audioRetention: AudioRetention { didSet { write(audioRetention.rawValue, .audioRetention) } }
    var activationMode: ActivationMode { didSet { write(activationMode.rawValue, .activationMode) } }
    var shortcuts: [ShortcutBinding] { didSet { writeCodable(shortcuts, .shortcuts) } }
    /// Compatibility for callers that still refer to the primary shortcut.
    var shortcut: ShortcutBinding {
        get { shortcuts.first ?? .default }
        set {
            if shortcuts.isEmpty { shortcuts = [newValue] }
            else { shortcuts[0] = newValue }
        }
    }
    var shortcutSummary: String {
        shortcuts.isEmpty ? "No shortcut" : shortcuts.map(\.displayName).joined(separator: " or ")
    }
    /// Unique id of the chosen input device. Nil means the system default.
    var microphoneID: String? { didSet { write(microphoneID, .microphoneID) } }
    /// Faithful cleanup defaults on. A saved user choice, including off,
    /// always wins over the initial default.
    var cleanUpByDefault: Bool { didSet { write(cleanUpByDefault, .cleanUpByDefault) } }
    /// True until the user has made a deliberate choice about cleanup, so the
    /// UI can explain why it is off rather than looking broken.
    private(set) var cleanUpChoiceIsDefault: Bool
    var matchAppStyle: Bool { didSet { write(matchAppStyle, .matchAppStyle) } }
    var showHUD: Bool { didSet { write(showHUD, .showHUD) } }
    var applyDictionary: Bool { didSet { write(applyDictionary, .applyDictionary) } }
    var expandSnippets: Bool { didSet { write(expandSnippets, .expandSnippets) } }
    /// Seconds of quiet before hands-free stops on its own.
    var handsFreeSilenceSeconds: Double { didSet { write(handsFreeSilenceSeconds, .handsFreeSilence) } }

    private enum Key: String {
        case appearance, audioRetention, activationMode, shortcut, shortcuts, microphoneID
        case cleanUpByDefault, matchAppStyle, showHUD, applyDictionary, expandSnippets
        case handsFreeSilence

        var storageKey: String { "preferences." + rawValue }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func string(_ key: Key) -> String? { defaults.string(forKey: key.storageKey) }
        func bool(_ key: Key, or fallback: Bool) -> Bool {
            defaults.object(forKey: key.storageKey) as? Bool ?? fallback
        }

        appearance = AppearanceChoice(rawValue: string(.appearance) ?? "") ?? .system
        // Seven days is the chosen default. Text is unaffected either way.
        audioRetention = AudioRetention(rawValue: string(.audioRetention) ?? "") ?? .sevenDays
        activationMode = ActivationMode(rawValue: string(.activationMode) ?? "") ?? .holdToTalk
        if let data = defaults.data(forKey: Key.shortcuts.storageKey),
           let saved = try? JSONDecoder().decode([ShortcutBinding].self, from: data) {
            shortcuts = saved
        } else {
            let legacy = defaults.data(forKey: Key.shortcut.storageKey)
                .flatMap { try? JSONDecoder().decode(ShortcutBinding.self, from: $0) }
            shortcuts = [legacy ?? .default]
        }
        microphoneID = string(.microphoneID)
        cleanUpChoiceIsDefault = defaults.object(forKey: Key.cleanUpByDefault.storageKey) == nil
        cleanUpByDefault = bool(.cleanUpByDefault, or: true)
        matchAppStyle = bool(.matchAppStyle, or: true)
        showHUD = bool(.showHUD, or: true)
        applyDictionary = bool(.applyDictionary, or: true)
        expandSnippets = bool(.expandSnippets, or: true)
        handsFreeSilenceSeconds = defaults.object(forKey: Key.handsFreeSilence.storageKey) as? Double ?? 1.2
    }

    /// Records that the user has now chosen for themselves.
    func noteCleanupChoiceMade() { cleanUpChoiceIsDefault = false }

    /// Applies the appearance to this process only. `NSApp.appearance = nil`
    /// hands control back to macOS; setting it never writes a system setting.
    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    private func write(_ value: Any?, _ key: Key) {
        if let value {
            defaults.set(value, forKey: key.storageKey)
        } else {
            defaults.removeObject(forKey: key.storageKey)
        }
    }

    private func writeCodable<T: Encodable>(_ value: T, _ key: Key) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key.storageKey)
    }
}

/// The key that starts dictation. Stored as a raw key code plus modifiers so a
/// non-US layout still round-trips.
struct ShortcutBinding: Codable, Equatable, Hashable {
    /// Carbon/AppKit virtual key code, or nil when the binding is a pure
    /// modifier such as Fn.
    var keyCode: UInt16?
    /// `NSEvent.ModifierFlags` raw value.
    var modifiers: UInt
    /// True when the binding is the Fn key on its own.
    var isFunctionKey: Bool
    /// AppKit button number (2 is the middle button; 3 and above are side buttons).
    var mouseButton: Int? = nil
    /// The keyboard-layout label captured when an ordinary key is recorded.
    var keyLabel: String? = nil

    /// macOS reserves Fn for its own dictation and emoji shortcuts. Whisplet
    /// watches it rather than reassigning anything in System Settings, and
    /// offers this alternative when that conflicts.
    static let `default` = ShortcutBinding(keyCode: nil, modifiers: 0, isFunctionKey: true)
    static let rightOption = ShortcutBinding(keyCode: rightOptionKeyCode,
                                             modifiers: NSEvent.ModifierFlags.option.rawValue,
                                             isFunctionKey: false)

    static let functionKeyCode: UInt16 = 63
    /// Right Option. Left Option is 58 and must not be conflated with it.
    static let rightOptionKeyCode: UInt16 = 61

    /// Modifier-only keys produce `flagsChanged` and never a key press, so they
    /// need a different path entirely. Returns the key code to filter on and
    /// the flag that says it is down, or nil for an ordinary key binding.
    var modifierWatch: (keyCode: UInt16, flag: NSEvent.ModifierFlags)? {
        if isFunctionKey { return (Self.functionKeyCode, .function) }
        if keyCode == Self.rightOptionKeyCode { return (Self.rightOptionKeyCode, .option) }
        return nil
    }

    var displayName: String {
        if isFunctionKey { return "fn" }
        if self == .rightOption { return "Right ⌥" }
        var parts: [String] = []
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        if flags.contains(.function) { parts.append("fn ") }
        if let mouseButton { parts.append("Mouse \(mouseButton + 1)") }
        else if let keyCode { parts.append(keyLabel ?? Self.keyName(keyCode)) }
        return parts.isEmpty ? "Not set" : parts.joined()
    }

    static func keyName(_ code: UInt16) -> String {
        if let index = functionKeyCodes.firstIndex(of: code) { return "F\(index + 1)" }
        switch code {
        case 49: return "Space"
        case 36: return "Return"
        case 48: return "Tab"
        case 51: return "Delete"
        case 117: return "Forward Delete"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 115: return "Home"
        case 119: return "End"
        case 116: return "Page Up"
        case 121: return "Page Down"
        case 61: return "Right ⌥"
        case 58: return "Left ⌥"
        default: return "Key \(code)"
        }
    }

    static let functionKeyCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
                                            103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
}
