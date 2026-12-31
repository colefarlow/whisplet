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
                intro: "How Whisplet cleans up what you said, depending on where it is going. These settings apply while Clean up speech is on in Settings. If Match the app\u{2019}s style is off, Everything else is used in every app.")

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

            // Not settings, so they are stated rather than shown as switches.
            MistCard(radius: 18, padding: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    MonoLabel(text: "What cleanup always does")
                    Text("It removes hesitation and repeated starts, and keeps your wording, names and numbers. It follows a few clear spoken corrections, such as \u{201C}at 9 no 10\u{201D}, and leaves unclear ones as you said them.")
                        .wUI(13.5).foregroundStyle(W.slate)
                        .frame(maxWidth: 620, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("The original transcript is always available. Speech recognition can still mishear a name or number, so check anything important.")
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
                    .accessibilityAddTraits(selected == option.0 ? .isSelected : [])
                }
            }
        }
    }

}
