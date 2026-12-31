import SwiftUI

/// Presentation-only meeting views. Inputs are values and explicit actions so
/// layouts can be rendered offscreen without starting capture or touching stores.
struct MeetingStatusLabel: View {
    let status: MeetingStatus
    private var title: String {
        switch status {
        case .starting: "Starting"
        case .recording: "Recording"
        case .paused: "Paused"
        case .processing: "Processing"
        case .ready: "Saved"
        case .interrupted: "Recording saved"
        case .failed: "Needs attention"
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            if status == .recording {
                Circle().fill(Color.red).frame(width: 6, height: 6)
            }
            Text(title).wUI(12, .medium)
        }
        .foregroundStyle(status == .recording ? W.ink : W.slate)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Capsule().fill(W.mist))
    }
}

enum MeetingLibraryTab: String, CaseIterable {
    case past = "Past notes", folders = "Folders"
}

/// One underlined tab, shared by the library and the meeting page.
struct MeetingTabButton: View {
    let title: String
    let selected: Bool
    var live = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if live { MeetingLiveWave(barCount: 4, height: 10) }
                Text(title).font(WFont.ui(14, selected ? .medium : .regular))
            }
            .foregroundStyle(selected ? W.ink : W.slate)
            .padding(.bottom, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(selected ? W.ink : .clear).frame(height: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Today and tomorrow from this Mac's calendar, with the later days under "Show
/// more". Before access is granted it offers "Show my calendar" instead.
struct UpcomingMeetingsBlock: View {
    let access: UpcomingMeetingsReader.Access
    let near: [MeetingCalendar.Day]
    let later: [MeetingCalendar.Day]
    var problem: String?
    let canStart: Bool
    let allow: () -> Void
    let openPrivacySettings: () -> Void
    let refresh: () -> Void
    let start: (CalendarMeeting) -> Void
    let join: (URL) -> Void
    let joinAndStart: (CalendarMeeting) -> Void
    @State private var showingLater = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if access == .allowed { calendarDays } else { invitation }
            if let problem {
                Text(problem).wUI(12.5).foregroundStyle(W.slate).textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
    }

    @ViewBuilder private var calendarDays: some View {
        ForEach(near + (showingLater ? later : []), id: \.title) { day in
            HStack(spacing: 8) {
                Text(day.title).wUI(11.5, .semibold, tracking: 0.06).foregroundStyle(W.slate).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if day.isToday { IconButton(symbol: "arrow.clockwise", help: "Refresh calendar", action: refresh) }
            }
            .frame(minHeight: 28)
            .padding(.leading, 10).padding(.top, day.isToday ? 4 : 10).padding(.bottom, 2)
            if day.meetings.isEmpty {
                Text(day.isToday ? "No more meetings today" : "Nothing scheduled").wUI(13.5).foregroundStyle(W.slate)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }
            ForEach(day.meetings) { meeting in
                // Collapsing brings the New meeting form above back into view.
                UpcomingMeetingRow(meeting: meeting, canStart: canStart,
                                   start: { showingLater = false; start(meeting) }, join: join,
                                   joinAndStart: { showingLater = false; joinAndStart(meeting) })
            }
        }
        if !later.isEmpty {
            Button { showingLater.toggle() } label: {
                Label(showingLater ? "Show less" : "Show more", systemImage: showingLater ? "chevron.up" : "chevron.down")
                    .font(WFont.ui(13, .medium)).foregroundStyle(W.slate)
                    .padding(.horizontal, 10).frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.top, 4)
            .help(showingLater ? "Show only today and tomorrow" : "Show the rest of the next six days")
        }
    }

    private var invitation: some View {
        HStack(spacing: 14) {
            Image(systemName: "calendar").font(.system(size: 15)).foregroundStyle(W.slate)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(W.sunk))
            VStack(alignment: .leading, spacing: 3) {
                Text("See your upcoming meetings").wUI(14, .medium).foregroundStyle(W.ink)
                Text("Optional. From this Mac’s Calendar, including Google calendars added in System Settings. Read only, and you can record without it.")
                    .wUI(12.5).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            if access == .denied {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Calendar access is off.").wUI(12.5).foregroundStyle(W.slate)
                    Button("Open Privacy Settings", action: openPrivacySettings)
                        .buttonStyle(.plain).font(WFont.ui(12.5, .medium)).foregroundStyle(W.accent)
                }
                .fixedSize()
            } else {
                Button("Show my calendar", action: allow).buttonStyle(PrimaryButtonStyle()).fixedSize()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
    }
}

private struct UpcomingMeetingRow: View {
    let meeting: CalendarMeeting
    let canStart: Bool
    let start: () -> Void
    let join: (URL) -> Void
    let joinAndStart: () -> Void
    @State private var hovered = false
    @State private var showingGuests = false
    private var tint: Color { meeting.color.map { Color(rgb: $0) } ?? W.slate }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { summary; actions }
                VStack(alignment: .leading, spacing: 8) { summary; actions.padding(.leading, 48) }
            }
            if showingGuests { guestNames.padding(.leading, 48) }
        }
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovered ? W.sunk : .clear))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(meeting.title), \(MeetingCalendar.timeRange(meeting))")
    }

    private var summary: some View {
        HStack(spacing: 14) {
            Text(String(meeting.title.first(where: { $0.isLetter || $0.isNumber }) ?? "#").uppercased())
                .font(WFont.documentTitle(17)).foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.18)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(meeting.title).wUI(14).foregroundStyle(W.ink).lineLimit(1).truncationMode(.tail).help(meeting.title)
                Text(MeetingCalendar.timeRange(meeting)).wUI(12).foregroundStyle(W.slate).lineLimit(1)
            }
            // A long title truncates; it never decides whether the buttons fit.
            .frame(minWidth: 120, idealWidth: 180, maxWidth: .infinity, alignment: .leading)
            if meeting.guests.count + meeting.unnamedGuests > 0 { guestButton }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let link = meeting.link {
                Button { join(link) } label: { Label("Join", systemImage: "video") }
                    .help("Open the meeting link. Nothing is recorded.")
                Button(action: joinAndStart) { Label("Join + Start", systemImage: "headphones") }
                    .disabled(!canStart).opacity(canStart ? 1 : 0.45)
                    .help("Set up an online recording. Nothing is recorded until you press Start recording.")
            }
            Button(action: start) { Label(meeting.link == nil ? "Start" : "Start in person", systemImage: "record.circle") }
                .disabled(!canStart).opacity(canStart ? 1 : 0.45)
                .help("Start recording this meeting in person")
        }
        .buttonStyle(RowButtonStyle()).fixedSize()
    }

    private var guestButton: some View {
        let shown = meeting.guests.prefix(3)
        let rest = meeting.guests.count + meeting.unnamedGuests - shown.count
        return Button { showingGuests.toggle() } label: {
            HStack(spacing: -7) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, name in
                    bubble(MeetingCalendar.initials(name), color: GuestTint.color(name))
                }
                if rest > 0 { bubble(shown.isEmpty ? "\(rest)" : "+\(rest)", color: W.slate) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize()
        .help(showingGuests ? "Hide who is invited" : "Show who is invited")
        .accessibilityLabel("\(meeting.guests.count + meeting.unnamedGuests) invited")
        .accessibilityValue(showingGuests ? "Names shown" : "Names hidden")
    }

    private func bubble(_ text: String, color: Color) -> some View {
        Text(text.isEmpty ? "?" : text).font(WFont.ui(10, .semibold)).foregroundStyle(color)
            .frame(width: 26, height: 26)
            .background(Circle().fill(color.opacity(0.18)).background(Circle().fill(W.card)))
            .padding(2).background(Circle().fill(hovered ? W.sunk : W.mist)).padding(-2)
    }

    private var guestNames: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(Array(meeting.guests.enumerated()), id: \.offset) { _, name in
                Text(name).wUI(12.5).foregroundStyle(W.ink).lineLimit(1).help(name)
            }
            if meeting.unnamedGuests > 0 {
                Text("\(meeting.unnamedGuests) without a name").wUI(12.5).foregroundStyle(W.slate)
            }
        }
        .padding(.bottom, 4)
    }
}

