import Foundation

/// Pure helpers behind the Meetings library: day groups, folders, search and
/// the short running clock. No storage, no UI.
enum MeetingLibrary {
    struct Group: Equatable {
        let title: String
        var records: [MeetingRecord]
    }

    /// Newest day first, newest meeting first within each day. Headings read
    /// "TODAY, NOV 13", then "FRI, NOV 6"; another year adds the year.
    static func groups(_ records: [MeetingRecord], now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        var result: [Group] = []
        var day: Date?
        for record in records.sorted(by: { $0.createdAt > $1.createdAt }) {
            let start = calendar.startOfDay(for: record.createdAt)
            if start == day {
                result[result.count - 1].records.append(record)
            } else {
                day = start
                result.append(Group(title: heading(for: record.createdAt, now: now, calendar: calendar), records: [record]))
            }
        }
        return result
    }

    static func heading(for date: Date, now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? .current
        if calendar.isDate(date, inSameDayAs: now) {
            formatter.setLocalizedDateFormatFromTemplate("MMMd")
            return "Today, \(formatter.string(from: date))".uppercased()
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "EEEMMMd" : "EEEMMMdy")
        return formatter.string(from: date).uppercased()
    }

    /// Folders in use, by name. A folder exists while a meeting is filed in it.
    static func folders(_ records: [MeetingRecord]) -> [Group] {
        Dictionary(grouping: records.filter { $0.folder != nil }) { $0.folder! }
            .map { Group(title: $0.key, records: $0.value) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// A typed folder name, trimmed. Reuses an existing folder that differs
    /// only by case or accents. Nil when nothing was typed.
    static func folderName(_ typed: String, in records: [MeetingRecord]) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return records.compactMap(\.folder).first {
            $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        } ?? name
    }

    /// Searches title, folder, notes, named speakers, summary and transcript,
    /// ignoring case, accents and surrounding spaces.
    static func matching(_ records: [MeetingRecord], query: String) -> [MeetingRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return records }
        func hit(_ text: String?) -> Bool {
            text?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        return records.filter { record in
            if hit(record.title) || hit(record.folder) || hit(record.notes) { return true }
            if record.speakerNames.values.contains(where: { hit($0) }) { return true }
            if record.claims.contains(where: { hit($0.text) || hit($0.owner) || hit($0.deadline) }) { return true }
            return record.passages.contains { hit($0.text) }
        }
    }

    /// "0:52", "12:05", "1:02:03".
    static func clock(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.isFinite ? seconds : 0))
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }
}
