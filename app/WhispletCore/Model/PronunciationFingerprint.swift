import Foundation

/// Local log-spectral templates, not model fine-tuning. Positive and contrasting
/// examples must separate before any automatic substitution is allowed.
/// Voice-derived features remain private dictionary data; raw setup audio is
/// discarded after extraction. Ambiguous/homophonic examples abstain.
enum PronunciationFingerprint {
    static func extract(_ samples: [Float]) -> [[Float]] {
        guard samples.count >= 800, samples.count <= 16000 * 8,
              samples.allSatisfy(\.isFinite) else { return [] }
        let peak = samples.map { abs($0) }.max() ?? 0
        guard peak > 0.003 else { return [] }
        let active = samples.indices.filter { abs(samples[$0]) > max(0.003, peak * 0.06) }
        guard let first = active.first, let last = active.last, last - first >= 640 else { return [] }
        let start = max(0, first - 160), end = min(samples.count, last + 161)
        let frequencies = (0..<24).map { 180.0 * pow(6000.0 / 180.0, Double($0) / 23) }
        var frames: [[Float]] = []
        for offset in stride(from: start, to: end - 399, by: 160) {
            let window = (0..<400).map { i in
                Double(samples[offset + i] / peak) * (0.5 - 0.5 * cos(2 * .pi * Double(i) / 399))
            }
            var frame = frequencies.map { frequency -> Float in
                let coefficient = 2 * cos(2 * .pi * frequency / 16000)
                var previous = 0.0, earlier = 0.0
                for sample in window {
                    let next = sample + coefficient * previous - earlier
                    earlier = previous; previous = next
                }
                return Float(log(max(1e-8, previous * previous + earlier * earlier - coefficient * previous * earlier)))
            }
            let mean = frame.reduce(0, +) / Float(frame.count)
            frame = frame.map { $0 - mean }
            let norm = sqrt(frame.reduce(0) { $0 + $1 * $1 })
            guard norm > 0 else { continue }
            frames.append(frame.map { $0 / norm })
        }
        // Bound DTW work and disk size while retaining temporal shape.
        let step = max(1, Int(ceil(Double(frames.count) / 120)))
        return stride(from: 0, to: frames.count, by: step).map { frames[$0] }
    }

    static func distance(_ a: [[Float]], _ b: [[Float]]) -> Float {
        guard valid(a), valid(b), a.count <= b.count * 3, b.count <= a.count * 3 else { return .infinity }
        var previous = Array(repeating: Float.infinity, count: b.count + 1)
        previous[0] = 0
        for i in a.indices {
            var current = Array(repeating: Float.infinity, count: b.count + 1)
            for j in b.indices {
                let cost = zip(a[i], b[j]).reduce(Float(0)) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }
                current[j + 1] = cost + min(previous[j], previous[j + 1], current[j])
            }
            previous = current
        }
        return previous[b.count] / Float(max(a.count, b.count))
    }

    static func canDistinguish(positives: [[[Float]]], negatives: [[[Float]]]) -> Bool {
        guard positives.count >= 2, negatives.count >= 2,
              positives.allSatisfy(valid), negatives.allSatisfy(valid) else { return false }
        // Leave-one-out calibration: each enrolled example must prefer another
        // example of its own class. Never make confidence out of a self-match.
        for (own, other) in [(positives, negatives), (negatives, positives)] {
            for i in own.indices {
                let same = own.indices.filter { $0 != i }.map { distance(own[i], own[$0]) }.min() ?? .infinity
                let different = other.map { distance(own[i], $0) }.min() ?? 0
                guard different > 0.08, same < different * 0.65 else { return false }
            }
        }
        return true
    }

    static func matches(_ candidate: [[Float]], positives: [[[Float]]], negatives: [[[Float]]]) -> Bool {
        guard valid(candidate), canDistinguish(positives: positives, negatives: negatives) else { return false }
        let positive = positives.map { distance(candidate, $0) }.min() ?? .infinity
        let negative = negatives.map { distance(candidate, $0) }.min() ?? 0
        let spread = positives.indices.flatMap { i in
            positives.indices.filter { $0 != i }.map { distance(positives[i], positives[$0]) }
        }.max() ?? 0
        return positive < min(0.35, max(0.08, spread * 1.5)) && positive < negative * 0.65
    }

    private static func valid(_ frames: [[Float]]) -> Bool {
        !frames.isEmpty && frames.count <= 120 && frames.allSatisfy { $0.count == 24 && $0.allSatisfy(\.isFinite) }
    }
}
