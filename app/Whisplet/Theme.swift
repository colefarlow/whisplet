import AppKit
import SwiftUI

// September 12, 2026. Keep local identity and system appearance support.
enum W {
    static let canvas = dynamic(light: 0xF5F4F1, dark: 0x151311)
    static let card = dynamic(light: 0xFCFCFB, dark: 0x1E1B18)
    static let mist = dynamic(light: 0xF6F3ED, dark: 0x28241F)
    static let sunk = dynamic(light: 0xEBE7DF, dark: 0x352F29)
    static let ink = dynamic(light: 0x1C1A17, dark: 0xF4F1EB)
    static let slate = dynamic(light: 0x4A4845, dark: 0xBBB5AB)
    /// Faint text. At least 4.5:1 on canvas, card, mist and sunk.
    static let smoke = dynamic(light: 0x6A6763, dark: 0xA39C92)
    static let line = dynamic(light: 0xEAE6DE, dark: 0x37312B)
    /// An "off" switch. At least 3:1 against every surface and its white knob.
    static let switchOff = dynamic(light: 0x85817A, dark: 0x857D72)
    static let accent = dynamic(light: 0x0759DA, dark: 0x4F8FF7)
    static let accentInk = dynamic(light: 0xFFFFFF, dark: 0x0B1A30)
    static let accentSoft = dynamic(light: 0xE0EAFC, dark: 0x16263F)
    static let mint = dynamic(light: 0xD1FFCA, dark: 0x2C4A27)
    static let inv = dynamic(light: 0x151515, dark: 0xF4F3F1)
    static let onInv = dynamic(light: 0xFFFFFF, dark: 0x151515)

    /// Ready/installed green. Fixed in both palettes, per the design tokens table.
    static let success = Color(rgb: 0x2F9E44)

    /// Secondary text on an inverted card. The design specifies #9c9995, which is
    /// correct on the light palette's #151515 card. In dark the inverted card
    /// flips to #f4f3f1, where #9c9995 falls to about 2.5:1 contrast, so the dark
    /// value is darkened to stay legible.
    static let onInvSecondary = dynamic(light: 0x9C9995, dark: 0x5C5955)

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255,
                  alpha: 1)
    }
}

extension Color {
    init(rgb: UInt32) { self.init(nsColor: NSColor(rgb: rgb)) }
}

// MARK: - Typography

// Native sans UI, serif document titles, and monospaced time values. Legacy
// bundled font resources remain available; no fonts are fetched at runtime.
enum WFont {
    enum Display: String { case semibold = "BarlowCondensed-SemiBold", bold = "BarlowCondensed-Bold" }
    enum UI: String { case regular = "Archivo-Regular", medium = "Archivo-Medium", semibold = "Archivo-SemiBold" }
    enum Mono: String { case regular = "JetBrainsMono-Regular", medium = "JetBrainsMono-Medium" }

    static func display(_ size: CGFloat, _ weight: Display = .bold) -> Font {
        .system(size: min(size, 30), weight: .regular, design: .serif)
    }
    static func ui(_ size: CGFloat, _ weight: UI = .regular) -> Font {
        .system(size: size, weight: weight == .semibold ? .semibold : (weight == .medium ? .medium : .regular))
    }
    static func mono(_ size: CGFloat, _ weight: Mono = .regular) -> Font {
        .system(size: size, weight: weight == .medium ? .medium : .regular, design: .monospaced)
    }
    static func documentTitle(_ size: CGFloat = 28) -> Font {
        .system(size: size, weight: .regular, design: .serif)
    }
    /// Home and window shell text, in faces that ship with macOS. Semibold is for headings.
    static func home(_ size: CGFloat, _ weight: UI = .regular) -> Font {
        .custom(weight == .semibold ? "AvenirNext-DemiBold" : "AvenirNext-Medium", fixedSize: size)
    }
    /// Serif accents on Home.
    static func editorial(_ size: CGFloat, italic: Bool = false) -> Font {
        .custom(italic ? "IowanOldStyle-Italic" : "IowanOldStyle-Roman", fixedSize: size)
    }
}

extension Text {
    /// Legacy display call sites now use restrained serif emphasis.
    func wDisplay(_ size: CGFloat, _ weight: WFont.Display = .bold, tracking em: CGFloat = -0.03) -> Text {
        font(WFont.display(size, weight)).tracking(-0.015 * min(size, 30))
    }
    /// Native sans-serif interface text.
    func wUI(_ size: CGFloat, _ weight: WFont.UI = .regular, tracking em: CGFloat = -0.01) -> Text {
        font(WFont.ui(size, weight)).tracking(em * size)
    }
    /// Monospaced values for timestamps and technical detail.
    func wMono(_ size: CGFloat, _ weight: WFont.Mono = .regular) -> Text {
        font(WFont.mono(size, weight)).tracking(-0.03 * size)
    }
}

// MARK: - Bundled font registration

enum BundledFonts {
    /// Registers every .ttf shipped in the app bundle with the process font
    /// manager. Called before the first view is built. Returns the faces that
    /// failed so a packaging mistake surfaces in the log instead of silently
    /// falling back to a system font.
    @discardableResult
    static func register() -> [String] {
        guard let resources = Bundle.main.resourceURL,
              let walker = FileManager.default.enumerator(at: resources,
                                                          includingPropertiesForKeys: nil)
        else { return ["bundle resources unreadable"] }

        let urls = walker.compactMap { $0 as? URL }.filter { $0.pathExtension.lowercased() == "ttf" }
        var failures: [String] = []
        for url in urls {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                failures.append(url.lastPathComponent)
            }
        }
        return failures
    }
}
