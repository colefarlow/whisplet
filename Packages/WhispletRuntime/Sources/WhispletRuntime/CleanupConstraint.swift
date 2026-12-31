import Foundation

/// Gives the normalizer punctuation choices, not permission to rewrite facts.
/// Names, numbers and quoted text remain literal grammar terminals.
/// Only explicit, narrowly recognized single-token corrections are resolved.
/// Hesitation and narrowly recognized stutters are removed before generation.
struct CleanupConstraint {
    private struct Word {
        var text: String
        var range: NSRange
        /// Source spacing and punctuation directly before this token.
        var before = ""
    }
    /// What must separate two kept tokens. Exact spacing is copied from the source.
    /// Otherwise the model may punctuate, and `text` is the source punctuation
    /// attached to the next token, such as the point in ".5".
    private struct Gap {
        var text = ""
        var exact = false
        /// Attached to what precedes it, so the token cannot be recapitalized.
        var attaches: Bool { exact ? text.last?.isWhitespace != true : !text.isEmpty }
    }
    private static let tokenPattern = #"`[^`\n]*`|[\p{L}\p{N}._%+-]+@[\p{L}\p{N}.-]+\.[\p{L}]{2,}|(?:https?://|www\.)[^\s]+|[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)*\.[a-z]{2,}|"[^"\n]*"|“[^”\n]*”|'[^'\n]+'|[+$£€−-]?\p{N}+(?:[.,:/-]\p{N}+)*(?:[%\p{L}]+)?|[\p{L}\p{N}_]+(?:['’–-][\p{L}\p{N}_]+)*|[^\s.,!?;:]"#
    private static let hesitation: Set<String> = ["um", "uh", "umm", "uhh", "erm"]
    private static let starts: Set<String> = ["i", "i'm", "i’m", "i've", "i’ve", "it", "we", "you", "he", "she", "they", "a", "let's", "let’s"]
    /// Words that can open a sentence without changing how a repeat after them reads.
    private static let connectives: Set<String> = ["and", "but", "so", "then", "well", "okay", "ok", "yeah", "yes", "no", "oh", "actually", "anyway"]
    private static let literalCues: Set<String> = ["word", "words", "say", "said", "spell", "spelled", "called", "term", "phrase", "quote", "quoted"]
    private static let colors: Set<String> = ["orange", "yellow", "red", "blue", "green", "purple", "pink", "black", "white", "brown", "gray", "grey"]
    private static let afterTime = #"^\s*(?:$|[.,!?;:\n]|(?:[ap]\.?m|o['’]clock|today|tomorrow|tonight|please|instead|sharp|and|on)\b)"#
    private let listLabels: [String]
    private let gaps: [Gap]
    let words: [String]
    let grammar: String

