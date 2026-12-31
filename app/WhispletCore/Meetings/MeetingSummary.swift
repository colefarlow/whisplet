import Foundation

enum MeetingSummary {
    struct EvidenceError: LocalizedError {
        var errorDescription: String? { "The summary contained unsupported evidence. The transcript is safe; retry the summary." }
    }
    /// Bounded transcript blocks cover every passage; one shared boundary
    /// passage preserves immediate context without losing original evidence IDs.
    static func blocks(_ passages: [MeetingPassage], limit: Int = 4000) -> [[MeetingPassage]] {
        var result: [[MeetingPassage]] = []
        var current: [MeetingPassage] = []
        var count = 0
        for passage in passages {
            let size = passage.text.count + 80
            if !current.isEmpty, (count + size > limit || current.count >= 8) {
                result.append(current)
                current = current.count > 1 ? [current.last!] : []
                count = current.reduce(0) { $0 + $1.text.count + 80 }
            }
            current.append(passage)
            count += size
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
    static func source(_ passages: [MeetingPassage]) -> String {
        passages.map { "[\($0.id)] [\(MeetingRecord.timestamp($0.start))] \($0.speaker.isEmpty ? "uncertain speaker" : $0.speaker): \($0.text)" }.joined(separator: "\n")
    }
    static func decode(_ text: String, passages: [MeetingPassage]) throws -> [MeetingClaim] {
        let claims = try JSONDecoder().decode([MeetingClaim].self, from: Data(text.utf8))
        guard claims.allSatisfy({ $0.isSupported(by: passages) }) else {
            throw EvidenceError()
        }
        return claims
    }
}

extension MeetingSummary {
    private struct Selection: Decodable {
        var passage: Int
        var owner: String?
        var deadline: String?
    }
    static func decodeSelections(_ text: String, section: MeetingClaim.Section, passages: [MeetingPassage]) throws -> [MeetingClaim] {
        let selections = try JSONDecoder().decode([Selection].self, from: Data(text.utf8))
        var seen = Set<Int>()
        return try selections.filter { seen.insert($0.passage).inserted }.map { selection in
            guard let passage = passages.first(where: { $0.id == selection.passage }) else { throw EvidenceError() }
            let claim = MeetingClaim(section: section, text: passage.text, evidence: [passage.id], quote: passage.text,
                                     owner: literal(selection.owner, in: passage.text), deadline: literal(selection.deadline, in: passage.text))
            guard claim.isSupported(by: passages) else { throw EvidenceError() }
            return claim
        }
    }
    /// An owner or deadline stays only when its exact words are in the source.
    /// A guess, such as the speaker label for "I will…", is dropped; the
    /// passage itself is still valid evidence and must not sink the summary.
    private static func literal(_ value: String?, in text: String) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              !["i", "we", "you", "he", "she", "they", "it"].contains(value.lowercased()),
              matches(text, "(?<!\\w)\(NSRegularExpression.escapedPattern(for: value))(?!\\w)") else { return nil }
        return value
    }
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Sentence-level notes that need no language model.
extension MeetingSummary {
    /// One spoken sentence, in its exact wording, with the passage it came from.
    struct Line {
        let passage: MeetingPassage
        let quote: String
        /// "Yeah, okay." is context, never a note.
        var isSubstantial: Bool { MeetingSummary.words(MeetingSummary.snippet(quote)).count >= 3 }
    }
    static func lines(_ passages: [MeetingPassage]) -> [Line] {
        passages.flatMap { passage in
            pieces(passage.text, .bySentences).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.map { Line(passage: passage, quote: $0) }
        }
    }
    /// Shown wording drops hesitations; the cited quote stays exact.
    static func claim(_ section: MeetingClaim.Section, _ line: Line, owner: String? = nil, deadline: String? = nil) -> MeetingClaim {
        MeetingClaim(section: section, text: snippet(line.quote), evidence: [line.passage.id], quote: line.quote,
                     owner: literal(owner, in: line.quote), deadline: literal(deadline, in: line.quote))
    }
    /// Conservative English cues find commitments and questions; wording that
    /// recurs finds the subjects. Unclear sentences stay in the transcript only.
    static func extract(_ passages: [MeetingPassage]) -> [MeetingClaim] {
        let lines = Self.lines(passages).filter(\.isSubstantial)
        var claims = lines.compactMap { line in section(of: line.quote).map { claim($0, line) } }
        var weight: [String: Int] = [:]
        for word in lines.flatMap({ subjects($0.quote) }) { weight[word, default: 0] += 1 }
        func pick(_ section: MeetingClaim.Section, from candidates: [Line]) {
            func score(_ line: Line) -> Double {
                let fresh = subjects(line.quote).compactMap { weight[$0] }
                return fresh.count < 2 ? 0 : Double(fresh.reduce(0, +)) / Double(words(line.quote).count).squareRoot()
            }
            guard let line = candidates.max(by: { score($0) < score($1) }), score(line) > 0 else { return }
            claims.append(claim(section, line))
            for word in subjects(line.quote) { weight[word] = nil } // The next pick covers something else.
        }
        // A decision, action or question already has its own entry.
        let unclaimed = lines.filter { section(of: $0.quote) == nil }
        pick(.overview, from: unclaimed)
        for _ in 0..<2 { pick(.topics, from: unclaimed) }
        if claims.isEmpty, let longest = lines.max(by: { $0.quote.count < $1.quote.count }), words(longest.quote).count >= 6 {
            claims = [claim(.overview, longest)]
        }
        return claims
    }
    /// Blocks are summarized separately. A long meeting keeps a short overview
    /// spread across its length and names a repeated subject once, never one a
    /// decision, action or question already states. Those are all kept: equal
    /// words can be separate promises.
    static func tidied(_ claims: [MeetingClaim], overviewLimit: Int = 5) -> [MeetingClaim] {
        func isBackground(_ claim: MeetingClaim) -> Bool { [.overview, .topics].contains(claim.section) }
        var seen = Set(claims.filter { !isBackground($0) }.map { $0.text.lowercased() })
        let unique = claims.filter { !isBackground($0) || seen.insert($0.text.lowercased()).inserted }
        let overview = unique.filter { $0.section == .overview }
        guard overview.count > overviewLimit, overviewLimit > 1 else { return unique }
        let kept = Set((0..<overviewLimit).map { overview[$0 * (overview.count - 1) / (overviewLimit - 1)].id })
        return unique.filter { $0.section != .overview || kept.contains($0.id) }
    }

    /// True only when the words themselves say a point is unsettled. A question
    /// mark is not enough: the answer is often the next thing said.
    static func isUnresolved(_ quote: String) -> Bool {
        matches(quote.replacingOccurrences(of: "’", with: "'"), #"\bstill (need|have) to (decide|figure out)\b|\b(undecided|unresolved|open question)\b|\b(don't know|not sure) (who|what|when|where|which|whether|how|if)\b"#)
    }
    private static func section(of quote: String) -> MeetingClaim.Section? {
        let text = quote.replacingOccurrences(of: "’", with: "'")
        if text.hasSuffix("?") { return matches(text, #"\b(right|okay|ok|huh|you know|makes? sense)\?$"#) ? nil : .questions }
        if isUnresolved(text) { return .questions }
        if matches(text, #"\bwe('ve| have)? (all )?(agreed|decided) not to\b"#) { return .decisions }
        if matches(text, #"\b(not|never|nobody|no one|maybe|might|could|would|should|if|unless|\w+n't)\b"#) { return nil }
        if matches(text, #"\b(we|everyone)('ve| have)? (all )?(agreed|decided|settled on|approved)\b|\bthe decision is\b|\b(let's|we'll|we will) go with\b|\bwe('re| are) going with\b"#) { return .decisions }
        let task = "(send|email|call|text|check|schedule|order|finish|review|update|write|draft|prepare|share|set up|follow up|confirm|submit|ask|look into|fix|build|test|book|create|file|pick up|bring|handle|contact|pay|install|deliver)"
        return matches(text, #"\b((?!(it|this|that|which)\b)\w+('ll| will|('m|'s|'re| am| is| are) going to)|needs? to|ha(s|ve) to|please) "# + task + #"\b"#) ? .actions : nil
    }
    private static func snippet(_ quote: String) -> String {
        var text = quote
        for (pattern, replacement) in [(#",?\s*\b(um+|uh+|erm+|hmm+)\b(?!-),?\s*"#, " "), (#"\s+([.?!,])(?!\d)"#, "$1"),
                                       (#"^\s*((yeah|yep|okay|ok|alright|well|so|like|you know|i mean)[,.]\s*)*"#, "")] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
    private static let common: Set<String> = ["about", "actually", "after", "again", "already", "another", "anything", "basically", "because", "before", "being", "could", "doing", "every", "everything", "going", "gonna", "great", "guess", "little", "maybe", "other", "pretty", "probably", "really", "right", "should", "something", "still", "their", "there", "these", "thing", "things", "think", "those", "through", "where", "which", "while", "would"]
    private static func subjects(_ text: String) -> Set<String> {
        Set(words(text).filter { $0.count > 4 && !common.contains($0) })
    }
    private static func words(_ text: String) -> [String] { pieces(text, .byWords).map { $0.lowercased() } }
    private static func pieces(_ text: String, _ unit: String.EnumerationOptions) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: unit) { piece, _, _, _ in result.append(piece ?? "") }
        return result
    }
}
