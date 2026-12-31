import AppKit
import Observation
import SwiftUI

struct ModelWork: Equatable {
    var title: String
    var detail = ""
    /// Nil when there is nothing honest to measure.
    var fraction: Double?
    var canCancel = false
}

/// Holds the app together: navigation, the durable stores, and the pieces that
/// do the actual dictation.
@MainActor
@Observable
final class AppState {
    private var navigation = AppNavigation()
    var screen: Screen { get { navigation.screen } set { navigation.screen = newValue } }
    var settingsOpen: Bool { get { navigation.settingsOpen } set { navigation.settingsOpen = newValue } }
    var settingsSection: SettingsSection { get { navigation.settingsSection } set { navigation.settingsSection = newValue } }
    /// Text handed to the Transforms screen by whoever sent the user there —
    /// a history row, or the scratchpad. The source is always carried; the
    /// screen never has to go looking for it.
    var transformText: String?
    /// The Meetings screen shows the selected meeting's full page instead of the library.
    var meetingPageOpen = false
    /// Home's Start asks Meetings for a blank New meeting form. Meetings clears this as it appears.
    var meetingSetupRequested = false

    let meetings = MeetingController(recorder: MeetingRecorder(), speakerModelURL: MeetingSpeakerModel.modelURL,
                                     speakerModelReady: MeetingSpeakerModel.isInstalled, installModel: MeetingSpeakerModel.install,
                                     alerts: MeetingAlerts())
    let pronunciation: PronunciationEnrollment
    let preferences: Preferences
    let store: Store
    let coordinator: SessionCoordinator
    /// Holds text that has nowhere to go yet, and delivers it when the user
    /// picks an editor.
    let delivery: DeliveryCoordinator
    private(set) var runtime: LocalRuntime
    private(set) var installedModels: [RuntimeModel] = []

    /// Whisplet can actually dictate: the recogniser is usable, both
    /// permissions are granted, and the runtime configured without complaint.
    /// Not "at least one model file is present" — that was never enough.
    var canDictate: Bool {
        !isManagingModels && !meetings.busy && !pronunciation.busy && hasMicrophoneAccess && hasAccessibilityAccess && runtimeProblem == nil
            && installedModels.contains { $0.role == .recogniser && $0.state.isInstalled }
    }
    /// Why the runtime could not be set up, when it could not be. Shown on the
    /// Models screen rather than swallowed.
    private(set) var runtimeProblem: String?
    /// The model change in progress. Dictation and meetings wait for it, so no
    /// model file is replaced underneath a recording.
    private(set) var modelWork: ModelWork?
    var modelProblem: String?
    private(set) var installedPacks: Set<ModelPack> = []
    private var modelTask: Task<Void, Never>?
    /// Notes, transforms and model loads under way. A count, because they can overlap.
    private var modelUses = 0
    var isManagingModels: Bool { modelWork != nil }
    var canManageModels: Bool {
        !isManagingModels && modelUses == 0 && !coordinator.phase.isBusy && !meetings.busy && !pronunciation.busy
    }
    private(set) var microphones: [AudioDevices.Device] = []

    /// What macOS last told us. A stored, observed value: reading the operating
    /// system inside a computed property meant nothing ever redrew when a
    /// permission changed, so the setup buttons stayed on screen after the user
    /// had already said Allow.
    ///
    /// This is for the interface only. The recorder, the insertion service and
    /// the shortcut monitor each ask macOS directly at the moment they act, so a
    /// stale snapshot here can never let Whisplet record or type without
    /// permission.
    let permissions: PermissionState

    var hasMicrophoneAccess: Bool { permissions.canRecord }
    var hasAccessibilityAccess: Bool { permissions.canType }

    private let recorder = AudioRecorder()
    private let pronunciationRecorder = AudioRecorder()
    private let shortcuts = ShortcutMonitor()
    private let targets: AccessibilityTargets
    private var hud: HUDController?
    /// Supplied by whichever scene appears first; only SwiftUI can hand out an
    /// `openWindow` action. `showMainWindow()` does not depend on it.
    var revealMainWindow: (() -> Void)?

