import AppKit

import AVFoundation
import ScreenCaptureKit
import CoreMedia

/// Writes two independent, clock-aligned 16 kHz files. Never holds a meeting's
/// audio in memory, and never deletes a partial recording on error.
final class MeetingRecorder: NSObject, SCStreamOutput, SCStreamDelegate, MeetingCapturing {
    private let engine = AVAudioEngine()
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "org.example.whisplet.meeting-audio")
    private var clock: MeetingClock?
    private var writers: [String: AVAudioFile] = [:]
    private var converters: [String: AVAudioConverter] = [:]
    /// The first failure, used only on `queue`.
    private var firstFailure: String?
    var failure: String? { queue.sync { firstFailure } }
    private var tapped = false
    var onFailure: ((String) -> Void)?
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    static var now: Double { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) }

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(deviceChanged), name: .AVAudioEngineConfigurationChange, object: engine)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(deviceChanged), name: NSWorkspace.willSleepNotification, object: nil)
    }
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    @objc private func deviceChanged() {
        queue.async { [weak self] in
            guard let self, self.clock != nil else { return }
            self.fail("Audio capture was interrupted by sleep or an audio-device change. The recording is preserved.")
        }
    }

    func start(mode: MeetingMode, directory: URL, deviceID: String?) async throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw RuntimeError.failed("Allow microphone access in Whisplet Settings before starting a meeting.")
        }
        var pendingStream: SCStream?
        if mode == .remote {
            // The permission prompt is triggered only by the user's Start action.
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw RuntimeError.failed("No display is available for system audio capture.") }
            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48000
            configuration.channelCount = 2
            // No screen output is registered or stored.
            configuration.width = 2
            configuration.height = 2
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let candidate = SCStream(filter: filter, configuration: configuration, delegate: self)
            try candidate.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            pendingStream = candidate
        }
        if let deviceID { try AudioDevices.select(deviceID, on: engine) }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RuntimeError.failed("No usable microphone is connected.") }
        try queue.sync {
            firstFailure = nil
            converters = [:]
            for track in mode == .remote ? ["mic", "system"] : ["mic"] {
                writers[track] = try AVAudioFile(forWriting: directory.appendingPathComponent("\(track).caf"), settings: Self.format.settings)
            }
            clock = MeetingClock(origin: Self.now)
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, time in
            guard let self else { return }
            let timestamp = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : Self.now
            // Consume while the engine owns the callback buffer.
            self.queue.sync { self.append(buffer, track: "mic", timestamp: timestamp) }
        }
        tapped = true
        stream = pendingStream
        do {
            engine.prepare()
            try engine.start()
            try await pendingStream?.startCapture()
        } catch {
            _ = await stop()
            throw error
        }
    }

    func pause() { queue.sync { clock?.pause(at: Self.now) } }
    func resume() { queue.sync { converters.values.forEach { $0.reset() }; clock?.resume(at: Self.now) } }
    var duration: Double {
        queue.sync { writers.values.map { Double($0.length) / 16000 }.max() ?? 0 }
    }
    func stop() async -> String? {
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        let oldStream = stream
        stream = nil
        let captureFailure: String? = queue.sync {
            clock = nil
            writers = [:]
            converters = [:]
            return firstFailure
        }
        guard let oldStream else { return captureFailure }
        let stopFailure: String? = await withCheckedContinuation { continuation in
            let completion = StopCompletion(continuation)
            oldStream.stopCapture { error in
                completion.finish(error == nil ? nil : "System audio stopped unexpectedly. Saved audio is preserved.")
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                completion.finish("System audio did not finish closing in time. Saved audio is preserved.")
            }
        }
        return captureFailure ?? stopFailure
    }

    private final class StopCompletion: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }
        func finish(_ message: String?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: message)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [weak self] in
            guard let self, self.clock != nil else { return }
            self.fail("System audio capture stopped: \(error.localizedDescription). Saved audio is preserved.")
        }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        pcm.frameLength = AVAudioFrameCount(count)
        let result = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count), into: pcm.mutableAudioBufferList)
        guard result == noErr else { fail("System audio could not be decoded. Saved audio is preserved."); return }
        append(pcm, track: "system", timestamp: CMTimeGetSeconds(sampleBuffer.presentationTimeStamp))
    }

    private func append(_ buffer: AVAudioPCMBuffer, track: String, timestamp: Double) {
        guard firstFailure == nil, let position = clock?.position(at: timestamp), position.isFinite,
              let file = writers[track] else { return }
        if converters[track]?.inputFormat != buffer.format {
            converters[track] = AVAudioConverter(from: buffer.format, to: Self.format)
        }
        guard let converter = converters[track],
              let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 1024) else {
            fail("Audio conversion is unavailable. Saved audio is preserved."); return
        }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if error != nil { fail("Audio conversion failed. Saved audio is preserved."); return }
        guard output.frameLength > 0 else { return }
        do {
            switch MeetingAudioPlacement.placement(position: position, written: file.length, incoming: Int64(output.frameLength)) {
            case .drop: return
            case .invalid: fail("An audio source lost synchronization. Saved audio is preserved."); return
            case .append(let gap):
                var remaining = gap
                while remaining > 0 {
                    let count = AVAudioFrameCount(min(remaining, 16000))
                    let silence = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: count)!
                    silence.frameLength = count
                    silence.floatChannelData![0].initialize(repeating: 0, count: Int(count))
                    try file.write(from: silence)
                    remaining -= Int64(count)
                }
            }
            try file.write(from: output)
        } catch { fail("The meeting recording could not be written: \(error.localizedDescription)") }
    }
    private func fail(_ message: String) {
        guard firstFailure == nil else { return }
        firstFailure = message
        DispatchQueue.main.async { [weak self] in self?.onFailure?(message) }
    }
}
