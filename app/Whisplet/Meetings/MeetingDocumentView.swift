import AppKit
import SwiftUI

enum MeetingDocumentTab: String, CaseIterable {
    case notes = "My thoughts", transcript = "Transcript", summary = "Summary"
}

/// Shown wherever a speaker could be named while the open meeting is being worked on.
private let namesLockedNote = "Names can be edited when processing finishes."

/// Widest the meeting page's reading column grows.
let meetingColumnWidth: CGFloat = 640

extension View {
    /// Centers content in the meeting page's reading column.
    func meetingColumn() -> some View {
        frame(maxWidth: meetingColumnWidth, alignment: .leading).frame(maxWidth: .infinity, alignment: .center)
    }
}

/// A full meeting page: back, actions and neighbours on top, then the title,
/// date, people and folder chips, and the notes / transcript / summary tabs. Presentation only.
struct MeetingPageView<Menu: View, Notice: View>: View {
    let record: MeetingRecord
    @Binding var title: String
    @Binding var notes: String
    @Binding var tab: MeetingDocumentTab
    let storageProblem: Bool
    let rename: (String, String) -> Void
    let folders: MeetingFolderActions
    let audio: MeetingAudioControl?
    let back: () -> Void
    let previous: (() -> Void)?
    let next: (() -> Void)?
    /// Lets an offscreen render show a hovered passage. The app leaves it nil.
    var hoveredPassage: Int? = nil
    /// True while this meeting is being worked on. Names cannot be saved then, so every name control says so.
    var processing = false
    @ViewBuilder var menu: Menu
    @ViewBuilder var notice: Notice
    @State private var naming = false

    private var live: Bool { record.status == .recording || record.status == .paused }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            VStack(alignment: .leading, spacing: 12) {
                TextField("Meeting title", text: $title, axis: .vertical)
                    .textFieldStyle(.plain).font(WFont.documentTitle(32)).foregroundStyle(W.ink)
                    .accessibilityLabel("Meeting title")
                HStack(spacing: 8) {
                    chip(dateChip)
                    if !record.speakers.isEmpty {
                        Button { naming = true } label: { chip(peopleChip, symbol: "person.2") }
                            .buttonStyle(.plain).disabled(processing).opacity(processing ? 0.6 : 1)
                            .help(processing ? namesLockedNote : "Name speakers").accessibilityLabel("People: \(peopleChip)")
                            .popover(isPresented: $naming, arrowEdge: .bottom) { MeetingSpeakerEditor(record: record, rename: rename, locked: processing) { naming = false } }
                    }
                    SwiftUI.Menu { MeetingFolderMenu(record: record, folders: folders) } label: {
                        chip(record.folder ?? "Add to folder", symbol: record.folder == nil ? "folder.badge.plus" : "folder")
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .accessibilityLabel(record.folder.map { "Folder: \($0)" } ?? "Add to folder")
                    if processing || record.status != .ready && !live { MeetingStatusLabel(status: processing ? .processing : record.status) }
                }
                notice
            }
            .meetingColumn().padding(.top, 14)
            tabBar.padding(.top, 26)
            Group {
                switch tab {
                case .notes: personalNotes
                case .transcript: MeetingTranscriptView(record: record, rename: rename, audio: audio, hovered: hoveredPassage, namesLocked: processing)
                case .summary: MeetingSummaryView(record: record, audio: audio, processing: processing)
                }
            }
            .meetingColumn().padding(.top, 22)
        }
        // A new transcript can give a label to another voice, so an open name editor closes.
        .onChange(of: record.passages) { naming = false }
    }

    private var topBar: some View {
        let text = tabText
        return HStack(spacing: 6) {
            MeetingSquareButton(symbol: "chevron.left", help: "All meetings", action: back)
            Spacer(minLength: 12)
            // Opens the Mac's share sheet. Nothing leaves until a destination is chosen there.
            ShareLink(item: shareText(text), subject: Text(record.title)) { Label("Share", systemImage: "square.and.arrow.up") }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(text.isEmpty).opacity(text.isEmpty ? 0.45 : 1)
                .help(text.isEmpty ? "Nothing to share on this tab yet" : "Share \(tab.rawValue)")
            SwiftUI.Menu { menu } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .medium)).foregroundStyle(W.slate).frame(width: 30, height: 30)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Meeting actions")
            arrow("chevron.left", help: "Previous meeting", action: previous)
            arrow("chevron.right", help: "Next meeting", action: next)
        }
    }

    private func arrow(_ symbol: String, help: String, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(action == nil ? W.smoke.opacity(0.6) : W.slate)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(action == nil).help(help)
    }

    /// Share follows Copy: it takes what the open tab shows.
    private var tabText: String {
        switch tab {
        case .notes: record.notes
        case .transcript: record.transcriptText
        case .summary: record.summaryText
        }
    }
    private func shareText(_ text: String) -> String {
        "\(record.title)\n\(record.createdAt.formatted(date: .abbreviated, time: .shortened))\n\n\(text)"
    }

    private var peopleChip: String {
        let names = record.speakers.map(record.speakerName)
        return names.prefix(2).joined(separator: ", ") + (names.count > 2 ? " +\(names.count - 2)" : "")
    }

    private var dateChip: String {
        if Calendar.current.isDateInToday(record.createdAt) { return "Today" }
        let sameYear = Calendar.current.isDate(record.createdAt, equalTo: Date(), toGranularity: .year)
        return record.createdAt.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }

    private func chip(_ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11)) }
            Text(text).wUI(12.5).lineLimit(1)
        }
        .foregroundStyle(W.slate)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(W.line, lineWidth: 1))
        .contentShape(Rectangle())
    }

    private var tabBar: some View {
        HStack(spacing: 28) {
            ForEach(MeetingDocumentTab.allCases, id: \.self) { item in
                MeetingTabButton(title: item.rawValue, selected: tab == item,
                                 live: item == .transcript && record.status == .recording) { tab = item }
            }
            Spacer(minLength: 0)
        }
        .meetingColumn()
        // The rule runs to the panel's edges, as Flow's does (the panel pads its content by 36).
        .overlay(alignment: .bottom) { Rectangle().fill(W.line).frame(height: 1).padding(.horizontal, -36) }
    }

    private var personalNotes: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $notes)
                    .font(WFont.ui(14.5)).foregroundStyle(W.ink).lineSpacing(5)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 320)
                    .accessibilityLabel("Personal meeting notes")
                if notes.isEmpty {
                    Text("Add your thoughts, questions, or anything to follow up on…")
                        .wUI(14.5).foregroundStyle(W.smoke).padding(.top, 1).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: storageProblem ? "exclamationmark.circle" : "checkmark")
                Text(storageProblem ? "Not saved. Retry saving above." : "Saved on this Mac · separate from the transcript")
            }.font(WFont.ui(12)).foregroundStyle(W.slate)
        }
    }
}

