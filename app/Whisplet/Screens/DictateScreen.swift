import AppKit
import UniformTypeIdentifiers
import SwiftUI

struct DictateScreen: View {
    @Environment(AppState.self) private var state
    @State private var width: CGFloat = 0
    @State private var playback = DictationPlayback()
    @State private var query = ""
    @State private var searching = false
    @State private var actionProblem: String?
    @FocusState private var searchFocused: Bool
    private var busy: Bool { state.meetings.busy || state.coordinator.phase.isBusy }
    /// Width is zero until the first layout pass, which assumes two columns.
    private var singleColumn: Bool { width > 0 && width < 740 }
    private var compactRail: Bool { width < 900 }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Welcome back").font(WFont.home(24, .semibold)).foregroundStyle(W.ink)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 24) {
                main
                if !singleColumn { rail.frame(width: compactRail ? 220 : 250) }
            }
        }
        .frame(maxWidth: 1160, alignment: .leading)
        .measureContainerWidth().onPreferenceChange(ContainerWidthKey.self) { width = $0 }
        .frame(maxWidth: .infinity)
        .onDisappear { playback.stop() }
        .onChange(of: busy) { _, busy in if busy { playback.stop() } }
        .alert("Could not complete that action", isPresented: Binding(get: { actionProblem != nil }, set: { if !$0 { actionProblem = nil } })) {
            Button("OK") { actionProblem = nil }
        } message: { Text(actionProblem ?? "") }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 24) {
            DictationWelcomeCard(title: heroHeadline, detail: heroDetail) { heroAction }
            if case .needsAttention(let recovery) = state.coordinator.phase { RecoveryCard(recovery: recovery) }
            DeliveryCard()
            HomeMeetingsCard()
            if singleColumn { statStrip }
            history.padding(.top, 22)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    enum SetupStep { case microphone, accessibility, models }
    private var setup: SetupStep? {
        if !state.hasMicrophoneAccess { return .microphone }
        if !state.hasAccessibilityAccess { return .accessibility }
        if !state.canDictate { return .models }
        return nil
    }
    private var heroHeadline: String {
        if state.isManagingModels { return "Setting up your models" }
        if state.meetings.busy { return "Your meeting is in progress" }
        if state.coordinator.isRecording { return "Listening…" }
        switch setup {
        case .microphone: return "Set up your microphone"
        case .accessibility: return "Write into any app"
        case .models: return "Set up local dictation"
        case nil:
            if state.preferences.shortcuts.isEmpty { return "Ready when you are" }
            return state.preferences.activationMode == .holdToTalk
                ? "Hold \(state.preferences.shortcutSummary) and speak"
                : "Press \(state.preferences.shortcutSummary) to dictate"
        }
    }
    private var heroDetail: String {
        if state.isManagingModels { return "Dictation and meetings are paused until this finishes." }
        if state.meetings.busy { return "Dictation resumes when the meeting finishes. Your past transcripts are still available below." }
        switch setup {
        case .microphone: return "Allow microphone access to transcribe your speech on this Mac."
        case .accessibility: return "Allow Accessibility so Whisplet can insert your words into the editor you’re using."
        case .models: return state.isMissing(.recogniser) ? "Download a speech model once. Dictation then works offline."
            : state.runtimeProblem ?? "Check your models to finish setting up."
        case nil: return state.preferences.cleanUpByDefault && !state.isMissing(.cleanup)
            ? "When you finish speaking, your words are cleaned up on this Mac."
            : state.preferences.cleanUpByDefault ? "Your words are transcribed on this Mac. Add a cleanup model in Models to tidy them."
            : "Your words are transcribed on this Mac. Cleanup is off in Settings."
        }
    }
    @ViewBuilder private var heroAction: some View {
        if state.isManagingModels {
            Button("View progress") { state.show(.models) }.buttonStyle(HeroButtonStyle())
        } else if state.meetings.busy {
            Button("Open meeting") { state.show(.meetings) }.buttonStyle(HeroButtonStyle())
        } else {
            switch setup {
            case .microphone:
                Button("Allow microphone") { Task { await state.requestMicrophoneAccess() } }.buttonStyle(HeroButtonStyle())
            case .accessibility:
                Button("Open Accessibility settings") { state.requestAccessibilityAccess() }.buttonStyle(HeroButtonStyle())
            case .models:
                Button("Choose models") { state.show(.models) }.buttonStyle(HeroButtonStyle())
            case nil:
                HStack(spacing: 12) {
                    Button(state.coordinator.isRecording ? "Stop and transcribe" : "Dictate") {
                        Task { state.coordinator.isRecording ? await state.finishDictation() : await state.startDictation() }
                    }.buttonStyle(HeroButtonStyle())
                    if state.coordinator.isRecording {
                        Button("Cancel") { Task { await state.cancelDictation() } }.buttonStyle(.plain).font(WFont.home(14)).foregroundStyle(.white)
                    }
                }
            }
        }
    }
    private var filteredHistory: [DictationRecord] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return state.store.history }
        return state.store.history.filter { $0.bestText.localizedStandardContains(term) || $0.rawText.localizedStandardContains(term) }
    }
    private var days: [Date] {
        Set(filteredHistory.map { Calendar.current.startOfDay(for: $0.startedAt) }).sorted(by: >)
    }
    @ViewBuilder private var history: some View {
        if state.store.history.isEmpty {
            EmptyState(headline: "Your dictations will appear here", detail: "Start dictating in any app. Your transcript is saved here so you can revisit or copy it.")
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if searching {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(W.slate)
                        TextField("Search transcripts", text: $query).textFieldStyle(.plain).font(WFont.home(14)).focused($searchFocused)
                        Button { query = ""; searching = false } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).help("Close search").accessibilityLabel("Close search")
                    }.padding(12).background(RoundedRectangle(cornerRadius: 10).fill(W.mist))
                }
                if filteredHistory.isEmpty {
                    Text("No transcripts match your search.").font(WFont.home(14)).foregroundStyle(W.slate).padding(.vertical, 16)
                }
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(days, id: \.self) { day in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text((day.formatted(.dateTime.month(.wide).day().year()) + (day == days.first ? " · Dictations" : "")).uppercased())
                                    .font(WFont.home(12, .semibold)).tracking(1).foregroundStyle(W.slate)
                                    .accessibilityAddTraits(.isHeader)
                                Spacer()
                                if day == days.first && !searching {
                                    Button { searching = true; searchFocused = true } label: {
                                        Image(systemName: "magnifyingglass").frame(width: 24, height: 24).contentShape(Rectangle())
                                    }
                                        .buttonStyle(.plain).foregroundStyle(W.slate).help("Search transcripts")
                                        .accessibilityLabel("Search transcripts")
                                }
                            }.frame(minHeight: 24)
                            VStack(spacing: 0) {
                                let records = filteredHistory.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }
                                ForEach(records) { record in
                                    DictationHistoryRow(record: record,
                                        audioAvailable: record.audioFile.flatMap { AudioLibrary.playableURL(forFileNamed: $0) } != nil,
                                        isPlaying: playback.recordID == record.id, busy: busy,
                                        play: { play(record) },
                                        undoEdit: { undoEdit(record) }, retry: { retry(record) },
                                        delete: { if playback.recordID == record.id { playback.stop() }; state.store.deleteRecord(record.id) },
                                        extract: { extract(record) })
                                    if record.id != records.last?.id { Divider().overlay(W.line) }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(W.line, lineWidth: 1).allowsHitTesting(false))
                        }
                    }
                }
            }
        }
    }

    private func play(_ record: DictationRecord) {
        guard !busy, let file = record.audioFile, let url = AudioLibrary.playableURL(forFileNamed: file) else { return }
        do { try playback.toggle(recordID: record.id, audioURL: url) }
        catch { actionProblem = error.localizedDescription }
    }

    private func undoEdit(_ record: DictationRecord) {
        guard !busy, var current = state.store.history.first(where: { $0.id == record.id }) else { return }
        current.cleanedText = nil
        state.store.update(current)
    }

    private func retry(_ record: DictationRecord) {
        guard !busy, let file = record.audioFile, let url = AudioLibrary.playableURL(forFileNamed: file) else { return }
        guard !state.isManagingModels else { actionProblem = "Wait for the model setup to finish, then try again."; return }
        playback.stop()
        Task { await state.coordinator.retryTranscription(for: record, audioURL: url) }
    }

    private func extract(_ record: DictationRecord) {
        guard let file = record.audioFile, let source = AudioLibrary.playableURL(forFileNamed: file) else {
            actionProblem = "This recording is no longer available to extract."
            return
        }
        let panel = NSSavePanel()
        panel.title = "Extract audio"
        panel.nameFieldStringValue = "Whisplet-\(record.startedAt.formatted(.iso8601.year().month().day()))-\(record.id.uuidString.prefix(6)).\(source.pathExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: source.pathExtension) ?? .audio]
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            Task {
                do {
                    try await Task.detached {
                        // The save panel obtains overwrite consent. Atomic write
                        // exports a copy and never moves or removes the original.
                        try Data(contentsOf: source, options: .mappedIfSafe).write(to: destination, options: .atomic)
                    }.value
                } catch { actionProblem = "Audio export failed: \(error.localizedDescription)" }
            }
        }
    }

    /// Nil shows a dash, never an invented zero.
    private var stats: [(value: String?, label: String)] {
        let history = state.store.history
        let meetings = MeetingInsightsCard.measured(state.meetings.store.meetings).count
        return [(history.isEmpty ? nil : Insights.abbreviate(history.reduce(0) { $0 + $1.wordCount }), "total words"),
                (meetings == 0 ? nil : "\(meetings)", meetings == 1 ? "meeting recorded" : "meetings recorded"),
                (Insights.dayStreak(history).map { "\($0)" }, "day streak")]
    }
    private var pace: String? { Insights.wordsPerMinute(state.store.history).map { "\($0)" } }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(stats, id: \.label) { stat in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    figure(stat.value)
                    Text(stat.label).font(WFont.home(15)).foregroundStyle(W.slate).lineLimit(1).minimumScaleFactor(0.85)
                }
                .frame(height: 43, alignment: .top).accessibilityElement(children: .combine)
            }
            Divider().overlay(W.line).padding(.top, 4).padding(.bottom, 18)
            VStack(alignment: .leading, spacing: 2) {
                Text("Dictation pace").font(WFont.home(16, .semibold)).foregroundStyle(W.ink)
                figure(pace)
                Text("words per minute").font(WFont.home(13)).foregroundStyle(W.slate)
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) {
                Image("HomeVoice").resizable().scaledToFit()
                    .frame(width: compactRail ? 56 : 80, height: compactRail ? 56 : 80).accessibilityHidden(true)
            }
        }
        .padding(compactRail ? 20 : 24).frame(maxWidth: .infinity, minHeight: 286, alignment: .topLeading)
        .modifier(StatSurface())
    }

    /// The same figures in one row when there is no room for the rail.
    private var statStrip: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(stats + [(value: pace, label: "words per minute")], id: \.label) { stat in
                VStack(alignment: .leading, spacing: 2) {
                    figure(stat.value)
                    Text(stat.label).font(WFont.home(13)).foregroundStyle(W.slate).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            }
        }
        .padding(20).modifier(StatSurface())
    }

    private func figure(_ value: String?) -> some View {
        Text(value ?? "—").font(WFont.editorial(26)).foregroundStyle(W.ink).lineLimit(1)
    }
}

