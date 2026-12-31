import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// The Meetings tab. Expects to sit inside the tab's NavigationStack, like the other tabs.
struct PhoneMeetingsView: View {
    let model: AppModel
    let meetings: MeetingController
    private enum Shelf { case past, folders }
    @State private var shelf = Shelf.past
    @State private var folder: String?
    @State private var query = ""
    @State private var searching = false
    @State private var opened: UUID?
    @State private var deleting: MeetingRecord?
    @State private var beginning = false
    @State private var choosingFile = false
    @State private var asking = false
    @State private var showingSettings = false
    @State private var typing = false
    @State private var sideRail: CGFloat = 0
    /// The system's side strip reserves more room than its buttons use, so the cards reach into it.
    private var reach: CGFloat { min(16, sideRail) }

    private var records: [MeetingRecord] { meetings.store.meetings }
    private var askable: [MeetingRecord] { records.filter { !$0.passages.isEmpty } }
    private var ready: Bool { model.modelsReady && meetings.speakerModelReady }
    private var canBegin: Bool { ready && !beginning && !meetings.busy && !model.meetingBlocked }
    private var microphoneOff: Bool { AVAudioApplication.shared.recordPermission == .denied }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PhoneMeetingProblem(model: model, meetings: meetings)
                if !ready { PhoneMeetingSetup(model: model, meetings: meetings).meetingCard() }
                if microphoneOff {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Microphone access is off, so meetings can’t be recorded. You can still import audio.").font(.subheadline)
                        PhoneMeetingPill(title: "Open Settings", action: openWhispletSettings)
                    }.meetingCard()
                }
                // Hidden during a search, so the field and its results stay above the keyboard.
                if !searching {
                    PhoneCalendarView(canStart: canBegin && !microphoneOff) { event in
                        begin { await model.startPhoneMeeting(title: event.title) }
                    }
                }
                // The labels line up with COMING UP; the hairline runs the full width of the cards.
                PhoneMeetingTabs(tabs: [(Shelf.past, "Past"), (.folders, "Folders")], selection: $shelf)
                    .padding(.leading, 15)
                    .background(alignment: .bottom) { Rectangle().fill(PhoneMeetingInk.sunk).frame(height: 1) }
                    .padding(.top, 13)
                if searching { PhoneMeetingSearchField(prompt: "Search meetings", query: $query) { searching = false } }
                if records.isEmpty { empty }
                else if shelf == .past { list(MeetingLibrary.matching(records, query: query)) }
                else if let folder { inside(folder) }
                else { folders }
            }
            .padding(.horizontal, 16).padding(.top, sideRail > 0 ? 9 : 16).padding(.bottom, 20).readableColumn()
            .padding(.trailing, -reach)
        }
        .scrollClipDisabled(sideRail > 0)
        .onGeometryChange(for: CGFloat.self) { $0.sideRail } action: { sideRail = $0 }
        .foregroundStyle(PhoneMeetingInk.ink)
        .background(PhoneMeetingInk.canvas).scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { PhoneMeetingDock(model: model, meetings: meetings, fades: true) { idleDock }.padding(.trailing, -reach) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in typing = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in typing = false }
        .navigationTitle("Meetings").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(PhoneMeetingInk.canvas, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Meetings").font(.meeting(20, as: .title3)).foregroundStyle(PhoneMeetingInk.ink)
                    .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Import audio", systemImage: "square.and.arrow.down") { choosingFile = true }.disabled(!canBegin)
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                } label: { Image(systemName: "line.3.horizontal").foregroundStyle(PhoneMeetingInk.ink) }
                    .accessibilityLabel("Import and settings")
            }
            // Fixed spacers keep the menu, search and questions in separate circles.
            if #available(iOS 26.0, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { if searching { query = "" }; searching.toggle() } label: { Image(systemName: "magnifyingglass").foregroundStyle(PhoneMeetingInk.ink) }
                    .accessibilityLabel("Search meetings").disabled(records.isEmpty)
            }
            if #available(iOS 26.0, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { asking = true } label: { Image(systemName: "sparkles").foregroundStyle(PhoneMeetingInk.ink) }
                    .accessibilityLabel("Ask your meetings").disabled(askable.isEmpty || meetings.ownsCapture || meetings.busy)
            }
        }
        .sheet(isPresented: $asking) { askSheet }
        .modifier(PhoneMeetingDeletion(model: model, meetings: meetings, record: $deleting))
        // Left open, it would keep the keyboard handoff from appearing.
        .onChange(of: model.showsKeyboardHandoff) { _, shown in if shown { asking = false } }
        .navigationDestination(isPresented: $showingSettings) { SettingsView(model: model) }
        .navigationDestination(item: $opened) { id in PhoneMeetingPage(model: model, meetings: meetings, id: id).id(id) }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.audio, .movie]) { result in
            switch result {
            case .failure(let error): model.meetingError = "That file could not be opened. \(error.localizedDescription)"
            case .success(let url):
                begin {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return await model.importPhoneMeeting(url)
                }
            }
        }
    }

    private func begin(_ work: @escaping @MainActor () async -> UUID?) {
        guard canBegin else { return }
        beginning = true
        Task { @MainActor in
            let id = await work()
            beginning = false
            // An import can take a while; don't pull the reader out of another meeting.
            if let id, opened == nil { opened = id }
        }
    }

    private var askSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Answers quote your transcripts, on this iPhone.").font(.meeting(14, as: .subheadline)).foregroundStyle(PhoneMeetingInk.slate)
                    MeetingAskBar(records: askable, isLibrary: true).padding(4).background(PhoneMeetingInk.card, in: Capsule())
                }.padding(16).readableColumn()
            }
            .background(PhoneMeetingInk.canvas)
            .navigationTitle("Ask your meetings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { asking = false }.tint(PhoneMeetingInk.ink) } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    /// Steps aside for the keyboard. The list ends above it, because the dock is a safe area inset.
    @ViewBuilder private var idleDock: some View {
        if !typing {
            VStack(spacing: 6) {
                if model.meetingBlocked { Text("Finish your dictation first.").font(.caption).foregroundStyle(PhoneMeetingInk.slate) }
                Button { begin { await model.startPhoneMeeting() } } label: {
                    Group {
                        if beginning { ProgressView().tint(PhoneMeetingInk.card) } else { Image(systemName: "record.circle").font(.system(size: 28)) }
                    }.frame(width: 62, height: 62).foregroundStyle(PhoneMeetingInk.card).background(PhoneMeetingInk.ink, in: Circle())
                }
                .buttonStyle(.plain).accessibilityLabel("Record a meeting").disabled(!canBegin || microphoneOff)
                .opacity(beginning || (canBegin && !microphoneOff) ? 1 : 0.45)
                // Rows passing underneath never show through a dimmed button.
                .background(PhoneMeetingInk.canvas, in: Circle())
            }.frame(maxWidth: .infinity).padding(.top, 20).padding(.bottom, 8)
            // Centered on the whole screen, not just the part beside the strip.
            .offset(x: (sideRail - reach) / 2)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Text("No meetings yet").font(.meeting(20, as: .title3))
            Text("Record a conversation or import an audio file. Audio, transcripts and notes stay on this iPhone.")
                .font(.subheadline).foregroundStyle(PhoneMeetingInk.slate).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 48).padding(.horizontal, 20)
    }

    @ViewBuilder private func list(_ shown: [MeetingRecord]) -> some View {
        if shown.isEmpty { note(query.isEmpty ? "No meetings here." : "No meetings match “\(query)”.") }
        LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(MeetingLibrary.groups(shown), id: \.title) { group in
                Text(group.title).meetingHeading().padding(.horizontal, 15).padding(.top, 16).padding(.bottom, 5)
                ForEach(group.records) { record in
                    Button { opened = record.id } label: { PhoneMeetingRow(record: record) }.buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { deleting = record } label: { Label("Delete meeting", systemImage: "trash") }
                                .disabled(!meetings.canDelete(record.id))
                        }
                }
            }
        }
    }

    @ViewBuilder private var folders: some View {
        let names = PhoneMeetingFolders.names(records)
        let shown = query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) }
        if names.isEmpty { note("No folders yet. Open a meeting and tap Add to folder to start one.") }
        else if shown.isEmpty { note("No folders match “\(query)”.") }
        LazyVStack(spacing: 5) {
            ForEach(shown, id: \.self) { name in
                Button { query = ""; searching = false; folder = name } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder").meetingTile(PhoneMeetingInk.slate)
                        Text(name).font(.meeting(16)).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Text("\(records.filter { $0.folder == name }.count)").font(.meeting(13, as: .footnote)).foregroundStyle(PhoneMeetingInk.slate)
                    }.meetingRow()
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func inside(_ name: String) -> some View {
        Button { folder = nil } label: {
            Label(name, systemImage: "chevron.left").font(.headline).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("Back to all folders")
        list(MeetingLibrary.matching(records.filter { $0.folder == name }, query: query))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(PhoneMeetingInk.slate).padding(.horizontal, 6).padding(.top, 14)
    }
}

/// The one confirmation that deletes a meeting, for the library and the meeting's page.
struct PhoneMeetingDeletion: ViewModifier {
    let model: AppModel
    let meetings: MeetingController
    @Binding var record: MeetingRecord?
    var deleted: () -> Void = {}
    func body(content: Content) -> some View {
        content.confirmationDialog("Delete this meeting?", isPresented: Binding(get: { record != nil }, set: { if !$0 { record = nil } }), titleVisibility: .visible, presenting: record) { item in
            Button("Delete meeting", role: .destructive) {
                model.meetingError = nil
                if meetings.delete(item.id) { deleted() }
            }
        } message: { Text("This permanently removes “\($0.shownTitle)” from this iPhone: its recording, transcripts, summary and your thoughts. It can’t be undone.") }
        // Left open, it would keep the keyboard handoff from appearing.
        .onChange(of: model.showsKeyboardHandoff) { _, shown in if shown { record = nil } }
    }
}

enum PhoneMeetingFolders {
    static func names(_ records: [MeetingRecord]) -> [String] {
        Set(records.compactMap(\.folder)).filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

extension Font {
    /// The Meetings library's typeface, still following Dynamic Type.
    static func meeting(_ size: CGFloat, semibold: Bool = false, as style: TextStyle = .body) -> Font {
        .custom(semibold ? "AvenirNext-DemiBold" : "AvenirNext-Medium", size: size, relativeTo: style)
    }
}

extension View {
    func meetingHeading() -> some View {
        font(.meeting(12, semibold: true, as: .caption)).tracking(1).textCase(.uppercase)
            .foregroundStyle(PhoneMeetingInk.slate).accessibilityAddTraits(.isHeader)
    }
    /// The pastel square that leads a row.
    func meetingTile(_ tint: Color) -> some View {
        foregroundStyle(tint).frame(width: 38, height: 38)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous)).accessibilityHidden(true)
    }
    /// One rounded library row. It grows with larger text.
    func meetingRow(_ fill: Color = PhoneMeetingInk.card, height: CGFloat = 68) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return padding(.horizontal, 15).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background(fill, in: shape).contentShape(shape)
    }
}