/// Soft rounded-square icon button, as Flow's back button.
struct MeetingSquareButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(W.ink)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? W.sunk : W.mist))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.help(help).accessibilityLabel(help)
    }
}

/// The rounded bar at the top of the Transcript and Summary tabs: a caption at
/// left, then search, copy and any extra icons at right.
private struct MeetingTabHeader<Extra: View>: View {
    let symbol: String
    let caption: Text
    let searchPrompt: String
    @Binding var query: String
    let copyText: String
    @ViewBuilder var extra: Extra
    @State private var searching = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: searching ? "magnifyingglass" : symbol).font(.system(size: 13)).foregroundStyle(W.slate)
            if searching {
                TextField(searchPrompt, text: $query).textFieldStyle(.plain).font(WFont.ui(13.5)).foregroundStyle(W.ink)
                IconButton(symbol: "xmark", help: "Close search") { query = ""; searching = false }
            } else {
                caption.font(WFont.ui(11.5, .semibold)).tracking(0.7).textCase(.uppercase).foregroundStyle(W.slate)
                Spacer(minLength: 8)
                IconButton(symbol: "magnifyingglass", help: "Search") { searching = true }
            }
            IconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copyText, forType: .string)
                copied = true
            }
            .disabled(copyText.isEmpty)
            extra
        }
        .padding(.leading, 16).padding(.trailing, 8).frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(W.mist))
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}

/// One color per speaker for name labels, readable in both themes (4.5:1 or better).
enum MeetingSpeakerColor {
    private static let palette: [Color] = [
        W.dynamic(light: 0xB0601C, dark: 0xF0A867), // amber
        W.dynamic(light: 0x2A7F4F, dark: 0x6FCB93), // green
        W.dynamic(light: 0x8352BA, dark: 0xC29BEB), // violet
        W.dynamic(light: 0x2C68C6, dark: 0x82AAF2), // blue
        W.dynamic(light: 0xB23C6E, dark: 0xEE8FB5), // rose
        W.dynamic(light: 0x19736F, dark: 0x6CC8C6), // teal
    ]
    static func color(_ speaker: String, in record: MeetingRecord) -> Color {
        guard let index = record.speakers.firstIndex(of: speaker) else { return W.slate }
        return palette[index % palette.count]
    }
}

