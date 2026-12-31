import AppKit
import Observation
import SwiftUI

/// A local-only recorder. It exists only while the shortcut sheet is open.
/// The normal dictation tap is stopped before this observer is installed.
@MainActor
@Observable
final class ShortcutRecorder {
    private var capture = ShortcutCapture()
    private var monitor: Any?
    private var activationObserver: NSObjectProtocol?
    var candidate: ShortcutBinding? { capture.candidate }
    var problem: String? { capture.problem }

    func start(onCancel: @escaping () -> Void) {
        stop()
        capture = ShortcutCapture()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .otherMouseDown, .otherMouseUp]) { [weak self] event in
            guard let self else { return event }
            let input: ShortcutInput
            switch event.type {
            case .keyDown, .keyUp:
                if event.isARepeat { return nil }
                input = .key(code: event.keyCode, modifiers: event.modifierFlags.rawValue,
                             down: event.type == .keyDown,
                             label: event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers)
            case .flagsChanged:
                input = .modifiers(code: event.keyCode, flags: event.modifierFlags.rawValue)
            case .otherMouseDown, .otherMouseUp:
                input = .mouse(button: event.buttonNumber, modifiers: event.modifierFlags.rawValue,
                               down: event.type == .otherMouseDown)
            default: return event
            }
            if self.capture.handle(input) { onCancel() }
            return event.type == .flagsChanged ? event : nil
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onCancel() }
            }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        monitor = nil
        activationObserver = nil
    }
}

struct ShortcutRecordingSheet: View {
    var editingIndex: Int? = nil
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var recorder = ShortcutRecorder()

    private var duplicate: Bool {
        guard let candidate = recorder.candidate else { return false }
        return state.preferences.shortcuts.enumerated().contains { index, binding in
            index != editingIndex && binding.hasSameTrigger(as: candidate)
        }
    }

    private var message: String {
        if duplicate { return "That shortcut is already in your list." }
        return recorder.problem ?? "Use Home, another key, a combination, or a middle/side mouse button. Assigned ordinary keys and mouse buttons are reserved for dictation while Whisplet is running. Escape cancels."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(editingIndex == nil ? "Add shortcut" : "Change shortcut").wDisplay(28, .semibold).foregroundStyle(W.ink)
            Text("Press your keys or a mouse side button.")
                .wUI(15).foregroundStyle(W.slate)
            Text(recorder.candidate?.displayName ?? "Listening…")
                .wMono(22).foregroundStyle(W.ink)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(RoundedRectangle(cornerRadius: 12).fill(W.sunk))
                .accessibilityLabel("Recorded shortcut: \(recorder.candidate?.displayName ?? "Listening")")
            Text(message)
                .wUI(13).foregroundStyle(recorder.problem == nil && !duplicate ? W.slate : W.accent)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Save shortcut") {
                    guard let binding = recorder.candidate, !duplicate else { return }
                    if let index = editingIndex {
                        guard state.preferences.shortcuts.indices.contains(index) else { return }
                        state.preferences.shortcuts[index] = binding
                    } else {
                        state.preferences.shortcuts.append(binding)
                    }
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(recorder.candidate == nil || duplicate)
            }
        }
        .padding(28)
        .frame(width: 480)
        .background(W.card)
        .onAppear {
            guard state.beginShortcutRecording() else { dismiss(); return }
            recorder.start { dismiss() }
        }
        .onDisappear {
            recorder.stop()
            state.endShortcutRecording()
        }
    }
}
