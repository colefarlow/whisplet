import SwiftUI

struct DictionaryScreen: View {
    @Environment(AppState.self) private var state
    @AppStorage("dictionary.introductionDismissed") private var introductionDismissed = false
    @State private var query = ""
    @State private var editor: DictionaryEditorSelection?
    @State private var deleting: DictionaryEntry?
    private var entries: [DictionaryEntry] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.store.dictionary.filter { search.isEmpty || $0.term.localizedCaseInsensitiveContains(search) || $0.soundsLike.localizedCaseInsensitiveContains(search) }
    }
    private var busy: Bool { state.coordinator.phase.isBusy || state.meetings.busy || state.pronunciation.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .center) {
                PageHeader(title: "Dictionary", intro: "Your words, spelled your way.")
                Spacer()
                Button { editor = .init(entry: nil) } label: {
                    Label("Add new word", systemImage: "plus")
                }.buttonStyle(PrimaryButtonStyle()).disabled(busy).opacity(busy ? 0.45 : 1)
            }
            if !introductionDismissed { introduction }
            HStack(spacing: 16) {
                Text("\(state.store.dictionary.count) \(state.store.dictionary.count == 1 ? "word" : "words")")
                    .font(WFont.ui(13, .medium)).foregroundStyle(W.slate)
                Spacer()
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(W.slate)
                    TextField("Search dictionary", text: $query).textFieldStyle(.plain)
                        .accessibilityLabel("Search dictionary")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear search").foregroundStyle(W.slate)
                    }
                }.font(WFont.ui(13)).padding(10).frame(width: 230)
                    .background(W.mist, in: RoundedRectangle(cornerRadius: 8))
            }
            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: query.isEmpty ? "book.closed" : "magnifyingglass")
                        .font(.system(size: 26, weight: .light)).foregroundStyle(W.slate)
                    Text(query.isEmpty ? "A little dictionary, all yours." : "No matching words")
                        .font(.system(size: 23, weight: .regular, design: .serif)).foregroundStyle(W.ink)
                    Text(query.isEmpty ? "Start with a name you use often, or a phrase Whisplet keeps getting wrong." : "Try another spelling or clear your search.")
                        .font(WFont.ui(13)).foregroundStyle(W.slate).multilineTextAlignment(.center).frame(maxWidth: 360)
                    if query.isEmpty {
                        Button("Add your first word") { editor = .init(entry: nil) }
                            .buttonStyle(SecondaryButtonStyle()).padding(.top, 6).disabled(busy)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 38)
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(W.line, lineWidth: 1))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        DictionaryListRow(entry: entry, busy: busy,
                            edit: { editor = .init(entry: entry) }, delete: { deleting = entry })
                        if index < entries.count - 1 { Divider().overlay(W.line).padding(.horizontal, 18) }
                    }
                }.background(W.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(W.line, lineWidth: 1))
            }
            Label("Saved on this Mac", systemImage: "laptopcomputer")
                .font(WFont.ui(12)).foregroundStyle(W.slate)
        }
        .frame(maxWidth: 960).frame(maxWidth: .infinity, alignment: .center)
        .sheet(item: $editor) { selection in DictionaryEntryEditor(entry: selection.entry) }
        .alert("Delete this dictionary entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete", role: .destructive) {
                if let deleting { state.store.deleteDictionaryEntry(deleting.id) }
                deleting = nil
            }
        } message: { Text("The word and any saved pronunciation examples will be removed.") }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Text("Make room for your words.")
                    .font(.system(size: 32, weight: .regular, design: .serif)).foregroundStyle(.white)
                Spacer(minLength: 12)
                Button { introductionDismissed = true } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white).padding(7).background(.white.opacity(0.15), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Dismiss dictionary introduction")
            }
            Text("Save a name, fix a recurring mix-up, or teach Whisplet how you say it.")
                .font(WFont.ui(14)).foregroundStyle(.white).lineSpacing(4).frame(maxWidth: 560, alignment: .leading)
            HStack(spacing: 8) {
                Image(systemName: "textformat.abc")
                Text("Names & terms")
                Text("·").padding(.horizontal, 4)
                Image(systemName: "arrow.right")
                Text("Replacements")
                Text("·").padding(.horizontal, 4)
                Image(systemName: "waveform")
                Text("Pronunciation")
            }.font(WFont.ui(12, .medium)).foregroundStyle(.white.opacity(0.95)).padding(.top, 10)
        }
        .padding(28).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { size in
                ZStack {
                    Color(red: 0.19, green: 0.16, blue: 0.15)
                    RadialGradient(colors: [Color(red: 0.56, green: 0.32, blue: 0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: size.size.width * 0.7)
                    RadialGradient(colors: [Color(red: 0.34, green: 0.40, blue: 0.34), .clear], center: .top, startRadius: 0, endRadius: size.size.width * 0.45)
                    RadialGradient(colors: [Color(red: 0.55, green: 0.30, blue: 0.12), .clear], center: .trailing, startRadius: 0, endRadius: size.size.width * 0.45)
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct DictionaryEditorSelection: Identifiable {
    let id = UUID()
    var entry: DictionaryEntry?
}

private struct DictionaryListRow: View {
    let entry: DictionaryEntry
    let busy: Bool
    let edit: () -> Void
    let delete: () -> Void
    @State private var hovered = false
    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                if DictionaryEntryDraft.kind(for: entry) == .replacement {
                    Text(entry.soundsLike).foregroundStyle(W.slate)
                    Image(systemName: "arrow.right").font(.system(size: 11)).foregroundStyle(W.slate)
                }
                Text(entry.term).foregroundStyle(W.ink)
            }.font(WFont.ui(14)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if entry.isAcoustic {
                Button(action: edit) {
                    Label(entry.canDistinguish ? "Voice trained" : "Set up voice", systemImage: "waveform")
                        .font(WFont.ui(11)).foregroundStyle(W.slate)
                }.disabled(busy).help("Edit pronunciation examples")
            }
            if !entry.isEnabled { Text("Paused").font(WFont.ui(11)).foregroundStyle(W.slate) }
            Button(action: edit) { Image(systemName: "pencil").frame(width: 26, height: 28) }
                .accessibilityLabel("Edit \(entry.term)").help("Edit word").disabled(busy)
            Button(action: delete) { Image(systemName: "trash").frame(width: 26, height: 28) }
                .accessibilityLabel("Delete \(entry.term)").help("Delete word").disabled(busy)
        }
        .buttonStyle(.plain).foregroundStyle(W.slate).padding(.horizontal, 18).padding(.vertical, 12)
        .background(hovered ? W.mist : .clear).contentShape(Rectangle()).onHover { hovered = $0 }
    }
}
