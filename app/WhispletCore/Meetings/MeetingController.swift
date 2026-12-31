import Foundation
import Observation

@MainActor
@Observable
final class MeetingController {
    let store: MeetingStore
    private(set) var current: MeetingRecord?
    private(set) var busy = false
    private(set) var progress = ""
    private(set) var problem: String?
    private(set) var speakerModelReady: Bool
    private let speakerModelURL: URL
    private let installModel: (@escaping @Sendable (String) async -> Void) async throws -> Void
    private var shuttingDown = false
    private var processingID: UUID?
    var selectedID: UUID?
    private let recorder: MeetingCapturing
    private let alerts: MeetingAlerting?
    private let convertAudio: (URL, URL) async throws -> Double
    private var task: Task<Void, Never>?
    private var importing: Task<Double, Error>?
    private var timer: Timer?

    var isRecording: Bool { current?.status == .recording }
    var isPaused: Bool { current?.status == .paused }
    var ownsCapture: Bool { isRecording || isPaused }
    var selected: MeetingRecord? { selectedID.flatMap { meeting($0) } }
    private func meeting(_ id: UUID) -> MeetingRecord? {
        current?.id == id ? current : store.meetings.first { $0.id == id }
    }
    /// Whether work is running on this meeting now. Its status only says how complete the shown version is.
    func isProcessing(_ id: UUID) -> Bool { processingID == id }
    init(store: MeetingStore = MeetingStore(), recorder: MeetingCapturing, speakerModelURL: URL,
         speakerModelReady: Bool, installModel: @escaping (@escaping @Sendable (String) async -> Void) async throws -> Void,
         convertAudio: @escaping (URL, URL) async throws -> Double = MeetingAudioImport.convert,
         alerts: MeetingAlerting? = nil) {
        self.store = store
        self.recorder = recorder
        self.alerts = alerts
        self.convertAudio = convertAudio
        self.speakerModelURL = speakerModelURL
        self.speakerModelReady = speakerModelReady
        self.installModel = installModel
        recorder.onFailure = { [weak self] message in
            Task { @MainActor in
                guard let self, self.ownsCapture else { return }
                self.alerts?.recordingStopped()
                await self.stopCapture(process: nil, failure: message)
            }
        }
        selectedID = store.meetings.first?.id
    }

    private func updateProgress(_ message: String) { progress = message }

    func installSpeakerModel() {
        guard !busy, !shuttingDown else { return }
        busy = true
        problem = nil
        task = Task {
            do {
                try await installModel { [self] message in
                    await self.updateProgress(message)
                }
                speakerModelReady = true
            } catch {
                // Stopping between good files proves nothing. Any other failure left a file missing or damaged.
                if !(error is CancellationError) { speakerModelReady = false }
                problem = error.localizedDescription
            }
            progress = ""
            busy = false
        }
    }

    /// Recordings and transcripts are never touched. `isInstalled` is read after `remove`, so a partial removal is not called ready.
    func removeSpeakerModel(_ remove: () throws -> Void, isInstalled: @autoclosure () -> Bool) {
        guard !busy, !shuttingDown else { return }
        problem = nil
        do { try remove() } catch { problem = "Speaker separation was not fully removed. \(error.localizedDescription)" }
        speakerModelReady = isInstalled()
    }