/// Soft, steady colors for guest initials: the same name always gets the same one.
private enum GuestTint {
    private static let palette = [
        W.dynamic(light: 0xB0601C, dark: 0xF0A867), W.dynamic(light: 0x2A7F4F, dark: 0x6FCB93),
        W.dynamic(light: 0x8352BA, dark: 0xC29BEB), W.dynamic(light: 0x2C68C6, dark: 0x82AAF2),
    ]
    static func color(_ name: String) -> Color { palette[name.utf8.reduce(0) { $0 + Int($1) } % palette.count] }
}

/// A compact card-colored button for rows inside the mist calendar block.
private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return configuration.label
            .font(WFont.ui(13, .medium)).foregroundStyle(W.ink)
            .padding(.vertical, 6).padding(.horizontal, 12)
            .background(shape.fill(W.card).padding(1).background(shape.fill(W.line)))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// "Past notes" and "Folders" with search, import and Start beside the tabs.
struct MeetingLibraryBar: View {
    @Binding var tab: MeetingLibraryTab
    @Binding var query: String
    let canSearch: Bool
    let canStart: Bool
    let start: () -> Void
    let importAudio: () -> Void
    @State private var searching = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 24) {
            ForEach(MeetingLibraryTab.allCases, id: \.self) { item in
                MeetingTabButton(title: item.rawValue, selected: tab == item) { tab = item }
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                if searching {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(W.slate)
                        TextField("Search meetings", text: $query).textFieldStyle(.plain).font(WFont.ui(13))
                            .frame(minWidth: 80, maxWidth: 200).focused($focused).onAppear { focused = query.isEmpty }
                        IconButton(symbol: "xmark", help: "Close search") { query = ""; searching = false }
                    }
                    .padding(.leading, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(W.mist))
                } else {
                    IconButton(symbol: "magnifyingglass", help: "Search titles, notes, people, transcripts and summaries") {
                        searching = true
                    }
                    .accessibilityLabel("Search meetings").disabled(!canSearch)
                }
                Group {
                    Button(action: importAudio) { Label("Import audio", systemImage: "square.and.arrow.down") }
                        .buttonStyle(SecondaryButtonStyle())
                    Button(action: start) { Label("Start", systemImage: "record.circle") }
                        .buttonStyle(PrimaryButtonStyle()).accessibilityLabel("Start meeting")
                }
                .fixedSize().disabled(!canStart).opacity(canStart ? 1 : 0.45)
            }
            .padding(.bottom, 8)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(W.line).frame(height: 1) }
        .onAppear { searching = !query.isEmpty }
    }
}

