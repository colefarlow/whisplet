import EventKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Reads upcoming events from this device's calendar store (which already syncs
/// any Google or iCloud calendars added in its Settings). Read only: it
/// never writes to the calendar, and it asks for access only from `requestAccess`,
/// which runs when the user presses "Show my calendar". Event details stay in memory.
@MainActor @Observable
final class UpcomingMeetingsReader {
    enum Access: Equatable { case notAsked, allowed, denied }

    private(set) var access: Access = UpcomingMeetingsReader.currentAccess
    private(set) var meetings: [CalendarMeeting] = []
    private(set) var problem: String?
    @ObservationIgnored private var store: EKEventStore?
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        // Access may also have been switched on in Settings while away.
        #if os(macOS)
        let activated = NSApplication.didBecomeActiveNotification
        #else
        let activated = UIApplication.didBecomeActiveNotification
        #endif
        let names: [Notification.Name] = [.EKEventStoreChanged, activated, .NSCalendarDayChanged,
                                          .NSSystemClockDidChange, .NSSystemTimeZoneDidChange]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private static var currentAccess: Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .allowed
        case .notDetermined: .notAsked
        default: .denied // write-only, denied or restricted: nothing to read
        }
    }

    /// Reloads today and the next six days. Never prompts.
    func refresh() {
        access = Self.currentAccess
        guard access == .allowed else { meetings = []; store = nil; return }
        let store = self.store ?? EKEventStore()
        self.store = store
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let end = calendar.date(byAdding: .day, value: MeetingCalendar.upcomingDays + 1, to: today) else { return }
        let predicate = store.predicateForEvents(withStart: today, end: end, calendars: nil)
        meetings = store.events(matching: predicate).map(Self.meeting)
        problem = nil
    }

    /// The one place Whisplet asks for calendar access. After a refusal it never
    /// asks again; the views offer Settings instead.
    func requestAccess() async {
        guard Self.currentAccess == .notAsked, !asking else { refresh(); return }
        asking = true
        defer { asking = false }
        let store = EKEventStore()
        do {
            _ = try await store.requestFullAccessToEvents()
            problem = nil
        } catch {
            problem = "Whisplet couldn’t open your calendar: \(error.localizedDescription)"
        }
        refresh()
    }

    static func openPrivacySettings() {
        #if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
        #else
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #endif
    }

    private static func meeting(_ event: EKEvent) -> CalendarMeeting {
        let declined = event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
        // People only: not the user, and not a booked room or its equipment.
        let guests = MeetingCalendar.guests((event.attendees ?? [])
            .filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }
            .map(\.name))
        let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return CalendarMeeting(
            id: "\(event.calendarItemIdentifier)-\(event.startDate.timeIntervalSince1970)",
            title: title.isEmpty ? "Untitled event" : title,
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            isDeclined: declined || event.status == .canceled,
            color: event.calendar.flatMap { rgb($0.cgColor) },
            link: MeetingCalendar.meetingLink(url: event.url, location: event.location, notes: event.notes),
            guests: guests.named,
            unnamedGuests: guests.unnamed)
    }

    private static func rgb(_ color: CGColor?) -> UInt32? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let parts = color?.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              parts.count >= 3 else { return nil }
        return parts.prefix(3).reduce(UInt32(0)) { $0 << 8 | UInt32((min(max($1, 0), 1) * 255).rounded()) }
    }
}
