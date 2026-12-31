import SwiftUI

struct DictionaryEntryEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DictionaryEntryDraft
    @State private var savedID: UUID?
    @State private var enabled: Bool
    @State private var confirmReset = false
    @State private var installing = false
    @State private var setupMessage: String?
    @State private var installed = VocabularyModel.isInstalled
    @FocusState private var focused: Field?
    private enum Field { case term, heard }

    init(entry: DictionaryEntry?) {
        _draft = State(initialValue: DictionaryEntryDraft(entry: entry))
        _savedID = State(initialValue: entry?.id)
        _enabled = State(initialValue: entry?.isEnabled ?? true)
    }
    private var savedEntry: DictionaryEntry? { state.store.dictionary.first { $0.id == savedID } }
    private var willResetExamples: Bool {
        guard let current = savedEntry, !(current.examples ?? []).isEmpty else { return false }
        return draft.kind != .pronunciation || current.term != draft.term.trimmed || current.soundsLike != draft.heard.trimmed
    }
    private var capturing: Bool { state.pronunciation.busy }
    private var blocked: Bool { capturing || state.coordinator.phase.isBusy || state.meetings.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Text(savedID == nil ? "Add new word" : "Edit word").font(WFont.ui(22, .semibold)).foregroundStyle(W.ink)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark").padding(6) }
                    .buttonStyle(.plain).foregroundStyle(W.slate).accessibilityLabel("Close word editor")
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("What would you like to do?").font(WFont.ui(13, .medium)).foregroundStyle(W.ink)
                Picker("Entry type", selection: $draft.kind) {
                    ForEach(DictionaryEntryDraft.Kind.allCases) { kind in Text(kind.title).tag(kind) }
                }.pickerStyle(.segmented).labelsHidden().disabled(capturing)
                Text(draft.kind.detail).font(WFont.ui(13)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 16) {
                if draft.kind == .replacement {
                    field("Replace this", placeholder: "For example, swift you eye", value: $draft.heard, focus: .heard)
                    field("With this", placeholder: "For example, SwiftUI", value: $draft.term, focus: .term)
                } else {
                    field(draft.kind == .word ? "Word or name" : "Word to recognize", placeholder: draft.kind == .word ? "For example, Whisplet or PhotoKit" : "For example, auth", value: $draft.term, focus: .term)
                    if draft.kind == .pronunciation {
                        field("Usually heard as", placeholder: "For example, off", value: $draft.heard, focus: .heard)
                    }
                }
            }.disabled(capturing)
            if let message = draft.validationMessage {
                Text(message).font(WFont.ui(12)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            } else if draft.kind == .word {
                Text("When this word appears in your transcript, Whisplet uses the spelling and capitalization above. No recording needed.")
                    .font(WFont.ui(12)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            }
            if willResetExamples {
                Label("Saving these changes resets the voice examples for the previous word.", systemImage: "exclamationmark.circle")
                    .font(WFont.ui(12)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            }
            if draft.kind == .pronunciation, let entry = savedEntry, !willResetExamples {
                Divider()
                training(entry)
            } else if draft.kind == .pronunciation {
                Text("Save the word first. Then record two examples of each word here.")
                    .font(WFont.ui(12)).foregroundStyle(W.slate)
            }
            if savedID != nil {
                Toggle("Use this entry during dictation", isOn: $enabled).toggleStyle(.checkbox)
                    .font(WFont.ui(13)).disabled(capturing)
            }
            Divider()
            HStack {
                if savedID != nil {
                    Text("\(savedEntry?.hits ?? 0) matches").font(WFont.ui(12)).foregroundStyle(W.slate)
                }
                Spacer()
                Button("Cancel") { close() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button(saveTitle, action: save).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(draft.validationMessage != nil || blocked)
                    .opacity(draft.validationMessage != nil || blocked ? 0.4 : 1)
            }
        }
        .padding(28).frame(width: 570).background(W.card)
        .onAppear { focused = draft.kind == .replacement ? .heard : .term }
        .onDisappear {
            if state.pronunciation.entryID == savedID { Task { await state.pronunciation.cancel() } }
        }
        .alert("Reset pronunciation examples?", isPresented: $confirmReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                if var entry = savedEntry { entry.examples = nil; state.store.updateDictionaryEntry(entry); draft = .init(entry: entry) }
            }
        } message: { Text("You can record fresh examples afterward. The dictionary word will stay.") }
    }
    private var saveTitle: String {
        if savedID == nil { return draft.kind == .pronunciation ? "Save and train" : "Add word" }
        return "Save changes"
    }
    private func field(_ label: String, placeholder: String, value: Binding<String>, focus: Field) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(WFont.ui(13, .medium)).foregroundStyle(W.ink)
            TextField(placeholder, text: value).textFieldStyle(.plain).font(WFont.ui(15)).foregroundStyle(W.ink)
                .padding(12).background(W.mist, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused == focus ? W.ink.opacity(0.6) : W.line, lineWidth: 1))
                .focused($focused, equals: focus).accessibilityLabel(label)
        }
    }
    @ViewBuilder private func training(_ entry: DictionaryEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your pronunciation").font(WFont.ui(14, .semibold)).foregroundStyle(W.ink)
                Spacer()
                Button("Reset examples") { confirmReset = true }.buttonStyle(.plain).font(WFont.ui(12))
                    .disabled((entry.examples ?? []).isEmpty || blocked)
            }
            if state.pronunciation.entryID == entry.id && state.pronunciation.recording {
                Label("Say “\(state.pronunciation.isContrast ? entry.soundsLike : entry.term)” on its own", systemImage: "waveform")
                    .font(WFont.ui(14)).foregroundStyle(W.ink)
                HStack {
                    Button("Stop and save") { Task { await state.pronunciation.finish() } }.buttonStyle(.borderedProminent)
                    Button("Cancel recording") { Task { await state.pronunciation.cancel() } }.buttonStyle(.bordered)
                }
            } else {
                HStack(spacing: 12) {
                    Button("Say “\(entry.term)” · \(entry.positiveExamples.count)/2") { record(entry, contrast: false) }
                    Button("Say “\(entry.soundsLike)” · \(entry.contrastExamples.count)/2") { record(entry, contrast: true) }
                }.buttonStyle(.bordered).disabled(blocked)
            }
            Text(entry.canDistinguish ? "Your examples are distinguishable and ready for personal matching." :
                (entry.positiveExamples.count >= 2 && entry.contrastExamples.count >= 2 ?
                 "These examples sound too similar. Whisplet will leave the original word unchanged. Try clearer examples." :
                 "Say each word twice, using your usual microphone. Recording stops after four seconds."))
                .font(WFont.ui(12)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            if let message = state.pronunciation.message {
                Text(message).font(WFont.ui(12)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Privacy and recognition settings") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Experimental matching. Voice features stay on this Mac until you reset or delete the word. Setup audio is discarded. Similar examples never authorize a replacement.")
                    Text(installed ? "The optional general vocabulary model is installed. Personal examples work without it." : "The optional 103 MB vocabulary model can help longer words without voice examples. Personal examples work without a download.")
                    if let setupMessage { Text(setupMessage) }
                    if !installed {
                        Button(installing ? "Downloading…" : "Download vocabulary model") { Task { await installModel() } }.disabled(installing)
                    }
                }.font(WFont.ui(12)).foregroundStyle(W.slate).padding(.top, 8)
            }.font(WFont.ui(12)).foregroundStyle(W.slate)
        }
    }
    private func save() {
        guard draft.validationMessage == nil, !blocked else { return }
        let isNew = savedID == nil
        var entry = draft.makeEntry()
        if let current = savedEntry {
            entry.hits = current.hits
            if !willResetExamples && current.term == entry.term && current.soundsLike == entry.soundsLike && current.isAcoustic == entry.isAcoustic { entry.examples = current.examples }
        }
        if willResetExamples { entry.examples = nil }
        entry.enabled = enabled
        state.store.saveDictionaryEntry(entry)
        if isNew && draft.kind == .pronunciation { savedID = entry.id; draft = .init(entry: entry); focused = nil }
        else { dismiss() }
    }
    private func close() {
        Task {
            if state.pronunciation.entryID == savedID { await state.pronunciation.cancel() }
            dismiss()
        }
    }
    private func record(_ entry: DictionaryEntry, contrast: Bool) {
        guard !blocked else { return }
        Task {
            guard state.hasMicrophoneAccess else { state.pronunciation.message = "Enable microphone access in Settings first."; return }
            await state.pronunciation.start(entry: entry, contrast: contrast, deviceID: state.preferences.microphoneID)
        }
    }
    private func installModel() async {
        installing = true
        defer { installing = false }
        do {
            try await VocabularyModel.install { text in await MainActor.run { setupMessage = text } }
            installed = VocabularyModel.isInstalled; setupMessage = "Ready for offline use."
        } catch { setupMessage = error.localizedDescription }
    }
}
