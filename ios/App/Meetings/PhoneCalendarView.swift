import SwiftUI

/// The calendar above the phone's meeting library: what is next today, with the rest
/// of the week under "Show more". Read only. `start` runs only when Start is tapped.
struct PhoneCalendarView: View {
    let canStart: Bool
    let start: (CalendarMeeting) -> Void
    @State private var calendar = UpcomingMeetingsReader()
    @State private var expanded = false

    var body: some View {
        let events = calendar.meetings
        VStack(alignment: .leading, spacing: 0) {
            heading
            if calendar.access == .allowed {
                // Redrawn each minute, so finished meetings leave and midnight rolls over.
                TimelineView(.everyMinute) { context in
                    let days = MeetingCalendar.upcoming(events, now: context.date)
                    if expanded { agenda(days.near + days.later) }
                    else if let next = days.near.first?.meetings.first { upNext(next) }
                    else { PhoneCalendarStrip(title: "All set for the day", symbol: "checkmark.circle") }
                }
            } else { invitation }
            if let problem = calendar.problem {
                Text(problem).font(.footnote).foregroundStyle(PhoneMeetingInk.slate).padding(.horizontal, 15).padding(.top, 8)
            }
        }
        .foregroundStyle(PhoneMeetingInk.ink)
        .onAppear { calendar.refresh() }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Text("Coming up").meetingHeading()
            Spacer(minLength: 0)
            if calendar.access == .allowed {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(expanded ? "Show less" : "Show more")
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").imageScale(.small).accessibilityHidden(true)
                    }.font(.meeting(13, as: .footnote)).foregroundStyle(PhoneMeetingInk.slate).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Today, tomorrow and the rest of the week")
            }
        }.frame(minHeight: 44).padding(.horizontal, 15)
    }

    private func upNext(_ meeting: CalendarMeeting) -> some View {
        Button { expanded = true } label: {
            PhoneCalendarStrip(title: meeting.title, detail: MeetingCalendar.timeRange(meeting), symbol: "calendar", opens: true)
        }.buttonStyle(.plain).accessibilityHint("Shows guests, and Start and Join")
    }

    private func agenda(_ shown: [MeetingCalendar.Day]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(shown, id: \.title) { day in
                Text(day.title).meetingHeading().padding(.top, day.isToday ? 0 : 4)
                if day.meetings.isEmpty {
                    Text(day.isToday ? "No more meetings today" : "Nothing scheduled").font(.meeting(14, as: .subheadline)).foregroundStyle(PhoneMeetingInk.slate)
                }
                ForEach(day.meetings) { meeting in
                    PhoneCalendarRow(meeting: meeting, canStart: canStart) { start(meeting) }
                }
            }
            if shown.contains(where: { $0.meetings.contains { $0.link != nil } }) {
                Label("Start records only the room, through this iPhone’s microphone. It can’t record a call you join on this iPhone. For online meetings, use Whisplet on your Mac.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(PhoneMeetingInk.slate).fixedSize(horizontal: false, vertical: true)
            }
        }.meetingCard()
    }

    private var invitation: some View {
        let denied = calendar.access == .denied
        return Button {
            if denied { UpcomingMeetingsReader.openPrivacySettings() } else { Task { await calendar.requestAccess() } }
        } label: {
            PhoneCalendarStrip(title: denied ? "Calendar access is off" : "Show my calendar",
                               detail: denied ? "Turn it on in Settings" : "Optional and read only", symbol: "calendar", opens: true)
        }.buttonStyle(.plain)
    }
}

/// The compact card under COMING UP.
private struct PhoneCalendarStrip: View {
    let title: String
    var detail: String?
    let symbol: String
    var opens = false
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(PhoneMeetingInk.slate).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.meeting(16, semibold: true)).lineLimit(textSize.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading)
                if let detail { Text(detail).font(.meeting(13, as: .footnote)).foregroundStyle(PhoneMeetingInk.slate) }
            }
            Spacer(minLength: 0)
            if opens { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(PhoneMeetingInk.slate).accessibilityHidden(true) }
        }.meetingRow(PhoneMeetingInk.sunk, height: 70).accessibilityElement(children: .combine)
    }
}

private struct PhoneCalendarRow: View {
    let meeting: CalendarMeeting
    let canStart: Bool
    let start: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var showingGuests = false
    private var guestCount: Int { meeting.guests.count + meeting.unnamedGuests }
    private var tint: Color {
        guard let rgb = meeting.color else { return PhoneMeetingInk.slate }
        return Color(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(String(meeting.title.first { $0.isLetter || $0.isNumber } ?? "#").uppercased())
                    .font(.custom("AvenirNext-DemiBold", fixedSize: 15)).meetingTile(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.title).font(.meeting(16)).lineLimit(2)
                    Text(MeetingCalendar.timeRange(meeting)).font(.meeting(13, as: .footnote)).foregroundStyle(PhoneMeetingInk.slate)
                }
                Spacer(minLength: 0)
            }.accessibilityElement(children: .combine)
            // Large text or a narrow screen stacks the guests under the buttons.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions; Spacer(minLength: 8); guestButton }
                VStack(alignment: .leading, spacing: 4) { HStack(spacing: 8) { actions }; guestButton }
                VStack(alignment: .leading, spacing: 4) { actions; guestButton }
            }.padding(.leading, 50)
            if showingGuests { guestNames.padding(.leading, 50) }
        }
    }

    @ViewBuilder private var actions: some View {
        if let link = meeting.link {
            pill("Join", symbol: "video") { openURL(link) }.accessibilityHint("Opens the meeting. Nothing is recorded.")
        }
        pill("Start", symbol: "record.circle", action: start)
            .disabled(!canStart).opacity(canStart ? 1 : 0.45)
            .accessibilityHint("Records the room with this iPhone’s microphone.")
    }

    private func pill(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 7).background(PhoneMeetingInk.sunk, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(title) \(meeting.title)")
    }

    @ViewBuilder private var guestButton: some View {
        if guestCount > 0 {
            let shown = meeting.guests.prefix(3)
            let rest = guestCount - shown.count
            Button { showingGuests.toggle() } label: {
                HStack(spacing: -8) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, name in
                        bubble(MeetingCalendar.initials(name), color: PhoneMeetingInk.voice(name.utf8.reduce(0) { $0 + Int($1) }))
                    }
                    if rest > 0 { bubble(shown.isEmpty ? "\(rest)" : "+\(rest)", color: PhoneMeetingInk.slate) }
                }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("\(guestCount) invited to \(meeting.title)")
            .accessibilityValue(showingGuests ? "Names shown" : "Names hidden")
        }
    }

    private func bubble(_ text: String, color: Color) -> some View {
        Text(text.isEmpty ? "?" : text).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            .frame(width: 28, height: 28).background(color.opacity(0.16), in: Circle())
            .padding(2).background(PhoneMeetingInk.card, in: Circle())
    }

    private var guestNames: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(meeting.guests.enumerated()), id: \.offset) { _, name in Text(name) }
            if meeting.unnamedGuests > 0 {
                Text("\(meeting.unnamedGuests) without a name").foregroundStyle(PhoneMeetingInk.slate)
            }
        }.font(.subheadline).padding(.bottom, 4)
    }
}
