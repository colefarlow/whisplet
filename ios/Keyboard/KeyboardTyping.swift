import UIKit
#if KEYBOARD_RENDERING_TESTS
@testable import WhispletIOS
#endif

/// The correction rules alone: no text field, no spelling dictionary, nothing remembered.
enum TypingRules {
    /// Mistakes with one sensible reading. Real words such as "ill", "well", "its" and "lets" stay out.
    static let known: [String: String] = [
        "i": "I", "i'm": "I'm", "i'll": "I'll", "i've": "I've", "i'd": "I'd", "im": "I'm", "ive": "I've",
        "dont": "don't", "doesnt": "doesn't", "dosent": "doesn't", "didnt": "didn't", "cant": "can't", "wont": "won't",
        "isnt": "isn't", "arent": "aren't", "wasnt": "wasn't", "werent": "weren't", "havent": "haven't", "hasnt": "hasn't",
        "hadnt": "hadn't", "couldnt": "couldn't", "shouldnt": "shouldn't", "wouldnt": "wouldn't", "youre": "you're",
        "youve": "you've", "youll": "you'll", "youd": "you'd", "theyre": "they're", "theyve": "they've", "theyll": "they'll",
        "weve": "we've", "thats": "that's", "thatll": "that'll", "itll": "it'll", "whats": "what's", "wheres": "where's",
        "heres": "here's", "theres": "there's", "whos": "who's", "hes": "he's", "shes": "she's",
        "couldve": "could've", "shouldve": "should've", "wouldve": "would've",
        "teh": "the", "hte": "the", "adn": "and", "taht": "that", "thier": "their", "wich": "which",
        "becuase": "because", "becasue": "because", "alot": "a lot", "tomorow": "tomorrow", "tommorow": "tomorrow",
        "tommorrow": "tomorrow", "definately": "definitely", "seperate": "separate", "recieve": "receive", "untill": "until",
        "wierd": "weird", "freind": "friend", "beleive": "believe", "occured": "occurred", "greatful": "grateful", "helo": "hello"
    ]
    private static let abbreviations: Set<String> = ["e.g.", "i.e.", "vs.", "mr.", "mrs.", "ms.", "dr."]
    private static let keyRows: [[Character]] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { Array($0) }
    private enum Slip { case strong, weak }

    /// The one guess worth making for a misspelled word, or nil. `word` is lowercase a to z.
    static func confident(_ word: String, guesses: [String]) -> String? {
        guard word.count >= 4 else { return nil }
        // Only the capital is missing, as in a weekday.
        if let name = guesses.first(where: { $0 != word && $0.lowercased() == word }) { return name }
        let slips = guesses.filter { $0.allSatisfy(\.isLetter) }.map { ($0, slip(from: Array(word), to: Array($0.lowercased()))) }
        let strong = slips.filter { $0.1 == .strong }, weak = slips.filter { $0.1 == .weak }
        if !strong.isEmpty { return strong.count == 1 ? strong[0].0 : nil }
        guard weak.count == 1, weak[0].0 == guesses.first, weak[0].0 == weak[0].0.lowercased() else { return nil }
        return weak[0].0
    }

    /// One slip after a correct first letter. Swapped and doubled letters are strong. A neighboring key,
    /// or a missing or extra letter in a longer word, is weak. Anything else is not a slip.
    private static func slip(from typed: [Character], to guess: [Character]) -> Slip? {
        let start = zip(typed, guess).prefix { $0 == $1 }.count
        let shared = min(typed.count, guess.count) - start
        let end = zip(typed.reversed(), guess.reversed()).prefix(shared).prefix { $0 == $1 }.count
        let old = Array(typed[start..<(typed.count - end)]), new = Array(guess[start..<(guess.count - end)])
        guard start > 0 else { return nil }
        switch (old.count, new.count) {
        case (2, 2): return old[0] == new[1] && old[1] == new[0] ? .strong : nil
        case (1, 1): return typed.count >= 5 && areNeighbors(old[0], new[0]) ? .weak : nil
        case (0, 1): return guess[start - 1] == new[0] ? .strong : typed.count >= 6 ? .weak : nil
        case (1, 0): return typed[start - 1] == old[0] ? .strong : typed.count >= 6 ? .weak : nil
        default: return nil
        }
    }

    private static func areNeighbors(_ a: Character, _ b: Character) -> Bool {
        keyRows.contains { row in
            guard let a = row.firstIndex(of: a), let b = row.firstIndex(of: b) else { return false }
            return abs(a - b) == 1
        }
    }

