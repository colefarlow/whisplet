import Foundation

/// Scores are normalized acoustic alignment scores, not probabilities. Require
/// both competitors, a usable absolute score, and a substantial unboosted margin.
enum VocabularyDecision {
    static func accepts(desired: Float, original: Float) -> Bool {
        desired.isFinite && original.isFinite && desired > -10 && desired - original > 2.5
    }
}