private struct StatSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(W.mist))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(W.line, lineWidth: 1).allowsHitTesting(false))
            .help("Counted from the dictations and meetings saved on this Mac")
    }
}

/// Shown when a dictation could not be delivered. The text is always here, and
/// every button is something the user chose.
private struct RecoveryCard: View {
    @Environment(AppState.self) private var state
    let recovery: Recovery

    var body: some View {
        MistCard(radius: 20, padding: 24) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: recovery.isTranscriptionReady ? "doc.text" : "exclamationmark.circle")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(recovery.isTranscriptionReady ? W.slate : W.accent)
                    Text(recovery.headline).wUI(15.5, .semibold).foregroundStyle(W.ink)
                }
                Text(recovery.detail)
                    .wUI(14).foregroundStyle(W.slate)
                    .fixedSize(horizontal: false, vertical: true)
                if !recovery.text.isEmpty {
                    Text(recovery.text)
                        .wUI(14)
                        .foregroundStyle(W.ink)
                        .textSelection(.enabled)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(W.card))
                }
                HStack(spacing: 10) {
                    ForEach(recovery.actions, id: \.self) { action in
                        Button(action.title) { perform(action) }
                            .buttonStyle(action == recovery.actions.first
                                         ? AnyButtonStyle(PrimaryButtonStyle())
                                         : AnyButtonStyle(SecondaryButtonStyle()))
                    }
                }
            }
        }
    }

    private func perform(_ action: Recovery.Action) {
        Task { await state.perform(action, on: recovery) }
    }
}

