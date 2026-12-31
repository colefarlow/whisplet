import Foundation

/// One calendar event, copied out of this device's calendar store. Values only, so
/// the upcoming-meetings block can be grouped, tested and rendered without
/// EventKit. Nothing here is saved or logged.
struct CalendarMeeting: Equatable, Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    var isAllDay = false
    /// Declined by the user, or cancelled by the organizer.
    var isDeclined = false
    /// The calendar's color as 0xRRGGBB, when it has one.
    var color: UInt32?
    /// A video-call link found in the event, opened by Join.
    var link: URL?
    /// The other people invited, by name. Never an email address.
    var guests: [String] = []
    /// Invited people the calendar lists without a name.
    var unnamedGuests = 0
}

/// Pure helpers behind the upcoming-meetings block: which events show, their
/// day groups and the time-range text. No EventKit, no UI.
enum MeetingCalendar {
    /// Today plus the six days after it.
    static let upcomingDays = 6

    struct Day: Equatable {
        let title: String
        let isToday: Bool
        var meetings: [CalendarMeeting]
    }

    /// "TODAY" always comes first, even when empty. Then each of the next six
    /// days that has a meeting, under "SATURDAY, NOV 14". All-day, declined,
    /// cancelled and already finished events are left out.
    static func days(_ events: [CalendarMeeting], now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        let today = calendar.startOfDay(for: now)
        guard let limit = calendar.date(byAdding: .day, value: upcomingDays + 1, to: today) else { return [] }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.setLocalizedDateFormatFromTemplate("EEEEMMMd")

        var result = [Day(title: "TODAY", isToday: true, meetings: [])]
        let shown = events
            .filter { !$0.isAllDay && !$0.isDeclined && $0.end > now && $0.start < limit }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        for event in shown {
            // A meeting already under way when the day began belongs to today.
            let day = max(calendar.startOfDay(for: event.start), today)
            if day == today {
                result[0].meetings.append(event)
            } else if let last = result.last, !last.isToday, let first = last.meetings.first,
                      calendar.isDate(first.start, inSameDayAs: event.start) {
                result[result.count - 1].meetings.append(event)
            } else {
                result.append(Day(title: formatter.string(from: event.start).uppercased(), isToday: false, meetings: [event]))
            }
        }
        return result
    }

    /// Today and tomorrow, always present even when empty, then the later days
    /// that "Show more" reveals.
    static func upcoming(_ events: [CalendarMeeting], now: Date = Date(), calendar: Calendar = .current) -> (near: [Day], later: [Day]) {
        var later = days(events, now: now, calendar: calendar)
        guard !later.isEmpty, let date = calendar.date(byAdding: .day, value: 1, to: now) else { return (later, []) }
        let today = later.removeFirst()
        var tomorrow = Day(title: "TOMORROW", isToday: false, meetings: [])
        if let first = later.first?.meetings.first, calendar.isDate(first.start, inSameDayAs: date) {
            tomorrow.meetings = later.removeFirst().meetings
        }
        return ([today, tomorrow], later)
    }

    /// Splits invited people into names that can be shown and a count of the
    /// rest. Calendars often put the email address where a name is missing.
    static func guests(_ names: [String?]) -> (named: [String], unnamed: Int) {
        let named = names.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains("@") }
        return (named, names.count - named.count)
    }

    /// "JS" for "Jamie Sample": the first letter of the first and last words.
    static func initials(_ name: String) -> String {
        let letters = name.split(separator: " ").compactMap { $0.first(where: \.isLetter) }
        return String([letters.first, letters.count > 1 ? letters.last : nil].compactMap { $0 }).uppercased()
    }

    /// "8:30 – 9:30 AM" in the device's own time style.
    static func timeRange(_ event: CalendarMeeting, calendar: Calendar = .current) -> String {
        let formatter = DateIntervalFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: event.start, to: max(event.start, event.end))
    }

    /// The first video-call link in the event's URL, location or notes. Only
    /// known meeting services count, so Join never opens an unrelated page.
    static func meetingLink(url: URL?, location: String?, notes: String?) -> URL? {
        var candidates = [url].compactMap { $0 }
        let text = [location, notes].compactMap { $0 }.joined(separator: "\n")
        if !text.isEmpty, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            candidates += detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
        }
        return candidates.lazy.compactMap(safeLink).first
    }

    /// A known service's meeting page over https, without embedded sign-in
    /// details or a custom port. A bare "zoom.us" is not a meeting.
    private static func safeLink(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.path.count > 1,
              let host = parts.host?.lowercased() else { return nil }
        let services = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "gotomeeting.com"]
        guard services.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        parts.scheme = "https"
        return parts.url
    }
}
