import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MeetingsScreen: View {
    @Environment(AppState.self) private var state
    @State private var mode: MeetingMode = .inPerson
    @State private var headphones = false
    @State private var tab: MeetingDocumentTab = .summary
    @State private var composing = false
    @State private var query = ""
    @State private var actionProblem: String?
    @State private var dropping = false
    @State private var calendar = UpcomingMeetingsReader()
    /// The calendar event a pending "New meeting" form is for. Only its title is
    /// ever saved, and only once recording starts.
    @State private var calendarEvent: CalendarMeeting?
    @State private var libraryTab: MeetingLibraryTab = .past
    @State private var folder: String?
    @State private var playback = MeetingPlayback()
    @State private var namingFolder = false
    @State private var folderTarget: UUID?
    @State private var folderName = ""
    @State private var separating: UUID?
    @State private var reprocessing: UUID?
    @State private var deleting: MeetingRecord?
    private var meetings: MeetingController { state.meetings }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let problem = meetings.problem ?? meetings.store.problem ?? actionProblem {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(W.slate)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(problem).wUI(13.5).foregroundStyle(W.ink).textSelection(.enabled)
                        if meetings.store.saveProblem != nil {
                            Button("Retry saving") { meetings.retrySave() }.buttonStyle(SecondaryButtonStyle())
                        } else if problem == meetings.store.loadProblem {
                            Button("Dismiss") { meetings.store.dismissLoadProblem() }.buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 10).fill(W.mist))
            }
            if state.meetingPageOpen, let record = meetings.selected {
                confirming(page(record))
            } else {
                library
            }
        }
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 12).fill(dropping ? W.mist : .clear).padding(-12))
        .dropDestination(for: URL.self) { urls, _ in
            guard canImport, let url = urls.first, url.isFileURL,
                  UTType(filenameExtension: url.pathExtension)?.conforms(to: .audiovisualContent) == true else { return false }
            importAudio(url)
            return true
        } isTargeted: { dropping = $0 && canImport }
        .onAppear {
            if state.meetingPageOpen { tab = defaultTab }
            // Cleared even when it can't be honoured, so the form never opens later by surprise.
            if state.meetingSetupRequested, !state.meetingPageOpen, available { openBlankForm() }
            state.meetingSetupRequested = false
        }
        .onChange(of: state.meetingPageOpen) { _, open in
            if open { closeForm(); tab = defaultTab } else { playback.stop() }
        }
        .onChange(of: mode) { if mode == .file { calendarEvent = nil } }
        .onChange(of: meetings.selectedID) { playback.stop() }
        .onChange(of: meetings.selected?.passages) { playback.stop() }
        .onChange(of: playbackBlocked) { _, blocked in if blocked { playback.stop() } }
        .onDisappear { playback.stop() }
        .alert("New folder", isPresented: $namingFolder, presenting: folderTarget) { id in
            TextField("Folder name", text: $folderName)
            Button("Add to folder") {
                if let name = MeetingLibrary.folderName(folderName, in: meetings.store.meetings) { file(id, in: name) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete this meeting?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { record in
            Button("Cancel", role: .cancel) {}
            Button("Delete meeting", role: .destructive) { if meetings.delete(record.id) { state.meetingPageOpen = false } }
        } message: { Text("“\($0.title)” moves to the Trash with its recording, transcripts, summary and your notes.") }
    }

    /// Both replace something saved, so neither starts from the menu alone.
    private func confirming(_ page: some View) -> some View {
        page
        .alert("Separate more speakers?", isPresented: Binding(get: { separating != nil }, set: { if !$0 { separating = nil } }), presenting: separating) { id in
            Button("Separate speakers") {
                guard canImport, let runtime = state.runtime as? LocalRuntimeAdapter else { return }
                meetings.processMeeting(id, runtime: runtime, moreSpeakers: true,
                    install: MeetingSpeakerModel.moreSpeakersReady ? nil : MeetingSpeakerModel.installMoreSpeakers)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(MeetingController.separationMessage(needsDownload: !MeetingSpeakerModel.moreSpeakersReady)) }
        .alert("Reprocess this recording?", isPresented: Binding(get: { reprocessing != nil }, set: { if !$0 { reprocessing = nil } }), presenting: reprocessing) { id in
            Button("Reprocess") {
                guard canImport, let runtime = state.runtime as? LocalRuntimeAdapter else { return }
                meetings.processMeeting(id, runtime: runtime)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("This replaces the transcript, summary and speaker names. Personal notes stay as they are, and you can restore the previous version.") }
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Meetings")
            MeetingLibraryBar(tab: $libraryTab, query: $query, canSearch: !meetings.store.meetings.isEmpty, canStart: available,
                start: openBlankForm,
                importAudio: {
                    if canImport, let url = chooseAudioFile() { importAudio(url) }
                    else if !canImport { mode = .file; composing = true }
                })
            if meetings.busy && !meetings.ownsCapture {
                MeetingCaptureBar(record: meetings.current, processing: isProcessing(meetings.current), progress: meetings.progress,
                    togglePause: {}, stop: {}, cancel: { meetings.cancelProcessing() })
            }
            if state.isManagingModels && !meetings.busy {
                Text("You can start or import a meeting when the model setup finishes.").wUI(13).foregroundStyle(W.slate)
            }
            if composing && available {
                if let event = calendarEvent { pendingMeeting(event, link: mode == .remote ? event.link : nil) }
                MeetingCaptureForm(mode: $mode, headphones: $headphones,
                    microphoneReady: state.hasMicrophoneAccess, speakerReady: meetings.speakerModelReady,
                    dictationBusy: state.coordinator.phase.isBusy,
                    start: { startRecording(mode, title: calendarEvent?.title) },
                    chooseFile: { if let url = chooseAudioFile() { importAudio(url) } },
                    setUp: { if available { meetings.installSpeakerModel() } },
                    allowMicrophone: { Task { await state.requestMicrophoneAccess() } },
                    dismiss: closeForm)
            }
            upcomingMeetings
            MeetingLibraryView(records: meetings.store.meetings, tab: libraryTab, query: query, folder: $folder,
                               recent: meetings.selectedID, folders: folderActions, canDelete: meetings.canDelete, delete: { deleting = $0 }, open: openMeeting)
        }
    }

    /// Redrawn each minute, so finished meetings leave and midnight rolls over.
    private var upcomingMeetings: some View {
        let events = calendar.meetings
        return TimelineView(.everyMinute) { context in
            let days = MeetingCalendar.upcoming(events, now: context.date)
            UpcomingMeetingsBlock(access: calendar.access, near: days.near, later: days.later,
                problem: calendar.problem,
                canStart: available && !state.coordinator.phase.isBusy,
                allow: { Task { await calendar.requestAccess() } },
                openPrivacySettings: UpcomingMeetingsReader.openPrivacySettings,
                refresh: { calendar.refresh() },
                start: startFromCalendar,
                join: { NSWorkspace.shared.open($0) },
                joinAndStart: { calendarEvent = $0; mode = .remote; composing = true })
        }
        .onAppear { calendar.refresh() }
    }

    /// Sits above the New meeting form while it is for a calendar event. Opening
    /// the link and starting the recording stay two separate choices.
    private func pendingMeeting(_ event: CalendarMeeting, link: URL?) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).wUI(14, .medium).foregroundStyle(W.ink).lineLimit(1)
                Text(link == nil ? "The recording will use this title. Nothing is recorded until you press Start recording."
                     : "Join the call, then come back and press Start recording. Nothing is recorded until you do.")
                    .wUI(12.5).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            if let link {
                Button { NSWorkspace.shared.open(link) } label: { Label("Join meeting", systemImage: "video") }
                    .buttonStyle(SecondaryButtonStyle()).fixedSize()
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 12).fill(W.mist))
    }

    /// Starts an in-person meeting named after the event. Without microphone
    /// access or the speaker model, the New meeting form explains what is missing.
    private func startFromCalendar(_ event: CalendarMeeting) {
        guard state.hasMicrophoneAccess, meetings.speakerModelReady else {
            calendarEvent = event
            mode = .inPerson
            composing = true
            return
        }
        startRecording(.inPerson, title: event.title)
    }

    /// The New meeting form for no particular event. Nothing records until its own button is pressed.
    private func openBlankForm() {
        calendarEvent = nil
        if mode == .file { mode = .inPerson }
        composing = true
    }

    /// Closes the form and drops the calendar event it was for, so a later
    /// recording can't pick up its title.
    private func closeForm() {
        composing = false
        calendarEvent = nil
    }

    /// The title is taken before the form closes; nothing is cleared after the
    /// start finishes, when a newer choice could be pending.
    private func startRecording(_ mode: MeetingMode, title: String?) {
        closeForm()
        Task {
            await state.startMeeting(mode: mode, title: title)
            if meetings.ownsCapture, let id = meetings.current?.id { openMeeting(id) }
        }
    }

    private func page(_ record: MeetingRecord) -> some View {
        // The library's order: newest first.
        let order = meetings.store.meetings.sorted { $0.createdAt > $1.createdAt }.map(\.id)
        let index = order.firstIndex(of: record.id)
        return MeetingPageView(record: record,
            title: Binding(get: { record.title }, set: { value in meetings.edit(record.id) { $0.title = value } }),
            notes: Binding(get: { record.notes }, set: { value in meetings.edit(record.id) { $0.notes = value } }),
            tab: $tab,
            storageProblem: meetings.store.saveProblem != nil,
            rename: { meetings.rename(record.id, speaker: $0, name: $1, passages: record.passages) },
            folders: folderActions,
            audio: audioControl(record),
            back: { state.meetingPageOpen = false },
            previous: index.flatMap { i in i > 0 ? { openMeeting(order[i - 1]) } : nil },
            next: index.flatMap { i in i + 1 < order.count ? { openMeeting(order[i + 1]) } : nil },
            processing: isProcessing(record)
        ) {
            meetingMenu(record)
        } notice: {
            if !isProcessing(record), let issue = record.issue, issue != meetings.problem {
                Text(issue).wUI(13).foregroundStyle(W.slate).textSelection(.enabled)
            }
            if !isProcessing(record), let gap = record.summaryGap {
                Text(gap.notice).wUI(13).foregroundStyle(W.slate).textSelection(.enabled)
            }
            if !meetings.busy && record.passages.isEmpty && FileManager.default.fileExists(atPath: meetings.store.directory(for: record.id).appendingPathComponent(record.mode.trackFiles[0]).path) {
                HStack(spacing: 12) {
                    Label("Recording saved", systemImage: "waveform").font(WFont.ui(13)).foregroundStyle(W.slate)
                    if let runtime = state.runtime as? LocalRuntimeAdapter {
                        Button("Create transcript") { if available { meetings.processMeeting(record.id, runtime: runtime) } }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(!available || state.coordinator.phase.isBusy || !meetings.speakerModelReady)
                    }
                }
            }
        }
    }

    private func isProcessing(_ record: MeetingRecord?) -> Bool { record.map { meetings.isProcessing($0.id) } ?? false }

    private var folderActions: MeetingFolderActions {
        MeetingFolderActions(names: MeetingLibrary.folders(meetings.store.meetings).map(\.title),
            assign: { file($0, in: $1) },
            create: { id in folderTarget = id; folderName = ""; namingFolder = true })
    }

    private func file(_ id: UUID, in name: String?) { meetings.edit(id) { $0.folder = name } }

    /// Never play over a microphone in use, or a transcript being replaced.
    private var playbackBlocked: Bool {
        meetings.ownsCapture || meetings.current?.status == .starting || isProcessing(meetings.selected)
            || state.coordinator.phase.isBusy || state.pronunciation.busy
    }

    private func audioControl(_ record: MeetingRecord) -> MeetingAudioControl? {
        let directory = meetings.store.directory(for: record.id)
        let tracks = record.mode.trackFiles.map { directory.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !tracks.isEmpty else { return nil }
        return MeetingAudioControl(playing: playback.passageID, enabled: !playbackBlocked) { passages in
            do {
                try playback.toggle(passages, tracks: tracks)
                actionProblem = nil
            } catch { actionProblem = error.localizedDescription }
        }
    }

    @ViewBuilder private func meetingMenu(_ record: MeetingRecord) -> some View {
        Button("Export Markdown…") { export(record) }
        Button("Show recording files") { NSWorkspace.shared.activateFileViewerSelecting([meetings.store.directory(for: record.id)]) }
        Divider()
        Button("Copy notes") { copy(record.notes) }.disabled(record.notes.isEmpty)
        Button("Copy transcript") { copy(record.transcriptText) }.disabled(record.passages.isEmpty)
        Button("Copy summary") { copy(record.summaryText) }.disabled(record.claims.isEmpty)
        if let runtime = state.runtime as? LocalRuntimeAdapter {
            Divider()
            if !record.passages.isEmpty {
                Button(record.claims.isEmpty ? "Generate summary" : "Generate summary again") { if available { meetings.processMeeting(record.id, runtime: runtime, summaryOnly: true) } }
                    .disabled(!available || state.coordinator.phase.isBusy)
            }
            if !record.passages.isEmpty, record.mode.trackFiles.allSatisfy({
                FileManager.default.fileExists(atPath: meetings.store.directory(for: record.id).appendingPathComponent($0).path)
            }) {
                Button("Separate more speakers…") { separating = record.id }.disabled(!canImport)
            }
            if meetings.hasPrevious(record.id) {
                Button("Restore previous version") { meetings.restorePrevious(record.id) }.disabled(meetings.busy)
            }
            Button("Reprocess recording…") {
                guard available else { return }
                if record.passages.isEmpty { meetings.processMeeting(record.id, runtime: runtime) } else { reprocessing = record.id }
            }
                .disabled(!available || state.coordinator.phase.isBusy || !meetings.speakerModelReady)
                .help("Creates new speaker labels and clears manual names. Personal notes stay intact.")
        }
        Divider()
        Button("Delete meeting", role: .destructive) { deleting = record }.disabled(!meetings.canDelete(record.id))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var defaultTab: MeetingDocumentTab {
        guard let record = meetings.selected else { return .summary }
        if record.status == .recording || record.status == .paused { return .notes }
        return record.mode == .file ? .transcript : .summary
    }

    private func openMeeting(_ id: UUID) {
        meetings.selectedID = id
        closeForm()
        tab = defaultTab
        state.meetingPageOpen = true
    }

    /// No meeting work and no model change is under way.
    private var available: Bool { !meetings.busy && !state.isManagingModels }

    private var canImport: Bool {
        available && meetings.speakerModelReady && !state.coordinator.phase.isBusy && !state.pronunciation.busy
    }

    private func chooseAudioFile() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.message = "Choose a recording to transcribe on this Mac."
        panel.prompt = "Transcribe"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func importAudio(_ url: URL) {
        closeForm()
        Task {
            guard let id = await state.importMeetingAudio(url) else { return }
            openMeeting(id)
        }
    }

    private func export(_ record: MeetingRecord) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "Meeting-\(record.id.uuidString.prefix(8)).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try record.markdown.write(to: url, atomically: true, encoding: .utf8) }
        catch { actionProblem = "Export failed: \(error.localizedDescription)" }
    }
}

/// The Stop / pause bar pinned under an open meeting's page while it records,
/// or progress while it is processed. Otherwise the question bar, for the open
/// meeting or the whole library. Hidden while another meeting is being worked on.
struct MeetingCaptureDock: View {
    @Environment(AppState.self) private var state
    var body: some View {
        let meetings = state.meetings
        if state.screen == .meetings, state.meetingPageOpen, meetings.busy,
           let current = meetings.current, current.id == meetings.selectedID {
            MeetingCaptureBar(record: current, processing: meetings.isProcessing(current.id), progress: meetings.progress,
                togglePause: { meetings.togglePause() },
                stop: { Task { await meetings.stopCapture(process: state.runtime as? LocalRuntimeAdapter) } },
                cancel: { meetings.cancelProcessing() })
                .meetingDock()
        } else if state.screen == .meetings, !meetings.busy {
            let open = state.meetingPageOpen ? meetings.selected : nil
            let records = (open.map { [$0] } ?? meetings.store.meetings).filter { !$0.passages.isEmpty }
            if !records.isEmpty {
                MeetingAskBar(records: records, isLibrary: open == nil)
                    .frame(maxWidth: .infinity).meetingDock()
            }
        }
    }
}
