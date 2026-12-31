import AVFoundation
import CoreML
import FluidAudio
import Foundation

enum MeetingSpeechEngine {
    private static let capacity: AVAudioFrameCount = 16000 * 20

    private static var speakerConfig: SortformerConfig {
        var config = SortformerConfig.efficientV2_1
        config.precision = .palettized
        return config
    }

    /// Speakers first for every track, then words, so the two models are never
    /// held together. `computeUnits` is for the speaker models; `speech` picks its own.
    /// `moreSpeakers` adds a slower pass between the two: the offline voice models,
    /// already installed beside the speaker model, name each turn. Off, nothing changes.
    static func process(files: [URL], speakerModel: URL, speech: SpeechEngine, speechModels: URL,
                        computeUnits: MLComputeUnits = .all, moreSpeakers: Bool = false,
                        progress: @escaping @Sendable (String) async -> Void) async throws -> MeetingSpeechResult {
        ModelHub.offlineMode = true
        let started = Date()
        let speakers: (tracks: [[Float]], loadSeconds: Double)
        do {
            speakers = try await speakerActivity(files, model: speakerModel, computeUnits: computeUnits, progress: progress)
        } catch where computeUnits != .cpuOnly && !Task.isCancelled && (error as NSError).domain == MLModelErrorDomain {
            // iOS refuses the Neural Engine once the app leaves the foreground.
            // The speaker model carries state between blocks, so start over on CPU.
            speakers = try await speakerActivity(files, model: speakerModel, computeUnits: .cpuOnly, progress: progress)
        }
        try Task.checkCancellation()
        var voices: (tracks: [[TimedSpeakerSegment]], loadSeconds: Double)?
        if moreSpeakers {
            let folder = speakerModel.deletingLastPathComponent()
            do {
                voices = try await voiceSegments(files, models: folder, computeUnits: computeUnits, progress: progress)
            } catch where computeUnits != .cpuOnly && !Task.isCancelled && (error as NSError).domain == MLModelErrorDomain {
                voices = try await voiceSegments(files, models: folder, computeUnits: .cpuOnly, progress: progress)
            }
            try Task.checkCancellation()
        }
        await progress("Loading local speech model…")
        let loading = Date()
        try await speech.load(from: speechModels)
        let loadSeconds = speakers.loadSeconds + (voices?.loadSeconds ?? 0) + Date().timeIntervalSince(loading)
        let frameSeconds = Double(speakerConfig.frameDurationSeconds)
        var passages: [MeetingSpeechSegment] = []
        for (index, url) in files.enumerated() {
            try Task.checkCancellation()
            let file = try AVAudioFile(forReading: url)
            let seconds = Double(file.length) / 16000
            let predictions = speakers.tracks[index]
            let track = url.deletingPathExtension().lastPathComponent
            var trackWords: [SpeechWord] = []
            var trackActivity: [[Float]] = []
            var kept: [SpeechWord] = []
            var previousDecoded: [SpeechWord] = []
            let speechBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity + 64000)!
            func samples(_ start: AVAudioFramePosition, _ end: AVAudioFramePosition) throws -> [Float] {
                file.framePosition = start
                try file.read(into: speechBuffer, frameCount: AVAudioFrameCount(end - start))
                return Array(UnsafeBufferPointer(start: speechBuffer.floatChannelData![0], count: Int(speechBuffer.frameLength)))
            }
            // A decode that opens mid-speech can stay silent for seconds, often
            // until the next speaker. Half a second of digital silence first
            // gives it a clean start. Word times are in recording seconds.
            func decode(_ audio: [Float]) async throws -> TranscriptionResult {
                try await speech.transcribe(samples: [Float](repeating: 0, count: 8000) + audio, modelsDirectory: speechModels)
            }
            func timed(_ words: [SpeechWord], from start: AVAudioFramePosition) -> [SpeechWord] {
                let offset = Double(start) / 16000 - 0.5
                return words.map { word in
                    SpeechWord(text: word.text, start: max(0, offset + word.start),
                               end: max(0, offset + word.start, min(seconds, offset + word.end)))
                }
            }
            var cursor: AVAudioFramePosition = 0
            while cursor < file.length {
                try Task.checkCancellation()
                // Decode one second of context around each 20-second block,
                // retaining only the words that belong to this block.
                let centralStart = Double(cursor) / 16000
                let centralEndFrame = min(file.length, cursor + Int64(capacity))
                let centralEnd = Double(centralEndFrame) / 16000
                let readStart = max(0, cursor - 16000)
                let readEnd = min(file.length, centralEndFrame + 16000)
                let offset = Double(readStart) / 16000
                let audio = try samples(readStart, readEnd)
                cursor = centralEndFrame
                guard audio.count >= 4800 else { continue }
                // Skip digital silence, not quiet voices.
                if audio.allSatisfy({ abs($0) < 0.00001 }) { continue }
                let result = try await decode(audio)
                if result.words.isEmpty, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    passages.append(.init(start: offset, end: offset + Double(audio.count) / 16000, speaker: "", text: result.text))
                }
                var decoded = timed(result.words, from: readStart)
                // Audible speech no decoded word covers, up to the end of the block.
                func skipped() -> [ClosedRange<Double>] {
                    let heard = decoded.map { SpeechWord(text: $0.text, start: max(0, $0.start - offset), end: $0.end - offset) }
                    return SpeechCoverage.suspiciousRegions(samples: audio, words: heard)
                        .map { offset + $0.start...offset + $0.end }.filter { $0.lowerBound < centralEnd }
                }
                // The decoder can also fall silent after a sentence end until its
                // window closes. Decode skipped speech again from a second earlier.
                for region in skipped() {
                    try Task.checkCancellation()
                    let start = max(0, AVAudioFramePosition((region.lowerBound - 1) * 16000))
                    let end = min(file.length, AVAudioFramePosition((region.upperBound + 1) * 16000))
                    let retry = try await decode(try samples(start, end))
                    decoded = recovered(decoded, retry: timed(retry.words, from: start), within: region)
                }
                // The previous block's overlap may have heard what both decodes missed.
                for region in skipped() {
                    decoded = recovered(decoded, retry: previousDecoded, within: region)
                }
                previousDecoded = decoded
                for word in blockWords(decoded, after: kept, centralStart: centralStart, centralEnd: centralEnd) {
                    kept = Array(kept.suffix(2)) + [word]
                    let first = max(0, Int(word.start / frameSeconds))
                    let last = min(predictions.count / 4, max(first + 1, Int(ceil(word.end / frameSeconds))))
                    trackWords.append(word)
                    trackActivity.append((0..<4).map { speaker in
                        last > first ? (first..<last).reduce(Float(0)) { $0 + predictions[$1 * 4 + speaker] } / Float(last - first) : 0
                    })
                }
                await progress("Transcribing · track \(index + 1)/\(files.count) · \(Int(centralEnd))/\(Int(seconds)) seconds")
            }
            let shares = voices.map { voiceShares(trackWords, segments: $0.tracks[index]) }
            passages += Self.passages(trackWords, activity: trackActivity, voices: shares, track: track)
        }
        passages.sort { $0.start < $1.start }
        return MeetingSpeechResult(segments: passages, loadSeconds: loadSeconds,
                                   operationSeconds: Date().timeIntervalSince(started) - loadSeconds)
    }

    /// Each track's voice probabilities, four per frame. The model is freed on return.
    private static func speakerActivity(_ files: [URL], model url: URL, computeUnits: MLComputeUnits,
                                        progress: @escaping @Sendable (String) async -> Void) async throws -> (tracks: [[Float]], loadSeconds: Double) {
        await progress("Loading local speaker model…")
        let loading = Date()
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let model = try await MLModel.load(contentsOf: url, configuration: configuration)
        let config = speakerConfig
        let models = try SortformerModels(config: config, main: model)
        let loadSeconds = Date().timeIntervalSince(loading)
        var tracks: [[Float]] = []
        for (index, url) in files.enumerated() {
            try Task.checkCancellation()
            let file = try AVAudioFile(forReading: url)
            guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1 else {
                throw RuntimeError.audioInvalid("Meeting recording must be 16 kHz mono.")
            }
            let diarizer = SortformerDiarizer(config: config)
            diarizer.initialize(models: models)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else {
                throw RuntimeError.audioInvalid("Could not allocate an audio block.")
            }
            let seconds = Double(file.length) / 16000
            while file.framePosition < file.length {
                try Task.checkCancellation()
                try file.read(into: buffer, frameCount: capacity)
                guard buffer.frameLength > 0 else { break }
                let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
                _ = try diarizer.process(samples: samples)
                await progress("Separating speakers · track \(index + 1)/\(files.count) · \(Int(Double(file.framePosition) / 16000))/\(Int(seconds)) seconds")
            }
            _ = try diarizer.finalizeSession()
            tracks.append(diarizer.timeline.finalizedPredictions)
        }
        return (tracks, loadSeconds)
    }

    /// Each track's speech by offline voice. The speaker model has four voice
    /// slots, so a larger meeting shares slots between people; these models tell
    /// any number of voices apart. They are freed on return. A track with no
    /// voices has no segments; a recording with none at all is an error, found
    /// before the long transcription starts.
    private static func voiceSegments(_ files: [URL], models directory: URL, computeUnits: MLComputeUnits,
                                      progress: @escaping @Sendable (String) async -> Void) async throws -> (tracks: [[TimedSpeakerSegment]], loadSeconds: Double) {
        await progress("Loading local voice models…")
        let loading = Date()
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        let models = try await OfflineDiarizerModels.load(from: directory, configuration: configuration)
        let loadSeconds = Date().timeIntervalSince(loading)
        var tracks: [[TimedSpeakerSegment]] = []
        for (index, url) in files.enumerated() {
            try Task.checkCancellation()
            await progress("Telling voices apart · track \(index + 1)/\(files.count)")
            let diarizer = OfflineDiarizerManager(config: OfflineDiarizerConfig(segmentationStepRatio: 0.1, minSegmentDuration: 0))
            diarizer.initialize(models: models)
            do {
                tracks.append(try await diarizer.process(url).segments)
            } catch OfflineDiarizationError.noSpeechDetected {
                tracks.append([])
            }
        }
        guard tracks.contains(where: { !$0.isEmpty }) else {
            throw RuntimeError.audioInvalid("No voices were found in this recording")
        }
        return (tracks, loadSeconds)
    }

    /// Each word's share of time inside each offline voice's speech, the
    /// voices in a fixed order.
    static func voiceShares(_ words: [SpeechWord], segments: [TimedSpeakerSegment]) -> [[Double]] {
        let names = Set(segments.map(\.speakerId)).sorted()
        let index = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        return words.map { word in
            let end = max(word.end, word.start + 0.05)
            var shares = [Double](repeating: 0, count: names.count)
            for segment in segments {
                let overlap = min(end, Double(segment.endTimeSeconds)) - max(word.start, Double(segment.startTimeSeconds))
                if overlap > 0, let k = index[segment.speakerId] { shares[k] = min(1, shares[k] + overlap / (end - word.start)) }
            }
            return shares
        }
    }

    /// Who spoke is decided per sentence, not per word. The speaker model lags
    /// a word or two behind a new voice and in crosstalk often hears no single
    /// clear voice, so labelling words one by one cut sentences apart and gave
    /// a new speaker's first words to the last one. A sentence ends at . ? !,
    /// or a pause before a capitalised word; after a pause of under three
    /// seconds a lower-case word continues it. A sentence splits only where
    /// another voice clearly holds two or more words. `activity` is each
    /// word's mean per-voice probability. With `voices`, each word's share of
    /// each offline voice, the turns stay the same and `pairedSpeaker` names them.
    static func passages(_ words: [SpeechWord], activity: [[Float]], voices: [[Double]]? = nil, track: String) -> [MeetingSpeechSegment] {
        var sentences: [Range<Int>] = []
        var start = 0
        for index in words.indices.dropFirst() {
            let previous = words[index - 1], gap = words[index].start - previous.end
            let ended = previous.text.last.map { ".?!".contains($0) } ?? false
            let continues = words[index].text.first?.isLowercase == true && gap < 3
            if ended || (gap >= 1 && !continues) {
                sentences.append(start..<index)
                start = index
            }
        }
        if start < words.count { sentences.append(start..<words.count) }
        // Seconds of speech up to each word, weighted by how far each voice leads the others.
        var support = [[Double]](repeating: [0], count: 4)
        for (word, voices) in zip(words, activity) {
            for v in 0..<4 {
                let others = voices.indices.filter { $0 != v }.map { voices[$0] }.max() ?? 0
                support[v].append(support[v].last! + max(0.1, word.end - word.start) * Double(voices[v] - others))
            }
        }
        // A change of voice must add more than a second of support. The sliver over
        // a second keeps rounding from splitting a sentence on an exact tie.
        let change = 1 + 1e-6
        // The turns with the most support, less the cost of each change, found in one
        // pass so a voice between two turns of another is weighed as a whole.
        func pieces(_ range: Range<Int>) -> [(words: Range<Int>, voice: Int)] {
            let low = range.lowerBound
            // Per voice, where its best current turn starts, and its score less the support before it.
            var open = (0..<4).map { (start: low, score: -support[$0][low]) }
            // Per word, the best turn ending there.
            var closed: [(voice: Int, start: Int, score: Double)] = []
            for end in (low + 1)...range.upperBound {
                // A new turn may start two words back, if two or more words come before it.
                let at = end - 2
                if at >= low + 2 {
                    let before = closed[at - low - 1].score - change
                    for v in 0..<4 where before - support[v][at] > open[v].score {
                        open[v] = (start: at, score: before - support[v][at])
                    }
                }
                var leader = (voice: 0, start: open[0].start, score: open[0].score + support[0][end])
                for v in 1..<4 where open[v].score + support[v][end] > leader.score {
                    leader = (voice: v, start: open[v].start, score: open[v].score + support[v][end])
                }
                closed.append(leader)
            }
            var turns: [(words: Range<Int>, voice: Int)] = []
            var last = range.upperBound
            while last > low {
                let turn = closed[last - low - 1]
                turns.append((words: turn.start..<last, voice: turn.voice))
                last = turn.start
            }
            return turns.reversed()
        }
        let turns = sentences.flatMap(pieces)
        let slots: [Int?] = turns.map { piece in
            // The voice must lead the piece: a mean of 0.3, at least 0.05 above any other voice.
            let means = (0..<4).map { v in piece.words.reduce(0) { $0 + Double(activity[$1][v]) } / Double(piece.words.count) }
            let others = means.indices.filter { $0 != piece.voice }.map { means[$0] }.max()!
            return means[piece.voice] >= 0.3 && means[piece.voice] - others >= 0.05 ? piece.voice : nil
        }
        let names = voices.map { voices in
            zip(turns, slots).map { pairedSpeaker(words, turn: $0.words, slot: $1, voices: voices) }
        } ?? slots
        var result: [MeetingSpeechSegment] = []
        for (piece, name) in zip(turns, names) {
            let identity = name.map { "\(track)-\($0)" } ?? ""
            let text = words[piece.words].map(\.text).joined(separator: " ")
            let first = words[piece.words.lowerBound], last = words[piece.words.upperBound - 1]
            // A speaker's sentences form one paragraph until a pause or about 30
            // seconds. Uncertain sentences stay apart: they may be different people.
            if let previous = result.last, !identity.isEmpty, previous.speaker == identity,
               first.start - previous.end < 2, last.end - previous.start < 30 {
                result[result.count - 1].text += " " + text
                result[result.count - 1].end = last.end
            } else {
                result.append(.init(start: first.start, end: last.end, speaker: identity, text: text))
            }
        }
        return result
    }

    /// With "Separate more speakers" on, a turn's speaker is the pair of its own
    /// two readings: the speaker model's slot and the offline voice. If either is
    /// unclear or missing, the turn is uncertain. No other turn is ever evidence:
    /// a folded reply and the main speaker's own short turn can look the same, so
    /// a rule that picks an owner would sometimes credit the wrong person.
    ///
    /// The contract: an uncertain turn or an extra speaker is acceptable; a turn
    /// under a label from another slot or another offline voice is not. So:
    /// - One person heard in two slots, or as two voices, is two speakers. Both
    ///   can be given the same name.
    /// - A short reply folded into the voice around it can be an extra speaker
    ///   with very little speech.
    /// - A turn with an unclear slot or voice is uncertain, even if a listener
    ///   could tell who it was.
    /// - Two people both models put in the same pair stay together.
    /// - A change of person inside one sentence and one slot is not split.
    private static func pairedSpeaker(_ words: [SpeechWord], turn: Range<Int>, slot: Int?, voices: [[Double]]) -> Int? {
        // As with slots, a voice must lead its turn: a mean of 0.3, at least 0.05 above any other.
        let weights = turn.map { max(0.1, words[$0].end - words[$0].start) }
        let total = weights.reduce(0, +)
        let means = voices[turn.lowerBound].indices.map { voice in
            zip(turn, weights).reduce(0.0) { $0 + voices[$1.0][voice] * $1.1 } / total
        }
        guard let slot, let voice = means.indices.max(by: { means[$0] < means[$1] }) else { return nil }
        let others = means.indices.filter { $0 != voice }.map { means[$0] }.max() ?? 0
        return means[voice] >= 0.3 && means[voice] - others >= 0.05 ? voice * 4 + slot : nil
    }

    /// The block's words plus what another decode heard in a stretch of speech
    /// the block's decode skipped, in time order. A stretch ends a quarter
    /// second short of the nearest word, so words reaching that far still
    /// count, unless they repeat a word the block already has.
    static func recovered(_ words: [SpeechWord], retry: [SpeechWord], within region: ClosedRange<Double>) -> [SpeechWord] {
        let found = retry.filter { word in
            word.end > region.lowerBound - 0.25 && word.start < region.upperBound + 0.25
                && !words.contains { ($0.start <= midpoint(word) && midpoint(word) <= $0.end) || repeats(word, $0) }
        }
        return (words + found).sorted { $0.start < $1.start }
    }

    /// The words one block contributes, in recording time, after the words
    /// already kept, less any unit a written amount just before it already says.
    static func blockWords(_ words: [SpeechWord], after kept: [SpeechWord],
                           centralStart: Double, centralEnd: Double) -> [SpeechWord] {
        continuation(words, after: kept, centralStart: centralStart, centralEnd: centralEnd).reduce(into: []) { result, word in
            if !repeatsUnit(word, after: kept + result) { result.append(word) }
        }
    }

    /// Neighbouring decodes share a second of audio and time a seam word
    /// slightly differently, so a midpoint test alone can keep that word twice
    /// or drop it. When this decode also heard the last kept word, continue
    /// right after it, preferring the copy whose preceding words match too: a
    /// short word can repeat nearby ("as long as"). Otherwise skip words that
    /// lie mostly inside the last kept word: a word cut by the window start, or
    /// written differently ("twenty four" and "24"), would come back.
    private static func continuation(_ words: [SpeechWord], after kept: [SpeechWord],
                                     centralStart: Double, centralEnd: Double) -> [SpeechWord] {
        guard let previous = kept.last else {
            return words.filter { midpoint($0) >= centralStart && midpoint($0) < centralEnd }
        }
        func agreement(_ index: Int) -> Int {
            var count = 0
            while count < min(index, kept.count - 1), key(words[index - count - 1]) == key(kept[kept.count - count - 2]) {
                count += 1
            }
            return count
        }
        let rank = { (index: Int) in (agreement(index), -abs(midpoint(words[index]) - midpoint(previous))) }
        if let match = words.indices.filter({ repeats(words[$0], previous) }).max(by: { rank($0) < rank($1) }) {
            return words[(match + 1)...].filter { midpoint($0) < centralEnd }
        }
        return words.filter {
            midpoint($0) >= centralStart && midpoint($0) < centralEnd
                && $0.start >= previous.end - 0.2 && midpoint($0) >= previous.end
        }
    }

    private static func midpoint(_ word: SpeechWord) -> Double { (word.start + word.end) / 2 }
    private static func key(_ word: SpeechWord) -> String { word.text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Two decodes' copies of one spoken word: same letters and digits, close in time.
    private static func repeats(_ word: SpeechWord, _ other: SpeechWord) -> Bool {
        !key(word).isEmpty && key(word) == key(other) && word.start <= other.end + 0.25 && word.end >= other.start - 0.25
    }

    /// "$74,000" and "$1.2 million" already say "dollars"; "15%" says "percent".
    /// The amount's timing can end just before that spoken word, so a second
    /// decode or the next block can hear it again as a word of its own.
    private static func repeatsUnit(_ word: SpeechWord, after previous: [SpeechWord]) -> Bool {
        let symbols: [String: Character] = ["dollar": "$", "dollars": "$", "percent": "%"]
        guard let symbol = symbols[key(word)], let last = previous.last else { return false }
        let amount = ["million", "billion"].contains(key(last)) && previous.count > 1 ? previous[previous.count - 2] : last
        return amount.text.contains(symbol) && amount.text.contains(where: \.isNumber) && word.start <= last.end + 0.5
    }
}
