import AVFoundation
import Foundation

/// Only the containing app owns this recorder. The keyboard never links it.
final class MicrophoneRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var writeError: Error?
    private var output: URL?
    private var startedAt: Date?
    private var tapInstalled = false
    private var idleTimer: Timer?
    /// The unused microphone just turned itself off.
    var idled: (() -> Void)?
    var sessionIsActive: Bool { engine.isRunning }


    func start() throws {
        guard output == nil else { throw IOSRuntimeError.message("A recording is already active.") }
        idleTimer?.invalidate()
        idleTimer = nil
        let reusingSession = engine.isRunning
        let session = AVAudioSession.sharedInstance()
        if !reusingSession {
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
            try session.setActive(true)
        }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            try? session.setActive(false)
            throw IOSRuntimeError.message("No microphone is available.")
        }
        try open(format)
        if !reusingSession {
            if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
            engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
                guard let self else { return }
                self.lock.lock()
                defer { self.lock.unlock() }
                do { try self.file?.write(from: buffer) } catch { self.writeError = error }
            }
            tapInstalled = true
        }
        do {
            if !reusingSession { engine.prepare(); try engine.start() }
            startedAt = Date()
        } catch {
            if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
            lock.lock(); file = nil; lock.unlock()
            if let url = output { RecoveryRecording.remove(url) }
            output = nil
            try? session.setActive(false)
            throw error
        }
    }

    /// Starts the file that receives the next utterance.
    func open(_ format: AVAudioFormat) throws {
        var directory = RecoveryRecording.directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Voice stays on this phone: keep recordings, including unfinished ones, out of device backups.
        var backup = URLResourceValues()
        backup.isExcludedFromBackup = true
        try directory.setResourceValues(backup)
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        let recording = try AVAudioFile(forWriting: url, settings: format.settings)
        lock.lock(); file = recording; writeError = nil; lock.unlock()
        output = url
        startedAt = Date()
    }

    func stop() throws -> URL {
        guard let url = output else { throw IOSRuntimeError.message("There is no active recording.") }
        // Close this utterance, retaining the explicitly active microphone session.
        // Between utterances the tap discards buffers; nothing is saved or transcribed.
        lock.lock(); file = nil; let error = writeError; lock.unlock()
        output = nil
        idleTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
            self?.cancel()
            self?.idled?()
        }
        if let error { throw error }
        guard Date().timeIntervalSince(startedAt ?? Date()) >= 0.3 else {
            RecoveryRecording.remove(url)
            throw IOSRuntimeError.message("That recording was too short. Hold the microphone a little longer.")
        }
        return url
    }

    func cancel() { release(keepingAudio: false) }

    /// Turns the microphone off. An interrupted utterance can stay on disk for Retry.
    @discardableResult
    func release(keepingAudio: Bool) -> Bool {
        idleTimer?.invalidate()
        idleTimer = nil
        guard tapInstalled || engine.isRunning || output != nil else { return false }
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        lock.lock(); file = nil; lock.unlock()
        let kept = keepingAudio && output != nil && Date().timeIntervalSince(startedAt ?? Date()) >= 0.3
        if let url = output, !kept { RecoveryRecording.remove(url) }
        output = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return kept
    }
}