/// The library under its tabs: meetings by day, or folders of them.
struct MeetingLibraryView: View {
    let records: [MeetingRecord]
    let tab: MeetingLibraryTab
    let query: String
    @Binding var folder: String?
    /// The meeting last opened, previewed until the pointer picks another.
    let recent: UUID?
    let folders: MeetingFolderActions
    let canDelete: (UUID) -> Bool
    let delete: (MeetingRecord) -> Void
    let open: (UUID) -> Void

    var body: some View {
        let shown = MeetingLibrary.matching(records, query: query)
        if records.isEmpty {
            empty("waveform", "No meetings yet", "Start a meeting to record it here, or import an audio file. You can also drop a recording anywhere on this page.")
        } else if tab == .past {
            list(shown)
        } else if let folder, folders.names.contains(folder) {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    MeetingSquareButton(symbol: "chevron.left", help: "All folders") { self.folder = nil }
                    Text(folder).font(WFont.documentTitle(24)).foregroundStyle(W.ink).lineLimit(1)
                }
                list(shown.filter { $0.folder == folder })
            }
        } else if folders.names.isEmpty {
            empty("folder", "No folders yet", "Choose “Add to folder” on a meeting’s page, or right-click a meeting under Past notes.")
        } else {
            let groups = MeetingLibrary.folders(shown)
            if groups.isEmpty { noMatches }
            VStack(spacing: 2) {
                ForEach(groups, id: \.title) { group in
                    MeetingFolderRow(name: group.title, count: group.records.count) { folder = group.title }
                }
            }
            .padding(6).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(groups.isEmpty ? .clear : W.mist))
        }
    }

    @ViewBuilder private func list(_ shown: [MeetingRecord]) -> some View {
        if shown.isEmpty { noMatches }
        else { MeetingDayList(records: shown, recent: recent, folders: folders, canDelete: canDelete, delete: delete, open: open) }
    }

    private var noMatches: some View {
        Text("No meetings match “\(query.trimmingCharacters(in: .whitespaces))”.").wUI(13.5).foregroundStyle(W.slate)
    }

    private func empty(_ symbol: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(W.slate)
            Text(title).font(WFont.documentTitle(24)).foregroundStyle(W.ink)
            Text(detail).wUI(13.5).foregroundStyle(W.slate).lineSpacing(5).multilineTextAlignment(.center).frame(maxWidth: 400)
            Label("Saved on this Mac", systemImage: "internaldrive").font(WFont.ui(12)).foregroundStyle(W.smoke).padding(.top, 4)
        }
        .padding(.vertical, 48).frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
    }
}

