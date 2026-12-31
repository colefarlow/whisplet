import SwiftUI
import Observation

@MainActor
protocol WhispletRuntimeService: AnyObject {
    var keyboardSessionActive: Bool { get }
    var modelsReady: Bool { get }
    var cleanupReady: Bool { get }
    var lastRawText: String { get }
    var recoveryRecordings: [RecoveryRecording] { get }
    func discardRecovery(_ recording: RecoveryRecording) throws
    func retryRecording(_ recording: RecoveryRecording, dictionary: [DictionaryReplacement.Entry], snippets: [String: String], style: String, cleanup: Bool) async throws -> String
    var statusDetail: String { get }
    func requestMicrophone() async -> Bool
    var compactReady: Bool { get }
    /// The speech pack a plain speech download installs or repairs.
    var chosenSpeech: PhoneModelPack { get }
    /// Downloads and verifies a pack without touching the one in use.
    func stagePack(_ pack: PhoneModelPack, progress: @escaping @MainActor (Double, String) -> Void) async throws
    func activatePack(_ pack: PhoneModelPack) async throws
    func removePack(_ pack: PhoneModelPack) async throws
    func startRecording(forKeyboard: Bool) async throws
    func stopRecording(dictionary: [DictionaryReplacement.Entry], snippets: [String: String], style: String, cleanup: Bool) async throws -> String
    func cancelRecording()
    /// Turns the microphone off and reports whether partial audio was kept for Retry.
    func interruptRecording() -> Bool
    /// Frees the loaded speech engine when nothing is using it.
    func enteredBackground()
}

extension WhispletRuntimeService {
    var keyboardSessionActive: Bool { false }
    func enteredBackground() {}
    var compactReady: Bool { false }
    var chosenSpeech: PhoneModelPack { .speech }
    func stagePack(_ pack: PhoneModelPack, progress: @escaping @MainActor (Double, String) -> Void) async throws {}
    func activatePack(_ pack: PhoneModelPack) async throws {}
    func removePack(_ pack: PhoneModelPack) async throws {}
}

