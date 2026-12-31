import SwiftUI

// Recurring pieces from the design's "Recurring components" section.

/// Mono 11px uppercase meta label.
struct MonoLabel: View {
    let text: String
    var size: CGFloat = 11
    var color: Color = W.smoke

    var body: some View {
        Text(text.uppercased()).wUI(size, .medium).foregroundStyle(color)
    }
}

/// Outlined mono chip: 1px `line` border, 48 radius.
struct MonoChip: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .wMono(11)
            .foregroundStyle(W.smoke)
            .padding(.vertical, 3)
            .padding(.horizontal, 9)
            .overlay(Capsule().strokeBorder(W.line, lineWidth: 1))
    }
}

/// The single honest signal used everywhere a design affordance is not built.
/// It is never a button, so there is nothing to click that does nothing.
struct UnavailableChip: View {
    enum Surface { case normal, inverted }

    var text = "Not available yet"
    var surface: Surface = .normal

    var body: some View {
        Text(text.uppercased())
            .wMono(11)
            .foregroundStyle(surface == .inverted ? W.onInvSecondary : W.smoke)
            .padding(.vertical, 3)
            .padding(.horizontal, 9)
            .background(
                Capsule().fill(surface == .inverted ? W.onInv.opacity(0.14) : W.sunk)
            )
            .accessibilityLabel(Text(text))
    }
}

/// Compact page heading with optional supporting context.
struct PageHeader: View {
    var eyebrow: String?
    let title: String
    var titleSize: CGFloat = 23
    var intro: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let eyebrow {
                MonoLabel(text: eyebrow, size: 12).padding(.bottom, 10)
            }
            Text(title)
                .wUI(min(titleSize, 24), .semibold)
                .foregroundStyle(W.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let intro {
                Text(intro)
                    .wUI(13.5)
                    .foregroundStyle(W.slate)
                    .lineSpacing(4)
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// `--mist` card, no border, no shadow.
struct MistCard<Content: View>: View {
    var radius: CGFloat = 12
    var padding: CGFloat = 22
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: min(radius, 16), style: .continuous).fill(W.mist))
    }
}

/// `--inv` card: ink in light, near-white in dark.
struct InvertedCard<Content: View>: View {
    var radius: CGFloat = 14
    var padding: CGFloat = 30
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: min(radius, 16), style: .continuous).fill(W.inv))
    }
}

/// Section divider row: mono label, then a hairline filling the remaining width.
struct DividerRow: View {
    let label: String

    var body: some View {
        HStack(spacing: 14) {
            MonoLabel(text: label)
            Rectangle().fill(W.line).frame(height: 1)
        }
    }
}

/// A stat slot with no data yet. Shows an em dash rather than an invented number.
struct EmptyStat: View {
    let label: String
    var valueSize: CGFloat = 38

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("—")
                .wDisplay(valueSize)
                .foregroundStyle(W.smoke)
            MonoLabel(text: label)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label): no data yet"))
    }
}

/// Explains, in one short paragraph, what a surface will hold and why it is
/// blank right now. Used on every screen that is roadmap-only.
struct NotBuiltNotice: View {
    let heading: String
    let detail: String

    var body: some View {
        MistCard(radius: 20, padding: 26) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "circle.dashed")
                        .font(.system(size: 15, weight: .light))
                        .foregroundStyle(W.smoke)
                    MonoLabel(text: heading)
                }
                Text(detail)
                    .wUI(14)
                    .foregroundStyle(W.slate)
                    .lineSpacing(14 * 0.55)
                    .frame(maxWidth: 620, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Controls

/// 46×27 track, 21px knob, 150ms ease, `accent` when on and `switchOff` when off.
struct WhispletToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 14) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? W.accent : W.switchOff)
                    .frame(width: 46, height: 27)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(.white)
                            .frame(width: 21, height: 21)
                            .padding(3)
                    }
            }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: configuration.isOn)
        .accessibilityAddTraits(configuration.isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

/// `--inv` background, `--oninv` text, radius 8.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WFont.ui(13, .medium))
            .foregroundStyle(W.onInv)
            .padding(.vertical, 8)
            .padding(.horizontal, 15)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(W.inv))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

/// Transparent with a 1px `line` border, radius 6.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WFont.ui(13, .medium))
            .foregroundStyle(W.ink)
            .padding(.vertical, 7)
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(W.line, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Reports the width of the surface a screen is laid out in. The design wraps
/// two-column screens to one column below roughly 720px; `ViewThatFits` cannot
/// decide that here because the cards inside are all willing to grow.
struct ContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    func measureContainerWidth() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: ContainerWidthKey.self, value: proxy.size.width)
            }
        )
    }
}

/// `--sunk` background, radius 6. The settings-row button from the design.
struct TertiaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(WFont.ui(13.5, .medium))
            .foregroundStyle(W.ink)
            .padding(.vertical, 9)
            .padding(.horizontal, 18)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(W.sunk))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// A mist-backed text field matching the design's input row.
struct WhispletField: View {
    let placeholder: String
    @Binding var text: String
    var symbol: String?
    var onSubmit: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .light))
                    .foregroundStyle(W.smoke)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(WFont.ui(14.5))
                .foregroundStyle(W.ink)
                .onSubmit { onSubmit?() }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(W.mist))
    }
}

/// Tabs from the design: 2px underline on the active one.
struct WhispletTabs<Tab: Hashable>: View {
    let tabs: [(tab: Tab, title: String)]
    @Binding var selection: Tab

    var body: some View {
        HStack(spacing: 26) {
            ForEach(tabs, id: \.tab) { item in
                Button { selection = item.tab } label: {
                    Text(item.title)
                        .font(WFont.ui(13, selection == item.tab ? .semibold : .regular))
                        .foregroundStyle(selection == item.tab ? W.ink : W.slate)
                        .padding(.bottom, 12)
                        .overlay(alignment: .bottom) {
                            Rectangle()
                                .fill(selection == item.tab ? W.ink : .clear)
                                .frame(height: 2)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item.tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(W.line).frame(height: 1) }
    }
}

/// Small icon button used on history rows.
struct IconButton: View {
    let symbol: String
    var help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .light))
                .foregroundStyle(W.slate)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovering ? W.mist : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// An empty state with a real explanation and, where there is one, an action.
struct EmptyState: View {
    let headline: String
    let detail: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        MistCard(radius: 20, padding: 26) {
            VStack(alignment: .leading, spacing: 12) {
                Text(headline).wUI(18, .semibold).foregroundStyle(W.ink)
                Text(detail)
                    .wUI(14).foregroundStyle(W.slate)
                    .lineSpacing(14 * 0.55)
                    .frame(maxWidth: 620, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.top, 4)
                }
            }
        }
    }
}

/// Formats a byte count the way the Models screen shows sizes.
func formattedBytes(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useGB, .useMB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}

func formattedSeconds(_ seconds: Double) -> String {
    seconds < 1 ? String(format: "%.0fms", seconds * 1000) : String(format: "%.2fs", seconds)
}
