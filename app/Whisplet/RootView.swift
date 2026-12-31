import SwiftUI

struct RootView: View {
    @Environment(AppState.self) private var state
    @State private var sidebarCollapsed = false

    var body: some View {
        @Bindable var state = state

        GeometryReader { window in
            HStack(spacing: 0) {
                WhispletSidebar(selected: state.screen,
                                select: { screen in
                                    // The Meetings item always lands on the library, as Flow's does.
                                    if screen == .meetings { state.meetingPageOpen = false }
                                    state.screen = screen
                                },
                                openSettings: { state.openSettings() },
                                collapsed: sidebarCollapsed,
                                recording: sidebarRecording,
                                openRecording: {
                                    state.meetings.selectedID = state.meetings.current?.id
                                    state.meetingPageOpen = true
                                    state.screen = .meetings
                                })
                    .frame(width: sidebarCollapsed ? 64 : (window.size.width < 1100 ? 190 : 216))
                ContentPanel()
            }
            .overlay(alignment: .top) {
                WindowChrome(titleBarHeight: window.safeAreaInsets.top, sidebarCollapsed: $sidebarCollapsed)
            }
            // The hidden title bar still reserves its height. The chrome band replaces it.
            .ignoresSafeArea(.container, edges: .top)
        }
        .background(W.canvas)
        .frame(minWidth: 940, minHeight: 620)
        .sheet(isPresented: $state.settingsOpen) {
            SettingsSheet().environment(state)
        }
    }

    /// The meeting being recorded, unless its page is already on screen.
    private var sidebarRecording: MeetingRecord? {
        guard state.meetings.ownsCapture, let current = state.meetings.current else { return nil }
        let onPage = state.screen == .meetings && state.meetingPageOpen && state.meetings.selectedID == current.id
        return onPage ? nil : current
    }
}

/// The single band above the workspace: sidebar toggle beside the traffic
/// lights, appearance and Settings on the right, and window dragging between.
private struct WindowChrome: View {
    static let height: CGFloat = 44

    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let titleBarHeight: CGFloat
    @Binding var sidebarCollapsed: Bool

    var body: some View {
        // The system centers the traffic lights in the title bar, so the toggle centers there too.
        let lights = max(titleBarHeight, 28)
        let isDark = colorScheme == .dark

        ZStack(alignment: .top) {
            WindowDragArea().padding(.top, titleBarHeight)
            HStack(spacing: 4) {
                ChromeButton(symbol: "sidebar.left", label: sidebarCollapsed ? "Expand sidebar" : "Collapse sidebar") {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { sidebarCollapsed.toggle() }
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .frame(height: lights)
                .frame(maxHeight: .infinity, alignment: .top)
                Spacer()
                ChromeButton(symbol: isDark ? "sun.max" : "moon", label: isDark ? "Switch to light mode" : "Switch to dark mode") {
                    state.preferences.appearance = isDark ? .light : .dark
                }
                ChromeButton(symbol: "gearshape", label: "Settings") { state.openSettings() }
            }
            .padding(.leading, 94)
            .padding(.trailing, 14)
        }
        .frame(height: Self.height)
    }
}

private struct ChromeButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(hovering ? W.ink : W.slate)
                .frame(width: 32, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? W.sunk : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The band is taller than the system title bar, which handles its own drags and
/// double-clicks. This makes the strip below it draggable too.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

private struct ContentPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let panel = RoundedRectangle(cornerRadius: 22, style: .continuous)

        ScrollView {
            screen
                .frame(maxWidth: 1160, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(40)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) { MeetingCaptureDock() }
        .background(W.card, in: panel)
        .clipShape(panel)
        .overlay(panel.strokeBorder(W.line, lineWidth: 1).allowsHitTesting(false))
        .padding(EdgeInsets(top: WindowChrome.height, leading: 0, bottom: 8, trailing: 8))
    }

    @ViewBuilder
    private var screen: some View {
        VStack(alignment: .leading, spacing: 18) {
            StorageAlerts()
            switch state.screen {
            case .dictate: DictateScreen()
            case .meetings: MeetingsScreen()
            case .notes: NotesScreen()
            case .insights: InsightsScreen()
            case .dictionary: DictionaryScreen()
            case .snippets: SnippetsScreen()
            case .transforms: TransformsScreen()
            case .style: StyleScreen()
            case .scratchpad: ScratchpadScreen()
            case .models: ModelsScreen()
            }
        }
    }
}

/// Storage problems are shown wherever the user happens to be, because a
/// transcript they believe is saved might not be.
private struct StorageAlerts: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ForEach(state.store.storageAlerts) { alert in
            MistCard(radius: 16, padding: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 14, weight: .light))
                            .foregroundStyle(W.accent)
                        Text(alert.title).wUI(14.5, .semibold).foregroundStyle(W.ink)
                    }
                    Text(alert.advice).wUI(13.5).foregroundStyle(W.slate)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(alert.detail).wMono(12).foregroundStyle(W.smoke)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        if alert.kind != .retention {
                            Button("Try again") { state.store.retryStorage(for: alert.file) }
                                .buttonStyle(PrimaryButtonStyle())
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: alert.path)])
                            }
                            .buttonStyle(SecondaryButtonStyle())
                        }
                        Button("Dismiss") { state.store.dismissAlert(alert.id) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }
}
