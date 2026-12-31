import SwiftUI

/// Settings. Every control here changes something real.
struct SettingsSheet: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 0) {
            sectionList
            detail
        }
        .frame(width: 870, height: 580)
        .background(W.card)
        .onExitCommand { state.closeSettings() }
    }

    private var sectionList: some View {
        VStack(alignment: .leading, spacing: 4) {
            MonoLabel(text: "Settings").padding(.horizontal, 12).padding(.bottom, 10)
            ForEach(SettingsSection.allCases) { section in
                Button { state.settingsSection = section } label: {
                    SectionRow(section: section, selected: state.settingsSection == section)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(state.settingsSection == section ? [.isButton, .isSelected] : .isButton)
            }
            Spacer(minLength: 20)
            MonoLabel(text: "Whisplet v0.1.0 · local build").padding(.horizontal, 12)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 12)
        .frame(width: 190, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(W.mist)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                Text(state.settingsSection.rawValue)
                    .font(WFont.documentTitle(25)).foregroundStyle(W.ink)
                Spacer()
                Button { state.closeSettings() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .light))
                        .foregroundStyle(W.slate)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(Text("Close settings"))
                .help("Close Settings and return to Dictate")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch state.settingsSection {
                    case .general: GeneralSettings()
                    case .system: SystemSettings()
                    case .shortcuts: ShortcutSettings()
                    case .models: ModelSettings()
                    case .dictation: DictationSettings()
                    case .privacy: PrivacySettings()
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(EdgeInsets(top: 28, leading: 30, bottom: 26, trailing: 26))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Re-read permission, device and model state whenever the user moves
        // between sections or comes back from System Settings. This only reads;
        // it never prompts.
        .task(id: state.settingsSection) { await state.refreshAfterSettingsChange() }
    }
}

// MARK: - Shared row shapes

/// A settings row with a title, an explanation, and whatever control belongs on
/// the right.
struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).wUI(13.5, .medium).foregroundStyle(W.ink)
                Text(detail).wUI(13).foregroundStyle(W.slate)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.vertical, 16)
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        MistCard(radius: 16, padding: 0) {
            VStack(spacing: 0) { content }.padding(.horizontal, 22)
        }
    }
}

struct RowDivider: View {
    var body: some View { Rectangle().fill(W.line).frame(height: 1) }
}

/// A segmented picker styled to the design rather than the system default.
struct ChoiceRow<Choice: Hashable>: View {
    let options: [(Choice, String)]
    @Binding var selection: Choice

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.0) { option in
                Button { selection = option.0 } label: {
                    Text(option.1)
                        .wUI(13, selection == option.0 ? .semibold : .regular)
                        .foregroundStyle(selection == option.0 ? W.onInv : W.ink)
                        .padding(.vertical, 7).padding(.horizontal, 12)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selection == option.0 ? W.inv : W.sunk))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == option.0 ? .isSelected : [])
            }
        }
    }
}

private struct SectionRow: View {
    let section: SettingsSection
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: section.symbol)
                .font(.system(size: 15, weight: .light)).frame(width: 20)
            Text(section.rawValue).font(WFont.ui(13, selected ? .medium : .regular)).tracking(-0.145)
            Spacer(minLength: 0)
        }
        .foregroundStyle(selected ? W.ink : W.slate)
        .padding(.vertical, 7).padding(.horizontal, 9)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? W.sunk : (hovering ? W.card : Color.clear))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Sections

private struct GeneralSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var preferences = state.preferences

        SettingsCard {
            SettingRow(title: "Appearance",
                       detail: "System follows macOS. Light and Dark apply to Whisplet only and leave your system setting alone.") {
                ChoiceRow(options: AppearanceChoice.allCases.map { ($0, $0.title) },
                          selection: $preferences.appearance)
            }
            RowDivider()
            SettingRow(title: "Microphone",
                       detail: state.hasMicrophoneAccess
                       ? "Which input Whisplet records from."
                       : "Whisplet does not have microphone access yet.") {
                if state.hasMicrophoneAccess {
                    Picker("Microphone", selection: Binding(
                        get: { preferences.microphoneID ?? "" },
                        set: { preferences.microphoneID = $0.isEmpty ? nil : $0 })) {
                        Text("System default").tag("")
                        ForEach(state.microphones) { device in
                            Text(device.name).tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                } else {
                    Button("Allow…") { Task { await state.requestMicrophoneAccess() } }
                        .buttonStyle(TertiaryButtonStyle())
                }
            }
            RowDivider()
            SettingRow(title: "Typing into other apps",
                       detail: state.hasAccessibilityAccess
                       ? "Whisplet can see which field is focused and paste into it. It never reads what is in the field."
                       : "Accessibility access is needed before Whisplet can paste anywhere.") {
                if state.hasAccessibilityAccess {
                    MonoChip(text: "Granted")
                } else {
                    Button("Open settings…") { state.requestAccessibilityAccess() }
                        .buttonStyle(TertiaryButtonStyle())
                }
            }
        }
    }
}

