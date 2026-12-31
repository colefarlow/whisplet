import SwiftUI

/// Home's compact look at Meetings: what is next on this Mac's calendar, or the
/// last few meetings saved here. It never asks for calendar access, joins a call,
/// or records without a press of Record.
struct HomeMeetingsCard: View {
    @Environment(AppState.self) private var state
    @State private var calendar = UpcomingMeetingsReader()
    @State private var tab = Tab.today
    @State private var connectHovered = false
    @State private var hoveredEvent: String?
    @FocusState private var focusedEvent: String?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private enum Tab: String, CaseIterable { case today = "Today", past = "Past" }
    private static let limit = 3
    private static let amber = W.dynamic(light: 0xE8A93C, dark: 0xD6A04A)
    private static let lilac = W.dynamic(light: 0xECE5F7, dark: 0x372F48)
    private static let lilacInk = W.dynamic(light: 0x6A4E9E, dark: 0xC9B8EC)
    private static let ivory = W.dynamic(light: 0xFFFEFB, dark: 0x453E36)
    private static let pastels = [W.dynamic(light: 0xFADCC8, dark: 0x5A3D2C), W.dynamic(light: 0xCFE8D5, dark: 0x2F4A39),
                                  W.dynamic(light: 0xCFE0F7, dark: 0x2D4160), W.dynamic(light: 0xE2D8F3, dark: 0x463A5E)]
    private var meetings: MeetingController { state.meetings }
    private var canStart: Bool { !meetings.busy && !state.coordinator.phase.isBusy && !state.pronunciation.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                tabs
                Spacer(minLength: 8)
                Button(action: openSetup) {
                    Label("Start", systemImage: "record.circle").font(WFont.home(13, .medium)).foregroundStyle(W.ink)
                        .padding(.horizontal, 14).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Self.ivory))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(W.line, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize()
                .disabled(!canStart).opacity(canStart ? 1 : 0.45)
                .help(canStart ? "Set up a recording in Meetings. Nothing is recorded yet." : "Available when Whisplet finishes what it is doing.")
                .accessibilityLabel("Set up a meeting recording")
            }
            if tab == .today { today } else { past }
            Button(action: openLibrary) {
                HStack(spacing: 4) { Text("See all"); Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium)) }
                    .font(WFont.home(13, .medium)).foregroundStyle(W.slate)
                    .padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("See all meetings")
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(W.mist))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(W.line, lineWidth: 1).allowsHitTesting(false))
        .accessibilityElement(children: .contain).accessibilityLabel("Meetings")
        .onAppear { calendar.refresh() }
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { item in
                Button { tab = item } label: {
                    Text(item.rawValue).font(WFont.home(13, .medium)).foregroundStyle(tab == item ? W.ink : W.slate)
                        .padding(.horizontal, 14).frame(height: 26)
                        .background {
                            if tab == item {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Self.ivory)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(3).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(W.sunk))
    }

    @ViewBuilder private var today: some View {
        if calendar.access == .allowed {
            let events = calendar.meetings
            // Redrawn each minute, so finished meetings leave.
            TimelineView(.everyMinute) { context in
                let days = MeetingCalendar.days(events, now: context.date)
                let current = days.first?.meetings ?? []
                // With today clear, the next day that has a meeting stands in.
                let shown = current.isEmpty ? days.dropFirst().first?.meetings ?? [] : current
                VStack(alignment: .leading, spacing: 0) {
                    if shown.isEmpty {
                        row(bar: Self.amber, title: "Your calendar is clear", detail: "Nothing scheduled in the next week") { calendarTile } trailing: { EmptyView() }
                    }
                    ForEach(shown.prefix(Self.limit)) { event in
                        eventRow(event, day: current.isEmpty ? "Up next, \(event.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) · " : "")
                    }
                    if shown.count > Self.limit {
                        Text("\(shown.count - Self.limit) more in Meetings").font(WFont.home(12)).foregroundStyle(W.slate).padding(.horizontal, 8)
                    }
                }
            }
        } else {
            // Access is only ever requested in Meetings, never from here.
            Button(action: openLibrary) {
                row(bar: Self.amber, title: calendar.access == .denied ? "Calendar access is off" : "Connect your calendar",
                    detail: calendar.access == .denied ? "Turn it on from Meetings" : "See upcoming meetings here") { calendarTile } trailing: {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(W.slate).padding(.trailing, 6)
                }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(connectHovered ? W.sunk : .clear))
            }
            .buttonStyle(.plain).onHover { connectHovered = $0 }
            .help("Open Meetings to choose. Your calendar is only ever read.")
        }
    }

    private func eventRow(_ event: CalendarMeeting, day: String) -> some View {
        let tint = event.color.map { Color(rgb: $0) } ?? W.accent
        let initials = event.guests.map { String(MeetingCalendar.initials($0).prefix(1)) }.filter { !$0.isEmpty }.prefix(3)
        let more = event.guests.count + event.unnamedGuests - initials.count
        let revealed = hoveredEvent == event.id || focusedEvent == event.id || voiceOver
        return row(bar: tint, title: event.title, detail: day + MeetingCalendar.timeRange(event)) {
            if initials.isEmpty { calendarTile } else { guestTile(Array(initials) + (more > 0 ? [more > 9 ? "9+" : "+\(more)"] : [])) }
        } trailing: {
            // Keeps its place while hidden, so the title never moves.
            startButton(event).buttonStyle(SecondaryButtonStyle()).fixedSize()
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.ivory))
                .focused($focusedEvent, equals: event.id)
                .opacity(revealed ? 1 : 0).allowsHitTesting(revealed).accessibilityHidden(false)
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hoveredEvent == event.id ? W.sunk : .clear))
        .onHover { inside in
            if inside { hoveredEvent = event.id } else if hoveredEvent == event.id { hoveredEvent = nil }
        }
    }

    private var calendarTile: some View {
        Image(systemName: "calendar").font(.system(size: 15, weight: .medium)).foregroundStyle(Self.lilacInk)
            .frame(width: 36, height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.lilac)).accessibilityHidden(true)
    }

    /// Up to four pastel squares, two by two: one initial per guest, then how many more.
    private func guestTile(_ cells: [String]) -> some View {
        let size: CGFloat = cells.count == 1 ? 36 : 17
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { first in
                HStack(spacing: 2) {
                    ForEach(first..<min(first + 2, cells.count), id: \.self) { index in
                        Text(cells[index]).font(WFont.home(cells.count == 1 ? 14 : 9, .semibold)).foregroundStyle(W.ink)
                            .frame(width: size, height: size)
                            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Self.pastels[index]))
                    }
                }
            }
        }
        .frame(width: 36, height: 36).accessibilityHidden(true)
    }

    /// The one row shape in this card: a color bar, a tile, two lines, then an action.
    private func row(bar: Color, title: String, detail: String, @ViewBuilder tile: () -> some View,
                     @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            Capsule().fill(bar).frame(width: 4, height: 36)
            tile()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(WFont.home(14, .medium)).foregroundStyle(W.ink).truncationMode(.tail).help(title)
                Text(detail).font(WFont.home(12)).foregroundStyle(W.slate)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.horizontal, 8).frame(minHeight: 56).contentShape(Rectangle())
    }

    /// Record appears only when everything is in place. Online meetings and missing
    /// setup go to Meetings, where the choices are explained.
    @ViewBuilder private func startButton(_ event: CalendarMeeting) -> some View {
        if event.link != nil {
            Button("Join or start", action: openLibrary).help("Choose in Meetings. Nothing is joined or recorded yet.")
                .accessibilityLabel("Join or start \(event.title) in Meetings")
        } else if !state.hasMicrophoneAccess || !meetings.speakerModelReady {
            Button("Set up", action: openLibrary).help("Finish setting up recording in Meetings. Nothing is recorded yet.")
                .accessibilityLabel("Set up recording for \(event.title) in Meetings")
        } else {
            Button { start(event) } label: { Label("Record", systemImage: "record.circle") }
                .disabled(!canStart).opacity(canStart ? 1 : 0.45)
                .help("Start recording this meeting in person. Let everyone know first.")
                .accessibilityLabel("Start recording \(event.title)")
        }
    }

    @ViewBuilder private var past: some View {
        let records = meetings.store.meetings.sorted { $0.createdAt > $1.createdAt }.prefix(Self.limit)
        VStack(alignment: .leading, spacing: 0) {
            if records.isEmpty {
                row(bar: W.line, title: "No meetings yet", detail: "Meetings you record or import appear here") { calendarTile } trailing: { EmptyView() }
            }
            ForEach(records) { record in
                Button { open(record.id) } label: {
                    row(bar: W.line, title: record.title,
                        detail: "\(record.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(meetingDuration(record.duration))") {
                        MeetingSpeakerTile(record: record)
                    } trailing: {
                        if record.status != .ready { MeetingStatusLabel(status: record.status) }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Straight to the New meeting form. Recording still waits for its own button there.
    private func openSetup() {
        guard canStart else { return }
        state.meetingSetupRequested = true
        openLibrary()
    }

    private func openLibrary() {
        state.meetingPageOpen = false
        state.show(.meetings)
    }

    private func open(_ id: UUID) {
        meetings.selectedID = id
        state.meetingPageOpen = true
        state.show(.meetings)
    }

    private func start(_ event: CalendarMeeting) {
        guard canStart else { return }
        Task {
            await state.startMeeting(mode: .inPerson, title: event.title)
            // If it could not start, Meetings shows why.
            if meetings.ownsCapture, let id = meetings.current?.id { open(id) } else { openLibrary() }
        }
    }
}

/// Totals from the meetings saved on this Mac. Anything without audio is left out.
struct MeetingInsightsCard: View {
    let records: [MeetingRecord]
    static func measured(_ records: [MeetingRecord]) -> [MeetingRecord] { records.filter { $0.duration > 0 } }

    var body: some View {
        let month = records.filter { Calendar.current.isDate($0.createdAt, equalTo: Date(), toGranularity: .month) }
        MistCard(radius: 20, padding: 22) {
            VStack(alignment: .leading, spacing: 14) {
                MonoLabel(text: "Meetings")
                HStack(alignment: .top, spacing: 44) {
                    stat("\(records.count)", records.count == 1 ? "meeting" : "meetings")
                    stat(length(records), "recorded")
                    stat("\(month.count)", "this month")
                }
                Text("Counted from recordings and imports saved on this Mac.").wUI(13.5).foregroundStyle(W.slate)
            }
        }
    }

    private func length(_ records: [MeetingRecord]) -> String {
        let seconds = records.reduce(0) { $0 + $1.duration }
        guard seconds >= 3600 else { return meetingDuration(seconds) }
        return "\((seconds / 3600).formatted(.number.precision(.fractionLength(0...1)))) hr"
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(WFont.documentTitle(28)).foregroundStyle(W.ink).lineLimit(1)
            Text(label).wUI(12.5).foregroundStyle(W.slate)
        }
        .accessibilityElement(children: .combine)
    }
}