    /// Opens the main window from a surface that has none of its own — the HUD's
    /// recovery button, or the menu bar. Falls back to AppKit so this still
    /// works if no scene has handed over an `openWindow` action yet.
    func showMainWindow() {
        NSApp.activate()
        if let revealMainWindow {
            revealMainWindow()
            return
        }
        NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
    }
    private var levelTimerStart: Date?
    private var retentionTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var workspaceObserver: NSObjectProtocol?
    /// When the input last rose above the silence threshold. Used only in
    /// hands-free, where there is no key release to end the dictation.
    private var lastSound: Date?

    /// Below this peak level counts as silence. Deliberately low so a quiet
    /// speaker is not cut off mid-sentence.
    private static let silenceThreshold: Float = 0.045

    init(preferences: Preferences? = nil,
         store: Store? = nil,
         runtime: LocalRuntime = LocalRuntimeAdapter()) {
        let preferences = preferences ?? Preferences()
        let store = store ?? Store()
        self.preferences = preferences
        self.store = store
        self.pronunciation = PronunciationEnrollment(store: store, recorder: pronunciationRecorder, readSamples: { try VocabularyAudio.read($0) })
        self.runtime = runtime

        let targets = AccessibilityTargets()
        self.targets = targets
        let insertion = InsertionService(targets: targets,
                                         pasteboard: SystemPasteboard(),
                                         keystrokes: SystemKeystrokes())
        let recorder = self.recorder
        self.coordinator = SessionCoordinator(recorder: recorder,
                                              insertion: insertion,
                                              runtime: runtime,
                                              settings: { .init() })
        self.delivery = DeliveryCoordinator(insertion: insertion)

        self.permissions = PermissionState(reader: SystemPermissionReader())
        AppPaths.ensureDirectories()
        coordinator.settings = { [weak self] in self?.currentSessionSettings() ?? .init() }
        coordinator.onFinished = { [weak self] record in self?.persist(record) }
        coordinator.onUpdated = { [weak self] record in self?.store.update(record) }
        coordinator.targetsRelease = { [weak targets] token in targets?.release(token) }
        // Registered here, once, for as long as the app exists. Not from a view.
        coordinator.onPhaseChange = { [weak self] phase in self?.hudShouldReact(to: phase) }
        delivery.onDelivered = { [weak self] id, text in
            guard let self, var record = self.store.history.first(where: { $0.id == id }) else { return }
            record.insertedText = text
            record.outcome = .pastePosted
            self.store.update(record)
        }
        pronunciationRecorder.onFailure = { [weak self] message in
            Task { @MainActor in
                await self?.pronunciation.cancel()
                self?.pronunciation.message = message
            }
        }
        recorder.onLevel = { [weak self] level in self?.publish(level: level) }
        recorder.onFailure = { [weak self] _ in
            Task { @MainActor in await self?.recordingFailed() }
        }
        let hud = HUDController(coordinator: coordinator)
        self.hud = hud
        // The problem card lives on Home, so go there before showing the window.
        hud.onShowRecovery = { [weak self] in
            self?.show(.dictate)
            self?.showMainWindow()
        }
        hud.onCopyText = { text in SystemPasteboard().writePlainText(text) }
        hud.onDismiss = { [weak self] in self?.hudDismissal.cancel() }
        hud.onHoverChanged = { [weak self] hovered in self?.hudDismissal.setHovered(hovered) }

        preferences.applyAppearance()
        refreshDevices()
        Task {
            await configureRuntime(reason: .launch)
            // Nothing saved and no speech model means a new install. Anyone with
            // history keeps landing on Home.
            if !hasSpeechModel, store.history.isEmpty, meetings.store.meetings.isEmpty, screen == .dictate { screen = .models }
        }
        store.recoverRecordings(retention: preferences.audioRetention)
        runRetentionSweep()
        scheduleRetentionSweep()
        observeActivation()
    }

