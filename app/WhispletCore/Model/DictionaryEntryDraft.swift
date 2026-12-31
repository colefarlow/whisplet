import Foundation

/// A dictionary entry starts with an explicit intent, not an audio checkbox.
struct DictionaryEntryDraft {
    enum Kind: String, CaseIterable, Identifiable {
        case word, replacement, pronunciation
        var id: String { rawValue }
        var title: String {
            switch self {
            case .word: return "Save a word"
            case .replacement: return "Replace a phrase"
            case .pronunciation: return "Teach pronunciation"
            }
        }
        var symbol: String {
            switch self {
            case .word: return "textformat.abc"
            case .replacement: return "arrow.right"
            case .pronunciation: return "waveform"
            }
        }
        var detail: String {
            switch self {
            case .word: return "Keep a name or term spelled and capitalized your way."
            case .replacement: return "Automatically replace a word or phrase with your preferred text."
            case .pronunciation: return "Record your word and its common mix-up for personal audio matching."
            }
        }
    }
    var kind: Kind = .word
    var term = ""
    var heard = ""
    private var original: DictionaryEntry?

    init(entry: DictionaryEntry? = nil) {
        original = entry
        if let entry {
            kind = Self.kind(for: entry)
            term = entry.term
            heard = kind == .word ? "" : entry.soundsLike
        }
    }
    static func kind(for entry: DictionaryEntry) -> Kind {
        if entry.isAcoustic { return .pronunciation }
        return entry.term.caseInsensitiveCompare(entry.soundsLike) == .orderedSame ? .word : .replacement
    }
    var validationMessage: String? {
        guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Enter the word or text you want Whisplet to use." }
        if kind == .word { return nil }
        let source = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return kind == .pronunciation ? "Enter the word Whisplet usually hears instead." : "Enter the word or phrase to replace." }
        guard source.caseInsensitiveCompare(term.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame else { return "Use different words for the original and replacement." }
        if kind == .pronunciation && (source.contains(where: \.isWhitespace) || term.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isWhitespace)) {
            return "Pronunciation training supports one word at a time. Use Replace a phrase for longer text."
        }
        return nil
    }
    var resetsExamples: Bool {
        guard let original, !(original.examples ?? []).isEmpty else { return false }
        return kind != .pronunciation || original.term != term.trimmingCharacters(in: .whitespacesAndNewlines)
            || original.soundsLike != heard.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func makeEntry() -> DictionaryEntry {
        let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
        var entry = original ?? DictionaryEntry(term: word, soundsLike: word)
        entry.term = word
        entry.soundsLike = kind == .word ? word : heard.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.usesAudio = kind == .pronunciation
        if resetsExamples { entry.examples = nil }
        return entry
    }
}
