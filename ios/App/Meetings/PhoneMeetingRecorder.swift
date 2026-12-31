import AVFoundation

/// Records an in-person meeting straight to disk as the 16 kHz mono CAF that Meetings transcribes.
/// CAF stays readable if Whisplet is stopped mid-recording. Audio already saved is never deleted here.
/// Used on the main thread: the controller calls from it, and system callbacks hop to it.
final class PhoneMeetingRecorder: NSObject, MeetingCapturing, AVAudioRecorderDelegate, @unchecked Sendable {
    var onFailure: ((String) -> Void)?
    /// True from when a meeting starts recording until its file closes, paused or not.
    private(set) static var holdsMicrophone = false
    private var recorder: AVAudioRecorder? { didSet { Self.holdsMicrophone = recorder != nil } }
    private var paused = false
    private(set) var failure: String?
    private var measured = 0.0
    private var timer: Timer?
    private var lastTime = 0.0
    private var stalled = false
    private var lostWhilePaused = false
    private static let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
    ]

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(audioServicesReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    var duration: Double {
        if let recorder { measured = max(measured, recorder.currentTime) }
        return measured
    }

    func start(mode: MeetingMode, directory: URL, deviceID: String?) async throws {
        guard mode == .inPerson else { throw RuntimeError.failed("On iPhone, meetings are recorded with the microphone.") }
        try await open(directory.appendingPathComponent(mode.trackFiles[0]))
    }

    @MainActor private func open(_ url: URL) throws {
        guard recorder == nil else { throw RuntimeError.failed("A meeting is already being recorded.") }
        failure = nil; measured = 0; lastTime = 0; paused = false; stalled = false; lostWhilePaused = false
        guard AVAudioApplication.shared.recordPermission == .granted else {
            throw RuntimeError.failed("Allow microphone access for Whisplet in Settings before starting a meeting.")
        }
        try AppPaths.keepOffBackups(url.deletingLastPathComponent())
        // An hour takes about 230 MB.
        guard Self.freeBytes(at: url) > 500_000_000 else {
            throw RuntimeError.failed("There is not enough free storage to record a meeting. Free up some space and try again.")
        }
        let session = AVAudioSession.sharedInstance()
        // Before the microphone opens, so a keyboard about to dictate gives way instead of interrupting the meeting.
        if let signal = MeetingActivity.file { try? MeetingActivity.beat(signal) }
        do {
            // No Bluetooth: an earbud microphone hears its wearer, not the room.
            try session.setCategory(.record, mode: .default)
            // A ringing call does not end the meeting. Answering it does.
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            try session.setActive(true)
            let next = try AVAudioRecorder(url: url, settings: Self.settings)
            next.delegate = self
            guard session.isInputAvailable, next.record() else { throw RuntimeError.failed("The microphone could not start. Close other apps that use it and try again.") }
            recorder = next
        } catch {
            releaseSession()
            if let signal = MeetingActivity.file { MeetingActivity.clear(signal) }
            throw error
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
    }

    func pause() {
        guard let recorder, !paused else { return }
        // A recorder that already stopped cannot be paused, and resuming it would start the file over.
        guard recorder.isRecording else { return fail(Self.stoppedMessage) }
        paused = true
        recorder.pause()
    }

    func resume() {
        guard let recorder, paused else { return }
        paused = false; stalled = false
        let message = "Recording could not continue. The audio before the pause is saved. Start a new meeting to keep recording."
        guard !lostWhilePaused else { return fail(message) }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            guard try Self.keepingAudio(at: recorder.url, record: { recorder.record() }, stop: { recorder.stop() }) else { return fail(message) }
        } catch { fail(message) }
    }

    /// Calling record() on a recorder that iOS stopped without saying so starts its file over.
    /// So copy the audio first (free on APFS) and put it back if the file shrank. False means recording did not continue.
    static func keepingAudio(at url: URL, record: () -> Bool, stop: () -> Void) throws -> Bool {
        let files = FileManager.default, spare = url.appendingPathExtension("spare")
        func size(_ file: URL) -> Int { (try? files.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0 }
        try files.copyItem(at: url, to: spare)
        let recording = record()
        guard size(url) >= size(spare) else {
            stop()
            // If this fails the spare stays beside the recording.
            _ = try files.replaceItemAt(url, withItemAt: spare)
            return false
        }
        try? files.removeItem(at: spare)
        return recording
    }

    func stop() async -> String? {
        await MainActor.run {
            close()
            return failure
        }
    }

    private func close() {
        timer?.invalidate(); timer = nil
        guard let finished = recorder else { return }
        recorder = nil
        finished.stop()
        if let file = try? AVAudioFile(forReading: finished.url), file.length > 0 {
            measured = Double(file.length) / file.fileFormat.sampleRate
        } else if failure == nil { failure = "No meeting audio could be read back. Try recording again." }
        releaseSession()
    }

    private func releaseSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setPrefersNoInterruptionsFromSystemAlerts(false)
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Closes the file first, so the audio is safe before anyone hears about the failure.
    private func fail(_ message: String) {
        guard recorder != nil, failure == nil else { return }
        failure = message
        close()
        onFailure?(message)
    }

    private static let stoppedMessage = "The microphone stopped responding. The audio so far is saved."

    /// Catches what iOS does not announce: a full disk, or a microphone that went quiet or was unplugged.
    /// Never calls record() again: on a stopped recorder that would erase the meeting so far.
    private func check() {
        guard let recorder, !paused else { return }
        guard Self.freeBytes(at: recorder.url) > 50_000_000 else {
            return fail("iPhone storage is almost full, so recording stopped. The audio so far is saved.")
        }
        guard recorder.isRecording else { return fail(Self.stoppedMessage) }
        let time = recorder.currentTime
        // One still reading can be a check that landed right after Resume. Two in a row is a dead microphone.
        if time == lastTime, stalled { return fail(Self.stoppedMessage) }
        stalled = time == lastTime
        lastTime = time
    }

    /// The larger of two readings, because either can be too low. Unknown counts as enough, so a failed reading never ends a meeting.
    private static func freeBytes(at url: URL) -> Int64 {
        let values = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return [values?.volumeAvailableCapacity.map { Int64($0) }, values?.volumeAvailableCapacityForImportantUsage].compactMap { $0 }.max() ?? .max
    }

    @objc private func interrupted(_ notification: Notification) {
        guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              type == AVAudioSession.InterruptionType.began.rawValue else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // A paused meeting is not using the microphone, so another app may. Resume then ends it with its audio kept.
            guard !self.paused else { self.lostWhilePaused = true; return }
            self.fail("A call or another app took the microphone, so recording stopped. The audio so far is saved.")
        }
    }

    @objc private func audioServicesReset() {
        DispatchQueue.main.async { [weak self] in self?.fail("iPhone audio restarted, so recording stopped. The audio so far is saved.") }
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) { ended(recorder) }
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) { ended(recorder) }

    /// `close` lets go of the recorder first, so only an ending nobody asked for reaches `fail`.
    private func ended(_ finished: AVAudioRecorder) {
        DispatchQueue.main.async { [weak self] in
            guard let self, finished === self.recorder else { return }
            self.fail("The meeting recording could not be written. The audio so far is saved.")
        }
    }
}