/// Day headings over rounded lists. Where there is room, resting on a row
/// previews it at right; one click always opens the meeting.
private struct MeetingDayList: View {
    let records: [MeetingRecord]
    let recent: UUID?
    let folders: MeetingFolderActions
    let canDelete: (UUID) -> Bool
    let delete: (MeetingRecord) -> Void
    let open: (UUID) -> Void
    @State private var previewID: UUID?
    @State private var width: CGFloat = 0

    private var previewed: MeetingRecord? {
        guard width >= 720 else { return nil }
        return records.first { $0.id == previewID } ?? records.first { $0.id == recent } ?? records.max { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        let detail = previewed
        HStack(alignment: .top, spacing: 24) {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(MeetingLibrary.groups(records), id: \.title) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title).wUI(11.5, .semibold, tracking: 0.06).foregroundStyle(W.slate).padding(.horizontal, 10)
                        VStack(spacing: 2) {
                            ForEach(group.records) { record in
                                MeetingLibraryRow(record: record, selected: detail?.id == record.id,
                                                  preview: { previewID = record.id }, open: { open(record.id) })
                                    .contextMenu {
                                        MeetingFolderMenu(record: record, folders: folders)
                                        Divider()
                                        Button("Delete meeting", role: .destructive) { delete(record) }.disabled(!canDelete(record.id))
                                    }
                            }
                        }
                        .padding(6).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
                    }
                }
            }
            if let detail {
                MeetingInspector(record: detail) { open(detail.id) }
                    .frame(width: 280)
                    // Stays in view while a long list scrolls.
                    .visualEffect { content, proxy in
                        content.offset(y: max(0, 24 - proxy.frame(in: .scrollView).minY))
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .measureContainerWidth()
        .onPreferenceChange(ContainerWidthKey.self) { width = $0 }
    }
}

private struct MeetingFolderRow: View {
    let name: String
    let count: Int
    let open: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "folder").font(.system(size: 15)).foregroundStyle(W.slate).frame(width: 36, height: 36)
                Text(name).wUI(14).foregroundStyle(W.ink).lineLimit(1)
                Spacer(minLength: 12)
                Text("\(count) \(count == 1 ? "meeting" : "meetings")").wUI(12).foregroundStyle(W.slate)
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovered ? W.sunk : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
    }
}

private struct MeetingLibraryRow: View {
    let record: MeetingRecord
    let selected: Bool
    let preview: () -> Void
    let open: () -> Void
    @State private var hovered = false
    @FocusState private var focused: Bool
    private var live: Bool { record.status == .recording || record.status == .paused }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                MeetingSpeakerTile(record: record)
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.title).wUI(14).foregroundStyle(W.ink).lineLimit(1).truncationMode(.tail)
                    Text(record.createdAt.formatted(date: .omitted, time: .shortened)).wUI(12).foregroundStyle(W.slate)
                }
                Spacer(minLength: 12)
                trailing
            }
            .padding(.vertical, 8).padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected || hovered || live ? W.sunk : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .focused($focused).onChange(of: focused) { if focused { preview() } }
        .task(id: hovered) {
            // A short rest, so crossing rows on the way to the preview keeps it.
            guard hovered, (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
            preview()
        }
        .accessibilityLabel("\(record.title), \(record.createdAt.formatted(date: .abbreviated, time: .shortened))")
    }

    @ViewBuilder private var trailing: some View {
        switch record.status {
        case .recording, .paused:
            HStack(spacing: 10) {
                if record.status == .paused { Text("Paused").wUI(12).foregroundStyle(W.slate) }
                MeetingLiveWave(active: record.status == .recording)
                MeetingElapsed(duration: record.duration, running: record.status == .recording)
                    .font(WFont.ui(13.5, .medium)).foregroundStyle(record.status == .recording ? W.success : W.slate)
            }
        case .starting, .processing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(record.status == .starting ? "Starting" : "Processing").wUI(12).foregroundStyle(W.slate)
            }
        case .interrupted: Text("Not transcribed").wUI(12).foregroundStyle(W.slate)
        case .failed: Text("Needs attention").wUI(12).foregroundStyle(W.slate)
        case .ready: EmptyView()
        }
    }
}