private struct PhoneMeetingRow: View {
    let record: MeetingRecord
    @Environment(\.dynamicTypeSize) private var textSize
    private var tint: Color { PhoneMeetingInk.voice(record.shownTitle.utf8.reduce(0) { $0 + Int($1) }) }
    private var time: String { record.createdAt.formatted(date: .omitted, time: .shortened) }
    private var status: String? {
        switch record.status {
        case .starting: "Starting"
        case .recording: "Recording"
        case .paused: "Paused"
        case .processing: "Processing"
        case .interrupted: record.passages.isEmpty ? "Not transcribed" : "Unfinished"
        case .failed: "Needs attention"
        case .ready: nil
        }
    }
    var body: some View {
        HStack(spacing: 12) {
            Group {
                if record.mode == .file { Image(systemName: "doc.text") }
                else if let initial = record.initials?.first { Text(String(initial)).font(.custom("AvenirNext-DemiBold", fixedSize: 14)) }
                else { Image(systemName: "waveform") }
            }.meetingTile(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.shownTitle).font(.meeting(16)).lineLimit(textSize.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading)
                Text(time).font(.meeting(13, as: .footnote)).foregroundStyle(PhoneMeetingInk.slate)
                    .accessibilityLabel("\(time), \(record.length)")
            }
            Spacer(minLength: 8)
            if let status {
                Text(status).font(.caption.weight(.medium)).foregroundStyle(record.status == .recording ? PhoneMeetingInk.record : PhoneMeetingInk.slate)
            }
        }.meetingRow().accessibilityElement(children: .combine)
    }
}

