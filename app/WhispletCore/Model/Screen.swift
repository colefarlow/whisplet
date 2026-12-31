/// Every screen in the accepted design.
enum Screen: String, CaseIterable, Identifiable {
    case dictate, meetings, notes, insights, dictionary, snippets, transforms, style, scratchpad, models

    var id: String { rawValue }

    /// Explicit keys preserve established navigation and never construct a
    /// Character from a multi-digit screen index.
    var commandKey: Character {
        switch self {
        case .dictate: return "1"
        case .notes: return "2"
        case .insights: return "3"
        case .dictionary: return "4"
        case .snippets: return "5"
        case .transforms: return "6"
        case .style: return "7"
        case .scratchpad: return "8"
        case .models: return "9"
        case .meetings: return "0"
        }
    }

    var title: String {
        switch self {
        case .dictate: return "Dictation"
        case .meetings: return "Meetings"
        case .notes: return "Notes"
        case .insights: return "Insights"
        case .dictionary: return "Dictionary"
        case .snippets: return "Snippets"
        case .transforms: return "Transforms"
        case .style: return "Style"
        case .scratchpad: return "Scratchpad"
        case .models: return "Models"
        }
    }

    /// SF Symbol standing in for the design's Material Symbols Rounded icon.
    var symbol: String {
        switch self {
        case .dictate: return "mic"
        case .meetings: return "person.2.wave.2"
        case .notes: return "doc.text"
        case .insights: return "chart.bar"
        case .dictionary: return "book"
        case .snippets: return "bolt"
        case .transforms: return "wand.and.sparkles"
        case .style: return "textformat.size"
        case .scratchpad: return "square.and.pencil"
        case .models: return "memorychip"
        }
    }

    static let primary: [Screen] = [.dictate, .meetings, .insights, .dictionary,
                                    .snippets, .style, .transforms, .scratchpad]
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General", system = "System", shortcuts = "Shortcuts"
    case models = "Models", dictation = "Dictation", privacy = "Privacy"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .system: return "laptopcomputer"
        case .shortcuts: return "keyboard"
        case .models: return "memorychip"
        case .dictation: return "waveform"
        case .privacy: return "shield"
        }
    }
}

/// Where the main window is, and whether Settings is open over it.
struct AppNavigation: Equatable {
    var screen: Screen = .dictate
    var settingsOpen = false
    var settingsSection: SettingsSection = .general

    /// Goes to a screen, closing Settings if it is in the way.
    mutating func show(_ screen: Screen) {
        settingsOpen = false
        self.screen = screen
    }

    /// Opens Settings at a section, or wherever it was last.
    mutating func openSettings(at section: SettingsSection? = nil) {
        if let section { settingsSection = section }
        settingsOpen = true
    }

    /// The design specifies that closing Settings returns to Dictate.
    mutating func closeSettings() { show(.dictate) }
}

extension Recovery {
    /// Where "Open Settings" can fix this problem. A failed transcription
    /// is a model problem, whether or not there is audio to try again. A recording that would
    /// not start and a refused paste are fixed by the microphone and
    /// Accessibility rows, which are both in General.
    var settingsSection: SettingsSection {
        isTranscriptionFailure || actions.contains(.retryTranscribe) ? .models : .general
    }
}
