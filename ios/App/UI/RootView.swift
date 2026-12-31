import SwiftUI

struct WhispletRootView: View {
    @Bindable var model: AppModel
    /// The handoff screen shows its own errors; an alert behind it would clear them.
    var showsErrors = true
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("whisplet.appearance.dark") private var dark = false
    var body: some View {
        Group {
            if model.onboardingComplete { MainTabs(model: model) }
            else { OnboardingView(model: model) }
        }
        .tint(WhispletTheme.blue)
        .preferredColorScheme(dark ? .dark : .light)
        .alert("Whisplet needs your attention", isPresented: Binding(get: { showsErrors && model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.refreshRuntime() } }
    }
}
private struct MainTabs: View {
    private enum Page { case meetings, dictation, dictionary, snippets }
    let model: AppModel
    @State private var page = Page.dictation
    var body: some View {
        TabView(selection: $page) {
            NavigationStack { PhoneMeetingsView(model: model, meetings: model.meetings) }.tabItem { Label("Meetings", systemImage: "pencil") }.tag(Page.meetings)
            NavigationStack { HomeView(model: model) }.tabItem { Label("Dictation", systemImage: "mic") }.tag(Page.dictation)
            NavigationStack { DictionaryView(model: model) }.tabItem { Label("Dictionary", systemImage: "person.text.rectangle") }.tag(Page.dictionary)
            NavigationStack { SnippetsView(model: model) }.tabItem { Label("Snippets", systemImage: "doc.on.doc") }.tag(Page.snippets)
        }
        // A switch tinted with ink would hide its white knob in the dark theme.
        .tint(PhoneMeetingInk.ink).toggleStyle(SwitchToggleStyle(tint: HomeTotals.green))
    }
}
struct BrandedToolbar: ViewModifier {
    let model: AppModel
    func body(content: Content) -> some View {
        // Icon and title together, so the system can stack these on a side rail.
        content.toolbar {
            if model.keyboardSessionActive {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await model.endSession() } } label: { Label("End session", systemImage: "mic.slash") }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { NavigationLink { SettingsView(model: model) } label: { Label("Settings", systemImage: "gearshape") } }
        }
    }
}
private func avenir(_ weight: String, _ size: CGFloat, _ style: Font.TextStyle = .body) -> Font { .custom("AvenirNext-\(weight)", size: size, relativeTo: style) }
private func dayTitle(_ day: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(day) { return "Today" }
    if calendar.isDateInYesterday(day) { return "Yesterday" }
    let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
    return day.formatted(calendar.isDate(day, equalTo: Date(), toGranularity: .year) ? style : style.year())
}
private extension DictationRecord {
    /// "3:20pm", or "15:20" on a 24-hour phone.
    var clock: String { date.formatted(date: .omitted, time: .shortened).lowercased().filter { !$0.isWhitespace } }
    /// The recognizer's text, when cleanup changed it.
    var original: String? { rawText == text || rawText?.isEmpty == true ? nil : rawText }
}
struct HomeView: View {
    private enum Destination: Hashable { case dictate, style, settings, record(UUID) }
    let model: AppModel
    @AppStorage("whisplet.appearance.dark") private var dark = false
    @State private var search = ""
    @State private var searching = false
    @State private var destination: Destination?
    @State private var deleting: DictationRecord?
    /// The system moved the bar buttons to the side, which leaves the whole top row to the title.
    @State private var sideRail: CGFloat = 0
    private var filteredHistory: [DictationRecord] { model.history.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        let shown = Dictionary(grouping: filteredHistory) { Calendar.current.startOfDay(for: $0.date) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                // Hidden during a search, so the results stay above the keyboard.
                if searching { PhoneMeetingSearchField(prompt: "Search dictations", query: $search) { searching = false } }
                else { HomeTotals(history: model.history, meetings: model.meetings.store.meetings).padding(.horizontal, 4).padding(.bottom, sideRail > 0 ? 9 : 12) }
                if model.history.isEmpty {
                    Text("Your dictations will appear here.").font(avenir("Regular", 16)).foregroundStyle(PhoneMeetingInk.slate).meetingCard()
                }
                ForEach(shown.keys.sorted(by: >), id: \.self) { day in
                    Text(dayTitle(day)).font(avenir("DemiBold", 16)).foregroundStyle(PhoneMeetingInk.slate)
                        .padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
                    block(shown[day] ?? []).padding(.bottom, 12)
                }
                if shown.isEmpty, !model.history.isEmpty { Text("No matching dictations.").font(avenir("Regular", 16)).foregroundStyle(PhoneMeetingInk.slate).padding(.horizontal, 4) }
            }.padding(.horizontal, 20).padding(.top, sideRail > 0 ? 9 : 16).padding(.bottom, 20).readableColumn()
            // The strip reserves more room than its buttons use, so the cards reach into it.
            .padding(.trailing, -min(20, sideRail))
        }
        .scrollClipDisabled(sideRail > 0)
        .foregroundStyle(PhoneMeetingInk.ink).background(PhoneMeetingInk.canvas).scrollDismissesKeyboard(.interactively)
        .onGeometryChange(for: CGFloat.self) { $0.sideRail } action: { sideRail = $0 }
        .navigationTitle("Dictation").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(PhoneMeetingInk.canvas, for: .navigationBar).toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItem(placement: .topBarTrailing) { menu }
        }
        .navigationDestination(item: $destination) { page in
            switch page {
            case .dictate: DictationView(model: model)
            case .style: StyleView(model: model)
            case .settings: SettingsView(model: model)
            case .record(let id): DictationRecordPage(model: model, id: id)
            }
        }
        .modifier(DeleteConfirmation(model: model, record: $deleting))
    }
    private var header: some View {
        HStack(spacing: 0) {
            PhoneMeetingIcon(symbol: model.modelsReady ? "mic" : "arrow.down.circle", label: dictateTitle) { destination = .dictate }
            Text("Dictation").font(avenir("Medium", 20, .headline)).lineLimit(1).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
            PhoneMeetingIcon(symbol: dark ? "sun.max" : "moon", label: dark ? "Use light appearance" : "Use dark appearance") { dark.toggle() }
        }
        .foregroundStyle(PhoneMeetingInk.ink).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // Beside a menu button the title stays centered only while it fits between equal margins.
        .frame(idealWidth: sideRail > 0 ? 354 : 240, maxWidth: sideRail > 0 ? 354 : 240)
    }
    private var dictateTitle: String { model.modelsReady ? "Dictate here" : "Set up dictation" }
    private var menu: some View {
        Menu {
            Button { destination = .dictate } label: { Label(dictateTitle, systemImage: model.modelsReady ? "mic.fill" : "arrow.down.circle") }
            if model.keyboardSessionActive { Button { Task { await model.endSession() } } label: { Label("End session", systemImage: "mic.slash") } }
            Divider()
            Button { searching = true } label: { Label("Search dictations", systemImage: "magnifyingglass") }.disabled(model.history.isEmpty)
            Button { destination = .style } label: { Label("Style", systemImage: "textformat") }
            Button { destination = .settings } label: { Label("Settings", systemImage: "gearshape") }
        } label: { Label("Menu", systemImage: "line.3.horizontal").foregroundStyle(PhoneMeetingInk.ink) }
    }
    private func block(_ records: [DictationRecord]) -> some View {
        VStack(spacing: 0) {
            ForEach(records) { record in
                if record.id != records.first?.id { Rectangle().fill(PhoneMeetingInk.sunk).frame(height: 1).padding(.horizontal, 16) }
                Button { destination = .record(record.id) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.text).font(avenir("Medium", 16)).multilineTextAlignment(.leading)
                        Text(record.clock).font(avenir("Regular", 13, .footnote)).foregroundStyle(PhoneMeetingInk.slate)
                    }.padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("Opens copy, share and delete")
                .contextMenu {
                    Button { UIPasteboard.general.string = record.text } label: { Label("Copy", systemImage: "doc.on.doc") }
                    if let original = record.original { Button { UIPasteboard.general.string = original } label: { Label("Copy original transcript", systemImage: "text.quote") } }
                    ShareLink(item: record.text)
                    Button(role: .destructive) { deleting = record } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }.meetingCard(0)
    }
}
/// One saved dictation: the full text to select, the original transcript, and every action.
private struct DictationRecordPage: View {
    let model: AppModel
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var deleting: DictationRecord?
    var body: some View {
        ScrollView {
            if let record = model.history.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("\(record.clock) · \(record.wordCount.formatted()) \(record.wordCount == 1 ? "word" : "words")").font(avenir("Regular", 13, .footnote)).foregroundStyle(PhoneMeetingInk.slate)
                    Text(record.text).textSelection(.enabled).meetingCard()
                    if let original = record.original {
                        Text("Original transcript").font(avenir("DemiBold", 16)).foregroundStyle(PhoneMeetingInk.slate).accessibilityAddTraits(.isHeader)
                        Text(original).textSelection(.enabled).meetingCard()
                    }
                }.font(avenir("Regular", 16)).padding(20).readableColumn()
                .navigationTitle(dayTitle(record.date))
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button { UIPasteboard.general.string = record.text; copied = true } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                        ShareLink(item: record.text)
                        Button { deleting = record } label: { Label("Delete dictation", systemImage: "trash") }
                    }
                }
            }
        }
        .foregroundStyle(PhoneMeetingInk.ink).background(PhoneMeetingInk.canvas).navigationBarTitleDisplayMode(.inline)
        .modifier(DeleteConfirmation(model: model, record: $deleting) { dismiss() })
    }
}
private struct DeleteConfirmation: ViewModifier {
    let model: AppModel
    @Binding var record: DictationRecord?
    var deleted: () -> Void = {}
    func body(content: Content) -> some View {
        content.confirmationDialog("Delete this dictation?", isPresented: Binding(get: { record != nil }, set: { if !$0 { record = nil } }), titleVisibility: .visible, presenting: record) { item in
            Button("Delete dictation", role: .destructive) { model.deleteRecord(item.id); deleted() }
        } message: { _ in Text("This removes it from this iPhone.") }
        // Left open, it would keep the keyboard handoff from appearing.
        .onChange(of: model.showsKeyboardHandoff) { _, shown in if shown { record = nil } }
    }
}
/// Swipeable totals from what is saved on this iPhone.
private struct HomeTotals: View {
    static let green = Color(red: 0.318, green: 0.722, blue: 0.549)
    let history: [DictationRecord]
    let meetings: [MeetingRecord]
    @State private var page: Int?
    private var pages: [(value: String, label: String, fact: String)] {
        let count = history.count, words = history.reduce(0) { $0 + $1.wordCount }
        let recorded = meetings.filter { $0.duration > 0 }
        let seconds = recorded.reduce(0) { $0 + $1.duration }
        let length = seconds >= 3600 ? "\((seconds / 3600).formatted(.number.precision(.fractionLength(0...1)))) hr"
            : seconds >= 60 || recorded.isEmpty ? "\(Int(seconds / 60)) min" : "\(Int(seconds)) sec"
        func counted(_ number: Int, _ noun: String) -> String { "\(number.formatted()) \(noun)\(number == 1 ? "" : "s")" }
        func across(_ number: Int, _ noun: String) -> String { number == 1 ? "In one \(noun)" : "Across \(counted(number, noun))" }
        let average = count == 0 ? 0 : Int((Double(words) / Double(count)).rounded())
        let saved = count == 0 ? "They stay on this iPhone" : count == 1 ? "\(counted(words, "word")) long" : "About \(counted(average, "word")) each"
        return [(counted(words, "word"), "You’ve dictated so far", count == 0 ? "Your first dictation starts the count" : across(count, "dictation")),
                (counted(count, "dictation"), "You’ve saved so far", saved),
                (length, "Your meeting time so far", recorded.isEmpty ? "No meetings yet" : across(recorded.count, "meeting"))]
    }
    var body: some View {
        let pages = self.pages
        VStack(spacing: 18) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(pages.indices, id: \.self) { index in
                        VStack(spacing: 6) {
                            Text(pages[index].value).font(.custom("Baskerville", size: 61, relativeTo: .largeTitle)).foregroundStyle(Self.green).lineLimit(1).minimumScaleFactor(0.4)
                            Text(pages[index].label)
                            Text(pages[index].fact)
                        }
                        .font(avenir("DemiBold", 16)).multilineTextAlignment(.center).padding(.horizontal, 8).padding(.vertical, 16).frame(minHeight: 224).containerRelativeFrame(.horizontal).accessibilityElement(children: .combine)
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging).scrollPosition(id: $page).scrollIndicators(.hidden)
            .background(PhoneMeetingInk.sunk).clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            HStack(spacing: 8) {
                ForEach(pages.indices, id: \.self) { index in
                    Circle().fill(index == page ?? 0 ? PhoneMeetingInk.ink : PhoneMeetingInk.slate.opacity(0.35)).frame(width: 8, height: 8)
                }
            }.accessibilityHidden(true)
        }
    }
}
struct DictationView: View {
    let model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeading(title: "Say something", subtitle: "Tap the microphone to start. Tap stop when you are done. Your words stay on this device.")
                if !model.modelsReady || ModelDownloadPanel.installing { ModelDownloadPanel(model: model) }
                // Above the result, so a long dictation never pushes the microphone off a short screen.
                CaptureControl(model: model)
                if !model.lastResult.isEmpty { Text(model.lastResult).textSelection(.enabled).meetingCard(20); ShareLink(item: model.lastResult) { Label("Share text", systemImage: "square.and.arrow.up") } }
                if model.cleanup && !model.cleanupReady { Text("Cleanup model is not installed. Your speech will be transcribed without cleanup.").font(.footnote).foregroundStyle(PhoneMeetingInk.slate) }
            }.padding(24).readableColumn()
        }.foregroundStyle(PhoneMeetingInk.ink).background(PhoneMeetingInk.canvas).navigationTitle("Dictation").navigationBarTitleDisplayMode(.inline)
    }
}
struct CaptureControl: View {
    let model: AppModel
    var body: some View {
        VStack(spacing: 18) {
            if model.phase == .recording, let start = model.recordingStarted {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    Text("LISTENING · \(Int(context.date.timeIntervalSince(start)))s").font(.system(.subheadline, design: .monospaced)).foregroundStyle(PhoneMeetingInk.ink)
                }
            }
            Button {
                Task { if model.phase == .recording { await model.stop() } else { await model.start() } }
            } label: {
                Group {
                    if model.phase == .processing || model.phase == .starting { ProgressView().tint(PhoneMeetingInk.canvas) }
                    else { Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill").font(.system(size: 32)) }
                }.frame(width: 88, height: 88).foregroundStyle(model.phase == .recording ? .white : PhoneMeetingInk.canvas).background(model.phase == .recording ? PhoneMeetingInk.recordFill : PhoneMeetingInk.ink, in: Circle())
            }.disabled(!model.modelsReady || model.phase == .processing || model.phase == .starting)
                .accessibilityLabel(model.phase == .recording ? "Stop dictation" : "Start dictation")
            Text(model.phase == .recording ? "Tap to finish" : model.phase == .processing ? "Transcribing on your iPhone…" : model.phase == .starting ? "Preparing speech recognition…" : "Tap to dictate").font(.subheadline).foregroundStyle(PhoneMeetingInk.slate)
            if model.phase == .recording { Button("Cancel", role: .cancel) { Task { await model.cancel() } } }
        }.frame(maxWidth: .infinity).padding(.vertical, 20)
    }
}