/// The bottom bar: recording controls, then processing progress, otherwise whatever the screen supplies.
struct PhoneMeetingDock<Idle: View>: View {
    let model: AppModel
    let meetings: MeetingController
    /// Lets the list fade out behind the idle content. Recording and progress keep a solid bar.
    var fades = false
    @ViewBuilder let idle: Idle

    var body: some View {
        Group {
            if meetings.ownsCapture, let record = meetings.current { capture(record) }
            else if meetings.busy { progress }
            else { idle }
        }.background {
            Group {
                if fades, !meetings.ownsCapture, !meetings.busy {
                    LinearGradient(stops: [.init(color: PhoneMeetingInk.canvas.opacity(0), location: 0), .init(color: PhoneMeetingInk.canvas, location: 0.4)],
                                   startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
                } else { PhoneMeetingInk.canvas }
            }.ignoresSafeArea()
        }
    }

    private func capture(_ record: MeetingRecord) -> some View {
        VStack(spacing: 6) {
            Text("\(record.shownTitle) · let everyone know you’re recording").font(.caption).foregroundStyle(PhoneMeetingInk.slate).lineLimit(1)
            HStack(spacing: 12) {
                PhoneMeetingIcon(symbol: meetings.isPaused ? "play.fill" : "pause.fill", label: meetings.isPaused ? "Resume recording" : "Pause recording") { meetings.togglePause() }
                    .background(PhoneMeetingInk.sunk, in: Circle())
                Circle().fill(meetings.isPaused ? PhoneMeetingInk.slate : PhoneMeetingInk.record).frame(width: 8, height: 8).accessibilityHidden(true)
                PhoneMeetingElapsed(duration: record.duration, running: meetings.isRecording).font(.title3.weight(.medium))
                if meetings.isPaused { Text("Paused").font(.subheadline).foregroundStyle(PhoneMeetingInk.slate) }
                Spacer(minLength: 8)
                Button { Task { await meetings.stopCapture(process: model.meetingProcessor) } } label: {
                    Label("Stop", systemImage: "stop.fill").font(.body.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 20).frame(minHeight: 48).background(PhoneMeetingInk.recordFill, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("Stop and transcribe")
            }
        }.meetingCard(12).padding(.horizontal, 16).padding(.vertical, 8).readableColumn()
    }

    private var progress: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text(!meetings.speakerModelReady ? "Setting up meetings" : meetings.current.map { meetings.isProcessing($0.id) } == true ? "Working on this iPhone" : "Preparing")
                    .font(.subheadline.weight(.semibold))
                if !meetings.progress.isEmpty { Text(meetings.progress).font(.caption).foregroundStyle(PhoneMeetingInk.slate).lineLimit(2) }
            }
            Spacer(minLength: 8)
            if meetings.current?.status != .starting {
                Button("Cancel") { meetings.cancelProcessing() }.font(.subheadline.weight(.medium)).frame(minWidth: 44, minHeight: 44)
            }
        }.meetingCard(12).padding(.horizontal, 16).padding(.vertical, 8).readableColumn()
    }
}

