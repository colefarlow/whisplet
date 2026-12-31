import SwiftUI

/// Home's banner. Copy and action share one line when they fit and stack when
/// they do not, so a long shortcut or setup message is never clipped. The
/// artwork is dark in both appearances, so its text and button colors are fixed.
struct DictationWelcomeCard<Actions: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions
    private let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) { copy; actions.fixedSize() }
            VStack(alignment: .leading, spacing: 16) { copy; actions }
        }
        .padding(24).frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .background {
            Color(rgb: 0x4B3D38)
                .overlay { Image("HomeAtmosphere").resizable().scaledToFill() }
                .overlay(Color.black.opacity(0.24))
                .clipShape(shape).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var copy: some View {
        VStack(alignment: .leading, spacing: 6) {
            headline.foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            // The ideal width lets a long detail wrap beside the button.
            Text(detail).font(WFont.home(14)).foregroundStyle(.white.opacity(0.9)).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(idealWidth: 300, maxWidth: .infinity, alignment: .leading)
        }
    }

    private var headline: Text {
        let first = title.prefix { $0 != " " }
        return Text(first).font(WFont.editorial(25, italic: true))
            + Text(title.dropFirst(first.count)).font(WFont.editorial(25))
    }
}

/// Ivory in both appearances because it always sits on the banner artwork.
struct HeroButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WFont.home(14, .semibold)).foregroundStyle(Color(rgb: 0x1F1B18))
            .padding(.vertical, 9).padding(.horizontal, 18)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(rgb: 0xFFFBF0)))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}
