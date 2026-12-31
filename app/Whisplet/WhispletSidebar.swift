import SwiftUI

struct WhispletSidebar: View {
    let selected: Screen
    let select: (Screen) -> Void
    let openSettings: () -> Void
    /// Collapsed keeps every destination as an icon.
    var collapsed = false
    var recording: MeetingRecord? = nil
    var openRecording: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image("WhispletMark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 25, height: 28)
                if !collapsed {
                    Text("Whisplet").font(WFont.home(21, .semibold)).tracking(-0.4).fixedSize()
                }
            }
            .foregroundStyle(W.ink)
            .padding(.horizontal, collapsed ? 0 : 10)
            .frame(maxWidth: .infinity, alignment: collapsed ? .center : .leading)
            // Clears the 44-point window chrome and starts navigation at 115.
            .padding(.top, 60)
            .frame(height: 115, alignment: .top)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Whisplet"))

            // Scrolls only when a short window also shows the recording card.
            ScrollView {
                VStack(spacing: 4) { ForEach(Screen.primary) { row($0) } }
            }
            .scrollBounceBehavior(.basedOnSize)

            if let recording {
                Group {
                    if collapsed {
                        NavRow(title: "Return to the meeting", symbol: "waveform", collapsed: true, action: openRecording)
                    } else {
                        MeetingSidebarCard(record: recording, open: openRecording)
                    }
                }
                .padding(.top, 8)
            }

            Rectangle().fill(W.line).frame(height: 1).padding(.vertical, 8)

            VStack(spacing: 4) {
                row(.notes)
                row(.models)
                NavRow(title: "Settings", symbol: "gearshape", collapsed: collapsed, action: openSettings)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ screen: Screen) -> some View {
        let symbol = switch screen {
        case .dictate: "square.grid.2x2"
        case .meetings: "record.circle"
        default: screen.symbol
        }
        return NavRow(title: screen == .dictate ? "Home" : screen.title, symbol: symbol,
                      selected: selected == screen, collapsed: collapsed) { select(screen) }
    }
}

private struct NavRow: View {
    let title: String
    let symbol: String
    var selected = false
    let collapsed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16.5))
                    .frame(width: 20)
                if !collapsed {
                    Text(title).font(WFont.home(14.5)).lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(W.ink)
            .padding(.horizontal, collapsed ? 0 : 12)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? W.sunk : (hovering ? W.sunk.opacity(0.5) : .clear))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(collapsed ? title : "")
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