/// Stored time updates every five seconds; count on between updates.
private struct PhoneMeetingElapsed: View {
    let duration: Double
    let running: Bool
    @State private var anchor = Date()
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(MeetingLibrary.clock(duration + (running ? min(6, max(0, context.date.timeIntervalSince(anchor))) : 0))).monospacedDigit()
        }
        .onChange(of: duration) { anchor = Date() }
        .onChange(of: running) { anchor = Date() }
    }
}

struct PhoneMeetingProblem: View {
    let model: AppModel
    let meetings: MeetingController
    var body: some View {
        if let problem = meetings.problem ?? meetings.store.problem ?? model.meetingError {
            VStack(alignment: .leading, spacing: 6) {
                Label(phoneMeetingMessage(problem), systemImage: "exclamationmark.circle").font(.subheadline).textSelection(.enabled)
                // Retrying the save is also the controller's way to clear a problem.
                Button(meetings.store.saveProblem == nil ? "Dismiss" : "Try saving again") {
                    // Only a warning that is on screen has been read.
                    if problem == meetings.store.loadProblem { meetings.store.dismissLoadProblem() }
                    model.meetingError = nil; meetings.retrySave()
                }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }.meetingCard()
        }
    }
}

/// One explicit download for whatever Meetings still needs.
struct PhoneMeetingSetup: View {
    let model: AppModel
    let meetings: MeetingController
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up meetings").font(.meeting(20, as: .title3))
            Text(model.modelsReady ? "Download the speaker model once (98 MB) to tell voices apart. After that, meetings are processed on this iPhone without a connection."
                 : "Download the speech and speaker models once. After that, meetings are processed on this iPhone without a connection.")
                .font(.subheadline).foregroundStyle(PhoneMeetingInk.slate)
            if model.downloading {
                ProgressView(value: min(1, max(0, model.downloadProgress)))
                Text(model.downloadDetail).font(.caption).foregroundStyle(PhoneMeetingInk.slate)
            } else if !meetings.busy {
                PhoneMeetingPill(title: "Download") {
                    Task { @MainActor in
                        if !model.modelsReady { await model.download() }
                        if model.modelsReady, !meetings.speakerModelReady { meetings.installSpeakerModel() }
                    }
                }.disabled(model.meetingBlocked).opacity(model.meetingBlocked ? 0.45 : 1)
            }
        }
    }
}
