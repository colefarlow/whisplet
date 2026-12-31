import SwiftUI

struct DictionaryView: View {
    let model: AppModel
    @State private var editing: DictionaryTerm?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeading(title: "Dictionary", subtitle: "Fix spellings after transcription. Pronunciation aliases replace matching phrases; plain terms match the same spelling, ignoring case.")
                Button { editing = DictionaryTerm(term: "", soundsLike: "") } label: { Label("Add word", systemImage: "plus").fontWeight(.semibold) }.frame(minHeight: 44)
                if model.dictionary.isEmpty {
                    Text("Add a preferred spelling and, optionally, the phrase transcription confuses it with. These are text replacements, not recognizer training.").foregroundStyle(WhispletTheme.muted).whispletCard()
                }
                ForEach(model.dictionary) { term in
                    Button { editing = term } label: {
                        HStack { VStack(alignment: .leading, spacing: 6) { Text(term.term).fontWeight(.semibold).foregroundStyle(WhispletTheme.ink); if !term.soundsLike.isEmpty { Text(term.soundsLike).font(.subheadline).foregroundStyle(WhispletTheme.muted) } }; Spacer(); Image(systemName: "chevron.right").font(.caption) }.frame(minHeight: 44).padding(.vertical, 10)
                    }
                    Divider()
                }
            }.padding(20)
        }.background(WhispletTheme.canvas).modifier(BrandedToolbar(model: model))
            .sheet(item: $editing) { term in TermEditor(model: model, term: term) }
    }
}
private struct TermEditor: View {
    let model: AppModel
    @State var term: DictionaryTerm
    @Environment(\.dismiss) private var dismiss
    private var duplicate: Bool { model.dictionary.contains { $0.id != term.id && $0.term.caseInsensitiveCompare(term.term.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame } }
    var body: some View {
        NavigationStack {
            Form {
                Section(header: formNote("Word or name")) { TextField("e.g. Whisplet", text: $term.term).textInputAutocapitalization(.words).autocorrectionDisabled(); TextField("Sounds like (optional)", text: $term.soundsLike).autocorrectionDisabled() }
                if duplicate { Text("This word is already in your dictionary.").foregroundStyle(.red) }
                if model.dictionary.contains(where: { $0.id == term.id }) { Button("Delete word", role: .destructive) { model.deleteTerm(term.id); dismiss() } }
            }.navigationTitle("Dictionary word").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { term.term = term.term.trimmingCharacters(in: .whitespacesAndNewlines); model.saveTerm(term); dismiss() }.disabled(term.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || duplicate) }
            }
        }.presentationDetents([.medium, .large])
    }
}
struct SnippetsView: View {
    let model: AppModel
    @State private var editing: TextSnippet?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack { PageHeading(title: "Snippets"); Button("+ New") { editing = TextSnippet(trigger: "", text: "") }.fontWeight(.semibold).frame(minWidth: 60, minHeight: 44) }
                Text("Say the trigger, get the block. Save the words you use again and again.").font(.subheadline).foregroundStyle(WhispletTheme.muted)
                if model.snippets.isEmpty { Text("Your shortcuts start here. Add a trigger like “my sign off” and the exact text you want inserted.").foregroundStyle(WhispletTheme.muted).whispletCard() }
                ForEach(model.snippets) { snippet in
                    Button { editing = snippet } label: {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack { Text("“\(snippet.trigger)”").fontWeight(.semibold).foregroundStyle(WhispletTheme.blue); Spacer(); Image(systemName: "ellipsis") }
                            Text(snippet.text).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(WhispletTheme.ink)
                        }.whispletCard()
                    }.buttonStyle(.plain)
                }
            }.padding(20)
        }.background(WhispletTheme.canvas).modifier(BrandedToolbar(model: model))
            .sheet(item: $editing) { snippet in SnippetEditor(model: model, snippet: snippet) }
    }
}
private struct SnippetEditor: View {
    let model: AppModel
    @State var snippet: TextSnippet
    @Environment(\.dismiss) private var dismiss
    private var duplicate: Bool { model.snippets.contains { $0.id != snippet.id && $0.trigger.caseInsensitiveCompare(snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame } }
    var body: some View {
        NavigationStack {
            Form {
                Section(header: formNote("Say this")) { TextField("Trigger phrase", text: $snippet.trigger).textInputAutocapitalization(.never).autocorrectionDisabled() }
                Section(header: formNote("Insert this")) { TextEditor(text: $snippet.text).frame(minHeight: 160).accessibilityLabel("Snippet text") }
                if duplicate { Text("Choose a different trigger. This one is already in use.").foregroundStyle(.red) }
                if model.snippets.contains(where: { $0.id == snippet.id }) { Button("Delete snippet", role: .destructive) { model.deleteSnippet(snippet.id); dismiss() } }
            }.navigationTitle("Snippet").navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { snippet.trigger = snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines); model.saveSnippet(snippet); dismiss() }.disabled(snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || snippet.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || duplicate) }
            }
        }
    }
}
struct StyleView: View {
    @Bindable var model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeading(title: "Style", subtitle: "Choose how dictation reads after the Whisplet app cleans it up. Words transcribed directly in the keyboard are not styled.")
                if !model.cleanupReady { Label("Style needs the optional cleanup model.", systemImage: "info.circle").font(.footnote).foregroundStyle(WhispletTheme.muted) }
                ForEach(WritingStyle.allCases) { style in
                    Button { model.style = style } label: {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack { Text(style.rawValue).font(WhispletTheme.heading(22)); Spacer(); if model.style == style { Image(systemName: "checkmark.circle.fill").foregroundStyle(WhispletTheme.blue) } }
                            Text(style.detail).font(.caption).foregroundStyle(WhispletTheme.muted)
                            Text(style.example).font(.body).lineSpacing(4)
                            Text(model.style == style ? "Selected" : "Tap to use").font(.caption.bold()).foregroundStyle(model.style == style ? WhispletTheme.blue : WhispletTheme.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).whispletCard().overlay(RoundedRectangle(cornerRadius: 20).stroke(model.style == style ? WhispletTheme.blue : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).accessibilityAddTraits(model.style == style ? .isSelected : [])
                }
            }.padding(20)
        }.background(WhispletTheme.canvas).modifier(BrandedToolbar(model: model))
    }
}
