import AppKit
import SwiftUI

/// The menu bar dropdown. Everything on it reflects real state.
struct MenuBarPanel: View {
    @Environment(AppState.self) private var state

    private var installed: Int { state.installedModels.filter { $0.state.isInstalled }.count }
    private var ready: Bool { state.canDictate }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(ready ? W.success : W.smoke).frame(width: 7, height: 7)
                MonoLabel(text: state.meetings.busy ? "Meeting active · offline" : (ready ? "Ready · offline" : "Setup needed"), color: W.slate)
                Spacer(minLength: 12)
                if let median = Insights.medianLatency(state.store.history) {
                    MonoLabel(text: "\(formattedSeconds(median)) median")
                }
            }
            .padding(.horizontal, 4)

            MistCard(radius: 14, padding: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline)
                        .wDisplay(22, .semibold).foregroundStyle(W.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail).wUI(13).foregroundStyle(W.smoke)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 0) {
                if ready {
                    // Deliberately NOT a RevealingButton. Activating Whisplet
                    // first would make Whisplet the captured target, and the
                    // paste would go nowhere useful.
                    PlainMenuBarRow(icon: state.coordinator.isRecording ? "stop.fill" : "mic",
                                    label: state.coordinator.isRecording ? "Stop and transcribe" : "Start dictating",
                                    meta: state.preferences.shortcutSummary) {
                        Task {
                            state.coordinator.isRecording
                                ? await state.finishDictation()
                                : await state.startDictation()
                        }
                    }
                }
                MenuBarRow(icon: "person.2", label: "Meetings",
                           meta: state.meetings.ownsCapture ? (state.meetings.isPaused ? "Paused" : "Recording") : "Local") { state.show(.meetings) }
                MenuBarRow(icon: "clock.arrow.circlepath", label: "Recent dictations",
                           meta: countLabel) { state.show(.dictate) }
                MenuBarRow(icon: "memorychip", label: "Models",
                           meta: installed == 0 ? "None" : "\(installed) of 3") { state.show(.models) }
                MenuBarRow(icon: "gearshape", label: "Settings…", meta: "⌘,") { state.openSettings() }
                QuitRow()
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(W.card)
    }

    private var headline: String {
        if state.meetings.busy { return state.meetings.isPaused ? "Meeting paused" : (state.meetings.isRecording ? "Meeting recording" : "Meeting processing") }
        if state.coordinator.isRecording { return "Listening" }
        if !state.hasMicrophoneAccess { return "Allow the microphone" }
        if !state.hasAccessibilityAccess { return "Allow typing" }
        if !state.installedModels.contains(where: { $0.role == .recogniser && $0.state.isInstalled }) {
            return "Add the recogniser"
        }
        if state.runtimeProblem != nil { return "Models need attention" }
        return state.preferences.shortcuts.isEmpty ? "Ready to dictate"
            : "\(state.preferences.activationMode == .handsFree ? "Press" : "Hold") \(state.preferences.shortcutSummary) to dictate"
    }

    private var detail: String {
        if state.meetings.busy { return "Open Meetings to pause, stop, or review processing. Dictation resumes when the meeting finishes." }
        if state.coordinator.isRecording {
            return state.isShortcutActive
                ? "Press Escape to cancel."
                : "Use Stop above when you are done. Escape needs Accessibility access."
        }
        if !ready { return "Open Whisplet to finish setting up." }
        if state.preferences.shortcuts.isEmpty { return "Choose Start dictating below." }
        return state.preferences.activationMode == .handsFree
            ? "Press once to start, once to stop."
            : "Hold the key while you speak."
    }

    private var countLabel: String {
        let today = state.store.recordsToday().count
        return today == 0 ? "None today" : "\(today) today"
    }
}

private struct MenuBarRow: View {
    let icon: String
    let label: String
    var meta: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            RevealingButton(action: action) {
                MenuBarRowLabel(icon: icon, label: label, meta: meta, enabled: true)
            }
            .buttonStyle(.plain)
        } else {
            MenuBarRowLabel(icon: icon, label: label, meta: meta, enabled: false)
                .accessibilityElement(children: .combine)
        }
    }
}

/// A row that runs its action without bringing Whisplet forward.
private struct PlainMenuBarRow: View {
    let icon: String
    let label: String
    var meta: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MenuBarRowLabel(icon: icon, label: label, meta: meta, enabled: true)
        }
        .buttonStyle(.plain)
    }
}

private struct QuitRow: View {
    var body: some View {
        Button { NSApp.terminate(nil) } label: {
            MenuBarRowLabel(icon: "power", label: "Quit Whisplet", meta: "⌘Q", enabled: true)
        }
        .buttonStyle(.plain)
    }
}

private struct MenuBarRowLabel: View {
    let icon: String
    let label: String
    var meta: String?
    let enabled: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .light)).frame(width: 18)
            Text(label).wUI(14, enabled ? .medium : .regular)
            Spacer(minLength: 12)
            if let meta {
                Text(meta).wMono(11).foregroundStyle(W.smoke)
            }
        }
        .foregroundStyle(enabled ? W.ink : W.smoke)
        .padding(.vertical, 8).padding(.horizontal, 10)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(enabled && hovering ? W.mist : Color.clear)
        }
        .contentShape(Rectangle())
        .onHover { hovering = enabled && $0 }
    }
}