private struct SystemSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var preferences = state.preferences

        SettingsCard {
            SettingRow(title: "Show the floating indicator",
                       detail: "A small pill showing what Whisplet is doing. It never takes focus from the app you are typing in.") {
                Toggle("", isOn: $preferences.showHUD)
                    .labelsHidden().toggleStyle(WhispletToggleStyle())
                    .accessibilityLabel(Text("Show the floating indicator"))
            }
            RowDivider()
            SettingRow(title: "Expand snippets",
                       detail: "Replace snippet triggers in what you dictate.") {
                Toggle("", isOn: $preferences.expandSnippets)
                    .labelsHidden().toggleStyle(WhispletToggleStyle())
                    .accessibilityLabel(Text("Expand snippets"))
            }
            RowDivider()
            SettingRow(title: "Apply the dictionary",
                       detail: "Fix the words in your dictionary after recognition.") {
                Toggle("", isOn: $preferences.applyDictionary)
                    .labelsHidden().toggleStyle(WhispletToggleStyle())
                    .accessibilityLabel(Text("Apply the dictionary"))
            }
        }
    }
}

private struct ShortcutSettings: View {
    @Environment(AppState.self) private var state
    @State private var recordingShortcut = false
    @State private var editingShortcutIndex: Int?

    var body: some View {
        @Bindable var preferences = state.preferences

        VStack(alignment: .leading, spacing: 16) {
            SettingsCard {
                SettingRow(title: "How dictation starts",
                           detail: "Hold to talk records while the key is down. Hands-free starts and stops on separate presses.") {
                    ChoiceRow(options: ActivationMode.allCases.map { ($0, $0.title) },
                              selection: $preferences.activationMode)
                        .disabled(state.coordinator.phase.isBusy)
                }
                RowDivider()
                SettingRow(title: "Dictation shortcuts",
                           detail: "All saved shortcuts stay active. Keep Fn for your laptop and add Home, other keys, combinations, or mouse side buttons for other keyboards.") {
                    VStack(alignment: .trailing, spacing: 12) {
                        ForEach(Array(preferences.shortcuts.enumerated()), id: \.offset) { index, binding in
                            HStack(spacing: 12) {
                                MonoChip(text: binding.displayName)
                                Spacer(minLength: 8)
                                Button {
                                    editingShortcutIndex = index
                                    recordingShortcut = true
                                } label: { Image(systemName: "pencil") }
                                .accessibilityLabel("Edit \(binding.displayName) shortcut")
                                Button {
                                    preferences.shortcuts.remove(at: index)
                                } label: { Image(systemName: "trash") }
                                .accessibilityLabel("Remove \(binding.displayName) shortcut")
                            }
                            .buttonStyle(TertiaryButtonStyle())
                            .disabled(state.coordinator.phase.isBusy)
                        }
                        if preferences.shortcuts.isEmpty {
                            Text("No shortcuts added").wUI(13).foregroundStyle(W.slate)
                        }
                        Button("Add shortcut…") {
                            editingShortcutIndex = nil
                            recordingShortcut = true
                        }
                            .buttonStyle(TertiaryButtonStyle())
                            .disabled(state.coordinator.phase.isBusy)
                    }
                    .frame(minWidth: 210)
                }
                SettingRow(title: "Quick additions", detail: "Add a laptop shortcut without replacing the others.") {
                    HStack {
                        Button("Add Fn") { preferences.shortcuts.append(.default) }
                            .disabled(preferences.shortcuts.contains { $0.hasSameTrigger(as: .default) })
                        Button("Add Right ⌥") { preferences.shortcuts.append(.rightOption) }
                            .disabled(preferences.shortcuts.contains { $0.hasSameTrigger(as: .rightOption) })
                    }
                    .buttonStyle(TertiaryButtonStyle())
                    .disabled(state.coordinator.phase.isBusy)
                }
                RowDivider()
                SettingRow(title: "Cancel",
                           detail: "Escape stops the current dictation. Nothing is pasted afterwards, even if the model was mid-sentence.") {
                    MonoChip(text: "Escape")
                }
            }
            if !state.hasAccessibilityAccess {
                MistCard(radius: 16, padding: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("The dictation key needs Accessibility access")
                            .wUI(14, .semibold).foregroundStyle(W.ink)
                        Text("Until that is granted, Whisplet cannot see the key press or type into other apps.")
                            .wUI(13).foregroundStyle(W.slate)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Accessibility settings…") { state.requestAccessibilityAccess() }
                            .buttonStyle(TertiaryButtonStyle())
                    }
                }
            }
        }
        .onChange(of: preferences.shortcuts) { _, _ in state.startShortcuts() }
        .onChange(of: preferences.activationMode) { _, _ in state.startShortcuts() }
        .sheet(isPresented: $recordingShortcut) {
            ShortcutRecordingSheet(editingIndex: editingShortcutIndex).environment(state)
        }
    }
}

