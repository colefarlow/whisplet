import SwiftUI

/// Short phrases that expand while a dictation is being processed. Triggers
/// match whole phrases, so "sign off" never fires inside "signed off on it".
struct SnippetsScreen: View {
    @Environment(AppState.self) private var state
    /// A snippet being written. It exists only here until the user taps Done,
    /// so dismissing the editor leaves nothing behind — least of all a trigger
    /// with a blank body, which would delete the phrase from every dictation.
    @State private var draft: Snippet?
    @State private var trigger = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .firstTextBaseline) {
                PageHeader(
                    title: "Snippets",
                    intro: "Say the trigger and Whisplet writes the whole thing. Expansion happens after recognition and before insertion.")
                Spacer(minLength: 24)
            }

            HStack(spacing: 12) {
                WhispletField(placeholder: "Say this…", text: $trigger, symbol: "plus") { add() }
                Button("+ New snippet", action: add)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(trigger.trimmed.isEmpty)
            }

            if state.store.snippets.isEmpty {
                EmptyState(headline: "No snippets",
                           detail: "Add a trigger phrase and the text it should become. The count on each card is real use, not an estimate.")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14)], spacing: 14) {
                    ForEach(state.store.snippets) { snippet in
                        SnippetCard(snippet: snippet) { draft = snippet }
                    }
                }
            }
        }
        .sheet(item: $draft) { snippet in
            SnippetEditor(snippet: snippet).environment(state)
        }
    }

    private func add() {
        let name = trigger.trimmed
        guard !name.isEmpty else { return }
        draft = Snippet(trigger: name, body: "")
        trigger = ""
    }
}

private struct SnippetCard: View {
    let snippet: Snippet
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            MistCard(radius: 18, padding: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("“\(snippet.trigger)”".uppercased())
                        .wMono(11)
                        .foregroundStyle(W.accent)
                        .padding(.vertical, 3).padding(.horizontal, 9)
                        .background(Capsule().fill(W.accentSoft))
                    Text(snippet.body)
                        .wUI(14).foregroundStyle(W.ink)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(W.card))
                    MonoLabel(text: snippet.uses == 0 ? "Not used yet" : "Used \(snippet.uses) times")
                }
            }
        }
        .buttonStyle(.plain)
    }
}

private struct SnippetEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Snippet

    init(snippet: Snippet) { _draft = State(initialValue: snippet) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Snippet").wDisplay(30).foregroundStyle(W.ink)
                Spacer()
                Button("Delete") { state.store.deleteSnippet(draft.id); dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                Button("Done") { state.store.updateSnippet(draft); dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.trigger.trimmed.isEmpty || draft.body.trimmed.isEmpty)
            }
            VStack(alignment: .leading, spacing: 8) {
                MonoLabel(text: "When you say")
                WhispletField(placeholder: "my sign off", text: $draft.trigger)
            }
            VStack(alignment: .leading, spacing: 8) {
                MonoLabel(text: "Write this")
                TextEditor(text: $draft.body)
                    .font(WFont.ui(15))
                    .foregroundStyle(W.ink)
                    .scrollContentBackground(.hidden)
                    .padding(16)
                    .frame(minHeight: 180)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
            }
            Text("The trigger is matched as a whole phrase, ignoring case. Both halves need something in them; closing without Done keeps nothing.")
                .wUI(13).foregroundStyle(W.smoke)
        }
        .padding(28)
        .frame(width: 560, height: 480)
        .background(W.card)
        .onExitCommand { dismiss() }
    }
}
