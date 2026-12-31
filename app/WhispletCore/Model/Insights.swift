import Foundation

/// Every figure on the Insights screen, derived from recorded history. Each one
/// returns nil rather than zero when there is nothing to measure, so the UI can
/// show an empty state instead of a misleading "0".
enum Insights {
    static func wordsToday(_ history: [DictationRecord],
                           now: Date = Date(),
                           calendar: Calendar = .current) -> Int? {
        let today = history.filter { calendar.isDate($0.startedAt, inSameDayAs: now) }
        guard !today.isEmpty else { return nil }
        return today.reduce(0) { $0 + $1.wordCount }
    }

    static func wordsThisMonth(_ history: [DictationRecord],
                               now: Date = Date(),
                               calendar: Calendar = .current) -> Int? {
        let month = history.filter {
            calendar.isDate($0.startedAt, equalTo: now, toGranularity: .month)
        }
        guard !month.isEmpty else { return nil }
        return month.reduce(0) { $0 + $1.wordCount }
    }

    /// Speaking rate, from words actually dictated over time actually recorded.
    static func wordsPerMinute(_ history: [DictationRecord]) -> Int? {
        let usable = history.filter { $0.duration > 0.5 && $0.wordCount > 0 }
        guard !usable.isEmpty else { return nil }
        let words = usable.reduce(0) { $0 + $1.wordCount }
        let minutes = usable.reduce(0.0) { $0 + $1.duration } / 60
        guard minutes > 0 else { return nil }
        return Int((Double(words) / minutes).rounded())
    }

    /// Median of the real end-to-end time, from the user finishing speaking to
    /// the text being posted. Includes cold model loading, because that is part
    /// of what the dictation felt like. Nil until something has been measured.
    static func medianLatency(_ history: [DictationRecord]) -> Double? {
        let values = history.compactMap(\.timings.reportedSeconds).sorted()
        guard !values.isEmpty else { return nil }
        let middle = values.count / 2
        return values.count.isMultiple(of: 2)
            ? (values[middle - 1] + values[middle]) / 2
            : values[middle]
    }

    static func percentile(_ history: [DictationRecord], _ fraction: Double) -> Double? {
        let values = history.compactMap(\.timings.reportedSeconds).sorted()
        guard !values.isEmpty else { return nil }
        let index = Int((Double(values.count - 1) * fraction).rounded())
        return values[index]
    }

    /// Consecutive days ending today or yesterday. Nil when there is no streak.
    static func dayStreak(_ history: [DictationRecord],
                          now: Date = Date(),
                          calendar: Calendar = .current) -> Int? {
        guard !history.isEmpty else { return nil }
        let days = Set(history.map { calendar.startOfDay(for: $0.startedAt) })
        var cursor = calendar.startOfDay(for: now)
        if !days.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: cursor),
                  days.contains(yesterday) else { return nil }
            cursor = yesterday
        }
        var streak = 0
        while days.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return streak
    }

    /// Where dictations landed, most used first.
    static func destinations(_ history: [DictationRecord]) -> [(name: String, count: Int, share: Double)] {
        let named = history.compactMap { $0.targetApp?.name }
        guard !named.isEmpty else { return [] }
        let counts = Dictionary(grouping: named, by: { $0 }).mapValues(\.count)
        let total = Double(named.count)
        return counts
            .map { (name: $0.key, count: $0.value, share: Double($0.value) / total) }
            .sorted { $0.count > $1.count }
    }

    /// One bucket per day for the last `days` days, oldest first. Nil entries
    /// are days with no dictation, which the chart leaves blank.
    static func dailyLatency(_ history: [DictationRecord],
                             days: Int = 30,
                             now: Date = Date(),
                             calendar: Calendar = .current) -> [(date: Date, seconds: Double?)] {
        let start = calendar.startOfDay(for: now)
        return (0..<days).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            let values = history
                .filter { calendar.isDate($0.startedAt, inSameDayAs: day) }
                .compactMap(\.timings.reportedSeconds)
            let mean = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            return (date: day, seconds: mean)
        }
    }

    /// How many dictations needed a model load. Reported separately so a cold
    /// start is visible instead of being averaged away.
    static func coldStarts(_ history: [DictationRecord]) -> Int {
        history.filter { $0.timings.wasWarm == false }.count
    }

    static func medianColdLoad(_ history: [DictationRecord]) -> Double? {
        let values = history.compactMap(\.timings.modelLoadSeconds).sorted()
        guard !values.isEmpty else { return nil }
        return values[values.count / 2]
    }

    static func totalRecordedSeconds(_ history: [DictationRecord]) -> Double {
        history.reduce(0) { $0 + $1.duration }
    }

    static func abbreviate(_ value: Int) -> String {
        value >= 1000 ? String(format: "%.1fK", Double(value) / 1000) : "\(value)"
    }
}