private struct ModelSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        SettingsCard {
            ForEach(Array(RuntimeModel.Role.allCases.enumerated()), id: \.element) { index, role in
                let model = state.installedModels.first { $0.role == role }
                SettingRow(title: role.title,
                           detail: model?.state.isInstalled == true
                           ? model!.name
                           : "Not installed.") {
                    Button("Manage…") { state.show(.models) }
                        .buttonStyle(TertiaryButtonStyle())
                }
                if index < RuntimeModel.Role.allCases.count - 1 { RowDivider() }
            }
        }
    }
}

private struct DictationSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var preferences = state.preferences

        SettingsCard {
            SettingRow(title: "Clean up speech",
                       detail: "Removes hesitation and repeated starts, and improves punctuation on this Mac. Keeps your wording, names and numbers. The original transcript is always available.") {
                Toggle("", isOn: Binding(
                    get: { preferences.cleanUpByDefault },
                    set: { preferences.cleanUpByDefault = $0; preferences.noteCleanupChoiceMade() }))
                    .labelsHidden().toggleStyle(WhispletToggleStyle())
                    .accessibilityLabel(Text("Clean up speech"))
            }
            RowDivider()
            SettingRow(title: "Match the app's style",
                       detail: "Picks the Style profile from the app you are dictating into. Only has any effect while cleanup is on.") {
                Toggle("", isOn: $preferences.matchAppStyle)
                    .labelsHidden().toggleStyle(WhispletToggleStyle())
                    .accessibilityLabel(Text("Match the app's style"))
            }
            RowDivider()
            SettingRow(title: "Hands-free silence",
                       detail: "How long Whisplet waits for you to stop talking before it ends a hands-free dictation.") {
                ChoiceRow(options: [(0.8, "0.8s"), (1.2, "1.2s"), (2.0, "2s")],
                          selection: $preferences.handsFreeSilenceSeconds)
            }
        }
    }
}

private struct PrivacySettings: View {
    @Environment(AppState.self) private var state
    /// A shorter time waiting for the user's yes. Nothing changes until then.
    @State private var shorter: (time: AudioRetention, warning: String)?

    var body: some View {
        @Bindable var preferences = state.preferences

        VStack(alignment: .leading, spacing: 16) {
            SettingsCard {
                SettingRow(title: "Keep audio for",
                           detail: "How long Whisplet keeps the recordings. Your transcripts are never affected by this and stay until you delete them.") {
                    Picker("Keep audio for", selection: Binding(
                        get: { shorter?.time ?? preferences.audioRetention },
                        set: { choose($0) })) {
                        ForEach(AudioRetention.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }
                RowDivider()
                SettingRow(title: "Transcripts",
                           detail: "Kept on this Mac, unencrypted, until you delete them. \(state.store.history.count) saved.") {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppPaths.root])
                    }
                    .buttonStyle(TertiaryButtonStyle())
                }
                RowDivider()
                SettingRow(title: "Network",
                           detail: "Whisplet has no cloud path. Transcription, cleanup and summaries all run on this Mac.") {
                    MonoChip(text: "Local only")
                }
            }
            Text("A new time applies right away, once you confirm a shorter one. After that, Whisplet deletes expired dictation recordings when it opens and once an hour. Meeting recordings are not affected.")
                .wUI(13).foregroundStyle(W.smoke)
                .fixedSize(horizontal: false, vertical: true)
            Button("Apply retention now") { state.runRetentionSweep() }
                .buttonStyle(SecondaryButtonStyle())
        }
        .onChange(of: preferences.audioRetention) { _, _ in state.runRetentionSweep() }
        .alert("Keep audio for less time?", isPresented: Binding(get: { shorter != nil }, set: { if !$0 { shorter = nil } }),
               presenting: shorter) { choice in
            Button("Cancel", role: .cancel) {}
            Button("Use shorter time", role: .destructive) { preferences.audioRetention = choice.time }
        } message: { Text($0.warning) }
    }

    private func choose(_ time: AudioRetention) {
        if let warning = RetentionSweeper.warning(from: state.preferences.audioRetention, to: time, records: state.store.history) {
            shorter = (time, warning)
        } else {
            state.preferences.audioRetention = time
        }
    }
}
