import SwiftUI

/// Notes you can write, and summaries the local model makes from something you
/// dictated. A summary never replaces its source.
struct NotesScreen: View {
    @Environment(AppState.self) private var state
    @State private var editing: Note?
    @State private var summarising: UUID?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .firstTextBaseline) {
                PageHeader(title: "Notes")
                Spacer(minLength: 24)
                // The note exists only in the editor until it closes, and a
                // blank one is never kept.
                Button("+ New note") { editing = Note() }
                    .buttonStyle(PrimaryButtonStyle())
            }

            summariseCard

            if let problem {
                MistCard(radius: 16, padding: 18) {
                    Text(problem).wUI(13.5).foregroundStyle(W.slate)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if state.store.notes.isEmpty {
                EmptyState(headline: "No notes yet",
                           detail: "Write one here, or summarise something you dictated. Notes are kept on this Mac until you delete them.")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14)], spacing: 14) {
                    ForEach(state.store.notes) { note in
                        NoteCard(note: note) { editing = note }
                    }
                }
            }
        }
        .sheet(item: $editing) { note in
            NoteEditor(note: note)
                .environment(state)
        }
    }

    private var summariseCard: some View {
        MistCard(radius: 26, padding: 26) {
            VStack(alignment: .leading, spacing: 12) {
                MonoLabel(text: "Local summary")
                Text("Summarise anything you dictated")
                    .wDisplay(30, .semibold).foregroundStyle(W.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(latest == nil
                     ? "Once you have dictated something, you can turn it into a short note here. The original transcript is always kept."
                     : "Turns your most recent dictation into a short note. The original transcript is kept exactly as it is.")
                    .wUI(14).foregroundStyle(W.slate)
                    .frame(maxWidth: 560, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button(summarising == nil ? "Summarise the latest dictation" : "Summarising…") {
                    Task { await summarise() }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(state.meetings.busy || state.isManagingModels || latest == nil || summarising != nil)
                .help(latest == nil ? "Dictate something first." : "Runs the summary model on this Mac.")
            }
        }
    }

    private var latest: DictationRecord? { state.store.history.first }

    private func summarise() async {
        guard !state.meetings.busy, !state.isManagingModels, let record = latest else { return }
        summarising = record.id
        problem = nil
        defer { summarising = nil }
        do {
            let result = try await state.transform(record.bestText, kind: .summary)
            var note = Note()
            note.title = "Summary — " + Self.day.string(from: record.startedAt)
            note.body = result.text
            note.sourceRecordID = record.id
            note.sourceText = record.bestText
            state.store.addNote(note)
        } catch {
            problem = (error as? RuntimeError)?.errorDescription ?? error.localizedDescription
        }
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter
    }()
}

private struct NoteCard: View {
    let note: Note
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            MistCard(radius: 18, padding: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        MonoLabel(text: Self.day.string(from: note.updatedAt))
                        Spacer()
                        if note.sourceText != nil { MonoLabel(text: "Summary") }
                    }
                    Text(note.title.isEmpty ? "Untitled" : note.title)
                        .wUI(17, .semibold).foregroundStyle(W.ink)
                        .lineLimit(2)
                    Text(note.body.isEmpty ? "Empty" : note.body)
                        .wUI(13.5).foregroundStyle(W.slate)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter
    }()
}

private struct NoteEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Note
    @State private var saved: Note
    @State private var confirmingDelete = false

    init(note: Note) {
        _draft = State(initialValue: note)
        _saved = State(initialValue: note)
    }

    private var isBlank: Bool { (draft.title + draft.body).allSatisfy(\.isWhitespace) }
    private var isStored: Bool { state.store.notes.contains { $0.id == draft.id } }

    private func save() {
        guard draft != saved, !isBlank else { return }
        state.store.updateNote(draft)
        saved = draft
    }

    /// Done and Escape both keep the edits. Clearing a saved note is a delete,
    /// so that asks first.
    private func close() {
        if isBlank, isStored { confirmingDelete = true } else { save(); dismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Note").wDisplay(30).foregroundStyle(W.ink)
                Spacer()
                Button("Delete") {
                    if isBlank, !isStored { dismiss() } else { confirmingDelete = true }
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("Done", action: close)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            WhispletField(placeholder: "Title", text: $draft.title)
            TextEditor(text: $draft.body)
                .font(WFont.ui(15))
                .foregroundStyle(W.ink)
                .scrollContentBackground(.hidden)
                .padding(16)
                .frame(minHeight: 240)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
            if let source = draft.sourceText {
                VStack(alignment: .leading, spacing: 8) {
                    MonoLabel(text: "Summarised from")
                    Text(source)
                        .wUI(13).foregroundStyle(W.slate)
                        .textSelection(.enabled)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(W.mist))
                }
            }
        }
        .padding(28)
        .frame(width: 620, height: 560)
        .background(W.card)
        .onExitCommand(perform: close)
        // Covers every other way out, such as going to another screen.
        .onDisappear(perform: save)
        .alert("Delete this note?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete note", role: .destructive) {
                saved = draft
                state.store.deleteNote(draft.id)
                dismiss()
            }
        } message: { Text("This deletes the note from this Mac.") }
    }
}