struct MeetingTranscriptView: View {
    let record: MeetingRecord
    let rename: (String, String) -> Void
    let audio: MeetingAudioControl?
    let namesLocked: Bool
    @State var hovered: Int?
    @State private var query = ""
    @State private var naming = false
    @State private var renamingRun: Int?
    @State private var source: MeetingPassage?
    @State private var width: CGFloat = 0

    init(record: MeetingRecord, rename: @escaping (String, String) -> Void, audio: MeetingAudioControl? = nil, hovered: Int? = nil, namesLocked: Bool = false) {
        self.record = record
        self.rename = rename
        self.audio = audio
        self.namesLocked = namesLocked
        _hovered = State(initialValue: hovered)
    }

    private var live: Bool { record.status == .recording || record.status == .paused }

    /// Consecutive passages by one speaker share one label. A search can leave
    /// gaps; a run stops there, so it never plays words it does not show.
    private var runs: [[MeetingPassage]] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let shown = needle.isEmpty ? record.passages : record.passages.filter {
            $0.text.localizedCaseInsensitiveContains(needle) || record.speakerName($0.speaker).localizedCaseInsensitiveContains(needle)
        }
        var result: [[MeetingPassage]] = []
        for passage in shown {
            if let last = result.last?.last, last.speaker == passage.speaker, last.id + 1 == passage.id { result[result.count - 1].append(passage) }
            else { result.append([passage]) }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MeetingTabHeader(symbol: "clock", caption: caption, searchPrompt: "Search transcript", query: $query, copyText: record.transcriptText) {
                IconButton(symbol: "person.badge.plus", help: namesLocked ? namesLockedNote : "Name speakers") { naming = true }
                    .disabled(record.speakers.isEmpty || namesLocked)
                    .popover(isPresented: $naming, arrowEdge: .bottom) { MeetingSpeakerEditor(record: record, rename: rename, locked: namesLocked) { naming = false } }
            }
            if record.passages.isEmpty {
                Text(live ? "When you stop, Whisplet transcribes the recording and labels each speaker on this Mac. Keep notes in My thoughts meanwhile."
                          : "Your recording is kept on this Mac. The transcript appears here after processing.")
                    .wUI(13).foregroundStyle(W.slate).lineSpacing(4).padding(.horizontal, 4)
            } else {
                Text("Speaker labels are estimates. \(namesLocked ? namesLockedNote : "Click a name to rename that speaker.")")
                    .wUI(12).foregroundStyle(W.smoke).padding(.horizontal, 4)
                if runs.isEmpty {
                    Text("Nothing in this transcript matches “\(query)”.").wUI(13.5).foregroundStyle(W.slate).padding(.top, 8)
                }
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(runs, id: \.first!.id) { run in runView(run) }
                }
                .padding(.top, 6)
            }
        }
        .measureContainerWidth()
        .onPreferenceChange(ContainerWidthKey.self) { width = $0 }
        .onChange(of: record.passages) { naming = false; renamingRun = nil; source = nil }
    }

    private var caption: Text {
        guard !record.passages.isEmpty else {
            return Text(live ? "Recording · " : "No transcript yet · ") + Text(MeetingLibrary.clock(record.duration))
        }
        let count = record.speakers.count
        return Text("\(count) \(count == 1 ? "speaker" : "speakers") · \(MeetingLibrary.clock(record.duration))")
    }

    private func runView(_ run: [MeetingPassage]) -> some View {
        let head = run[0]
        let shownTime = run.first { $0.id == hovered || $0.id == source?.id }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { if !head.speaker.isEmpty { renamingRun = head.id } } label: {
                    Text(record.speakerName(head.speaker)).wUI(13.5, .medium)
                        .foregroundStyle(MeetingSpeakerColor.color(head.speaker, in: record))
                }
                .buttonStyle(.plain).disabled(namesLocked)
                .help(head.speaker.isEmpty ? "" : namesLocked ? namesLockedNote : "Rename this speaker")
                .popover(isPresented: Binding(get: { renamingRun == head.id }, set: { if !$0 { renamingRun = nil } }), arrowEdge: .bottom) {
                    MeetingSpeakerRename(record: record, speaker: head.speaker, rename: rename, locked: namesLocked) { renamingRun = nil }
                }
                if let audio { MeetingPlayButton(passages: run, speaker: record.speakerName(head.speaker), audio: audio) }
                if let passage = shownTime {
                    Button { source = passage } label: {
                        Text(MeetingLibrary.clock(passage.start)).wUI(12).monospacedDigit().foregroundStyle(W.smoke)
                    }
                    .buttonStyle(.plain).help("Show the original passage")
                    .popover(item: Binding(get: { source?.id == passage.id ? source : nil }, set: { source = $0 })) { MeetingPassagePopover(record: record, passage: $0, audio: audio) }
                }
            }
            .frame(height: 18)
            ForEach(run) { passage in
                HStack(spacing: 12) {
                    Text(passage.text).wUI(14.5).foregroundStyle(W.ink).lineSpacing(4).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 9).padding(.horizontal, 14)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(head.speaker.isEmpty ? W.mist : MeetingSpeakerColor.color(head.speaker, in: record).opacity(0.09)))
                        .frame(maxWidth: width > 0 ? width * 0.75 : 640, alignment: .leading)
                    Spacer(minLength: 0)
                    IconButton(symbol: "doc.on.doc", help: "Copy passage") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(passage.text, forType: .string)
                    }
                    .opacity(hovered == passage.id ? 1 : 0)
                }
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { hovered = passage.id } else if hovered == passage.id { hovered = nil }
                }
            }
        }
    }
}