/// A small moving waveform that says "recording now". It is an activity
/// indicator, not a level meter. Paused or reduced motion holds it still.
struct MeetingLiveWave: View {
    var active = true
    var barCount = 11
    var height: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let envelope: [Double] = [0.15, 0.3, 0.55, 0.85, 0.6, 1, 0.75, 0.9, 0.5, 0.3, 0.15]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !active || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<barCount, id: \.self) { index in
                    let shape = Self.envelope[index * Self.envelope.count / barCount]
                    let motion = active && !reduceMotion ? 0.45 + 0.55 * abs(sin(time * 4.2 + Double(index) * 0.8)) : 0.7
                    Capsule().fill(active ? W.success : W.smoke)
                        .frame(width: 2, height: active ? max(2, height * shape * motion) : 2)
                }
            }
            .frame(height: height)
        }
        .accessibilityHidden(true)
    }
}

/// The running meeting clock. The stored duration updates every few seconds,
/// so this counts on between updates (never more than six seconds ahead).
struct MeetingElapsed: View {
    let duration: Double
    let running: Bool
    @State private var anchor = Date()
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let extra = running ? min(6, max(0, context.date.timeIntervalSince(anchor))) : 0
            Text(MeetingLibrary.clock(duration + extra)).monospacedDigit()
        }
        .onChange(of: duration) { anchor = Date() }
        .onChange(of: running) { anchor = Date() }
    }
}

/// While a meeting records: a Stop pill with a green square, pause, and the
/// live clock. While it is prepared or processed: progress and Cancel.
struct MeetingCaptureBar: View {
    let record: MeetingRecord?
    let processing: Bool
    let progress: String
    let togglePause: () -> Void
    let stop: () -> Void
    let cancel: () -> Void
    private var capturing: Bool { record?.status == .recording || record?.status == .paused }
    private var paused: Bool { record?.status == .paused }

    var body: some View {
        if capturing {
            VStack(spacing: 10) {
                Text("Audio stays on this Mac. Let everyone know you’re recording.").wUI(12).foregroundStyle(W.slate)
                HStack(spacing: 10) {
                    Button(action: stop) {
                        HStack(spacing: 9) {
                            RoundedRectangle(cornerRadius: 3).fill(W.success).frame(width: 13, height: 13)
                            Text("Stop").wUI(14, .semibold).foregroundStyle(W.ink)
                        }
                        .padding(.horizontal, 18).frame(height: 42).pill()
                    }
                    .buttonStyle(.plain).help("Stop and transcribe")
                    Button(action: togglePause) {
                        Image(systemName: paused ? "play.fill" : "pause.fill").font(.system(size: 13)).foregroundStyle(W.ink)
                            .frame(width: 42, height: 42).pill()
                    }
                    .buttonStyle(.plain).help(paused ? "Resume meeting" : "Pause meeting")
                    Spacer(minLength: 12)
                    if paused { Text("Paused").wUI(12.5).foregroundStyle(W.slate) }
                    MeetingLiveWave(active: !paused)
                    MeetingElapsed(duration: record?.duration ?? 0, running: !paused)
                        .font(WFont.ui(15, .medium)).foregroundStyle(paused ? W.slate : W.success)
                }
            }
        } else {
            HStack(spacing: 14) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    Text(processing && record?.mode == .file ? "Transcribing your audio file"
                         : processing ? "Transcribing on this Mac" : "Preparing")
                        .wUI(13.5, .semibold).foregroundStyle(W.ink)
                    if !progress.isEmpty {
                        Text(progress).wUI(12.5).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                if record?.status != .starting {
                    Button("Cancel", action: cancel).buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(W.mist))
        }
    }
}

private extension View {
    func pill() -> some View {
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        // A 1pt ring made of two fills: the line color, then the card inset by 1pt.
        return background(shape.fill(W.card).padding(1).background(shape.fill(W.line))).contentShape(shape)
    }
}

extension View {
    /// Pins the capture bar under the meeting page, inside the content panel.
    func meetingDock() -> some View {
        meetingColumn()
            .padding(.horizontal, 36).padding(.top, 12).padding(.bottom, 18)
            .background(UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18, style: .continuous).fill(W.card))
    }
}

/// Sidebar card for a meeting that is recording while its page is not shown.
struct MeetingSidebarCard: View {
    let record: MeetingRecord
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 7) {
                Text(record.title).wUI(12.5, .medium).foregroundStyle(W.ink).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 8) {
                    MeetingLiveWave(active: record.status == .recording, barCount: 9, height: 12)
                    MeetingElapsed(duration: record.duration, running: record.status == .recording)
                        .font(WFont.ui(12.5, .medium)).foregroundStyle(record.status == .recording ? W.success : W.slate)
                    if record.status == .paused { Text("Paused").wUI(11.5).foregroundStyle(W.slate) }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(W.sunk))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Return to the meeting")
        .accessibilityLabel("Recording: \(record.title). Return to the meeting")
    }
}

