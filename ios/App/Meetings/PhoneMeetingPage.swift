import AVFoundation
import SwiftUI

/// One meeting: editable title, details, then thoughts, transcript and summary.
struct PhoneMeetingPage: View {
    let model: AppModel
    let meetings: MeetingController
    let id: UUID
    private enum Tab { case thoughts, transcript, summary }
    @State private var tab: Tab
    @State private var player = PhoneMeetingPlayer()
    /// The voice being named, and the transcript it was picked from.
    @State private var renaming: (speaker: String, passages: [MeetingPassage])?
    @State private var namingFolder = false
    @State private var draft = ""
    @State private var confirmingRedo = false
    @State private var confirmingSeparation = false
    @State private var deleting: MeetingRecord?
    @State private var deleted = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var writing: Bool

    init(model: AppModel, meetings: MeetingController, id: UUID) {
        self.model = model
        self.meetings = meetings
        self.id = id
        let record = Self.find(id, in: meetings)
        _tab = State(initialValue: record?.mode == .file && record?.claims.isEmpty != false ? .transcript
            : record?.passages.isEmpty != false ? .thoughts : record?.claims.isEmpty != false ? .transcript : .summary)
    }

    private static func find(_ id: UUID, in meetings: MeetingController) -> MeetingRecord? {
        meetings.current?.id == id ? meetings.current : meetings.store.meetings.first { $0.id == id }
    }
    private var canProcess: Bool { !meetings.busy && !model.meetingBlocked }
    /// Anything recording owns the audio session; playback must stay out of its way.
    private var microphoneInUse: Bool {
        meetings.ownsCapture || meetings.current?.status == .starting || model.phase != .idle || model.keyboardSessionActive
    }
    private func audio(_ record: MeetingRecord) -> URL? {
        guard !record.isLive else { return nil }
        return record.mode.trackFiles.map { meetings.store.directory(for: id).appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func playback(_ record: MeetingRecord, _ url: URL?) -> ((Double) -> Void)? {
        guard let url, !microphoneInUse else { return nil }
        return { start in player.play(url, from: start, passages: record.passages) }
    }

    var body: some View {
        Group {
            if let record = Self.find(id, in: meetings) { confirmingSpeakers(page(record)) }
            else if !deleted { ContentUnavailableView("Meeting unavailable", systemImage: "doc.text") }
        }
        .modifier(PhoneMeetingDeletion(model: model, meetings: meetings, record: $deleting) { deleted = true; dismiss() })
        .foregroundStyle(PhoneMeetingInk.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(PhoneMeetingInk.canvas)
        .navigationBarTitleDisplayMode(.inline).toolbarBackground(PhoneMeetingInk.canvas, for: .navigationBar)
        .onChange(of: microphoneInUse) { _, inUse in if inUse { player.close(releaseSession: false) } }
        .onChange(of: Self.find(id, in: meetings)?.passages) { player.close(releaseSession: !microphoneInUse) }
        .onDisappear { player.close(releaseSession: !microphoneInUse) }
        // Unplugging headphones must not put a private meeting on the speaker.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { change in
            if change.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { player.pause() }
        }
    }

    private func page(_ record: MeetingRecord) -> some View {
        let url = audio(record)
        let play = playback(record, url)
        return ScrollView {
            VStack(spacing: 14) {
                header(record)
                PhoneMeetingProblem(model: model, meetings: meetings)
                recovery(record, hasAudio: url != nil)
                if let problem = player.problem { Text(problem).font(.subheadline).meetingCard() }
                PhoneMeetingTabs(tabs: [(Tab.thoughts, "My thoughts"), (.transcript, "Transcript"), (.summary, "Summary")], selection: $tab)
                switch tab {
                case .thoughts: thoughts(record)
                case .transcript:
                    PhoneMeetingTranscript(record: record, player: player, play: play, rename: meetings.isProcessing(id) ? nil : {
                        draft = record.speakerNames[$0] ?? ""
                        renaming = (speaker: $0, passages: record.passages)
                    })
                case .summary:
                    PhoneMeetingSummaryTab(record: record, processing: meetings.isProcessing(id), play: play, write: canProcess ? { process(summaryOnly: true) } : nil)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24).readableColumn()
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if player.active { PhoneMeetingPlayerBar(player: player) }
                PhoneMeetingDock(model: model, meetings: meetings) {
                    // Out of the way while the title or thoughts are being typed.
                    if !record.passages.isEmpty, !writing {
                        MeetingAskBar(records: [record], isLibrary: false)
                            .padding(4).background(PhoneMeetingInk.card, in: Capsule())
                            .frame(maxWidth: .infinity).padding(.horizontal, 8).padding(.vertical, 8).readableColumn()
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { actions(record, hasAudio: url != nil) } label: { Image(systemName: "ellipsis").foregroundStyle(PhoneMeetingInk.ink).frame(minWidth: 32, minHeight: 32) }
                    .accessibilityLabel("Share, copy and more")
            }
            ToolbarItemGroup(placement: .keyboard) { if writing { Spacer(); Button("Done") { writing = false } } }
        }
        .alert("Name this speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { target in
            TextField("Name", text: $draft).textInputAutocapitalization(.words)
            Button("Save") { meetings.rename(id, speaker: target.speaker, name: draft, passages: target.passages) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("The name applies to everything this speaker says in this meeting.") }
        .alert("New folder", isPresented: $namingFolder) {
            TextField("Folder name", text: $draft).textInputAutocapitalization(.words)
            Button("Save") { if let name = MeetingLibrary.folderName(draft, in: meetings.store.meetings) { file(name) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Transcribe this recording again?", isPresented: $confirmingRedo, titleVisibility: .visible) {
            Button("Transcribe again") { process() }
        } message: { Text("This replaces the transcript, summary and speaker names. My thoughts stays as it is, and you can restore the previous version.") }
    }

    private func confirmingSpeakers(_ page: some View) -> some View {
        page
        .confirmationDialog("Separate more speakers?", isPresented: $confirmingSeparation, titleVisibility: .visible) {
            Button("Separate speakers") { process(moreSpeakers: true) }
        } message: { Text(MeetingController.separationMessage(needsDownload: !MeetingSpeakerModel.moreSpeakersReady)) }
    }

    private func header(_ record: MeetingRecord) -> some View {
        let count = record.speakers.count
        let details = [record.createdAt.formatted(date: .abbreviated, time: .shortened), record.isLive ? nil : record.length,
                       count == 0 ? nil : "\(count) \(count == 1 ? "speaker" : "speakers")"].compactMap { $0 }
        return VStack(spacing: 6) {
            TextField("Untitled meeting", text: Binding(get: { record.title }, set: { value in
                // The field wraps, so Return arrives as a new line: treat it as Done.
                if value.contains("\n") { writing = false }
                meetings.edit(id) { $0.title = value.replacingOccurrences(of: "\n", with: "") }
            }), axis: .vertical)
            .font(.system(.title, design: .serif)).multilineTextAlignment(.center).submitLabel(.done).focused($writing).accessibilityLabel("Meeting title")
            Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(PhoneMeetingInk.slate).multilineTextAlignment(.center)
            Menu { folderChoices(record) } label: {
                Label(record.folder ?? "Add to folder", systemImage: "folder").font(.footnote.weight(.medium)).lineLimit(1)
                    .foregroundStyle(PhoneMeetingInk.slate).padding(.horizontal, 14).frame(minHeight: 34).background(PhoneMeetingInk.sunk, in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
        }.frame(maxWidth: .infinity).padding(.top, 8)
    }

    @ViewBuilder private func folderChoices(_ record: MeetingRecord) -> some View {
        ForEach(PhoneMeetingFolders.names(meetings.store.meetings), id: \.self) { name in
            Button { file(name) } label: { if record.folder == name { Label(name, systemImage: "checkmark") } else { Text(name) } }
        }
        Button { draft = ""; namingFolder = true } label: { Label("New folder…", systemImage: "folder.badge.plus") }
        if record.folder != nil { Button("Remove from folder") { file(nil) } }
    }
    /// Nil takes the meeting out of its folder.
    private func file(_ name: String?) { meetings.edit(id) { $0.folder = name } }

    /// What went wrong, and the one step that finishes the meeting.
    @ViewBuilder private func recovery(_ record: MeetingRecord, hasAudio: Bool) -> some View {
        let unfinished = record.status == .interrupted || record.status == .failed
        let needsTranscript = record.passages.isEmpty && hasAudio
        if unfinished, !meetings.busy {
            VStack(alignment: .leading, spacing: 12) {
                if let issue = record.issue, issue != meetings.problem { Text(phoneMeetingMessage(issue)).font(.subheadline).textSelection(.enabled) }
                if needsTranscript, !(model.modelsReady && meetings.speakerModelReady) {
                    Text("Your recording is saved. Finish setup to transcribe it.").font(.subheadline)
                    PhoneMeetingSetup(model: model, meetings: meetings)
                } else if needsTranscript {
                    Label("Your recording is saved.", systemImage: "waveform").font(.subheadline)
                    PhoneMeetingPill(title: "Create transcript") { process() }.disabled(!canProcess).opacity(canProcess ? 1 : 0.45)
                } else if !record.passages.isEmpty {
                    Text("Your transcript is saved. The summary isn’t finished.").font(.subheadline)
                    PhoneMeetingPill(title: "Finish summary") { process(summaryOnly: true) }.disabled(!canProcess).opacity(canProcess ? 1 : 0.45)
                } else { Text("No recording was saved for this meeting.").font(.subheadline) }
            }.meetingCard()
        }
    }

    private func process(summaryOnly: Bool = false, moreSpeakers: Bool = false) {
        if summaryOnly {
            // Only a speech pass needs the audio session cleared; playback carries on while a summary is written.
            guard canProcess else { return }
            model.meetingError = nil
        } else {
            guard model.makeWayForMeeting() else { return }
            player.close(releaseSession: true)
        }
        meetings.processMeeting(id, runtime: model.meetingProcessor, summaryOnly: summaryOnly, moreSpeakers: moreSpeakers,
            install: !moreSpeakers || MeetingSpeakerModel.moreSpeakersReady ? nil : MeetingSpeakerModel.installMoreSpeakers)
    }

    private func thoughts(_ record: MeetingRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Thoughts, questions, anything to follow up on…", text: Binding(get: { record.notes }, set: { value in meetings.edit(id) { $0.notes = value } }), axis: .vertical)
                .lineLimit(8...).lineSpacing(5).focused($writing).accessibilityLabel("My thoughts").meetingCard()
            Text(meetings.store.saveProblem == nil ? "Saved on this iPhone, separate from the transcript." : "Not saved yet. Try saving again above.")
                .font(.caption).foregroundStyle(PhoneMeetingInk.slate).padding(.horizontal, 6)
        }
    }

    @ViewBuilder private func actions(_ record: MeetingRecord, hasAudio: Bool) -> some View {
        Section("Share") {
            ShareLink(item: record.markdown, subject: Text(record.shownTitle)) { Label("Everything", systemImage: "square.and.arrow.up") }
            if !record.passages.isEmpty { ShareLink("Transcript", item: record.transcriptText, subject: Text(record.shownTitle)) }
            if !record.claims.isEmpty { ShareLink("Summary", item: record.summaryText, subject: Text(record.shownTitle)) }
        }
        Section("Copy") {
            Button("My thoughts") { UIPasteboard.general.string = record.notes }.disabled(record.notes.isEmpty)
            Button("Transcript") { UIPasteboard.general.string = record.transcriptText }.disabled(record.passages.isEmpty)
            Button("Summary") { UIPasteboard.general.string = record.summaryText }.disabled(record.claims.isEmpty)
        }
        if !record.isLive {
            Section {
                if !record.passages.isEmpty {
                    Button(record.claims.isEmpty ? "Write summary" : "Write summary again") { process(summaryOnly: true) }.disabled(!canProcess)
                    Button("Transcribe again…") { confirmingRedo = true }
                        .disabled(!canProcess || !hasAudio || !model.modelsReady || !meetings.speakerModelReady)
                    if hasAudio {
                        Button("Separate more speakers…") { confirmingSeparation = true }
                            .disabled(!canProcess || !model.modelsReady || !meetings.speakerModelReady)
                    }
                    if meetings.hasPrevious(id) {
                        Button("Restore previous version") { meetings.restorePrevious(id) }.disabled(!canProcess)
                    }
                }
            }
        }
        Section {
            Button(role: .destructive) { deleting = record } label: { Label("Delete meeting", systemImage: "trash") }
                .disabled(!meetings.canDelete(id))
        }
    }
}

private struct PhoneMeetingPlayerBar: View {
    let player: PhoneMeetingPlayer
    var body: some View {
        HStack(spacing: 8) {
            PhoneMeetingIcon(symbol: player.playing ? "pause.fill" : "play.fill", label: player.playing ? "Pause playback" : "Play") { player.toggle() }
            Slider(value: Binding(get: { min(player.time, player.length) }, set: { player.seek($0) }), in: 0...max(1, player.length)).accessibilityLabel("Playback position")
            Text(MeetingLibrary.clock(player.time)).font(.caption).monospacedDigit().foregroundStyle(PhoneMeetingInk.slate)
            PhoneMeetingIcon(symbol: "xmark", label: "Close player") { player.close(releaseSession: true) }
        }.meetingCard(4).padding(.horizontal, 16).padding(.vertical, 8).readableColumn().background(PhoneMeetingInk.canvas)
    }
}

/// Caption, search and copy above the transcript or summary.
private struct PhoneMeetingTabHeader: View {
    let caption: String
    let prompt: String
    @Binding var query: String
    let text: String
    @State private var searching = false
    @State private var copied = false
    var body: some View {
        if searching { PhoneMeetingSearchField(prompt: prompt, query: $query) { searching = false } }
        else {
            HStack(spacing: 0) {
                Text(caption).font(.footnote).foregroundStyle(PhoneMeetingInk.slate)
                Spacer(minLength: 8)
                PhoneMeetingIcon(symbol: "magnifyingglass", label: prompt) { searching = true }
                PhoneMeetingIcon(symbol: copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied" : "Copy") { UIPasteboard.general.string = text; copied = true }
            }
            .padding(.leading, 6)
            .task(id: copied) { if copied { try? await Task.sleep(for: .seconds(2)); copied = false } }
        }
    }
}

private struct PhoneMeetingTranscript: View {
    let record: MeetingRecord
    let player: PhoneMeetingPlayer
    let play: ((Double) -> Void)?
    /// Nil while this meeting is being processed.
    let rename: ((String) -> Void)?
    @State private var query = ""

    /// Consecutive passages by one speaker share a label and a bubble.
    private var runs: [[MeetingPassage]] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        var result: [[MeetingPassage]] = []
        for passage in record.passages where needle.isEmpty || passage.text.localizedCaseInsensitiveContains(needle)
            || record.speakerName(passage.speaker).localizedCaseInsensitiveContains(needle) {
            if result.last?.last?.speaker == passage.speaker { result[result.count - 1].append(passage) } else { result.append([passage]) }
        }
        return result
    }

    var body: some View {
        if record.passages.isEmpty {
            Text(record.isLive ? "When you stop, this iPhone transcribes the recording and labels each speaker. Write in My thoughts meanwhile."
                 : record.status == .processing ? "The transcript appears here when it’s ready." : "No transcript yet.")
                .font(.subheadline).foregroundStyle(PhoneMeetingInk.slate).meetingCard()
        } else {
            let shown = runs
            PhoneMeetingTabHeader(caption: "Speaker labels are estimates. Tap a name to change it.", prompt: "Search transcript", query: $query, text: record.transcriptText)
            if shown.isEmpty { Text("Nothing matches “\(query)”.").font(.subheadline).foregroundStyle(PhoneMeetingInk.slate) }
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(shown, id: \.first?.id) { run in
                    VStack(alignment: .leading, spacing: 2) {
                        label(run[0].speaker)
                        VStack(alignment: .leading, spacing: 10) { ForEach(run) { paragraph($0) } }.meetingCard(14)
                    }
                }
            }
        }
    }

    private func label(_ speaker: String) -> some View {
        Button { rename?(speaker) } label: {
            Text(record.speakerName(speaker)).font(.subheadline.weight(.semibold)).foregroundStyle(PhoneMeetingInk.speaker(speaker, in: record))
                .padding(.horizontal, 6).frame(minHeight: 40).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(speaker.isEmpty || rename == nil).accessibilityHint(speaker.isEmpty || rename == nil ? "" : "Rename this speaker")
    }

    private func paragraph(_ passage: MeetingPassage) -> some View {
        let current = player.passageID == passage.id
        let playing = current && player.playing
        return VStack(alignment: .leading, spacing: 0) {
            Button { if current { player.toggle() } else { play?(passage.start) } } label: {
                HStack(spacing: 6) {
                    if play != nil { Image(systemName: playing ? "pause.fill" : "play.fill").font(.caption2) }
                    Text(MeetingLibrary.clock(passage.start)).font(.caption).monospacedDigit()
                }
                .foregroundStyle(current ? PhoneMeetingInk.record : PhoneMeetingInk.slate).frame(minWidth: 44, minHeight: 36, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(play == nil)
            .accessibilityLabel("\(playing ? "Pause" : "Play from") \(MeetingLibrary.clock(passage.start))")
            Text(passage.text).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PhoneMeetingSummaryTab: View {
    let record: MeetingRecord
    let processing: Bool
    let play: ((Double) -> Void)?
    /// Nil while the phone is busy.
    let write: (() -> Void)?
    @State private var query = ""
    @State private var source: MeetingPassage?

    private func shown(_ section: MeetingClaim.Section) -> [MeetingClaim] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return record.claims.filter { $0.section == section && (needle.isEmpty || $0.text.localizedCaseInsensitiveContains(needle)) }
    }

    var body: some View {
        if record.claims.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text(record.isLive || processing ? "The summary is written after the transcript." : "No summary yet.").font(.subheadline).foregroundStyle(PhoneMeetingInk.slate)
                if !record.passages.isEmpty, record.status == .ready, let write { PhoneMeetingPill(title: "Write summary", action: write) }
            }.meetingCard()
        } else {
            let sections = MeetingClaim.Section.allCases.filter { !shown($0).isEmpty }
            PhoneMeetingTabHeader(caption: "A draft. Tap a time to check the source.", prompt: "Search summary", query: $query, text: record.summaryText)
            if sections.isEmpty { Text("Nothing matches “\(query)”.").font(.subheadline).foregroundStyle(PhoneMeetingInk.slate) }
            VStack(alignment: .leading, spacing: 24) {
                ForEach(sections, id: \.self) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.title).font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(shown(section)) { claim in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if section != .overview { Text("•").accessibilityHidden(true) }
                                entry(claim)
                            }
                        }
                    }
                }
            }
            .meetingCard()
            .sheet(item: $source) { sourceSheet($0) }
        }
    }

    private func entry(_ claim: MeetingClaim) -> some View {
        let details = [claim.owner.map { "Owner: \($0)" }, claim.deadline.map { "Due: \($0)" }].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 2) {
            Text(claim.text).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !details.isEmpty { Text(details.joined(separator: " · ")).font(.footnote).foregroundStyle(PhoneMeetingInk.slate) }
            HStack(spacing: 12) {
                ForEach(record.passages.filter { claim.evidence.contains($0.id) }) { passage in
                    Button { source = passage } label: {
                        Text(MeetingLibrary.clock(passage.start)).font(.caption).monospacedDigit().underline().foregroundStyle(PhoneMeetingInk.slate)
                            .frame(minWidth: 44, minHeight: 36, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Source at \(MeetingLibrary.clock(passage.start))")
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceSheet(_ passage: MeetingPassage) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(record.speakerName(passage.speaker)) · \(MeetingLibrary.clock(passage.start))").font(.subheadline.weight(.semibold))
                    .foregroundStyle(PhoneMeetingInk.speaker(passage.speaker, in: record))
                Text(passage.text).lineSpacing(4).textSelection(.enabled)
                if let play { PhoneMeetingPill(title: "Play from here") { source = nil; play(passage.start) } }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(PhoneMeetingInk.ink).background(PhoneMeetingInk.canvas).presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}