/// The exact words behind a timestamp, with the audio they came from.
private struct MeetingPassagePopover: View {
    let record: MeetingRecord
    let passage: MeetingPassage
    let audio: MeetingAudioControl?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("\(record.speakerName(passage.speaker)) · \(MeetingRecord.timestamp(passage.start))")
                    .wUI(13, .semibold).foregroundStyle(W.slate)
                if let audio { MeetingPlayButton(passages: [passage], speaker: record.speakerName(passage.speaker), audio: audio) }
            }
            Text(passage.text).wUI(13.5).foregroundStyle(W.ink).lineSpacing(5).textSelection(.enabled)
            Text("Original transcript").wUI(12).foregroundStyle(W.slate)
        }.padding(24).frame(width: 420, alignment: .leading)
    }
}

/// "Name speakers": one field per speaker, stored in the meeting's manual names.
struct MeetingSpeakerEditor: View {
    let record: MeetingRecord
    let rename: (String, String) -> Void
    var locked = false
    let done: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Name speakers").wUI(16, .semibold).foregroundStyle(W.ink)
            Text(locked ? namesLockedNote : "Names apply to every passage from that speaker in this meeting.").wUI(12.5).foregroundStyle(W.slate)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(record.speakers, id: \.self) { speaker in
                HStack(spacing: 12) {
                    Text("Speaker \((record.speakers.firstIndex(of: speaker) ?? 0) + 1)")
                        .wUI(13, .medium).foregroundStyle(MeetingSpeakerColor.color(speaker, in: record))
                        .frame(width: 76, alignment: .leading)
                    TextField("Name", text: Binding(get: { record.speakerNames[speaker] ?? "" }, set: { rename(speaker, $0) }))
                        .textFieldStyle(.roundedBorder).font(WFont.ui(13.5)).disabled(locked)
                }
            }
            HStack { Spacer(); Button("Done", action: done).buttonStyle(PrimaryButtonStyle()) }
        }.padding(22).frame(width: 340)
    }
}

/// Renames one speaker from its label.
private struct MeetingSpeakerRename: View {
    let record: MeetingRecord
    let speaker: String
    let rename: (String, String) -> Void
    let locked: Bool
    let done: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Name Speaker \((record.speakers.firstIndex(of: speaker) ?? 0) + 1)").wUI(13, .semibold).foregroundStyle(W.ink)
            TextField("Name", text: Binding(get: { record.speakerNames[speaker] ?? "" }, set: { rename(speaker, $0) }))
                .textFieldStyle(.roundedBorder).font(WFont.ui(13.5)).onSubmit(done).disabled(locked)
            Text(locked ? namesLockedNote : "Applies to all of this speaker’s passages.").wUI(12).foregroundStyle(W.slate)
        }.padding(18).frame(width: 260)
    }
}

struct MeetingSummaryView: View {
    let record: MeetingRecord
    var audio: MeetingAudioControl? = nil
    var processing = false
    @State private var query = ""
    @State private var evidence: MeetingPassage?
    @State private var about = false

