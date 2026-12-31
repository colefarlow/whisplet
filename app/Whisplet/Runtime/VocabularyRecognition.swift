import Foundation
import WhispletRuntime

/// Only known confusions are candidates. CTC must prefer the requested spelling
/// on the same audio window. Enrolled words instead use calibrated personal
/// positive/contrast templates, so the generic model need not know a new name.
/// Raw transcript remains separately available to Undo AI edit.
final class VocabularyRecognition {
    private let recognizer = LocalVocabularyRecognizer()

    struct Result {
        var text: String
        var hits: [UUID: Int] = [:]
        var warnings: [String] = []
        var loadSeconds: Double?
    }

    func apply(text: String, words: [SpeechWord], audioURL: URL,
               entries: [DictionaryEntry]) async throws -> Result {
        let entries = entries.filter { $0.isAcoustic && $0.isEnabled }
        var result = Result(text: text)
        guard !entries.isEmpty else { return result }
        // Mapping each timed word back to its occurrence avoids replacing every
        // occurrence of 'off' after recognizing one occurrence of 'auth'.
        var cursor = text.startIndex
        var edits: [(Range<String.Index>, String, UUID)] = []
        var checks = 0
        let protected: Set<String> = ["no", "not", "never", "haven't", "hasn't", "don't", "doesn't", "can't", "won't", "isn't", "wasn't"]
        for word in words {
            try Task.checkCancellation()
            let token = word.text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            guard !token.isEmpty, let range = text.range(of: token, options: .caseInsensitive, range: cursor..<text.endIndex) else { continue }
            cursor = range.upperBound
            guard (range.lowerBound == text.startIndex || !text[text.index(before: range.lowerBound)].isLetter),
                  (range.upperBound == text.endIndex || !text[range.upperBound].isLetter) else { continue }
            let candidates = entries.filter { $0.soundsLike.lowercased() == token.lowercased() }
            guard candidates.count == 1, let entry = candidates.first,
                  !protected.contains(token.lowercased()), !token.contains(where: \.isNumber),
                  word.start.isFinite, word.end.isFinite, word.start >= 0,
                  word.end > word.start, word.end - word.start < 4 else { continue }
            guard checks < 24 else {
                result.warnings = ["The audio dictionary reached its per-recording limit. Review the remaining terms."]
                break
            }
            checks += 1
            let samples = try VocabularyAudio.read(audioURL, start: max(0, word.start - 0.04), end: word.end + 0.04)
            // Short common words need personal positive AND contrasting evidence.
            // Merely adding 'auth' can never turn every 'off' into 'auth'.
            if entry.term.count <= 4 || !(entry.examples ?? []).isEmpty {
                let features = await Task.detached { PronunciationFingerprint.extract(samples) }.value
                guard PronunciationFingerprint.matches(features, positives: entry.positiveExamples,
                                                       negatives: entry.contrastExamples) else { continue }
                edits.append((range, entry.term, entry.id))
                continue
            }
            guard VocabularyModel.isInstalled else {
                result.warnings = ["General vocabulary matching needs setup in Dictionary. Personal voice examples still work offline."]
                continue
            }
            let evidence = try await recognizer.evidence(samples: samples, terms: [entry.term, token], modelDirectory: VocabularyModel.directory)
            if let load = evidence.loadMilliseconds { result.loadSeconds = (result.loadSeconds ?? 0) + load / 1000 }
            let scores = evidence.scores
            guard let desired = scores[entry.term], let original = scores[token],
                  VocabularyDecision.accepts(desired: desired, original: original) else { continue }
            edits.append((range, entry.term, entry.id))
        }
        for (range, replacement, id) in edits.reversed() {
            result.text.replaceSubrange(range, with: replacement)
            result.hits[id, default: 0] += 1
        }
        return result
    }
}
