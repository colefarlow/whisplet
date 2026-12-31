import Foundation
import FluidAudio

/// Offline acoustic evidence for a candidate spelling and the original words.
/// Scores are independent best keyword alignments, not calibrated probabilities
/// or competing transcript likelihoods. Compare both terms on the same short
/// audio window; a higher score alone does not authorize a replacement.
public actor LocalVocabularyRecognizer {
    private let gate = OperationGate()
    private var loadedDirectory: URL?
    private var spotter: CtcKeywordSpotter?
    private var tokenizer: CtcTokenizer?

    public init() {}

    public struct Evidence: Sendable {
        public let scores: [String: Float]
        public let loadMilliseconds: Double?
    }

    public func score(samples: [Float], terms: [String], modelDirectory: URL) async throws -> [String: Float] {
        try await evidence(samples: samples, terms: terms, modelDirectory: modelDirectory).scores
    }


    /// Samples must be 16 kHz mono. Empty input yields no evidence. Missing or
    /// invalid local models throw; this method never downloads or uses ModelHub.
    /// Unscorable terms are omitted, so callers must require evidence for both
    /// candidate and original rather than interpreting missing scores as zero.
    public func evidence(samples: [Float], terms: [String], modelDirectory: URL) async throws -> Evidence {
        guard !samples.isEmpty, !terms.isEmpty else { return Evidence(scores: [:], loadMilliseconds: nil) }
        guard samples.allSatisfy(\.isFinite) else { throw CocoaError(.fileReadCorruptFile) }
        await gate.acquire()
        do {
            try Task.checkCancellation()
            var loadMilliseconds: Double?
            let directory = modelDirectory.standardizedFileURL
            if loadedDirectory != directory || spotter == nil || tokenizer == nil {
                let loadStart = Date()
                let models = try await CtcModels.loadDirect(from: directory)
                let localTokenizer = try await CtcTokenizer.load(from: directory)
                try Task.checkCancellation()
                spotter = CtcKeywordSpotter(models: models)
                tokenizer = localTokenizer
                loadedDirectory = directory
                loadMilliseconds = Date().timeIntervalSince(loadStart) * 1000
            }
            guard let spotter, let tokenizer else { throw CocoaError(.fileReadCorruptFile) }
            var vocabulary: [CustomVocabularyTerm] = []
            for term in Set(terms).sorted() where !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for ids in tokenizer.encodeVariants(term) where !ids.isEmpty {
                    vocabulary.append(CustomVocabularyTerm(text: term, ctcTokenIds: ids))
                }
            }
            let context = CustomVocabularyContext(terms: vocabulary, minTermLength: 1)
            // Deliberately permissive: obtain weak evidence for the original as
            // well as the candidate. The caller owns the conservative margin
            // and absolute threshold; this is not a keyword-presence decision.
            let result = try await spotter.spotKeywordsWithLogProbs(
                audioSamples: samples, customVocabulary: context, minScore: -1000)
            try Task.checkCancellation()
            var scores: [String: Float] = [:]
            for detection in result.detections where detection.score.isFinite {
                scores[detection.term.text] = max(scores[detection.term.text] ?? -.infinity, detection.score)
            }
            await gate.release()
            return Evidence(scores: scores, loadMilliseconds: loadMilliseconds)
        } catch {
            await gate.release()
            throw error
        }
    }
}
