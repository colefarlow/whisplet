import Foundation

/// Energy is a coverage alarm, not a speech detector. Noise can trigger it and
/// quiet speech can escape it; a covered interval does not prove accurate ASR.
enum SpeechCoverage {
    static let minimumSamples = 800 // 50 ms at 16 kHz; short answers are valid.
    static let rate = 16_000.0
    static let maximumRetries = 2
    static let maximumRetrySeconds = 12.0

    struct Region: Equatable {
        let start: Double
        let end: Double
    }

    static func padded(_ samples: [Float]) -> [Float] {
        guard samples.count < 16_000 else { return samples }
        return samples + Array(repeating: 0, count: 16_000 - samples.count)
    }

    static func suspiciousRegions(samples: [Float], words: [SpeechWord]) -> [Region] {
        let window = 320 // 20 ms
        var uncovered: [Region] = []
        var regionStart: Double?
        let validWords = words.filter { $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start }
            .sorted { $0.start < $1.start }
        var wordIndex = 0
        let offsets = Array(stride(from: 0, to: samples.count, by: window))
        let energies = offsets.map { offset -> Double in
            let end = min(offset + window, samples.count)
            return sqrt(samples[offset..<end].reduce(0.0) { $0 + Double($1) * Double($1) } / Double(end - offset))
        }
        // Median of the loudest 200 ms rejects isolated clicks while retaining
        // short answers and speech bursts in long recordings. Lower-level steady
        // background sound between louder words is not a missing-speech alarm.
        let loudest = Array(energies.sorted().suffix(10))
        let reference = loudest.isEmpty ? 0 : loudest[loudest.count / 2]
        let floor = max(0.005, reference * 0.2)
        for (index, offset) in offsets.enumerated() {
            let end = min(offset + window, samples.count)
            let startTime = Double(offset) / rate
            let endTime = Double(end) / rate
            while wordIndex < validWords.count && validWords[wordIndex].end + 0.25 < startTime {
                wordIndex += 1
            }
            let covered = wordIndex < validWords.count
                && validWords[wordIndex].start - 0.25 <= endTime
            if energies[index] >= floor && !covered {
                if regionStart == nil { regionStart = startTime }
            } else if let start = regionStart {
                if startTime - start >= 0.08 { uncovered.append(Region(start: start, end: startTime)) }
                regionStart = nil
            }
        }
        if let start = regionStart {
            let end = Double(samples.count) / rate
            if end - start >= 0.08 { uncovered.append(Region(start: start, end: end)) }
        }
        // Join brief interruptions, retaining enough context to retry naturally.
        var merged: [Region] = []
        for region in uncovered {
            if let last = merged.last, region.start - last.end <= 0.3 {
                merged[merged.count - 1] = Region(start: last.start, end: region.end)
            } else { merged.append(region) }
        }
        return merged
    }

    static func retryRegions(_ regions: [Region], audioSeconds: Double) -> [Region] {
        var result: [Region] = []
        for region in regions {
            var cursor = max(0, region.start - 0.5)
            let end = min(audioSeconds, region.end + 0.5)
            while cursor < end && result.count < maximumRetries {
                let next = min(end, cursor + maximumRetrySeconds)
                result.append(Region(start: cursor, end: next))
                cursor = next
            }
            if result.count == maximumRetries { break }
        }
        return result
    }
}
