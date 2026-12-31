import AVFoundation

/// Decodes an audio or video file into the 16 kHz mono track Meetings
/// transcribes. Anything AVFoundation can play works: MP3, M4A, WAV, AIFF,
/// FLAC, CAF, MP4 and MOV. Several audio tracks are mixed into one.
enum MeetingAudioImport {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    /// Writes `destination` only when the whole file decoded. Returns its length in seconds.
    static func convert(_ source: URL, to destination: URL) async throws -> Double {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw RuntimeError.failed("The file has no sound track.") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".partial-" + destination.lastPathComponent)
        do {
            let frames = try write(reader, output, to: partial)
            guard frames > 0 else { throw RuntimeError.failed("The file contains no audio.") }
            try FileManager.default.moveItem(at: partial, to: destination)
            return Double(frames) / 16000
        } catch {
            reader.cancelReading()
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    /// The writer closes when this returns, before the file is moved.
    private static func write(_ reader: AVAssetReader, _ output: AVAssetReaderOutput, to url: URL) throws -> Int64 {
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        guard reader.startReading() else { throw reader.error ?? RuntimeError.failed("The file could not be opened.") }
        var frames: Int64 = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList)
            guard status == noErr else { throw RuntimeError.failed("The audio could not be decoded (\(status)).") }
            try file.write(from: buffer)
            frames += Int64(count)
        }
        if reader.status == .failed { throw reader.error ?? RuntimeError.failed("The audio could not be decoded.") }
        return frames
    }
}