    /// Whether the next word opens a sentence. A period needs a space after it, so "example.com" does not.
    static func startsSentence(after before: String) -> Bool {
        guard let last = before.lastIndex(where: { !$0.isWhitespace }) else { return true }
        let gap = before[before.index(after: last)...]
        if gap.contains(where: \.isNewline) { return true }
        guard !gap.isEmpty, let end = before[...last].last(where: { !"\"”'’)".contains($0) }), ".!?".contains(end) else { return false }
        let word = before[...last].split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
        return !abbreviations.contains(String(word.drop { !$0.isLetter }))
    }

    /// Whether dictated text needs a space first: not at the start of a field or line, after a space, or after an
    /// opening bracket or quote. A straight quote opens only where a word could start.
    static func needsSpace(after before: String) -> Bool {
        guard let last = before.last, !last.isWhitespace, !"([{<“‘«".contains(last) else { return false }
        return !"\"'".contains(last) || needsSpace(after: String(before.dropLast()))
    }
}

/// Types into the field and corrects a word as it ends, only when every letter of it was typed here and the field still
/// shows it. Nothing is stored, logged or sent. Any doubt leaves the text exactly as typed.
@MainActor
final class KeyboardTyping {
    private struct Correction { let word, trail, old, new: String }
    private var word = ""
    /// The keyboard capitalized the word by itself. Nobody pressed Shift.
    private var automaticCapital = false
    /// A period or colon after the word. It may belong to an address, so every correction waits for the space.
    private var trail = ""
    private var field: UUID?
    private var fieldWasEmpty = false
    private var applied: Correction?
    private var rejected: Set<String> = []
    private var protected: Set<String>?
    private let checker = UITextChecker()
    private let savedTerms: () -> [String]?
    private lazy var language: String? = {
        let english = UITextChecker.availableLanguages.filter { $0.hasPrefix("en") }
        return english.first { $0.count > 2 && Locale.current.identifier.hasPrefix($0) } ?? english.first { $0 == "en_US" } ?? english.first
    }()

    init(savedTerms: @escaping () -> [String]? = InlineVocabulary.savedTerms) { self.savedTerms = savedTerms }

    /// Forgets the current word. Words the user changed back stay left alone until the field changes.
    func reset() { word = ""; trail = ""; applied = nil; protected = nil }

    func insert(_ value: String, into proxy: UITextDocumentProxy, automaticCapital: Bool = false) {
        applied = nil
        guard value.count == 1, let character = value.first, (proxy.selectedText ?? "").isEmpty else {
            word = ""; trail = ""
            return proxy.insertText(value)
        }
        if character.isLetter || (character == "'" && !word.isEmpty && trail.isEmpty) {
            if word.isEmpty || !trail.isEmpty {
                begin(in: proxy)
                self.automaticCapital = automaticCapital
            }
            let text = character == "'" && proxy.smartQuotesType == .yes ? "’" : value
            word += text
            return proxy.insertText(text)
        }
        let ends = character.isWhitespace || (trail.isEmpty && ",!?;)\"”".contains(character))
        if ends, !word.isEmpty, let fixed = correction(endingWith: character, in: proxy) {
            replace(word + trail, with: fixed + trail, in: proxy)
            proxy.insertText(value) // On its own, because some fields send on a lone return.
            applied = Correction(word: word, trail: trail, old: word + trail, new: fixed + trail + value)
            word = ""; trail = ""
            return
        }
        if ".:".contains(character), trail.isEmpty, !word.isEmpty { trail = value } else { word = ""; trail = "" }
        proxy.insertText(value)
    }

    /// Finished speech goes in as it is, apart from the space before it. Typing must not correct it afterwards.
    func insertDictation(_ text: String, into proxy: UITextDocumentProxy) {
        let spaced = text.first?.isWhitespace == false && TypingRules.needsSpace(after: proxy.documentContextBeforeInput ?? "")
        proxy.insertText(spaced ? " " + text : text)
        reset()
    }

    /// Right after a correction, puts back what was typed. Otherwise deletes one character.
    func backspace(in proxy: UITextDocumentProxy) {
        let last = applied
        applied = nil
        if let last, textBefore(last.new, in: proxy) != nil {
            rejected.insert(Self.key(last.word))
            replace(last.new, with: last.old, in: proxy)
            word = last.word; trail = last.trail
            return
        }
        if !(proxy.selectedText ?? "").isEmpty { word = ""; trail = "" }
        else if !trail.isEmpty { trail = "" }
        else if !word.isEmpty { word.removeLast() }
        proxy.deleteBackward()
    }