    /// Coming back to Whisplet is the moment to notice that Accessibility has
    /// been granted. Reads the permission; never prompts.
    private func observeActivation() {
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Coming back to Whisplet is when a grant made in System
                    // Settings becomes visible. Re-read first, then act on it.
                    self.permissions.refresh()
                    if self.hasAccessibilityAccess && !self.isShortcutActive { self.startShortcuts() }
                    self.refreshDevices()
                }
            }
        // The user switching to another app is how they choose a destination
        // for text Whisplet is holding.
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self,
                          let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          app.bundleIdentifier != Bundle.main.bundleIdentifier
                    else { return }
                    self.targets.enableAccessibility(for: app.processIdentifier)
                    guard self.delivery.state.isWaiting else { return }
                    Task { @MainActor in
                        // Let the app settle before asking what is focused.
                        try? await Task.sleep(for: .milliseconds(350))
                        let target = await self.targets.lookUp(in: app)
                        // If the user has moved on, that switch is the choice.
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
                        else { return }
                        await self.delivery.editorBecameFrontmost(target)
                    }
                }
            }
    }

    // MARK: - Navigation

    func show(_ screen: Screen) { navigation.show(screen) }
    func openSettings(at section: SettingsSection? = nil) { navigation.openSettings(at: section) }
    func closeSettings() { navigation.closeSettings() }

    // MARK: - Wiring

    /// Read once, at the moment a session starts. The style category is decided
    /// by the coordinator from the target it already has, so this never probes
    /// Accessibility a second time and never mints a token nobody releases.
    private func currentSessionSettings() -> SessionCoordinator.SessionSettings {
        .init(
            // Cleanup is an optional download. Without it there is nothing to try.
            cleanUpByDefault: preferences.cleanUpByDefault && !isMissing(.cleanup),
            postProcessor: TextPostProcessor(dictionary: store.dictionary,
                                             snippets: store.snippets,
                                             applyDictionary: preferences.applyDictionary,
                                             expandSnippets: preferences.expandSnippets),
            keepAudio: preferences.audioRetention != .none,
            microphoneID: preferences.microphoneID,
            matchAppStyle: preferences.matchAppStyle,
            controlsForCategory: { [weak self] category in
                self?.store.style(for: category).controls ?? StyleControls()
            })
    }

    private func persist(_ record: DictationRecord) {
        store.add(record)
        store.recordDictionaryHits(record.dictionaryHitsApplied)
        store.recordSnippetUses(record.snippetUsesApplied)
        // "Don't keep audio" means exactly that: drop it as soon as the text is out.
        if preferences.audioRetention == .none, let file = record.audioFile {
            _ = AudioLibrary.delete(fileNamed: file)
        }
    }

    private func publish(level: Float) {
        guard let start = levelTimerStart else { return }
        let now = Date()
        coordinator.updateLevel(level, elapsed: now.timeIntervalSince(start))

        // Applies to any session the key is not being held for: the hands-free
        // mode, and a double-tap session started from hold-to-talk.
        guard coordinator.isRecording, isHandsFreeSession else { return }
        if level > Self.silenceThreshold {
            lastSound = now
            return
        }
        // Only start counting silence once the user has actually said
        // something, so a slow start does not end the dictation immediately.
        guard let lastSound,
              now.timeIntervalSince(lastSound) >= preferences.handsFreeSilenceSeconds
        else { return }
        self.lastSound = nil
        Task { await finishDictation() }
    }

    // MARK: - Dictation

    func startMeeting(mode: MeetingMode, title: String? = nil) async {
        guard !isManagingModels, !coordinator.phase.isBusy, !meetings.busy, !pronunciation.busy else { return }
        await meetings.start(mode: mode, deviceID: preferences.microphoneID, title: title)
    }

    func importMeetingAudio(_ url: URL) async -> UUID? {
        guard !isManagingModels, !coordinator.phase.isBusy, !meetings.busy, !pronunciation.busy,
              let runtime = runtime as? LocalRuntimeAdapter else { return nil }
        return await meetings.importAudio(url, runtime: runtime)
    }

    /// Starts a session from a button or the menu bar. Captures the target now,
    /// because the text will not exist until later.
    /// `externalTarget` is the editor to dictate into. Starts driven by the
    /// global shortcut pass the target they captured while the user's own app
    /// was still frontmost. Starts from Whisplet's own window or menu bar pass
    /// nil, because by then the frontmost app is Whisplet and pasting there
    /// would be useless — that text is held for deliberate delivery instead.
    func startDictation(externalTarget: InsertionTarget? = nil, search: TargetSearch? = nil, byPress: Bool = false) async {
        guard !isManagingModels, !meetings.busy, !pronunciation.busy else {
            if let externalTarget { targets.release(externalTarget.token) }
            shortcuts.sessionEndedExternally(); return
        }
        // The live answer, not the cached one: the snapshot drives the
        // interface and must never be what authorises recording.
        guard AudioPermissions.microphoneStatus == .authorized else {
            permissions.refresh()
            if let externalTarget { targets.release(externalTarget.token) }
            shortcuts.sessionEndedExternally()
            return
        }
        levelTimerStart = Date()
        lastSound = nil
        await coordinator.begin(target: externalTarget, search: search, byPress: byPress)
        // The microphone did not open, so the next press must start, not stop.
        if case .needsAttention = coordinator.phase { shortcuts.sessionEndedExternally() }
    }

    /// Started by the global shortcut, which fires while the user's editor is
    /// still frontmost, so the target is real. An app that will not name its
    /// editor is searched while recording, so the first words are never lost.
    func startDictationFromShortcut() async {
        guard !coordinator.phase.isBusy else {
            // Recording already, from a double tap's first press or a button:
            // carry on. Otherwise nothing started, so the press is forgotten.
            if !coordinator.isRecording { shortcuts.sessionEndedExternally() }
            return
        }
        let captured = targets.captureNow()
        await startDictation(externalTarget: captured.target, search: captured.search, byPress: true)
    }

    func finishDictation() async {
        levelTimerStart = nil
        lastSound = nil
        let session = coordinator.generation
        await coordinator.finish()
        // Cancelled meanwhile: that already reset the shortcut, and the key may
        // be down again for a newer dictation.
        guard coordinator.generation == session else { return }
        shortcuts.sessionEndedExternally()
    }

    func cancelDictation() async {
        levelTimerStart = nil
        lastSound = nil
        // First, because the key may be down again before the cancel returns.
        shortcuts.sessionEndedExternally()
        await coordinator.cancel()
    }

    /// The capture died mid-recording. Transcribe what it caught; the recorder
    /// hands over the reason, and the result says it ended early.
    private func recordingFailed() async {
        guard coordinator.isRecording else { return }
        await finishDictation()
    }

    /// Results dismiss a few seconds after processing or leaving a hovered
    /// result. Recording/model loading never time out; recovery stays in-app.
    private let hudDismissal = HUDDismissal()

    func hudShouldReact(to phase: SessionPhase) {
        switch phase {
        case .idle:
            hud?.hide()
        case .listening, .transcribing, .cleaning:
            if preferences.showHUD { hud?.show() }
        case .needsAttention, .delivered:
            if preferences.showHUD { hud?.show() }
        }
        hudDismissal.update(for: phase) { [weak self] in
            self?.coordinator.returnToIdle()
            self?.hud?.hide()
        }
    }

    private(set) var isRecordingShortcut = false

    func beginShortcutRecording() -> Bool {
        guard !coordinator.phase.isBusy else { return false }
        isRecordingShortcut = true
        shortcuts.stop()
        return true
    }

    func endShortcutRecording() {
        guard isRecordingShortcut else { return }
        isRecordingShortcut = false
        startShortcuts()
    }

    func startShortcuts() {
        guard !isRecordingShortcut else { return }
        if let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            targets.enableAccessibility(for: app.processIdentifier)
        }
        shortcuts.bindings = preferences.shortcuts
        shortcuts.mode = preferences.activationMode
        shortcuts.onAction = { [weak self] action in
            guard let self else { return }
            Task { @MainActor in
                switch action {
                case .start: await self.startDictationFromShortcut()
                case .finish: await self.finishDictation()
                case .cancel:
                    // Escape cancels whatever is running, however it started —
                    // a button and the menu bar included.
                    if self.coordinator.phase.isBusy { await self.cancelDictation() }
                    else if self.delivery.state.isWaiting { self.delivery.cancel() }
                case .ignoredShortTap: await self.coordinator.endShortTap()
                case .none: break
                }
            }
        }
        _ = shortcuts.start()
    }

    var isShortcutActive: Bool { shortcuts.isListening }

    /// True when nothing is holding a key down for this session, so only
    /// silence or an explicit stop can end it.
    private var isHandsFreeSession: Bool {
        preferences.activationMode == .handsFree || shortcuts.isHandsFreeSessionRunning
    }

    // MARK: - Permissions, always user-initiated

    /// Shows the system microphone prompt, or the Mac's microphone privacy page
    /// once it has been refused, then publishes the answer. Waiting for the
    /// request to finish before re-reading is what makes the setup button
    /// disappear the moment the user clicks Allow.
    func requestMicrophoneAccess() async {
        switch permissions.refresh().microphoneRequest {
        case .prompt: _ = await AudioPermissions.requestMicrophone()
        case .openSystemSettings: AudioPermissions.openMicrophoneSettings()
        case .alreadyAllowed: break
        }
        permissions.refresh()
        refreshDevices()
    }

    /// Prompts for Accessibility. Only ever called from a button.
    func requestAccessibilityAccess() {
        _ = AudioPermissions.hasAccessibility(prompt: true)
        permissions.refresh()
        AudioPermissions.openAccessibilitySettings()
    }

    func refreshDevices() {
        microphones = AudioDevices.inputs()
    }

    // MARK: - Models

    /// Reads what is installed. Deliberately does NOT configure the runtime:
    /// `configure` bumps the runtime's generation, which would cancel a
    /// dictation in flight just because somebody opened the Models screen.
    func refreshModels() async {
        let models = await runtime.models()
        let packs = await Task.detached { Set(ModelPack.allCases.filter { ModelDownloads.installed($0) }) }.value
        installedModels = models
        installedPacks = packs
    }

    var hasSpeechModel: Bool { installedModels.contains { $0.role == .recogniser && $0.state.isInstalled } }

    /// Known to be absent, as opposed to not read yet.
    func isMissing(_ role: RuntimeModel.Role) -> Bool {
        installedModels.contains { $0.role == role && !$0.state.isInstalled }
    }

    /// Downloads only what the user chose. A role that already has a model is
    /// skipped unless `replacing` says the user confirmed it.
    func installModels(_ packs: [ModelPack], speakers: Bool = false, replacing: Bool = false) {
        manageModels("Checking what is installed", canCancel: true) { [self] in
            await refreshModels()
            let wanted = replacing ? packs : packs.filter { isMissing($0.role) }
            let total = Double(max(1, wanted.reduce(0) { $0 + $1.bytes }))
            var finished: Int64 = 0
            var failure: Error?
            for pack in wanted {
                let before = Double(finished)
                do {
                    try await ModelDownloads.install(pack) { [self] fraction, detail in
                        await self.showProgress((before + fraction * Double(pack.bytes)) / total, "Downloading \(pack.title)", detail)
                    }
                    finished += pack.bytes
                } catch { failure = error; break }
            }
            let stopped = Task.isCancelled
            // Whatever did finish is made usable even if a later one failed.
            if finished > 0 { await activateModels() }
            if let failure, !stopped { throw failure }
            if speakers, !stopped { try await installSpeakers() }
        }
    }

    func removeModel(_ pack: ModelPack) {
        manageModels("Removing \(pack.title)") { [self] in
            let result = await Task.detached { Result { try ModelDownloads.remove(pack) } }.value
            await activateModels()
            try result.get()
        }
    }

    /// Copies in a model the user already has. The original is only read.
    func importModel(_ url: URL, for role: RuntimeModel.Role) {
        manageModels("Copying your model") { [self] in
            _ = try ModelInventory.validate(url, for: role).get()
            let result = await Task.detached(priority: .userInitiated) { Result { try ModelInventory.install(url, for: role) } }.value
            await activateModels()
            try result.get()
        }
    }

    func cancelModelWork() {
        guard modelWork?.canCancel == true else { return }
        modelTask?.cancel()
    }

    private func manageModels(_ title: String, canCancel: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
        guard canManageModels else { return }
        modelProblem = nil
        modelWork = ModelWork(title: title, canCancel: canCancel)
        modelTask = Task {
            do { try await work() }
            catch { if !Task.isCancelled { modelProblem = error.localizedDescription } }
            modelWork = nil
            modelTask = nil
        }
    }

    private func showProgress(_ fraction: Double, _ title: String, _ detail: String) {
        guard modelWork?.canCancel == true else { return }
        modelWork = ModelWork(title: title, detail: detail, fraction: min(1, max(0, fraction)), canCancel: true)
    }

    /// Runs apart from the download, so stopping one never skips this step.
    private func activateModels() async {
        modelWork = ModelWork(title: "Getting your models ready")
        await Task {
            // Reconfiguring cancels local inference, so let a meeting finish first.
            while meetings.busy { try? await Task.sleep(for: .milliseconds(500)) }
            await configureRuntime(reason: .modelsChanged)
        }.value
    }

    private func installSpeakers() async throws {
        modelWork = ModelWork(title: "Setting up speaker separation")
        meetings.installSpeakerModel()
        while meetings.busy {
            modelWork?.detail = meetings.progress
            try await Task.sleep(for: .milliseconds(300))
        }
        if !meetings.speakerModelReady {
            throw RuntimeError.failed(meetings.problem ?? "Speaker separation could not be set up. Try again.")
        }
    }

    /// Points the runtime at the models folder. Only after a deliberate change:
    /// at launch, and after an import. Never on a screen appearing.
    func configureRuntime(reason: ConfigureReason) async {
        guard let adapter = runtime as? LocalRuntimeAdapter else { return }
        if reason == .modelsChanged { await adapter.reset() }
        switch await adapter.configure() {
        case .success: runtimeProblem = nil
        case .failure(let error): runtimeProblem = error.errorDescription
        }
        await refreshModels()
    }

    enum ConfigureReason { case launch, modelsChanged }

    /// Re-reads permission, device and model state, and re-arms the global
    /// shortcut if Accessibility has since been granted. Reads only: it never
    /// prompts and never configures the runtime.
    func refreshAfterSettingsChange() async {
        permissions.refresh()
        refreshDevices()
        await refreshModels()
        if hasAccessibilityAccess && !isShortcutActive {
            startShortcuts()
        }
    }

    /// Loads a model now. Reports the measured time; never claims a number it
    /// did not measure.
    func warm(_ role: RuntimeModel.Role) async -> String? {
        guard !isManagingModels else { return "Wait for the model setup to finish." }
        guard !meetings.busy else { return "Finish the meeting before changing loaded models." }
        guard let adapter = runtime as? LocalRuntimeAdapter else { return nil }
        modelUses += 1
        defer { modelUses -= 1 }
        switch await adapter.warm(role) {
        case .success(let seconds):
            await refreshModels()
            return "Loaded in \(formattedSeconds(seconds))."
        case .failure(let error):
            return error.errorDescription
        }
    }

    /// Text work the user asked for. No model is changed until it finishes.
    func transform(_ text: String, kind: TransformKind) async throws -> TextResult {
        guard !isManagingModels else { throw RuntimeError.failed("Wait for the model setup to finish, then try again.") }
        modelUses += 1
        defer { modelUses -= 1 }
        return try await runtime.transform(text, kind: kind)
    }

    var hasInferenceHelper: Bool {
        (runtime as? LocalRuntimeAdapter)?.hasInferenceHelper ?? false
    }

    // MARK: - Recovery actions

    func perform(_ action: Recovery.Action, on recovery: Recovery) async {
        // Settings can be opened at any time, a meeting included.
        guard action == .openSettings || (!meetings.busy && !pronunciation.busy) else { return }
        if isManagingModels, action == .retryCleanup || action == .retryTranscribe { return }
        switch action {
        case .retryCleanup:
            guard let id = recovery.recordID,
                  let record = store.history.first(where: { $0.id == id }) else { return }
            await coordinator.retryCleanup(for: record)
        case .retryTranscribe:
            guard let id = recovery.recordID,
                  let record = store.history.first(where: { $0.id == id }),
                  let name = record.audioFile,
                  let url = AudioLibrary.playableURL(forFileNamed: name) else { return }
            await coordinator.retryTranscription(for: record, audioURL: url)
        case .retryInsert:
            // Never paste into Whisplet. Hand it to the delivery workflow and
            // let the user choose the editor deliberately.
            delivery.hold(recovery.text, recordID: recovery.recordID)
            delivery.armForNextEditor()
            coordinator.dismissAttention()
        case .useRaw:
            guard let id = recovery.recordID,
                  let record = store.history.first(where: { $0.id == id }) else { return }
            coordinator.useRaw(for: record)
        case .copy:
            let pasteboard = SystemPasteboard()
            pasteboard.writePlainText(recovery.text)
            coordinator.dismissAttention()
        case .openSettings:
            openSettings(at: recovery.settingsSection)
        case .dismiss:
            coordinator.dismissAttention()
        }
    }

    func replaceRuntime(_ runtime: LocalRuntime) {
        self.runtime = runtime
        coordinator.replaceRuntime(runtime)
        Task { await refreshModels() }
    }

    // MARK: - Retention

    /// Runs at launch and hourly. Only ever removes audio.
    func runRetentionSweep() {
        let outcome = RetentionSweeper().sweep(records: store.history, retention: preferences.audioRetention)
        store.applyRetention(outcome)
    }

    private func scheduleRetentionSweep() {
        retentionTimer?.invalidate()
        retentionTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runRetentionSweep() }
        }
    }

    /// Runs only on real termination, never on the main window closing.
    /// Bounded: a wedged child process must not leave Whisplet hanging in the
    /// Dock, and the user's text is flushed before anything slow is attempted.
    func shutdown() async -> ShutdownSequence.Result {
        modelTask?.cancel()
        retentionTimer?.invalidate()
        hudDismissal.cancel()
        shortcuts.stop()
        // What is already here goes to disk first. Then the dictation under way,
        // within the same limit, so a stuck microphone cannot block quitting.
        _ = await ShutdownSequence(flush: { [store] in store.flush() },
                                   stopRuntime: { [coordinator] in await coordinator.saveForQuit() }).run()
        if let observer = activationObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        return await ShutdownSequence(
            flush: { [store, meetings] in store.flush(); meetings.saveCurrent() },
            stopRuntime: { [runtime, meetings, pronunciation] in
                // Together, so a slow recording stop cannot use up the helpers' time.
                async let helpers: Void = runtime.shutdown()
                await pronunciation.cancel()
                await meetings.shutdown()
                await helpers
            }
        ).run()
    }
}
