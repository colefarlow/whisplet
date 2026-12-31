import SwiftUI

/// Every number here comes from recorded history. When there is nothing to
/// measure the screen says so instead of showing a zero.
struct InsightsScreen: View {
    @Environment(AppState.self) private var state
    @State private var tab = Tab.usage

    enum Tab: Hashable { case usage, device }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(title: "Insights")
            WhispletTabs(tabs: [(Tab.usage, "Your usage"), (Tab.device, "On device")], selection: $tab)

            if tab == .usage && !meetings.isEmpty { MeetingInsightsCard(records: meetings) }
            if state.store.history.isEmpty {
                EmptyState(headline: meetings.isEmpty ? "Nothing measured yet" : "No dictations measured yet",
                           detail: "These figures are built from your own dictations. Once you have made a few, this fills in.")
            } else if tab == .usage {
                usage
            } else {
                device
            }
        }
    }

    private var history: [DictationRecord] { state.store.history }
    private var meetings: [MeetingRecord] { MeetingInsightsCard.measured(state.meetings.store.meetings) }

    private var usage: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                card(Insights.wordsPerMinute(history).map { "\($0)" }, "Words per minute",
                     "Across \(history.count) dictation\(history.count == 1 ? "" : "s").")
                card(Insights.wordsThisMonth(history).map(Insights.abbreviate), "Words this month",
                     "Counted from the text Whisplet produced.")
                card(Insights.medianLatency(history).map(formattedSeconds), "Median processing",
                     Insights.percentile(history, 0.95).map { "p95 at \(formattedSeconds($0))." } ?? "Measured, not estimated.")
            }
            destinations
        }
    }

    private var destinations: some View {
        MistCard(radius: 20, padding: 24) {
            VStack(alignment: .leading, spacing: 16) {
                MonoLabel(text: "Where it lands")
                let rows = Insights.destinations(history)
                if rows.isEmpty {
                    Text("No dictation has been pasted into another app yet.")
                        .wUI(13.5).foregroundStyle(W.slate)
                } else {
                    ForEach(rows.prefix(6), id: \.name) { row in
                        HStack(spacing: 14) {
                            Text(row.name).wMono(11).foregroundStyle(W.smoke)
                                .frame(width: 130, alignment: .leading)
                                .lineLimit(1)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 6).fill(W.sunk)
                                    RoundedRectangle(cornerRadius: 6).fill(W.accent)
                                        .frame(width: max(28, proxy.size.width * row.share))
                                        .overlay(alignment: .trailing) {
                                            Text("\(Int(row.share * 100))%")
                                                .wMono(11).foregroundStyle(.white)
                                                .padding(.trailing, 8)
                                        }
                                }
                            }
                            .frame(height: 26)
                        }
                    }
                }
            }
        }
    }

    private var device: some View {
        VStack(alignment: .leading, spacing: 20) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                card("\(history.count)", "Dictations recorded", "Kept until you delete them.")
                card(formattedSeconds(Insights.totalRecordedSeconds(history)), "Audio recorded",
                     "Audio follows the retention setting; text does not.")
                card("0", "Network requests", "Whisplet has no cloud path. Everything runs here.")
            }
            latency
        }
    }

    private var latency: some View {
        MistCard(radius: 20, padding: 24) {
            VStack(alignment: .leading, spacing: 14) {
                MonoLabel(text: "Processing time, last 30 days")
                let days = Insights.dailyLatency(history)
                let peak = days.compactMap(\.seconds).max() ?? 1
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(day.seconds == nil ? W.sunk : W.accent)
                            .frame(height: day.seconds.map { max(4, CGFloat($0 / peak) * 160) } ?? 4)
                    }
                }
                .frame(height: 160)
                HStack {
                    MonoLabel(text: days.first.map { Self.day.string(from: $0.date) } ?? "")
                    Spacer()
                    MonoLabel(text: days.last.map { Self.day.string(from: $0.date) } ?? "")
                }
                Text("Days with no dictation are blank rather than zero.")
                    .wUI(12.5).foregroundStyle(W.smoke)
            }
        }
    }

    private func card(_ value: String?, _ label: String, _ detail: String) -> some View {
        MistCard(radius: 20, padding: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text(value ?? "—").wDisplay(46).foregroundStyle(value == nil ? W.smoke : W.ink)
                MonoLabel(text: label)
                Rectangle().fill(W.line).frame(height: 1)
                Text(detail).wUI(13.5).foregroundStyle(W.slate)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter
    }()
}