    init(_ source: String) {
        let ns = source as NSString
        let tokens = Self.tokens(source)
        let markers = Self.listMarkers(source)
        listLabels = markers.count >= 2 ? markers.map { ns.substring(with: $0.range(at: 1)) } : []
        let listNumberLocations = listLabels.isEmpty ? Set<Int>() : Set(markers.map { $0.range(at: 1).location })
        var kept: [Word] = []
        var sentenceWords: [String] = []
        var previousEnd = 0
        for (tokenIndex, token) in tokens.enumerated() {
            let gap = ns.substring(with: NSRange(location: previousEnd, length: token.range.location - previousEnd))
            if gap.contains(where: { ".!?\n".contains($0) }) { sentenceWords = [] }
            var token = token
            token.before = gap
            let lower = token.text.lowercased()
            let literal = sentenceWords.suffix(4).contains(where: Self.literalCues.contains)
            previousEnd = NSMaxRange(token.range)
            sentenceWords.append(lower)
            let meaningfulUh = lower == "uh" && tokenIndex + 1 < tokens.count
                && ["oh", "huh"].contains(tokens[tokenIndex + 1].text.lowercased())
            // "UH" and "ERM" are names, and "r/um" is one term. Hesitations stand alone.
            let isName = token.text != lower && token.text == token.text.uppercased()
            let attached = (tokenIndex > 0 && gap.isEmpty)
                || (tokenIndex + 1 < tokens.count && tokens[tokenIndex + 1].range.location == previousEnd)
            if Self.hesitation.contains(lower), !literal, !meaningfulUh, !isName, !attached { continue }
            kept.append(token)
        }

        // Adjacent repeated starts only. Preserve emphasis ("very very"),
        // grammatical repetition ("had had", "that that"), and sentence breaks.
        // Keep any repeat that also reads as two clauses ("whatever it is it is").
        var index = 0
        while index < kept.count {
            var removed = false
            if Self.starts.contains(kept[index].text.lowercased()) {
                if index + 2 < kept.count,
                   ["again", "actually"].contains(kept[index + 1].text.lowercased()),
                   kept[index].text.lowercased() == kept[index + 2].text.lowercased() {
                    let start = NSMaxRange(kept[index].range)
                    let span = ns.substring(with: NSRange(location: start, length: kept[index + 2].range.location - start))
                    if !span.contains(where: { ".!?\n".contains($0) }), Self.isStutter(kept, at: index, length: 1, second: index + 2, in: ns) {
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
                    if first == second, !span.contains(where: { ".!?\n".contains($0) }),
                       Self.isStutter(kept, at: index, length: length, second: index + length, in: ns) {
                        kept.removeSubrange(index..<(index + length))
                        removed = true
                        break
                    }
                }
            }
            if !removed { index += 1 }
        }
        // Resolve only unmistakable single-token repairs. Bare "no" needs
        // matching colors with commas, or a numeric time after "at" that is not
        // counting something ("at 9, no 3 guests stayed").
        // Alternatives ("or", "er") and ordinary negation remain literal.
        index = 1
        while index + 1 < kept.count {
            guard kept[index].text.lowercased() == "no" else { index += 1; continue }
            let explicit = index + 3 < kept.count
                && kept[index + 1].text.lowercased() == "i"
                && kept[index + 2].text.lowercased() == "mean"
            let replacementIndex = index + (explicit ? 3 : 1)
            let previous = kept[index - 1]
            let replacement = kept[replacementIndex]
            let span = ns.substring(with: NSRange(location: NSMaxRange(previous.range), length: replacement.range.location - NSMaxRange(previous.range)))
            let context = ns.substring(to: previous.range.location)
                .components(separatedBy: CharacterSet(charactersIn: ".!?\n")).last ?? ""
            let literal = Self.tokens(context).suffix(4).contains { Self.literalCues.contains($0.text.lowercased()) }
            let plainWords = [previous.text, replacement.text].allSatisfy {
                $0.range(of: #"^[\p{L}]+$"#, options: .regularExpression) != nil
            }
            let numericPair = [previous.text, replacement.text].allSatisfy {
                $0.range(of: #"^\d+(?::\d+)?$"#, options: .regularExpression) != nil
            }
            let commaColors = Self.colors.contains(previous.text.lowercased())
                && Self.colors.contains(replacement.text.lowercased())
                && span.filter { $0 == "," }.count >= 2
            let numericTime = numericPair && index >= 2 && kept[index - 2].text.lowercased() == "at"
                && previous.before.allSatisfy(\.isWhitespace)
                && ns.substring(from: NSMaxRange(replacement.range)).range(of: Self.afterTime, options: [.regularExpression, .caseInsensitive]) != nil
            let protected: Set<String> = ["not", "no", "never", "don't", "i", "we", "you", "he", "she", "they", "and", "or", "but", "yes"]
            let explicitWord = explicit && (plainWords || numericPair)
                && !protected.contains(previous.text.lowercased())
                && !protected.contains(replacement.text.lowercased())
            if !literal, !span.contains(where: { ".!?\n".contains($0) }),
               !listNumberLocations.contains(previous.range.location),
               explicitWord || (!explicit && (commaColors || numericTime)) {
                kept.removeSubrange((index - 1)..<replacementIndex)
                index = max(1, index - 1)
            } else { index += 1 }
        }
        words = kept.map(\.text)
        var terminals: [String] = []
        var gaps: [Gap] = []
        for (index, token) in kept.enumerated() {
            let start = index == 0 ? 0 : NSMaxRange(kept[index - 1].range)
            let span = ns.substring(with: NSRange(location: start, length: token.range.location - start))
            var gap = index == 0 ? Gap(text: Self.attachedMark((span == token.before ? " " : "") + token.before)) : Self.gap(span, before: token, after: kept[index - 1])
            if index > 0, listNumberLocations.contains(kept[index - 1].range.location) { gap = Gap(text: token.before, exact: true) }
            gaps.append(gap)
            if index > 0, !gap.exact {
                let marks = span.dropLast(gap.text.count)
                terminals.append(marks.contains("?") ? Self.literal("? ") : marks.contains("!") ? Self.literal("! ") : "separator")
            }
            if !gap.text.isEmpty { terminals.append(Self.literal(gap.text)) }
            terminals.append("(" + Self.forms(token.text, after: gap).map(Self.literal).joined(separator: " | ") + ")")
        }
        self.gaps = gaps
        let tail = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = tail.hasSuffix("?") ? Self.literal("?") : tail.hasSuffix("!") ? Self.literal("!") : "ending"
        grammar = words.isEmpty ? "root ::= \"\"" : "root ::= " + terminals.joined(separator: " ") + " " + ending
            + "\nseparator ::= [,.!?;:]? (\" \" | \"\\n\\n\")\nending ::= [.!?]?"
    }

    /// Defend against a server ignoring the grammar as well as truncation.
    func accepts(_ output: String) -> Bool {
        if !listLabels.isEmpty {
            let ns = output as NSString
            let labels = Self.listMarkers(output).map { ns.substring(with: $0.range(at: 1)) }
            guard labels == listLabels else { return false }
        }
        let result = Self.tokens(output)
        guard result.count == words.count else { return false }
        let ns = output as NSString
        var end = 0
        for (index, token) in result.enumerated() {
            let gap = gaps[index]
            let actual = ns.substring(with: NSRange(location: end, length: token.range.location - end))
            end = NSMaxRange(token.range)
            let kept = gap.exact ? actual == gap.text
                : Self.attachedMark((index == 0 ? " " : "") + actual) == gap.text
                    && (index == 0 || actual.contains(where: \.isWhitespace))
            guard kept, Self.forms(words[index], after: gap).contains(token.text) else { return false }
        }
        return true
    }

    private static func listMarkers(_ text: String) -> [NSTextCheckingResult] {
        let regex = try! NSRegularExpression(pattern: #"(?m)^[ \t]*(\d+)\.[ \t]+"#)
        return regex.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    /// Whether the repeat starting at `second` can only be a restart. "It", "you" and
    /// phrases also end one clause and open the next, so they need a sentence start.
    private static func isStutter(_ kept: [Word], at index: Int, length: Int, second: Int, in source: NSString) -> Bool {
        func opensSentence(_ position: Int) -> Bool {
            guard position > 0 else { return true }
            let start = NSMaxRange(kept[position - 1].range)
            return source.substring(with: NSRange(location: start, length: kept[position].range.location - start))
                .contains(where: { ".!?\n".contains($0) })
        }
        var start = index
        while !opensSentence(start), connectives.contains(kept[start - 1].text.lowercased()) { start -= 1 }
        let opening = opensSentence(start)
        let word = kept[index].text, repeated = kept[second]
        let comma = repeated.before.contains(",")
        // "A/A/B" repeats a label, not a phrase.
        guard kept[(index + 1)...(second + length - 1)].allSatisfy({ !$0.before.isEmpty }) else { return false }
        if length > 1 || ["it", "you"].contains(word.lowercased()) { return opening }
        if word.lowercased() == "a" { return repeated.text == "a" && (word == "a" || (opening && !comma)) }
        // A lone "I" after a capitalized word can be a numeral ("World War I, I read").
        if word == "I", !opening, kept[index - 1].text.first?.isUppercase == true { return !comma && opensSentence(index - 1) }
        return true
    }

    private static func gap(_ span: String, before token: Word, after previous: Word) -> Gap {
        if span == token.before {
            let spacing = span.filter(\.isWhitespace)
            // "that.So" is a missed sentence space. "v1.2", "AT&T" and "a.m" are one term.
            let missedSpace = !span.isEmpty && previous.text.last?.isLowercase == true
                && span.allSatisfy { ".!?".contains($0) }
                && token.text.range(of: #"^\p{Lu}\p{Ll}"#, options: .regularExpression) != nil
            return spacing == " " || missedSpace ? Gap(text: attachedMark(span)) : Gap(text: span, exact: true)
        }
        // Words were removed in between. Keep the line break they sat beside.
        let mark = attachedMark(token.before)
        guard span.contains("\n") else { return Gap(text: mark) }
        let lead = span.prefix { ".,!?;:".contains($0) }
        return Gap(text: lead + (span.contains("\n\n") ? "\n\n" : "\n") + mark, exact: true)
    }

    /// Punctuation written against the following token, as in " .5".
    private static func attachedMark(_ gap: String) -> String {
        guard let space = gap.lastIndex(where: \.isWhitespace) else { return "" }
        return String(gap[gap.index(after: space)...])
    }

    private static func forms(_ word: String, after gap: Gap) -> [String] {
        guard !gap.attaches, let first = word.first, first.isLowercase,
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