    func shouldCapitalize(_ proxy: UITextDocumentProxy) -> Bool {
        guard ![.URL, .emailAddress, .webSearch].contains(proxy.keyboardType ?? .default) else { return false }
        let before = proxy.documentContextBeforeInput ?? ""
        switch proxy.autocapitalizationType ?? .sentences {
        case .none: return false
        case .allCharacters: return true
        case .words: return before.last?.isWhitespace ?? true
        default: return TypingRules.startsSentence(after: before)
        }
    }

    private func begin(in proxy: UITextDocumentProxy) {
        word = ""; trail = ""
        let current = Self.identifier(of: proxy)
        if current != field { rejected = [] }
        field = current
        fieldWasEmpty = (proxy.documentContextBeforeInput ?? "").isEmpty
    }

    private func correction(endingWith character: Character, in proxy: UITextDocumentProxy) -> String? {
        let key = Self.key(word), capital = word.first?.isUppercase == true
        guard !word.dropFirst().contains(where: \.isUppercase), !rejected.contains(key), allowsCorrection(proxy),
              let before = textBefore(word + trail, in: proxy), let own = protectedWords(), !own.contains(key) else { return nil }
        // "i." may be a list or an abbreviation.
        if key == "i", !trail.isEmpty || !(character.isWhitespace || character == ",") { return nil }
        // A capital may be a name, even where the keyboard added it, so only a known mistake that starts a sentence is
        // fixed. "Im" and "Ive" are names as well: with Shift pressed they stay.
        if capital, !TypingRules.startsSentence(after: before) || (["im", "ive"].contains(key) && !automaticCapital) { return nil }
        var fixed = TypingRules.known[key]
        if fixed == nil, !capital, key.count >= 4, key.allSatisfy({ $0.isASCII && $0.isLetter }), let language {
            let range = NSRange(location: 0, length: key.utf16.count)
            if checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound {
                fixed = TypingRules.confident(key, guesses: checker.guesses(forWordRange: range, in: key, language: language) ?? [])
            }
        }
        guard var fixed else { return nil }
        if capital, fixed.lowercased() != key { fixed = fixed.prefix(1).uppercased() + fixed.dropFirst() }
        if proxy.smartQuotesType == .yes || word.contains("’") { fixed = fixed.replacingOccurrences(of: "'", with: "’") }
        return fixed == word ? nil : fixed
    }

    private func allowsCorrection(_ proxy: UITextDocumentProxy) -> Bool {
        proxy.autocorrectionType != .no && proxy.spellCheckingType != .no && proxy.isSecureTextEntry != true
            && [.default, .twitter].contains(proxy.keyboardType ?? .default)
            // Names, addresses, codes and passwords all declare what they hold.
            && ((proxy.textContentType ?? nil)?.rawValue ?? "").isEmpty
            && proxy.documentInputMode?.primaryLanguage?.hasPrefix("en") != false
    }

    /// What precedes `text`, or nil unless the same field shows exactly `text` as a whole word at the cursor.
    /// A field that has not caught up, or shows too little to be sure, gives nil.
    private func textBefore(_ text: String, in proxy: UITextDocumentProxy) -> String? {
        guard let field, field == Self.identifier(of: proxy), (proxy.selectedText ?? "").isEmpty,
              proxy.documentContextAfterInput?.first?.isWhitespace != false,
              let context = proxy.documentContextBeforeInput, context.hasSuffix(text) else { return nil }
        let before = String(context.dropLast(text.count))
        guard let edge = before.last else { return fieldWasEmpty ? before : nil }
        return edge.isWhitespace || "(\"“".contains(edge) ? before : nil
    }

    /// Changes only what differs, from the end of `old`.
    private func replace(_ old: String, with new: String, in proxy: UITextDocumentProxy) {
        let kept = zip(old, new).prefix { $0 == $1 }.count
        for _ in 0..<(old.count - kept) { proxy.deleteBackward() }
        if new.count > kept { proxy.insertText(String(new.dropFirst(kept))) }
    }

    /// The user's own dictionary, read once until `reset`. Nil when it cannot be read, so nothing is corrected
    /// over a word it may hold. The next word tries again.
    private func protectedWords() -> Set<String>? {
        if let protected { return protected }
        guard let terms = savedTerms() else { return nil }
        let words = Set(terms.flatMap { $0.split(whereSeparator: \.isWhitespace).map { Self.key(String($0)) } })
        protected = words
        return words
    }

    private static func key(_ word: String) -> String { word.lowercased().replacingOccurrences(of: "’", with: "'") }

    /// The host may have no field, and Swift traps on a missing value here, so ask without assuming one.
    private static func identifier(of proxy: UITextDocumentProxy) -> UUID? {
        let name = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard proxy.responds(to: name) else { return nil }
        return proxy.perform(name)?.takeUnretainedValue() as? UUID
    }
}
