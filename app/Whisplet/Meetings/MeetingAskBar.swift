import SwiftUI

/// Questions asked since launch, kept in memory only. Each meeting has its own
/// thread, so a slow reply always lands in the meeting it was asked in.
@MainActor @Observable
final class MeetingAskSession {
    struct Exchange: Identifiable {
        let id = UUID()
        let question: String
        var reply: MeetingQuestions.Reply?
    }
    static let shared = MeetingAskSession()
    private(set) var threads: [String: [Exchange]] = [:]

    /// Nil asks for a follow-up draft of the one open meeting.
    func ask(_ question: String?, records: [MeetingRecord], isLibrary: Bool, scope: String) {
        let exchange = Exchange(question: question ?? "Draft follow-up")
        threads[scope, default: []].append(exchange)
        Task {
            let reply = await Task.detached(priority: .userInitiated) { () -> MeetingQuestions.Reply in
                if question == nil, let record = records.first { return await MeetingQuestions.followUp(record) }
                return await MeetingQuestions.answer(question ?? "", in: records, isLibrary: isLibrary)
            }.value
            guard let index = threads[scope]?.firstIndex(where: { $0.id == exchange.id }) else { return }
            threads[scope]?[index].reply = reply
        }
    }
}

/// A quiet pill for asking about one meeting or the whole library. Replies open
/// in a popover on the Mac and a sheet on iPhone.
struct MeetingAskBar: View {
    let records: [MeetingRecord]
    let isLibrary: Bool
    @State private var question = ""
    @State private var showing = false

    init(records: [MeetingRecord], isLibrary: Bool) {
        self.records = records
        self.isLibrary = isLibrary
    }

    private var scope: String { isLibrary ? "library" : records.first?.id.uuidString ?? "" }
    private var ready: Bool { records.contains { !$0.passages.isEmpty } }
    /// A reply that quotes a meeting no longer in the list is not shown.
    private var thread: [MeetingAskSession.Exchange] {
        let present = Set(records.map(\.id))
        return (MeetingAskSession.shared.threads[scope] ?? []).filter { $0.reply?.sources.allSatisfy { present.contains($0.meetingID) } ?? true }
    }

    var body: some View {
        HStack(spacing: 6) {
            composer
            if !thread.isEmpty {
                Button { showing = true } label: {
                    Image(systemName: "clock.arrow.circlepath").font(AskStyle.font(13)).foregroundStyle(AskStyle.slate)
                        .frame(width: AskStyle.control, height: AskStyle.control).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Questions from this session").accessibilityLabel("Questions from this session")
            }
            if !isLibrary {
                Button("Draft follow-up") { send(nil) }
                    .buttonStyle(.plain).font(AskStyle.font(13, .medium)).foregroundStyle(AskStyle.ink).lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).frame(height: AskStyle.control)
                    .background(Capsule().fill(AskStyle.sunk)).contentShape(Capsule())
                    .disabled(!ready).opacity(ready ? 1 : 0.5)
            }
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
        .background(Capsule().fill(AskStyle.mist))
        .frame(maxWidth: 560)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onChange(of: scope) { question = ""; showing = false }
        #if os(macOS)
        .popover(isPresented: $showing, arrowEdge: .top) { panel.frame(width: 440, height: 460) }
        #else
        .sheet(isPresented: $showing) { panel.presentationDetents([.medium, .large]).presentationDragIndicator(.visible) }
        #endif
    }

    private var composer: some View {
        let blank = question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 6) {
            TextField(ready ? (isLibrary ? "Ask your meetings" : "Ask about this meeting") : "Ask once there is a transcript", text: $question)
                .textFieldStyle(.plain).font(AskStyle.font(14)).foregroundStyle(AskStyle.ink)
                .submitLabel(.send).onSubmit { send(question) }
                .accessibilityLabel(isLibrary ? "Ask your meetings" : "Ask about this meeting")
            if !blank {
                Button { send(question) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(AskStyle.canvas)
                        .frame(width: 26, height: 26).background(Circle().fill(AskStyle.ink))
                        .frame(width: AskStyle.control, height: AskStyle.control).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Ask").accessibilityLabel("Ask")
            }
        }
        .frame(minHeight: AskStyle.control).disabled(!ready)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isLibrary ? "Your meetings" : records.first?.title ?? "Meeting").font(AskStyle.font(14, .semibold)).lineLimit(1)
                Spacer(minLength: 12)
                Button("Done") { showing = false }.buttonStyle(.plain).font(AskStyle.font(14, .medium))
                    .frame(minHeight: AskStyle.control).contentShape(Rectangle())
            }
            .foregroundStyle(AskStyle.ink).padding(.horizontal, 20).padding(.top, 12)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        ForEach(thread) { MeetingAskReply(exchange: $0).id($0.id) }
                    }
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear { showLatest(proxy) }
                .onChange(of: thread.last?.reply) { showLatest(proxy) }
                .onChange(of: thread.count) { showLatest(proxy) }
            }
            composer.padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 4)
                .background(Capsule().fill(AskStyle.mist)).padding(.horizontal, 16).padding(.bottom, 16)
        }
        .background(AskStyle.canvas.ignoresSafeArea())
    }

    private func showLatest(_ proxy: ScrollViewProxy) {
        if let id = thread.last?.id { proxy.scrollTo(id, anchor: .top) }
    }

    private func send(_ text: String?) {
        let asked = text.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)) }
        guard ready, asked?.isEmpty != true else { return }
        MeetingAskSession.shared.ask(asked, records: records, isLibrary: isLibrary, scope: scope)
        if asked != nil { question = "" }
        showing = true
    }
}

