import AVFoundation
import Foundation

/// A generated signal used to prepare Core ML before microphone activation.
/// It contains no user audio and is never retained in history.
enum SpeechProbeAudio {
    static func make() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        for i in 0..<48000 {
            let envelope = sin(.pi * Double(i) / 48000)
            buffer.floatChannelData![0][i] = Float(0.15 * envelope * sin(2 * .pi * 220 * Double(i) / 16000))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
