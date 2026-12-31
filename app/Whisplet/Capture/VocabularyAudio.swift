import AVFoundation
import Foundation

enum VocabularyAudio {
    static func read(_ url: URL, start: Double = 0, end: Double? = nil) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1 else {
            throw RuntimeError.failed("Pronunciation matching requires Whisplet's 16 kHz mono recording.")
        }
        let first = min(file.length, max(0, AVAudioFramePosition(start * 16000)))
        let last = min(file.length, end.map { AVAudioFramePosition($0 * 16000) } ?? file.length)
        guard last > first, last - first <= 16000 * 8 else { throw RuntimeError.failed("Say one word in under four seconds.") }
        file.framePosition = first
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(last - first)) else {
            throw RuntimeError.failed("Could not read the pronunciation recording.")
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }
}