struct MeetingCaptureForm: View {
    @Binding var mode: MeetingMode
    @Binding var headphones: Bool
    let microphoneReady: Bool
    let speakerReady: Bool
    let dictationBusy: Bool
    let start: () -> Void
    let chooseFile: () -> Void
    let setUp: () -> Void
    let allowMicrophone: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text("New meeting").font(WFont.documentTitle(25)).foregroundStyle(W.ink)
                Spacer()
                IconButton(symbol: "xmark", help: "Close new meeting", action: dismiss)
            }
            HStack(spacing: 12) {
                modeButton(.inPerson, title: "In person", detail: "Microphone", symbol: "person.2")
                modeButton(.remote, title: "Online", detail: "Microphone + computer audio", symbol: "headphones")
                modeButton(.file, title: "Audio file", detail: "A recording you already have", symbol: "waveform")
            }
            .fixedSize(horizontal: false, vertical: true)
            if mode == .remote {
                Toggle("I’m wearing headphones", isOn: $headphones)
                    .font(WFont.ui(14)).foregroundStyle(W.ink)
                    .toggleStyle(.checkbox)
                Text("Headphones keep the same voice from being recorded twice. Computer audio includes other apps, so close unrelated audio sources.")
                    .wUI(13).foregroundStyle(W.slate).lineSpacing(4)
            }
            HStack(spacing: 12) {
                if mode != .file && !microphoneReady {
                    Button("Allow microphone access", action: allowMicrophone).buttonStyle(PrimaryButtonStyle())
                } else if !speakerReady {
                    Button("Set up speaker model", action: setUp).buttonStyle(PrimaryButtonStyle()).disabled(dictationBusy)
                    Text("One-time download · 98 MB").wUI(12.5).foregroundStyle(W.slate)
                } else if mode == .file {
                    Button(action: chooseFile) {
                        Label("Choose audio file…", systemImage: "folder")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(dictationBusy).opacity(dictationBusy ? 0.45 : 1)
                    Text(dictationBusy ? "Finish your dictation first." : "Or drop a file on this page. Audio and video files both work.")
                        .wUI(12.5).foregroundStyle(W.slate)
                } else {
                    Button(action: start) {
                        Label("Start recording", systemImage: "record.circle")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(dictationBusy || (mode == .remote && !headphones))
                    .opacity(dictationBusy || (mode == .remote && !headphones) ? 0.45 : 1)
                    Text(dictationBusy ? "Finish your dictation first." : "Let everyone know you’re recording.")
                        .wUI(12.5).foregroundStyle(W.slate)
                }
            }
            DisclosureGroup {
                Text("Audio and notes stay on this Mac until you remove them. Meeting recordings do not follow dictation’s audio expiry setting. Online meetings may require macOS Screen & System Audio Recording access; no screen images are saved. An imported file is copied into Whisplet; the original is not changed. Speaker labels are estimates, with up to four voices per audio track.")
                    .wUI(12.5).foregroundStyle(W.slate).lineSpacing(4).padding(.top, 8)
            } label: {
                Label("Privacy & recording details", systemImage: "lock")
                    .font(WFont.ui(12.5)).foregroundStyle(W.slate)
            }
        }
        .padding(26)
        .background(RoundedRectangle(cornerRadius: 12).fill(W.mist))
    }

    private func modeButton(_ option: MeetingMode, title: String, detail: String, symbol: String) -> some View {
        Button { mode = option } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 21, weight: .light)).frame(width: 28)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).wUI(14.5, .semibold)
                    Text(detail).wUI(12).foregroundStyle(W.slate)
                }
                Spacer(minLength: 2)
                Image(systemName: mode == option ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(mode == option ? W.accent : W.slate)
            }
            .foregroundStyle(W.ink).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(mode == option ? W.card : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(mode == option ? W.accent : W.line, lineWidth: 1))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(mode == option ? .isSelected : [])
    }
}

func meetingDuration(_ seconds: Double) -> String {
    seconds >= 60 ? "\(Int(seconds / 60)) min" : "\(max(0, Int(seconds))) sec"
}
