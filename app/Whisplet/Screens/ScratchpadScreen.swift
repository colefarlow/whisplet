import SwiftUI

/// A plain text pad, kept on this Mac.
struct ScratchpadScreen: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var store = state.store

        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .firstTextBaseline) {
                PageHeader(title: "Scratchpad")
                Spacer(minLength: 24)
                MonoLabel(text: "Saved on this Mac", color: W.slate)
            }

            TextEditor(text: $store.scratchpad)
                .font(WFont.ui(16))
                .foregroundStyle(W.ink)
                .lineSpacing(16 * 0.65)
                .scrollContentBackground(.hidden)
                .padding(EdgeInsets(top: 24, leading: 28, bottom: 24, trailing: 28))
                .frame(minHeight: 420, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(W.mist))
                .accessibilityLabel(Text("Scratchpad text"))

            HStack(spacing: 12) {
                Button("Summarise this") {
                    state.transformText = store.scratchpad
                    state.show(.transforms)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(store.scratchpad.trimmed.isEmpty)
                Button("Save as a note") {
                    var note = Note()
                    note.title = "From the scratchpad"
                    note.body = store.scratchpad
                    state.store.addNote(note)
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(store.scratchpad.trimmed.isEmpty)
                Spacer()
                Text("Saved automatically as you type.")
                    .wUI(13).foregroundStyle(W.smoke)
            }
        }
    }
}