struct DictationRecord: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var text: String
    var rawText: String?
    var processingSeconds: Double
    var wordCount: Int { text.split(whereSeparator: \.isWhitespace).count }
}
struct DictionaryTerm: Identifiable, Codable {
    var id = UUID()
    var term: String
    var soundsLike: String
}
struct TextSnippet: Identifiable, Codable {
    var id = UUID()
    var trigger: String
    var text: String
}
enum WritingStyle: String, CaseIterable, Codable, Identifiable {
    case formal = "Formal", casual = "Casual", veryCasual = "Very casual"
    var id: String { rawValue }
    var detail: String {
        switch self { case .formal: "Caps + punctuation"; case .casual: "Caps + less punctuation"; case .veryCasual: "Minimal punctuation · preserve names" }
    }
    var example: String {
        switch self {
        case .formal: "Hey, are you free for lunch tomorrow? Let’s do 12 if that works for you."
        case .casual: "Hey are you free for lunch tomorrow? Let’s do 12 if that works for you"
        case .veryCasual: "Hey are you free for lunch tomorrow? Let’s do 12 if that works for you"
        }
    }
}

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case idle, starting, recording, processing }
    private struct Saved: Codable {
        var history: [DictationRecord] = []
        var dictionary: [DictionaryTerm] = []
        var snippets: [TextSnippet] = []
        var style: WritingStyle = .formal
        var cleanup = true
        var haptics = true
        var onboardingComplete = false
    }
    private let runtime: any WhispletRuntimeService
    let meetings: MeetingController
    let meetingProcessor = PhoneMeetingProcessor()
    var meetingError: String?
    private var meetingStarting = false
    private let defaults: UserDefaults
    private var saved: Saved
    private var generation = UUID()
    var didStart: (() -> Void)?
    var didStop: (() -> Void)?
    var didFinish: ((String) -> Void)?
    var didCancel: (() -> Void)?
    var didFail: ((String) -> Void)?
    var didSave: (() -> Void)?
    var keyboardSessionActive = false
    func refreshSessionStatus() { keyboardSessionActive = runtime.keyboardSessionActive }
    /// The keyboard has asked for a dictation that has not started yet.
    var keyboardStartPending = false
    /// Shows the microphone status and swipe-back steps, however Whisplet was opened.
    var showsKeyboardHandoff = false
    var phase: Phase = .idle
    var errorMessage: String?
    var modelsReady = false
    var cleanupReady = false
    /// Compact is the installed speech model. `modelsReady` without it means Standard.
    var compactReady = false
    /// Model files are being switched or removed, so nothing may load them.
    private var changingModels = false
    var runtimeDetail = ""
    var downloading = false
    var downloadProgress = 0.0
    var downloadDetail = ""
    var recordingStarted: Date?
    var microphoneGranted = false
    var recoveries: [RecoveryRecording] = []
    var lastResult = ""
    var history: [DictationRecord] { saved.history }
    var dictionary: [DictionaryTerm] { saved.dictionary }
    var snippets: [TextSnippet] { saved.snippets }
    var style: WritingStyle { get { saved.style } set { saved.style = newValue; persist() } }
    var cleanup: Bool { get { saved.cleanup } set { saved.cleanup = newValue; persist() } }
    var haptics: Bool { get { saved.haptics } set { saved.haptics = newValue; persist() } }
    var onboardingComplete: Bool { get { saved.onboardingComplete } set { saved.onboardingComplete = newValue; persist() } }

    init(runtime: any WhispletRuntimeService, defaults: UserDefaults = .standard, meetings: MeetingController? = nil) {
        self.runtime = runtime
        self.meetings = meetings ?? MeetingController(recorder: PhoneMeetingRecorder(), speakerModelURL: PhoneSpeakerModel.modelURL,
                                                      speakerModelReady: PhoneSpeakerModel.ready, installModel: PhoneSpeakerModel.install, alerts: MeetingAlerts())
        self.defaults = defaults
        if let data = defaults.data(forKey: "whisplet.ios.library"), let decoded = try? JSONDecoder().decode(Saved.self, from: data) { saved = decoded } else { saved = Saved() }
        refreshRuntime()
    }
    private func persist() {
        UserDefaults(suiteName: SessionExchangeStore.appGroupIdentifier)?.set(saved.style.rawValue, forKey: "keyboard.style")
        didSave?()
        do { defaults.set(try JSONEncoder().encode(saved), forKey: "whisplet.ios.library") }
        catch { errorMessage = "Could not save your changes: \(error.localizedDescription)" }
    }
    func refreshRuntime() { refreshSessionStatus(); recoveries = runtime.recoveryRecordings; modelsReady = runtime.modelsReady; cleanupReady = runtime.cleanupReady; compactReady = runtime.compactReady; runtimeDetail = runtime.statusDetail }
    func requestMicrophone() async {
        microphoneGranted = await runtime.requestMicrophone()
        if !microphoneGranted { errorMessage = "Microphone access is off. Enable Microphone for Whisplet in Settings, then try again." }
    }
    /// Why dictation must wait, or nil. Meetings and dictation share one microphone and too little memory for two speech engines.
    var meetingHold: String? {
        if changingModels { return "Whisplet is switching models. Try again in a moment." }
        if meetingStarting || meetings.ownsCapture || meetings.current?.status == .starting { return "A meeting is being recorded. Stop it in Whisplet before dictating." }
        return meetings.busy ? "Whisplet is busy in Meetings. Dictate again when it finishes." : nil
    }
    var meetingBlocked: Bool { phase != .idle || keyboardStartPending || meetingHold != nil }

    /// Only the person's own tap starts a meeting. Without a title it is named by date.
    func startPhoneMeeting(title: String? = nil) async -> UUID? {
        guard makeWayForMeeting() else { return nil }
        meetingStarting = true
        defer { meetingStarting = false }
        microphoneGranted = await runtime.requestMicrophone()
        guard microphoneGranted else {
            meetingError = "Microphone access is off. Enable Microphone for Whisplet in Settings, then try again."
            return nil
        }
        await meetings.start(mode: .inPerson, deviceID: nil, title: title)
        guard meetings.ownsCapture else { meetingError = meetings.problem ?? "The meeting could not start. Try again."; return nil }
        return meetings.current?.id
    }

    func importPhoneMeeting(_ url: URL) async -> UUID? {
        guard makeWayForMeeting() else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let id = await meetings.importAudio(url, runtime: meetingProcessor)
        if id == nil { meetingError = meetings.problem }
        return id
    }

    /// Turns off a keyboard microphone left on between dictations. Never touches one that is recording.
    func makeWayForMeeting() -> Bool {
        guard !meetingBlocked else {
            meetingError = changingModels ? meetingHold : meetings.ownsCapture ? "A meeting is already being recorded." : meetings.busy ? "Whisplet is still busy in Meetings. Try again when it finishes." : "Finish the current dictation first."
            return false
        }
        meetingError = nil
        // Even when it looks off: a route change stops the engine but leaves its idle timer, which would later turn off the meeting's microphone.
        _ = runtime.interruptRecording()
        refreshSessionStatus()
        runtime.enteredBackground()
        return true
    }

    /// Never switches speech packs: Compact stays Compact.
    func download(cleanup: Bool = false) async { await installPack(cleanup ? .cleanup : runtime.chosenSpeech) }

    /// Installs, repairs or switches to a pack. The installed one stays in use until the new one is verified.
    func installPack(_ pack: PhoneModelPack) async {
        await changePack("Preparing download…") {
            try await runtime.stagePack(pack) { [weak self] value, detail in self?.downloadProgress = value; self?.downloadDetail = detail }
            try await whenIdle { try await runtime.activatePack(pack) }
            downloadProgress = 1; downloadDetail = "Installed and verified"
        }
    }

    func removePack(_ pack: PhoneModelPack) async {
        await changePack("Removing…") { try await whenIdle { try await runtime.removePack(pack) } }
    }

    private func changePack(_ detail: String, _ work: () async throws -> Void) async {
        guard !downloading else { return }
        guard !meetingBlocked else {
            errorMessage = phase != .idle || keyboardStartPending ? "Finish the current dictation first." : "Whisplet is busy in Meetings. Change models when it finishes."
            return
        }
        downloading = true; downloadProgress = 0; downloadDetail = detail
        defer { downloading = false; refreshRuntime() }
        do { try await work() }
        catch is CancellationError {}
        catch let error as URLError where error.code == .cancelled {}
        catch { errorMessage = error.localizedDescription }
    }

    /// Waits out any dictation or meeting begun during the download, then holds new ones off while files change.
    private func whenIdle(_ change: () async throws -> Void) async throws {
        while meetingBlocked {
            downloadDetail = "Finishing when Whisplet is idle…"
            try await Task.sleep(for: .milliseconds(500))
        }
        changingModels = true
        defer { changingModels = false }
        try await change()
    }

    func start(forKeyboard: Bool = false) async {
        guard phase == .idle else { return }
        if let meetingHold { errorMessage = meetingHold; didFail?(meetingHold); return }
        generation = UUID()
        let operation = generation
        lastResult = ""; errorMessage = nil
        phase = .starting
        do {
            try await runtime.startRecording(forKeyboard: forKeyboard)
            guard generation == operation else { return }
            recordingStarted = Date(); phase = .recording
            didStart?()
            if haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        } catch { guard generation == operation else { return }; phase = .idle; errorMessage = error.localizedDescription; didFail?(error.localizedDescription) }
        guard generation == operation else { return }
        refreshRuntime()
    }
    func stop() async {
        guard phase == .recording else { return }
        let operation = generation
        phase = .processing
        didStop?()
        let began = Date()
        defer { if generation == operation { phase = .idle; recordingStarted = nil; refreshRuntime() } }
        do {
            let text = try await runtime.stopRecording(dictionary: dictionary.map { DictionaryReplacement.Entry(term: $0.term, soundsLike: $0.soundsLike) }, snippets: Dictionary(snippets.map { ($0.trigger, $0.text) }, uniquingKeysWith: { _, latest in latest }), style: style.rawValue, cleanup: cleanup)
            guard generation == operation else { return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { errorMessage = "No speech was detected. Try again a little closer to the microphone."; didFail?(errorMessage!); return }
            lastResult = text
            saved.history.insert(DictationRecord(text: text, rawText: runtime.lastRawText.isEmpty ? nil : runtime.lastRawText, processingSeconds: Date().timeIntervalSince(began)), at: 0)
            persist()
            didFinish?(text)
            if haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        } catch { if generation == operation { errorMessage = error.localizedDescription; didFail?(error.localizedDescription) } }
    }
    func cancel() async { didCancel?(); generation = UUID(); runtime.cancelRecording(); refreshRuntime(); phase = .idle; recordingStarted = nil }
    /// Turns the microphone off. Speech already being processed still finishes.
    func endSession() async { if phase == .processing { interrupt() } else { await cancel() } }
    /// Recording cannot continue. Unlike cancel, keep what was said for Retry.
    func interrupt(atLimit: Bool = false) {
        let kept = runtime.interruptRecording()
        refreshSessionStatus()
        // Idle has nothing to lose, and closed audio can still finish transcribing.
        guard phase == .starting || phase == .recording else { return }
        generation = UUID(); phase = .idle; recordingStarted = nil
        refreshRuntime()
        let message = kept ? "\(atLimit ? "Dictation stopped at the ten-minute limit." : "Recording stopped early.") What you said is saved in Settings under Unfinished recordings." : "Recording was interrupted. Start again when ready."
        errorMessage = message
        didFail?(message)
    }
    func retry(_ recording: RecoveryRecording) async {
        guard phase == .idle else { return }
        if let meetingHold { errorMessage = meetingHold; return }
        generation = UUID()
        let operation = generation
        phase = .processing
        errorMessage = nil
        defer { if generation == operation { phase = .idle; refreshRuntime() } }
        do {
            let text = try await runtime.retryRecording(recording, dictionary: dictionary.map { .init(term: $0.term, soundsLike: $0.soundsLike) }, snippets: Dictionary(snippets.map { ($0.trigger, $0.text) }, uniquingKeysWith: { _, latest in latest }), style: style.rawValue, cleanup: cleanup)
            guard generation == operation else { return }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            saved.history.insert(DictationRecord(text: text, rawText: runtime.lastRawText, processingSeconds: 0), at: 0)
            persist()
            lastResult = text
        } catch { if generation == operation { errorMessage = error.localizedDescription } }
    }
    func discardRecovery(_ recording: RecoveryRecording) {
        do { try runtime.discardRecovery(recording); refreshRuntime() }
        catch { errorMessage = error.localizedDescription }
    }
    func saveTerm(_ term: DictionaryTerm) { if let i = saved.dictionary.firstIndex(where: { $0.id == term.id }) { saved.dictionary[i] = term } else { saved.dictionary.append(term) }; persist() }
    func deleteTerm(_ id: UUID) { saved.dictionary.removeAll { $0.id == id }; persist() }
    func saveSnippet(_ snippet: TextSnippet) { if let i = saved.snippets.firstIndex(where: { $0.id == snippet.id }) { saved.snippets[i] = snippet } else { saved.snippets.append(snippet) }; persist() }
    func deleteSnippet(_ id: UUID) { saved.snippets.removeAll { $0.id == id }; persist() }
    func deleteRecord(_ id: UUID) { saved.history.removeAll { $0.id == id }; persist() }
    func eraseLibrary() { saved.history = []; saved.dictionary = []; saved.snippets = []; lastResult = ""; persist() }
}
