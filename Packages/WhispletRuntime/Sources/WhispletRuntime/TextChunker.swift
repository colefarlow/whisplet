import Foundation

/// Splits oversized cleanup input on real boundaries. Pure logic, so it is
/// testable without a running model.
///
/// The rule that matters: nothing is ever cut mid-sentence. A single sentence
/// over the limit is an error the user can act on, not a silent truncation that
/// loses meaning.
enum TextChunker {
    /// Conservative token estimate for when the server's /tokenize is
    /// unavailable. ~3 chars/token under-counts characters per token, so it
    /// over-counts tokens and errs toward rejecting rather than overflowing.
    static func heuristicTokens(_ text: String) -> Int {
        (text.count + 2) / 3
    }

    static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n")
            .split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .map { $0.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func sentences(_ paragraph: String) -> [String] {
        var out: [String] = []
        var current = ""
        var iterator = paragraph.makeIterator()
        var pending: Character?

        while let character = pending ?? iterator.next() {
            pending = nil
            current.append(character)
            guard character == "." || character == "!" || character == "?" else { continue }

            // Consume the whitespace that follows a terminator; that whitespace
            // is what makes it a sentence break rather than a decimal point or
            // an abbreviation.
            var whitespace = ""
            while let next = iterator.next() {
                if next.isWhitespace {
                    whitespace.append(next)
                } else {
                    pending = next
                    break
                }
            }
            if !whitespace.isEmpty {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { out.append(trimmed) }
                current = ""
            }
        }

        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    /// Split `text` so every chunk plus the control line fits under `limit`.
    ///
    /// `countTokens` is injected so tests can drive this with a known tokenizer
    /// and real callers can use the server's exact count.
    static func chunk(
        _ text: String,
        limit: Int,
        controlTokens: Int,
        countTokens: (String) throws -> Int
    ) throws -> [String] {
        let blocks = paragraphs(text)
        guard !blocks.isEmpty else { return [] }

        var units: [String] = []
        for block in blocks {
            if try countTokens(block) + controlTokens <= limit {
                units.append(block)
                continue
            }
            // Too big alone: fall back to sentences.
            for sentence in sentences(block) {
                let count = try countTokens(sentence)
                guard count + controlTokens <= limit else {
                    throw RuntimeError.sentenceTooLong(tokens: count, limit: limit)
                }
                units.append(sentence)
            }
        }

        var chunks: [String] = []
        var current = ""
        for unit in units {
            let candidate = current.isEmpty ? unit : current + "\n\n" + unit
            if !current.isEmpty, try countTokens(candidate) + controlTokens > limit {
                chunks.append(current)
                current = unit
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }
}