/// Text Whisplet is holding because it has nowhere safe to put it. The user
/// picks the destination; Whisplet never guesses.
private struct DeliveryCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let instruction = state.delivery.instruction, let pending = state.delivery.state.pending {
            MistCard(radius: 20, padding: 24) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: state.delivery.state.isWaiting ? "arrow.right.circle" : "tray.full")
                            .font(.system(size: 15, weight: .light))
                            .foregroundStyle(W.accent)
                        Text(state.delivery.state.isWaiting ? "Waiting for your editor" : "Text waiting to be sent")
                            .wUI(15.5, .semibold).foregroundStyle(W.ink)
                    }
                    Text(instruction).wUI(14).foregroundStyle(W.slate)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pending.text)
                        .wUI(14).foregroundStyle(W.ink)
                        .textSelection(.enabled)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(W.card))
                    HStack(spacing: 10) {
                        if state.delivery.state.isWaiting {
                            Button("Stop waiting") { state.delivery.cancel() }
                                .buttonStyle(SecondaryButtonStyle())
                        } else {
                            Button("Send to my editor") { state.delivery.armForNextEditor() }
                                .buttonStyle(PrimaryButtonStyle())
                        }
                        Button("Copy") {
                            let pasteboard = SystemPasteboard()
                            pasteboard.writePlainText(pending.text)
                            state.delivery.cancel()
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        Button("Discard") { state.delivery.cancel() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }
}

/// Lets one row pick between two button styles without generic gymnastics.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
