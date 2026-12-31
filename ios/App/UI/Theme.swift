import SwiftUI
import CoreText

/// The whole app shares the meeting palette, so every screen follows light and dark together.
enum WhispletTheme {
    static let canvas = PhoneMeetingInk.canvas
    static let ink = PhoneMeetingInk.ink
    static let muted = PhoneMeetingInk.slate
    /// The accent. Selection and tint are ink, not blue; put `canvas`, never white, on top of it.
    static let blue = PhoneMeetingInk.ink
    static func heading(_ size: CGFloat = 32) -> Font { .custom("AvenirNext-DemiBold", size: size, relativeTo: .largeTitle) }
    static func registerFonts() {
        if let url = Bundle.main.url(forResource: "BarlowCondensed-Bold", withExtension: "ttf") { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
    }
}
struct WhispletMark: View {
    var size: CGFloat
    private static let image: UIImage? = {
        guard let url = Bundle.main.url(forResource: "WhispletMark", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }()
    var body: some View {
        Group {
            if let image = Self.image { Image(uiImage: image).renderingMode(.template).resizable().scaledToFit() }
            else { Image(systemName: "waveform").resizable().scaledToFit() }
        }.foregroundStyle(WhispletTheme.ink).frame(width: size, height: size).accessibilityHidden(true)
    }
}
struct Brand: View {
    var body: some View {
        HStack(spacing: 8) { WhispletMark(size: 28); Text("Whisplet").font(.custom("AvenirNext-Medium", size: 20, relativeTo: .headline)) }.foregroundStyle(WhispletTheme.ink)
    }
}
/// A form section title or row value. The system's own gray is too faint in light mode.
func formNote(_ text: String) -> Text { Text(text).foregroundStyle(WhispletTheme.muted) }
struct PageHeading: View {
    var title: String
    var subtitle: String?
    /// Short screens: smaller type, and the title may use the full width.
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            Text(compact ? title.replacingOccurrences(of: "\n", with: " ") : title).font(WhispletTheme.heading(compact ? 26 : 32)).tracking(-0.4)
                .foregroundStyle(WhispletTheme.ink)
            if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(WhispletTheme.muted).lineSpacing(4) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct PrimaryButton: View {
    var title: String
    var systemImage: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack { Spacer(); if let systemImage { Image(systemName: systemImage) }; Text(title).font(.custom("AvenirNext-DemiBold", size: 17, relativeTo: .body)); Spacer() }.padding(.vertical, 18)
        }.buttonStyle(.plain).foregroundStyle(WhispletTheme.canvas).background(WhispletTheme.ink, in: RoundedRectangle(cornerRadius: 16))
    }
}
struct Eyebrow: View {
    var text: String
    var body: some View { Text(text).font(.custom("AvenirNext-Medium", size: 13, relativeTo: .footnote)).foregroundStyle(WhispletTheme.muted) }
}
extension GeometryProxy {
    /// Width of a system button strip down the trailing side. Zero when the bars are at the top and bottom.
    var sideRail: CGFloat { max(0, safeAreaInsets.trailing - safeAreaInsets.leading) }
}
extension View {
    func whispletCard(padding: CGFloat = 20) -> some View {
        self.padding(padding).foregroundStyle(WhispletTheme.ink).background(PhoneMeetingInk.card, in: RoundedRectangle(cornerRadius: 20))
    }
    /// Keeps lines readable on a wide display.
    func readableColumn() -> some View { frame(maxWidth: 600, alignment: .leading).frame(maxWidth: .infinity) }
}
func openWhispletSettings() { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
