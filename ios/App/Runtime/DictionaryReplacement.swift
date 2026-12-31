import Foundation

/// Literal, user-authored pronunciation aliases only. No fuzzy matching or inferred names.
struct DictionaryReplacement {
    struct Entry {
        let term: String
        let soundsLike: String
    }

    static func apply(_ text: String, entries: [Entry]) -> String {
        let original = text as NSString
        let fullRange = NSRange(location: 0, length: original.length)
        let ordered = entries.enumerated().filter {
            !$0.element.soundsLike.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.element.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.sorted {
            let lhs = $0.element.soundsLike.utf16.count
            let rhs = $1.element.soundsLike.utf16.count
            return lhs == rhs ? $0.offset < $1.offset : lhs > rhs
        }
        var replacements: [(range: NSRange, term: String)] = []
        for (_, entry) in ordered {
            let alias = NSRegularExpression.escapedPattern(for: entry.soundsLike)
            // Unicode letters, marks, numbers and connector punctuation form token interiors.
            // Lookarounds also work for aliases ending in punctuation, such as "c++".
            let pattern = "(?<![\\p{L}\\p{M}\\p{N}\\p{Pc}])" + alias + "(?![\\p{L}\\p{M}\\p{N}\\p{Pc}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                guard !replacements.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) else { continue }
                replacements.append((match.range, entry.term))
            }
        }
        // All matches came from the original string. Reverse edits preserve those ranges and
        // prevent a replacement term from becoming input to another dictionary rule.
        let result = NSMutableString(string: text)
        for replacement in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: replacement.range, with: replacement.term)
        }
        return result as String
    }
}