    private var readMinutes: Int {
        let words = record.summaryText.split(whereSeparator: \.isWhitespace).count
        return max(1, Int((Double(words) / 200).rounded(.up)))
    }

    private func shown(_ section: MeetingClaim.Section) -> [MeetingClaim] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return record.claims.filter { $0.section == section && (needle.isEmpty || $0.text.localizedCaseInsensitiveContains(needle)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if record.claims.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "doc.text").font(.system(size: 24, weight: .light)).foregroundStyle(W.slate)
                    Text(processing ? "Putting the meeting together" : "No summary yet").wUI(18, .semibold).foregroundStyle(W.ink)
                    Text(processing ? "Your transcript and notes stay available while Whisplet works on this Mac."
                         : "The summary is a draft of selected transcript passages. Generate it from the … menu after transcription.")
                        .wUI(13.5).foregroundStyle(W.slate).lineSpacing(5).frame(maxWidth: 480, alignment: .leading)
                }.padding(.vertical, 28)
            } else {
                MeetingTabHeader(symbol: "lightbulb", caption: Text("\(readMinutes) min read"), searchPrompt: "Search summary", query: $query, copyText: record.summaryText) { EmptyView() }
                HStack(spacing: 6) {
                    Text("Experimental summary. It can miss decisions; check important details against the transcript.")
                        .wUI(12).foregroundStyle(W.smoke).lineLimit(1).truncationMode(.tail)
                    Button { about = true } label: { Image(systemName: "info.circle").font(.system(size: 12)).foregroundStyle(W.smoke) }
                        .buttonStyle(.plain).help("About this experimental summary")
                        .popover(isPresented: $about) {
                            Text("This experimental summary uses original transcript excerpts. It can omit or miscategorize decisions and actions. Speaker labels may also need correction. Owners and deadlines are included only when their words appear in the source. Review the full transcript before relying on the draft.")
                                .font(WFont.ui(13.5)).foregroundStyle(W.ink).lineSpacing(5).padding(24).frame(width: 370)
                        }
                }
                .padding(.horizontal, 4)
                VStack(alignment: .leading, spacing: 26) {
                    let overview = shown(.overview)
                    if !overview.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(overview) { claim in line(claim) }
                        }
                    }
                    ForEach(MeetingClaim.Section.allCases.filter { $0 != .overview && !shown($0).isEmpty }, id: \.self) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title).wUI(14.5, .semibold).foregroundStyle(W.ink)
                            ForEach(shown(section)) { claim in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text("•").wUI(14.5).foregroundStyle(W.ink)
                                    line(claim)
                                }
                                .padding(.leading, 6)
                            }
                        }
                    }
                }
                .padding(.top, 10)
            }
        }
        .onChange(of: record.passages) { evidence = nil }
        .popover(item: $evidence) { MeetingPassagePopover(record: record, passage: $0, audio: audio) }
    }

    /// The claim with owner and due inline, speaker names in their color, and
    /// the cited passages as quiet timestamp links.
    private func line(_ claim: MeetingClaim) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            (Text(colored(claim.text))
             + Text(claim.owner.flatMap { $0.isEmpty ? nil : "  ·  Owner: \($0)" } ?? "").foregroundColor(W.slate)
             + Text(claim.deadline.flatMap { $0.isEmpty ? nil : "  ·  Due: \($0)" } ?? "").foregroundColor(W.slate))
                .font(WFont.ui(14.5)).foregroundStyle(W.ink).lineSpacing(9).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(claim.evidence, id: \.self) { id in
                if let passage = record.passages.first(where: { $0.id == id }) {
                    Button { evidence = passage } label: {
                        Text(MeetingLibrary.clock(passage.start)).wUI(12).monospacedDigit().foregroundStyle(W.accent)
                    }
                    .buttonStyle(.plain).help("Read the original transcript passage")
                }
            }
        }
    }

    private func colored(_ text: String) -> AttributedString {
        var value = AttributedString(text)
        for speaker in record.speakers {
            let name = record.speakerName(speaker)
            guard name.count > 1 else { continue }
            var search = value.startIndex..<value.endIndex
            while let found = value[search].range(of: name) {
                value[found].swiftUI.foregroundColor = MeetingSpeakerColor.color(speaker, in: record)
                search = found.upperBound..<value.endIndex
            }
        }
        return value
    }
}