    /// `title` names the meeting, as when it is started from a calendar event.
    func start(mode: MeetingMode, deviceID: String?, title: String? = nil) async {
        guard !busy, !shuttingDown else { return }
        do { try persistCurrent() } catch { problem = store.problem; return }
        busy = true
        problem = nil
        var meeting = MeetingRecord(mode: mode)
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        meeting.title = named.isEmpty ? "Meeting · \(meeting.createdAt.formatted(date: .abbreviated, time: .shortened))" : named
        meeting.status = .starting
        current = meeting
        selectedID = meeting.id
        progress = "Starting capture…"
        do {
            try store.save(meeting) // Crash recovery exists before capture opens.
            try await recorder.start(mode: mode, directory: store.directory(for: meeting.id), deviceID: deviceID)
            guard !shuttingDown else {
                _ = await recorder.stop()
                current?.status = .interrupted
                saveCurrent()
                busy = false
                return
            }
            // Capture can end while it is still opening, before there is a recording for onFailure to stop.
            if let failure = recorder.failure {
                alerts?.recordingStopped()
                throw RuntimeError.failed(failure)
            }
            current?.status = .recording
            alerts?.askPermission()
            saveCurrent()
            progress = "Recording locally. Transcript and speaker labels are processed after Stop."
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkpoint() }
            }
        } catch {
            _ = await recorder.stop()
            current?.status = .failed
            current?.issue = error.localizedDescription
            problem = error.localizedDescription
            saveCurrent()
            busy = false
        }
    }
    func togglePause() {
        if isRecording { recorder.pause(); current?.status = .paused }
        else if isPaused { recorder.resume(); current?.status = .recording }
        else { return }
        saveCurrent()
    }
    private func checkpoint() {
        guard ownsCapture else { return }
        current?.duration = recorder.duration
        saveCurrent()
    }
    /// `reported` is why the recorder ended by itself. A save problem is separate: it never holds back the transcript.
    func stopCapture(process runtime: MeetingProcessing?, failure reported: String? = nil) async {
        guard ownsCapture else { return }
        timer?.invalidate(); timer = nil
        current?.duration = recorder.duration
        current?.status = .processing // Prevent a second stop during the await.
        processingID = current?.id
        let stopped = await recorder.stop()
        let failure = reported ?? stopped
        if let failure { problem = failure }
        current?.status = .interrupted
        current?.issue = failure
        saveCurrent()
        processingID = nil
        busy = false
        if failure == nil, let runtime, let id = current?.id { processMeeting(id, runtime: runtime) }
    }
    /// Copies an audio or video file into a new meeting, then transcribes it
    /// like a recording. Returns once the audio is saved; processing continues.
    /// A file that cannot be read creates no meeting.
    func importAudio(_ source: URL, runtime: MeetingProcessing) async -> UUID? {
        guard !busy, !shuttingDown else { return nil }
        do { try persistCurrent() } catch { problem = store.problem; return nil }
        busy = true
        problem = nil
        progress = "Reading \(source.lastPathComponent)…"
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("Whisplet-import-\(UUID().uuidString).caf")
        let conversion = Task { try await convertAudio(source, staged) }
        importing = conversion
        var meeting = MeetingRecord(mode: .file)
        meeting.title = source.deletingPathExtension().lastPathComponent
        meeting.status = .interrupted
        do {
            meeting.duration = try await conversion.value
            try store.save(meeting)
            try FileManager.default.moveItem(at: staged, to: store.directory(for: meeting.id).appendingPathComponent(MeetingMode.file.trackFiles[0]))
        } catch {
            importing = nil
            try? FileManager.default.removeItem(at: staged)
            if store.meetings.contains(where: { $0.id == meeting.id }) {
                meeting.status = .failed
                meeting.issue = "The audio could not be saved. Import the file again."
                try? store.save(meeting)
            } else { store.abandon(meeting.id) }
            if !(error is CancellationError) {
                problem = "\(source.lastPathComponent) could not be read as audio. \(error.localizedDescription)"
            }
            progress = ""
            busy = false
            return nil
        }
        importing = nil
        current = meeting
        busy = false
        processMeeting(meeting.id, runtime: runtime)
        return meeting.id
    }

    static func separationMessage(needsDownload: Bool) -> String {
        "Whisplet will listen to this recording again on this device. \(needsDownload ? "The first use downloads 22 MB. " : "")This can take a few minutes. It replaces the transcript, summary and speaker names. Your notes stay as they are. One person may get two labels, so check the speakers afterward. You can restore the previous version."
    }

    func hasPrevious(_ id: UUID) -> Bool { meeting(id)?.previous != nil }
    func restorePrevious(_ id: UUID) {
        guard !busy, !shuttingDown else { return }
        problem = nil
        edit(id) { $0.restorePrevious() }
    }

    /// `moreSpeakers` listens again with the slower pass that tells more voices apart.
    /// `install` is given only when the models for it are not on this device yet.
    func processMeeting(_ id: UUID, runtime: MeetingProcessing, summaryOnly: Bool = false, moreSpeakers: Bool = false,
                        install: ((@escaping @Sendable (String) async -> Void) async throws -> Void)? = nil) {
        guard !busy, !shuttingDown, let record = meeting(id) else { return }
        do { try persistCurrent() } catch { problem = store.problem; return }
        busy = true
        processingID = id
        problem = nil
        current = record
        selectedID = id
        // A saved transcript keeps its own status until its content changes, so quitting midway leaves it as it was.
        if record.passages.isEmpty {
            current?.status = .processing
            current?.issue = nil
        }
        saveCurrent()
        task = Task {
            defer {
                progress = ""
                saveCurrent()
                processingID = nil
                busy = false
            }
            do {
                var passages = record.passages
                var heard: MeetingVersion?
                if !summaryOnly {
                    let report: @Sendable (String) async -> Void = { [self] message in await self.updateProgress(message) }
                    if let install {
                        try await install(report)
                        try Task.checkCancellation()
                    }
                    let directory = store.directory(for: id)
                    let result = try await runtime.transcribeMeeting(files: record.mode.trackFiles.map { directory.appendingPathComponent($0) },
                                                                     speakerModel: speakerModelURL, moreSpeakers: moreSpeakers, progress: report)
                    try Task.checkCancellation()
                    passages = result.passages
                    // Re-running diarization can change slots, so old names never carry to new identities.
                    heard = MeetingVersion(passages: passages, modelLoadSeconds: result.loadSeconds,
                                           processingSeconds: result.operationSeconds, status: .processing)
                }
                guard !passages.isEmpty else {
                    throw RuntimeError.failed("No speech was recognized. The recording is preserved for retry.")
                }
                if moreSpeakers, let heard {
                    var other = record
                    other.version = heard
                    if other.voiceOrder == record.voiceOrder, passages.map(\.text) == record.passages.map(\.text) {
                        if record.status == .ready { current?.issue = nil }
                        problem = "No other voices were found. Nothing changed."
                        return
                    }
                }
                // A shown transcript, however bare, and the versions behind it stay until the whole new run succeeds.
                // Only a recording's first transcript is saved early, so quitting midway keeps it.
                let earlier = record.claims
                let keepsEarlier = !record.passages.isEmpty
                if !keepsEarlier, let heard {
                    current?.version = heard
                    try persistCurrent()
                }
                // An imported file is for its transcript; its summary is made on request, then kept up to date.
                let wantsSummary = summaryOnly || record.mode != .file || !earlier.isEmpty || record.summaryGap != nil
                // Summaries are optional: without them a transcription still finishes. Asking for one still reports why it cannot run.
                var gap: MeetingSummaryGap?
                if wantsSummary, !summaryOnly {
                    gap = await runtime.summaryGap()
                    try Task.checkCancellation()
                }
                let blocks = wantsSummary && gap == nil ? MeetingSummary.blocks(passages) : []
                var claims: [MeetingClaim] = []
                for (index, block) in blocks.enumerated() {
                    progress = "Writing cited summary · part \(index + 1)/\(blocks.count)…"
                    let found = try await runtime.summarizeMeeting(block)
                    try Task.checkCancellation()
                    for claim in found where !claims.contains(where: { $0.id == claim.id }) { claims.append(claim) }
                    if !keepsEarlier {
                        current?.claims = claims
                        current?.status = .processing // Quitting now must show unfinished work.
                        try persistCurrent()
                    }
                }
                if gap == nil, claims.isEmpty, !earlier.isEmpty { throw RuntimeError.failed("The new summary came back empty.") }
                // Read now, not when the run began, so names typed meanwhile stay with the version they were typed on.
                // Only a first transcript or a first summary completes the shown version. Any other run adds one.
                if keepsEarlier, let shown = current?.version, heard != nil || !earlier.isEmpty { current?.replaceVersion(with: heard ?? shown) }
                current?.claims = MeetingSummary.tidied(claims)
                current?.status = .ready
                current?.issue = nil
                current?.summaryGap = gap
            } catch {
                let stopped = Task.isCancelled || error is CancellationError
                let reason = stopped ? "Processing was stopped. The recording is saved." : error.localizedDescription
                let kept = !record.passages.isEmpty // Nothing replaces a shown transcript before the run succeeds.
                let notice = kept ? "The earlier version was kept. \(reason)" : reason
                if !kept {
                    current?.status = .failed
                    current?.issue = notice
                } else if !shuttingDown, record.status == .ready || record.issue == nil {
                    current?.issue = notice // An unfinished version keeps saying what is unfinished.
                }
                problem = stopped ? nil : notice
            }
        }
    }

    /// The one way to name a speaker. `passages` are the ones on screen: a run can give this voice's id to someone else.
    func rename(_ id: UUID, speaker: String, name: String, passages: [MeetingPassage]) {
        guard !isProcessing(id), meeting(id)?.passages == passages else {
            problem = "That name was not saved. Name the speaker again when processing finishes."
            return
        }
        edit(id) { $0.speakerNames[speaker] = name }
    }
    func edit(_ id: UUID, _ change: (inout MeetingRecord) -> Void) {
        if current?.id == id {
            change(&current!)
            saveCurrent()
        } else if var record = store.meetings.first(where: { $0.id == id }) {
            change(&record)
            save(record)
        }
    }
    /// Not while this meeting is starting, recording, paused or being processed. Work on another one doesn't matter.
    func canDelete(_ id: UUID) -> Bool {
        !isProcessing(id) && !(current?.id == id && (ownsCapture || current?.status == .starting))
    }
    /// Only the confirmed Delete meeting button calls this. True when the meeting is gone.
    func delete(_ id: UUID) -> Bool {
        guard canDelete(id) else { return false }
        problem = nil
        do { try store.delete(id) } catch {
            problem = "The meeting was not deleted. \(error.localizedDescription)"
            return false
        }
        if current?.id == id { current = nil } // Otherwise the next save would write it back.
        if selectedID == id { selectedID = nil }
        return true
    }
    private func persistCurrent() throws {
        if let current { try store.save(current) }
    }

    func saveCurrent() {
        if let current { save(current) }
    }
    /// The store reports a failed save until one works, so `problem` keeps no copy that could outlive it.
    private func save(_ record: MeetingRecord) {
        try? store.save(record)
    }
    /// Saves every meeting with unsaved changes, not only the current one.
    func retrySave() {
        problem = nil
        for record in store.meetings where store.unsaved.contains(record.id) && record.id != current?.id { save(record) }
        saveCurrent()
    }

    func cancelProcessing() {
        guard busy, !ownsCapture, current?.status != .starting else { return }
        progress = "Stopping local processing. Your recording is safe…"
        task?.cancel()
        importing?.cancel()
    }

    func shutdown() async {
        shuttingDown = true
        task?.cancel()
        importing?.cancel()
        if ownsCapture { await stopCapture(process: nil) }
        retrySave()
    }
}