private struct MeetingAskReply: View {
    let exchange: MeetingAskSession.Exchange
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exchange.question).font(AskStyle.font(14, .semibold)).foregroundStyle(AskStyle.ink).accessibilityAddTraits(.isHeader)
            if let reply = exchange.reply {
                Text(reply.text).font(AskStyle.font(14)).foregroundStyle(AskStyle.ink).lineSpacing(4).textSelection(.enabled)
                if !reply.note.isEmpty { Text(reply.note).font(AskStyle.font(12)).foregroundStyle(AskStyle.slate) }
                if !reply.sources.isEmpty {
                    Button { copy(reply.copyText) } label: {
                        Label(copied ? "Copied" : (reply.isDraft ? "Copy draft" : "Copy answer"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(AskStyle.font(13, .medium)).foregroundStyle(AskStyle.ink)
                            .frame(minHeight: AskStyle.control).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(reply.sources) { source in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(source.speaker) · \(source.citation)").font(AskStyle.font(12, .medium)).foregroundStyle(AskStyle.slate)
                        Text(source.quote).font(AskStyle.font(13)).foregroundStyle(AskStyle.ink).lineSpacing(3).textSelection(.enabled)
                    }
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(AskStyle.mist))
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the transcript on this device").font(AskStyle.font(13)).foregroundStyle(AskStyle.slate)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copied = true
    }
}

/// The Mac app's warm palette, repeated here because the iPhone app has no `W`.
private enum AskStyle {
    static let canvas = color(light: 0xFDFDFD, dark: 0x20201F)
    static let mist = color(light: 0xF5F4F1, dark: 0x282827)
    static let sunk = color(light: 0xECEAE4, dark: 0x302F2C)
    static let ink = color(light: 0x151515, dark: 0xF4F3F1)
    static let slate = color(light: 0x4A4845, dark: 0xB5B2AE)

    #if os(macOS)
    static let control: CGFloat = 30
    static func color(light: UInt32, dark: UInt32) -> Color { W.dynamic(light: light, dark: dark) }
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    #else
    static let control: CGFloat = 44
    static func color(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        })
    }
    /// Text styles, so replies follow the reader's Dynamic Type size.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size >= 14 ? .callout : (size >= 13 ? .subheadline : .footnote), weight: weight)
    }
    #endif
}
