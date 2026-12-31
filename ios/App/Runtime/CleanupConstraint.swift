import Foundation

/// Gives the normalizer punctuation choices, not permission to rewrite facts.
/// Names, numbers, corrections and quoted text remain literal grammar terminals.
/// Hesitation and narrowly recognized stutters are removed before generation.
struct CleanupConstraint {
    private struct Word {
        var text: String
        var range: NSRange
    }
    private static let tokenPattern = #"`[^`\n]*`|[\p{L}\p{N}._%+-]+@[\p{L}\p{N}.-]+\.[\p{L}]{2,}|(?:https?://|www\.)[^\s]+|[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)*\.[a-z]{2,}|"[^"\n]*"|“[^”\n]*”|'[^'\n]+'|[+$£€−-]?\p{N}+(?:[.,:/-]\p{N}+)*(?:[%\p{L}]+)?|[\p{L}\p{N}_]+(?:['’–-][\p{L}\p{N}_]+)*|[^\s.,!?;:]"#
    private static let hesitation: Set<String> = ["um", "uh", "umm", "uhh", "erm"]
    private static let starts: Set<String> = ["i", "i'm", "i’m", "i've", "i’ve", "it", "we", "you", "he", "she", "they", "a", "let's", "let’s"]
    private static let literalCues: Set<String> = ["word", "words", "say", "said", "spell", "spelled", "called", "term"]
    let words: [String]
    let grammar: String

    init(_ source: String) {
        let ns = source as NSString
        let tokens = Self.tokens(source)
        var kept: [Word] = []
        var sentenceWords: [String] = []
        var previousEnd = 0
        for (tokenIndex, token) in tokens.enumerated() {
            let gap = ns.substring(with: NSRange(location: previousEnd, length: token.range.location - previousEnd))
            if gap.contains(where: { ".!?\n".contains($0) }) { sentenceWords = [] }
            let lower = token.text.lowercased()
            let literal = sentenceWords.suffix(4).contains(where: Self.literalCues.contains)
            previousEnd = NSMaxRange(token.range)
            sentenceWords.append(lower)
            let meaningfulUh = lower == "uh" && tokenIndex + 1 < tokens.count
                && ["oh", "huh"].contains(tokens[tokenIndex + 1].text.lowercased())
            if Self.hesitation.contains(lower), !literal, !meaningfulUh { continue }
            kept.append(token)
        }

        // Adjacent repeated starts only. Preserve emphasis ("very very"),
        // grammatical repetition ("had had", "that that"), and sentence breaks.
        var index = 0
        while index < kept.count {
            var removed = false
            if Self.starts.contains(kept[index].text.lowercased()) {
                if index + 2 < kept.count,
                   ["again", "actually"].contains(kept[index + 1].text.lowercased()),
                   kept[index].text.lowercased() == kept[index + 2].text.lowercased() {
                    let start = NSMaxRange(kept[index].range)
                    let span = ns.substring(with: NSRange(location: start, length: kept[index + 2].range.location - start))
                    if !span.contains(where: { ".!?\n".contains($0) }) {
                        kept.removeSubrange(index..<(index + 2))
                        continue
                    }
                }
                for length in stride(from: min(6, (kept.count - index) / 2), through: 1, by: -1) {
                    let first = kept[index..<(index + length)].map { $0.text.lowercased() }
                    let second = kept[(index + length)..<(index + length * 2)].map { $0.text.lowercased() }
                    let start = NSMaxRange(kept[index].range)
                    let end = kept[index + length * 2 - 1].range.location
                    let span = ns.substring(with: NSRange(location: start, length: max(0, end - start)))
                    if first == second, !span.contains(where: { ".!?\n".contains($0) }) {
                        kept.removeSubrange(index..<(index + length))
                        removed = true
                        break
                    }
                }
            }
            if !removed { index += 1 }
        }
        words = kept.map(\.text)
        var terminals: [String] = []
        for (index, token) in kept.enumerated() {
            if index > 0 {
                let previous = kept[index - 1]
                let gap = ns.substring(with: NSRange(location: NSMaxRange(previous.range), length: token.range.location - NSMaxRange(previous.range)))
                if gap.contains("?") { terminals.append(Self.literal("? ")) }
                else if gap.contains("!") { terminals.append(Self.literal("! ")) }
                else { terminals.append("separator") }
            }
            terminals.append("(" + Self.forms(token.text).map(Self.literal).joined(separator: " | ") + ")")
        }
        let tail = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = tail.hasSuffix("?") ? Self.literal("?") : tail.hasSuffix("!") ? Self.literal("!") : "ending"
        grammar = words.isEmpty ? "root ::= \"\"" : "root ::= " + terminals.joined(separator: " ") + " " + ending
            + "\nseparator ::= [,.!?;:]? (\" \" | \"\\n\\n\")\nending ::= [.!?]?"
    }

    /// Defend against a server ignoring the grammar as well as truncation.
    func accepts(_ output: String) -> Bool {
        let result = Self.tokens(output).map(\.text)
        return result.count == words.count && zip(words, result).allSatisfy { Self.forms($0).contains($1) }
    }

    private static func forms(_ word: String) -> [String] {
        guard let first = word.first, first.isLowercase,
              word.range(of: #"^[\p{L}]+(?:['’][\p{L}]+)*$"#, options: .regularExpression) != nil
        else { return [word] }
        return [word, String(first).uppercased() + word.dropFirst()]
    }

    private static func literal(_ value: String) -> String {
        // GBNF quoted literals share JSON's quote/backslash/control escapes.
        let data = try! JSONEncoder().encode(value)
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
    }

    private static func tokens(_ text: String) -> [Word] {
        let regex = try! NSRegularExpression(pattern: tokenPattern)
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .map { Word(text: ns.substring(with: $0.range), range: $0.range) }
    }
}
