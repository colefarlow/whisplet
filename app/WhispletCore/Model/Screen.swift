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
