import SwiftUI

/// Cleanup settings per kind of app. These are the axes the cleanup model is
/// actually driven by, not free-text instructions.
struct StyleScreen: View {
    @Environment(AppState.self) private var state
    @State private var category: StyleProfile.Category = .messaging

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageHeader(
                title: "Style",
                intro: "How Whisplet cleans up what you said, depending on where it is going. These settings only apply while cleanup is switched on, which it is not by default.")

            WhispletTabs(tabs: StyleProfile.Category.allCases.map { ($0, $0.title) },
                         selection: $category)

            InvertedCard(radius: 22, padding: 26) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(headline).wDisplay(30, .semibold).foregroundStyle(W.onInv)
                    Text(subhead).wUI(14).foregroundStyle(W.onInvSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            let profile = state.store.style(for: category)

            controlCard("Capitalisation",
                        StyleControls.Capitalisation.allCases.map { ($0, $0.title) },
                        profile.controls.capitalisation) { choice in
                var updated = profile
                updated.controls.capitalisation = choice
                state.store.updateStyle(updated)
            }

            controlCard("Punctuation",
                        StyleControls.Punctuation.allCases.map { ($0, $0.title) },
                        profile.controls.punctuation) { choice in
                var updated = profile
                updated.controls.punctuation = choice
                state.store.updateStyle(updated)
            }

            // What the model does with filler and spoken corrections is not a
            // setting: it does both, unreliably, and no switch changes that.
            // Saying so is more use than a toggle that does nothing.
            MistCard(radius: 18, padding: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    MonoLabel(text: "What cleanup always does")
                    Text("It tries to drop filler words and to honour spoken corrections such as \u{201C}nine, no, ten\u{201D}. Neither is a setting, and neither is reliable: the same model has been seen changing a time, dropping a sentence and getting a name wrong. Read what it produces before you rely on it.")
                        .wUI(13.5).foregroundStyle(W.slate)
                        .frame(maxWidth: 620, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("Cleanup is experimental. The installed model has been seen changing a time, dropping sentences and getting a name wrong, and it still fails the \u{201C}nine, no, ten\u{201D} correction. Whisplet does not paper over that with find-and-replace. The raw transcript is always kept, and cleanup is off unless you turn it on.")
                .wUI(13).foregroundStyle(W.smoke)
                .frame(maxWidth: 620, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var headline: String {
        switch category {
        case .messaging: return "Applies in messaging apps"
        case .email: return "Applies in mail apps"
        case .code: return "Applies in editors and terminals"
        case .everythingElse: return "Applies everywhere else"
        }
    }

    private var subhead: String {
        let apps: [String]
        switch category {
        case .messaging: apps = ["Messages", "Slack", "Discord", "WhatsApp", "Teams"]
        case .email: apps = ["Mail", "Outlook", "Spark", "Superhuman"]
        case .code: apps = ["Xcode", "VS Code", "Zed", "Terminal", "iTerm"]
        case .everythingElse: return "Any app Whisplet does not recognise as one of the others."
        }
        return "Recognised apps: " + apps.joined(separator: ", ") + "."
    }

    private func controlCard<Choice: Hashable>(
        _ title: String,
        _ options: [(Choice, String)],
        _ selected: Choice,
        _ apply: @escaping (Choice) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: title)
            HStack(spacing: 12) {
                ForEach(options, id: \.0) { option in
                    Button { apply(option.0) } label: {
                        Text(option.1)
                            .wUI(14, selected == option.0 ? .semibold : .regular)
                            .foregroundStyle(W.ink)
                            .padding(.vertical, 12).padding(.horizontal, 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(W.mist))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(selected == option.0 ? W.accent : .clear, lineWidth: 2)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

}
