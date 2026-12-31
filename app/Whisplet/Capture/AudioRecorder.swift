import AVFoundation
import Foundation

/// Records from a chosen input device with AVAudioEngine and writes 16 kHz mono
/// into Whisplet's own audio folder. Nothing is captured until `start` is called
/// by a deliberate user action.
///
/// The audio tap runs on a real-time thread while `stop` and `cancel` run on the
/// main actor. All mutable capture state therefore lives behind a serial queue,
/// and a tap callback that arrives after finalisation is dropped rather than
/// writing into a file that is being closed.
final class AudioRecorder: AudioRecording {
    private let engine = AVAudioEngine()
    /// Guards everything in `Capture`. Never blocks the main thread for longer
    /// than a pointer swap.
    private let queue = DispatchQueue(label: "org.example.whisplet.recorder")

    private final class Capture {
        var file: AVAudioFile?
        var converter: AVAudioConverter?
        var name: String
        var url: URL
        var frames: AVAudioFramePosition = 0
        /// Set once finalisation starts; late tap callbacks check it and return.
        var isClosed = false
        /// The first write or conversion failure. Reported instead of ignored.
        var failure: String?

        init(name: String, url: URL) {
            self.name = name
            self.url = url
        }
    }

    private var capture: Capture?
    var onLevel: ((Float) -> Void)?
    /// Told when the capture dies on its own — device unplugged, engine
    /// stopped, the Mac slept. The app turns this into a recoverable state
    /// rather than a session that silently records nothing.
    var onFailure: ((String) -> Void)?

    static let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: 16_000,
                                            channels: 1,
                                            interleaved: false)!

    enum RecorderError: LocalizedError {
        case microphoneDenied
        case noInputDevice
        case storageUnavailable
        case couldNotOpenFile(String)
        case captureFailed(String)

        var errorDescription: String? {
            switch self {
            case .microphoneDenied: return "Whisplet does not have microphone access."
            case .noInputDevice: return "No microphone is available."
            case .storageUnavailable: return "Whisplet's audio folder is not usable."
            case .couldNotOpenFile(let detail): return "Could not start writing the recording: \(detail)"
            case .captureFailed(let detail): return "The recording failed: \(detail)"
            }
        }
    }

    init() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(configurationChanged),
            name: .AVAudioEngineConfigurationChange, object: engine)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// A device change mid-recording invalidates the capture. Report it rather
    /// than carry on writing silence.
    @objc private func configurationChanged() {
        queue.async { [weak self] in
            guard let self, let capture = self.capture, !capture.isClosed else { return }
            capture.failure = "The audio device changed while recording."
            let message = capture.failure
            DispatchQueue.main.async { self.onFailure?(message ?? "") }
        }
    }

    func start(deviceID: String?) async throws {
        guard AudioPermissions.microphoneStatus == .authorized else { throw RecorderError.microphoneDenied }
        // Validate the destination before opening anything.
        guard AppPaths.ensureDirectories(), AudioLibrary.isSafeDirectory(AppPaths.audio) else {
            throw RecorderError.storageUnavailable
        }

        if let deviceID { try AudioDevices.select(deviceID, on: engine) }

        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw RecorderError.noInputDevice }

        let name = AudioLibrary.newFileName(for: UUID())
        guard let url = AudioLibrary.url(forFileNamed: name) else { throw RecorderError.storageUnavailable }

        let pending = Capture(name: name, url: url)
        do {
            pending.file = try AVAudioFile(forWriting: url,
                                           settings: Self.targetFormat.settings,
                                           commonFormat: .pcmFormatFloat32,
                                           interleaved: false)
        } catch {
            throw RecorderError.couldNotOpenFile(error.localizedDescription)
        }
        pending.converter = AVAudioConverter(from: inputFormat, to: Self.targetFormat)
        guard pending.converter != nil else {
            _ = AudioLibrary.delete(fileNamed: name)
            throw RecorderError.noInputDevice
        }
        queue.sync { capture = pending }

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            // Never leave the tap installed and a part-written file behind when
            // the engine refuses to start.
            input.removeTap(onBus: 0)
            queue.sync {
                capture?.file = nil
                capture = nil
            }
            _ = AudioLibrary.delete(fileNamed: name)
            throw RecorderError.captureFailed(error.localizedDescription)
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        queue.sync {
            guard let capture, !capture.isClosed, capture.failure == nil,
                  let file = capture.file, let converter = capture.converter
            else { return }

            let ratio = Self.targetFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
            guard let output = AVAudioPCMBuffer(pcmFormat: Self.targetFormat, frameCapacity: capacity) else { return }

            var consumed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            if let error {
                capture.failure = "Audio conversion failed: \(error.localizedDescription)"
                report(capture.failure)
                return
            }
            guard output.frameLength > 0 else { return }

            do {
                try file.write(from: output)
            } catch {
                capture.failure = "Could not write the recording: \(error.localizedDescription)"
                report(capture.failure)
                return
            }
            capture.frames += AVAudioFramePosition(output.frameLength)

            if let samples = output.floatChannelData?[0] {
                var peak: Float = 0
                for index in 0..<Int(output.frameLength) { peak = max(peak, abs(samples[index])) }
                let smoothed = min(1, peak * 3)
                let callback = onLevel
                DispatchQueue.main.async { callback?(smoothed) }
            }
        }
    }

    private func report(_ message: String?) {
        guard let message else { return }
        let callback = onFailure
        DispatchQueue.main.async { callback?(message) }
    }

    func stop() async throws -> RecordedAudio {
        teardownEngine()
        // Finalise under the lock so a tap callback in flight cannot write into
        // a file that is being closed.
        let result: Result<RecordedAudio, Error> = queue.sync {
            guard let capture else { return .failure(RecorderError.captureFailed("nothing was recording")) }
            capture.isClosed = true
            capture.file = nil
            capture.converter = nil
            self.capture = nil
            if let failure = capture.failure {
                _ = AudioLibrary.delete(fileNamed: capture.name)
                return .failure(RecorderError.captureFailed(failure))
            }
            guard capture.frames > 0 else {
                _ = AudioLibrary.delete(fileNamed: capture.name)
                return .failure(RecorderError.captureFailed("no audio was captured"))
            }
            return .success(RecordedAudio(fileURL: capture.url,
                                          fileName: capture.name,
                                          duration: Double(capture.frames) / Self.targetFormat.sampleRate))
        }
        return try result.get()
    }

    /// Stops and removes the part-written file. A cancelled dictation leaves
    /// nothing behind.
    func cancel() async {
        teardownEngine()
        let name: String? = queue.sync {
            guard let capture else { return nil }
            capture.isClosed = true
            capture.file = nil
            capture.converter = nil
            self.capture = nil
            return capture.name
        }
        if let name { _ = AudioLibrary.delete(fileNamed: name) }
    }

    private func teardownEngine() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }
}
