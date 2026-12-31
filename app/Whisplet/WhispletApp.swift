import AppKit
import SwiftUI

enum WindowID {
    static let main = "main"
}

/// The one `AppState` for this process.
///
/// Both the scenes and the application delegate reach it from here, so neither
/// depends on the other having appeared. Whisplet runs with no window open and
/// with the menu popover never shown; quitting from either state still flushes
/// and shuts down through the same object.
@MainActor
enum AppRuntime {
    static let shared = AppState()
}

@main
struct WhispletApp: App {
    private let state = AppRuntime.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        let failures = BundledFonts.register()
        if !failures.isEmpty {
            NSLog("Whisplet: bundled fonts failed to register: \(failures.joined(separator: ", "))")
        }
    }

    var body: some Scene {
        // A single window. Whisplet is one app shell, not a document app, so
        // there is no File > New Window that would open an empty duplicate.
        Window("Whisplet", id: WindowID.main) {
            RootView()
                .environment(state)
                .modifier(MainWindowReveal(state: state))
                .onAppear { NSApp.setActivationPolicy(.regular) }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 780)
        .commands { AppCommands(state: state) }

        // The design's menu bar surface. Closing the main window leaves this
        // running, which is why every action here reveals the window first.
        MenuBarExtra {
            MenuBarPanel()
                .environment(state)
                .modifier(MainWindowReveal(state: state))
        } label: {
            Image(nsImage: .whispletMenuBarIcon)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Main menu

struct AppCommands: Commands {
    let state: AppState

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            RevealingButton { state.openSettings() } label: {
                Text("Settings…")
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        // Nothing to create, import or print in this build; leave no menu item
        // that would open a dialog and go nowhere.
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .help) {}

        CommandMenu("Dictate") {
            DictationMenuItems(state: state)
        }

        CommandMenu("Go") {
            ForEach(Screen.allCases) { screen in
                RevealingButton { state.show(screen) } label: {
                    Text(screen.title)
                }
                .keyboardShortcut(KeyEquivalent(screen.commandKey), modifiers: .command)
            }
        }
    }
}

/// Closing the main window is not quitting: the menu bar item, the dictation
/// shortcut, the runtime and the retention sweep all keep running. Only real
/// termination shuts anything down, and it waits for the flush without hanging
/// forever if a child process is wedged.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isShuttingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // AppState is created before NSApplicationMain; event monitors must wait
        // until AppKit has finished setting up the application and its event loop.
        AppRuntime.shared.startShortcuts()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isShuttingDown else { return .terminateNow }
        isShuttingDown = true
        Task { @MainActor in
            // AppRuntime.shared, not a reference handed over by a view: the
            // menu popover may never have been opened.
            _ = await AppRuntime.shared.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Whisplet keeps running with no windows: that is the menu-bar mode.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Every menu and menu-bar action routes through here. SwiftUI destroys a
/// `Window` scene when the user closes it, so acting on state alone would
/// change a window nobody can see. `openWindow` recreates or focuses it.
struct RevealingButton<Label: View>: View {
    @Environment(\.openWindow) private var openWindow
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button {
            action()
            NSApp.setActivationPolicy(.regular)
            openWindow(id: WindowID.main)
            NSApp.activate()
        } label: {
            label
        }
    }
}

/// Starting and cancelling from the main menu, so dictation is reachable
/// without the global shortcut (which needs Accessibility).
struct DictationMenuItems: View {
    let state: AppState

    var body: some View {
        // Not a RevealingButton: activating Whisplet first would make Whisplet
        // the captured target. Text started from here is held for deliberate
        // delivery instead.
        Button("Start Dictating") { Task { await state.startDictation() } }
            .disabled(!state.hasMicrophoneAccess || state.coordinator.isRecording)

        Button("Stop and Transcribe") { Task { await state.finishDictation() } }
            .disabled(!state.coordinator.isRecording)

        Button("Cancel Dictation") { Task { await state.cancelDictation() } }
            .keyboardShortcut(.escape, modifiers: [])
            .disabled(!state.coordinator.phase.isBusy)
    }
}

/// Hands `openWindow` to the app state. Attached to both scenes, so whichever
/// appears first supplies it; `AppState.showMainWindow()` has an AppKit
/// fallback for the case where neither has yet.
private struct MainWindowReveal: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let state: AppState

    func body(content: Content) -> some View {
        content.task {
            state.revealMainWindow = {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: WindowID.main)
                NSApp.activate()
            }
        }
    }
}

// MARK: - Menu bar icon

extension NSImage {
    /// The 16pt template mark macOS tints for light and dark menu bars.
    static let whispletMenuBarIcon: NSImage = {
        guard let mark = NSImage(named: "WhispletMark"), mark.size.height > 0 else {
            return NSImage(size: NSSize(width: 16, height: 16))
        }
        let size = NSSize(width: mark.size.width * 16 / mark.size.height, height: 16)
        let icon = NSImage(size: size, flipped: false) { rect in
            mark.draw(in: rect)
            return true
        }
        icon.isTemplate = true
        return icon
    }()
}
