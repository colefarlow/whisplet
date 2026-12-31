import AppKit
import SwiftUI

/// Explicit rewrites. Nothing here runs on its own — the user picks the text and
/// the transform, and the original is always kept.
struct TransformsScreen: View {
    @Environment(AppState.self) private var state
    @State private var source: String = ""
    @State private var result: TextResult?
    @State private var running: TransformKind?
    @State private var problem: String?

    /// The transforms in the accepted design, plus action items, which the
    /// runtime also supports.
    private var kinds: [TransformKind] {
        [.summary, .bulletPoints, .actionItems, .email, .commitMessage, .plainEnglish]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(
                eyebrow: "Experimental",
                title: "Transforms",
                intro: "Rewrite something you dictated. Every one of these is a deliberate request to the local model, and your original stays exactly as it is. The result is shown next to the source so you can check it before using it — the installed models have been caught changing numbers and dropping sentences.")

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    MonoLabel(text: "Text to work on")
                    Spacer()
                    if let record = state.store.history.first {
                        Button("Use the latest dictation") { source = record.bestText }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                TextEditor(text: $source)
                    .font(WFont.ui(15))
                    .foregroundStyle(W.ink)
                    .scrollContentBackground(.hidden)
                    .padding(16)
                    .frame(minHeight: 140)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
            }

            VStack(spacing: 12) {
                ForEach(kinds) { kind in
                    TransformRow(kind: kind,
                                 isRunning: running == kind,
                                 isSupported: Self.isSupported(kind),
                                 canRun: !state.meetings.busy && !state.isManagingModels && !source.trimmed.isEmpty && running == nil) {
                        Task { await run(kind) }
                    }
                }
            }

            if let problem {
                MistCard(radius: 16, padding: 18) {
                    Text(problem).wUI(13.5).foregroundStyle(W.slate)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let result {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        MonoLabel(text: resultLabel(result))
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(result.text, forType: .string)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        Button("Save as a note") {
                            var note = Note()
                            note.title = "Transform"
                            note.body = result.text
                            note.sourceText = source
                            state.store.addNote(note)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                    // Source and output together. Reading them side by side is
                    // the only way to catch the model quietly changing a number
                    // or dropping a sentence, which it does.
                    HStack(alignment: .top, spacing: 12) {
                        comparison("What you gave it", source, tint: W.sunk)
                        comparison("What it produced", result.text, tint: W.mist)
                    }
                    Text("Check the two against each other before you use the result. Whisplet does not correct the model's mistakes for you.")
                        .wUI(12.5).foregroundStyle(W.smoke)
                }
            }
        }
        .onAppear {
            if let handed = state.transformText {
                source = handed
                state.transformText = nil
            }
        }
    }

    /// Cleanup is not offered here; it is a separate step that runs during a
    /// dictation. Everything else the runtime can do.
    static func isSupported(_ kind: TransformKind) -> Bool { kind != .cleanUp }

    private func resultLabel(_ result: TextResult) -> String {
        var parts = ["Result", result.modelName, formattedSeconds(result.seconds)]
        if let load = result.loadSeconds { parts.append("+\(formattedSeconds(load)) to load") }
        return parts.joined(separator: " · ")
    }

    private func comparison(_ title: String, _ text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel(text: title)
            Text(text)
                .wUI(14).foregroundStyle(W.ink)
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint))
        }
    }

    private func run(_ kind: TransformKind) async {
        guard !state.meetings.busy, !state.isManagingModels else { return }
        running = kind
        problem = nil
        defer { running = nil }
        do {
            result = try await state.transform(source, kind: kind)
        } catch {
            result = nil
            let message = (error as? RuntimeError)?.errorDescription ?? error.localizedDescription
            let advice = (error as? RuntimeError)?.recoverySuggestion
            problem = [message, advice].compactMap { $0 }.joined(separator: " ")
        }
    }
}

private struct TransformRow: View {
    let kind: TransformKind
    let isRunning: Bool
    let isSupported: Bool
    let canRun: Bool
    let run: () -> Void

    var body: some View {
        MistCard(radius: 16, padding: 18) {
            HStack(alignment: .center, spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(isSupported ? W.accent : W.smoke)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(kind.title).wUI(16, .semibold).foregroundStyle(W.ink)
                    Text(isSupported ? kind.detail : "Not in the local runtime yet, so Whisplet will not pretend to run it.")
                        .wUI(13.5).foregroundStyle(W.slate)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if isSupported {
                    Button(isRunning ? "Working…" : "Run", action: run)
                        .buttonStyle(TertiaryButtonStyle())
                        .disabled(!canRun)
                } else {
                    UnavailableChip(text: "Not available")
                }
            }
        }
    }

    private var symbol: String {
        switch kind {
        case .cleanUp: return "sparkles"
        case .bulletPoints: return "list.bullet"
        case .email: return "envelope"
        case .commitMessage: return "chevron.left.forwardslash.chevron.right"
        case .plainEnglish: return "character.book.closed"
        case .summary: return "text.alignleft"
        case .actionItems: return "checklist"
        }
    }
}
