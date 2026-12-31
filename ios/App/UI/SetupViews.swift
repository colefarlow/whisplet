import SwiftUI

struct OnboardingView: View {
    @Bindable var model: AppModel
    @State private var step = 0
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
            // A short display keeps every instruction and its button above the fold.
            let compact = geometry.size.height < 640
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 14 : 26) {
                    if step == 0 {
                        VStack(spacing: compact ? 14 : 26) {
                            Spacer(minLength: compact ? 0 : 36)
                            WhispletMark(size: compact ? 64 : 112)
                                .padding(20).background(PhoneMeetingInk.card, in: RoundedRectangle(cornerRadius: 28))
                            VStack(spacing: 12) {
                                Text("Whisplet").font(WhispletTheme.heading(44)).tracking(-0.8).foregroundStyle(WhispletTheme.ink)
                                Text("Dictation that never leaves your iPhone. Speak into any app from the keyboard.")
                                    .font(.system(size: 17)).foregroundStyle(WhispletTheme.muted).lineSpacing(4)
                                    .frame(maxWidth: 300)
                            }.multilineTextAlignment(.center)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) { welcomeBadges }
                                VStack(spacing: 8) { welcomeBadges }
                            }
                            Spacer(minLength: compact ? 0 : 48)
                            PrimaryButton(title: "Get started") { step = 1 }
                            Text("Four steps. Models download directly to this iPhone.")
                                .font(.footnote).foregroundStyle(WhispletTheme.muted).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, compact ? 0 : 24)
                    } else {
                        HStack(spacing: 6) { ForEach(1...4, id: \.self) { i in Capsule().fill(i <= step ? WhispletTheme.ink : WhispletTheme.ink.opacity(0.14)).frame(height: 4) } }
                        Eyebrow(text: "Step \(step) of 4 · \(["", "Keyboard", "Microphone", "Models", "Try it"][step])")
                        switch step {
                        case 1: keyboardStep(compact)
                        case 2: microphoneStep(compact)
                        case 3: modelStep(compact)
                        default: tryStep(compact)
                        }
                    }
                }.padding(.horizontal, 24).padding(.vertical, compact ? 12 : 24).readableColumn()
            }
            }.background(WhispletTheme.canvas).toolbar {
                if step > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { step -= 1 } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous step")
                    }
                }
                if step > 0 { ToolbarItem(placement: .topBarTrailing) { Button("Set up later") { model.onboardingComplete = true } } }
            }
        }
    }
    @ViewBuilder private var welcomeBadges: some View {
        welcomeBadge("No account")
        welcomeBadge("No cloud")
        welcomeBadge("Works offline")
    }
    private func welcomeBadge(_ title: String) -> some View {
        Text(title).font(.custom("AvenirNext-Medium", size: 12, relativeTo: .caption)).lineLimit(1)
            .foregroundStyle(WhispletTheme.muted).padding(.horizontal, 9).padding(.vertical, 6)
            .overlay(Capsule().stroke(WhispletTheme.ink.opacity(0.14), lineWidth: 1))
    }
    private func keyboardStep(_ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 24) {
            PageHeading(title: "Add the\nWhisplet keyboard", subtitle: "This is how Whisplet inserts text into your other apps. iOS makes you do this part by hand.", compact: compact)
            VStack(alignment: .leading, spacing: compact ? 14 : 24) {
                instruction(1, "Open Settings", "General → Keyboard → Keyboards")
                instruction(2, "Add New Keyboard", "Choose Whisplet from the list")
                instruction(3, "Allow Full Access", "Open Whisplet’s keyboard settings and enable Full Access to share dictation with the app.")
            }.whispletCard(padding: compact ? 16 : 20)
            Label { Text("Full Access lets the keyboard exchange text with the Whisplet app. Speech processing stays on this iPhone.").font(.footnote) } icon: { Image(systemName: "shield") }.foregroundStyle(WhispletTheme.muted)
            PrimaryButton(title: "Open Settings", systemImage: "arrow.up.right") { openWhispletSettings() }
            Button("Continue to microphone") { step = 2 }.frame(maxWidth: .infinity, minHeight: 44)
        }
    }
    private func microphoneStep(_ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 24) {
            Image(systemName: "mic").font(.system(size: 52)).padding(.vertical, compact ? 4 : 24)
            PageHeading(title: "Let Whisplet\nhear you", subtitle: "Audio is transcribed on this iPhone. Whisplet listens only while a dictation session is active.", compact: compact)
            PrimaryButton(title: model.microphoneGranted ? "Microphone allowed · Continue" : "Allow microphone", systemImage: "mic") {
                Task { if !model.microphoneGranted { await model.requestMicrophone() }; if model.microphoneGranted { step = 3 } }
            }
            Text("iOS will ask once. You can change microphone access anytime in Settings.").font(.footnote).foregroundStyle(WhispletTheme.muted)
            Button("Open microphone settings") { openWhispletSettings() }.frame(minHeight: 44)
        }
    }
    private func modelStep(_ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 24) {
            PageHeading(title: "Bring the\nmodels home", subtitle: "Download once. Then dictation works offline, even in Airplane Mode.", compact: compact)
            ModelDownloadPanel(model: model)
            // Until speech works, the panel's download is the one primary button.
            if model.modelsReady {
                PrimaryButton(title: "Continue") { step = 4 }.disabled(ModelDownloadPanel.installing).opacity(ModelDownloadPanel.installing ? 0.45 : 1)
            }
            Label("Whisplet’s models download only when you tap. iOS may download Apple’s speech model once for the keyboard. Your recordings are never uploaded.", systemImage: "wifi").font(.footnote).foregroundStyle(WhispletTheme.muted)
        }
    }
    private func tryStep(_ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 14 : 24) {
            PageHeading(title: "Say something", subtitle: "Tap the microphone and talk like you would to a person. Tap again when you are done.", compact: compact)
            CaptureControl(model: model)
            if !model.lastResult.isEmpty { Text(model.lastResult).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).whispletCard() }
            PrimaryButton(title: "Done, take me home") { model.onboardingComplete = true }.disabled(model.phase != .idle)
        }
    }
    private func instruction(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)").font(.subheadline.bold()).frame(width: 28, height: 28).background(WhispletTheme.canvas, in: Circle())
            VStack(alignment: .leading, spacing: 6) { Text(title).fontWeight(.semibold); Text(detail).font(.subheadline).foregroundStyle(WhispletTheme.muted) }
        }
    }
}
/// One catalog entry. Sizes come from the pinned downloads; guidance stays qualitative because nothing here was benchmarked.
private enum ModelItem: Hashable, Identifiable {
    case pack(PhoneModelPack), speakers
    var id: Self { self }
    var name: String {
        switch self {
        case .pack(.speech): "Parakeet v3"
        case .pack(.compact): "Parakeet v3 Compact"
        case .pack(.cleanup): "S1-mini by Superwhisper"
        case .speakers: "Speaker separation"
        }
    }
    var tag: String? {
        switch self { case .pack(.speech): "Recommended"; case .pack(.compact): "Smallest"; default: nil }
    }
    var bestFor: String {
        switch self {
        case .pack(.speech): "Best for everyday speech"
        case .pack(.compact): "Best for low storage"
        case .pack(.cleanup): "Tidies dictated English"
        case .speakers: "Tells voices apart in meetings"
        }
    }
    var about: String {
        switch self {
        case .pack(.speech): "Parakeet TDT 0.6B v3 for Core ML. Recognizes 25 languages. The best starting point for most people."
        case .pack(.compact): "The same Parakeet model with a more compressed encoder. Recognizes the same 25 languages in less space, and may be less accurate."
        case .pack(.cleanup): "Optional. Cleans up English dictation after it is transcribed. Without it, you get the recognizer’s text."
        case .speakers: "Optional. Meetings need it to label who is speaking. Dictation does not use it. The 22 MB “Separate more speakers” models are separate: add them from a recording in Meetings."
        }
    }
    var bytes: Int64 { if case .pack(let pack) = self { return pack.bytes }; return 98_000_000 }
    var size: String { Self.megabytes(bytes) }
    var source: URL {
        switch self {
        case .pack(.speech), .pack(.compact): URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml")!
        case .pack(.cleanup): URL(string: "https://huggingface.co/superwhisper/s1-mini-GGUF")!
        case .speakers: URL(string: "https://huggingface.co/FluidInference/diar-streaming-sortformer-coreml")!
        }
    }
    @MainActor func installed(in model: AppModel) -> Bool {
        switch self {
        // One speech model is in use at a time.
        case .pack(.speech): model.modelsReady && !model.compactReady
        case .pack(.compact): model.compactReady
        case .pack(.cleanup): model.cleanupReady
        case .speakers: model.meetings.speakerModelReady
        }
    }
    static func megabytes(_ bytes: Int64) -> String { "\(Int((Double(bytes) / 1_000_000).rounded())) MB" }
}
/// Outlives the screen that started it, so leaving setup never drops the rest of the downloads or starts a second set.
@MainActor @Observable
private final class ModelSetupRun {
    static let shared = ModelSetupRun()
    private(set) var running = false
    private(set) var stage = ""
    private(set) var failed: ModelItem?
    func install(_ items: [ModelItem], on model: AppModel) async {
        guard !running, !model.downloading, !model.meetingBlocked else { return }
        running = true; failed = nil
        // A locked iPhone suspends Whisplet and would break off a long download.
        UIApplication.shared.isIdleTimerDisabled = true
        defer { running = false; stage = ""; UIApplication.shared.isIdleTimerDisabled = false }
        for (index, item) in items.enumerated() {
            stage = items.count == 1 ? item.name : "\(item.name) · \(index + 1) of \(items.count)"
            model.errorMessage = nil
            switch item {
            case .pack(let pack): await model.installPack(pack)
            case .speakers: await installSpeakers(on: model)
            }
            guard model.errorMessage == nil, item.installed(in: model) else {
                failed = item
                return
            }
        }
    }
    /// Meetings owns this download and reports through its own state.
    private func installSpeakers(on model: AppModel) async {
        guard !model.meetingBlocked else {
            model.errorMessage = "Speaker separation was not downloaded because Whisplet was in use. Add it later in Settings under Models."
            return
        }
        model.meetings.installSpeakerModel()
        while model.meetings.busy { try? await Task.sleep(for: .milliseconds(250)) }
        if !model.meetings.speakerModelReady { model.errorMessage = model.meetings.problem ?? "Speaker separation could not be downloaded. Try again." }
    }
}
/// Choices and one download button until speech works, then a control for each model.
struct ModelDownloadPanel: View {
    let model: AppModel
    @State private var speech = PhoneModelPack.speech
    @State private var wantsCleanup = true
    @State private var wantsSpeakers = false
    @State private var replacing: PhoneModelPack?
    @State private var removing: ModelItem?
    private var run: ModelSetupRun { .shared }
    private let teal = PhoneMeetingInk.voice(5)
    static var installing: Bool { ModelSetupRun.shared.running }

    private var speechItems: [ModelItem] {
        if #available(iOS 18, *) { return [.pack(.speech), .pack(.compact)] }
        return model.compactReady ? [.pack(.speech), .pack(.compact)] : [.pack(.speech)]
    }
    private let extras: [ModelItem] = [.pack(.cleanup), .speakers]
    private var active: Bool { run.running || model.downloading }
    private var blocked: Bool { active || model.meetingBlocked }
    private var selection: [ModelItem] {
        [.pack(speech)] + extras.filter { !$0.installed(in: model) && ($0 == .speakers ? wantsSpeakers : wantsCleanup) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                section("Speech recognition")
                ForEach(speechItems) { row($0) }
                Rectangle().fill(PhoneMeetingInk.sunk).frame(height: 1).padding(.vertical, 10)
                section("Optional")
                ForEach(extras) { row($0) }
            }
            if active { progress }
            else {
                if let failed = run.failed, !failed.installed(in: model) { Label("\(failed.name) was not installed. Check your connection and free space, then try again.", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(PhoneMeetingInk.record) }
                if !model.modelsReady {
                    PrimaryButton(title: "Download and install · \(ModelItem.megabytes(selection.reduce(0) { $0 + $1.bytes }))") { install(selection) }
                        .disabled(blocked).opacity(blocked ? 0.45 : 1)
                }
                if blocked { Text(model.meetingHold ?? "Finish the current dictation to change models.").font(.footnote).foregroundStyle(WhispletTheme.muted) }
            }
            DisclosureGroup("Compare models and sources") {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(speechItems + extras) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).font(.meeting(15, semibold: true, as: .subheadline))
                            Text(item.about).font(.footnote).foregroundStyle(WhispletTheme.muted)
                            Link("Source and terms ↗", destination: item.source).font(.footnote).foregroundStyle(teal)
                                .frame(minHeight: 44).accessibilityLabel("Source and terms for \(item.name)")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
            }.font(.meeting(15, as: .subheadline)).tint(teal)
        }
        .whispletCard(padding: 16)
        .confirmationDialog("Switch speech model?", isPresented: shown($replacing), titleVisibility: .visible, presenting: replacing) { pack in
            Button("Download and switch · \(ModelItem.pack(pack).size)") { install([.pack(pack)]) }
        } message: { pack in Text("\(ModelItem.pack(pack).name) replaces your current speech model once it is downloaded and verified. History and settings are kept.") }
        .confirmationDialog("Remove this model?", isPresented: shown($removing), titleVisibility: .visible, presenting: removing) { item in
            Button("Remove \(item.name)", role: .destructive) { remove(item) }
        } message: { item in
            switch item {
            case .pack(.cleanup): Text("Dictation keeps working and returns the recognizer’s text. You can download cleanup again.")
            case .pack: Text("Dictation and meeting transcripts stop working until you download a speech model again. History and recordings are kept.")
            case .speakers: Text("You can’t record, import or transcribe meetings until you download it again. Dictation, saved recordings and transcripts stay as they are. The “Separate more speakers” models are kept.")
            }
        }
    }
    private func remove(_ item: ModelItem) {
        if case .pack(let pack) = item { Task { await model.removePack(pack) }; return }
        guard !blocked else {
            model.errorMessage = "Speaker separation was not removed because Whisplet was in use. Try again when it finishes."
            return
        }
        model.meetings.removeSpeakerModel(MeetingSpeakerModel.remove, isInstalled: MeetingSpeakerModel.isInstalled)
        if let problem = model.meetings.problem { model.errorMessage = problem }
        wantsSpeakers = false
    }
    private func install(_ items: [ModelItem]) { Task { await run.install(items, on: model) } }
    private func shown<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
    private func section(_ title: String) -> some View {
        Text(title).font(.meeting(13, as: .footnote)).foregroundStyle(WhispletTheme.muted).accessibilityAddTraits(.isHeader)
    }
    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(run.stage.isEmpty ? "Downloading" : run.stage).font(.meeting(15, semibold: true, as: .subheadline))
            if model.downloading { ProgressView(value: min(1, max(0, model.downloadProgress))) } else { ProgressView() }
            Text(model.downloading ? model.downloadDetail : model.meetings.progress).font(.caption).lineLimit(1).truncationMode(.middle)
            Text("Large files can sit at one point for a while. Keep Whisplet open until this finishes.").font(.footnote)
        }.foregroundStyle(WhispletTheme.muted).tint(teal)
    }
    /// Before setup a row is a choice. Afterwards it shows what is installed and how to change it.
    @ViewBuilder private func row(_ item: ModelItem) -> some View {
        let installed = item.installed(in: model)
        if model.modelsReady || installed {
            HStack(spacing: 8) {
                label(item, marked: installed, detail: installed ? "Installed" : item.bestFor)
                    .accessibilityElement(children: .combine).accessibilityAddTraits(installed ? .isSelected : [])
                control(item, installed: installed).disabled(blocked)
            }
        } else {
            Button { choose(item) } label: { label(item, marked: selection.contains(item), detail: item.bestFor) }
                .buttonStyle(.plain).disabled(blocked).accessibilityAddTraits(selection.contains(item) ? .isSelected : [])
        }
    }
    private func choose(_ item: ModelItem) {
        switch item {
        case .pack(.cleanup): wantsCleanup.toggle()
        case .pack(let pack): speech = pack
        case .speakers: wantsSpeakers.toggle()
        }
    }
    @ViewBuilder private func control(_ item: ModelItem, installed: Bool) -> some View {
        if installed {
            Menu {
                Button { install([item]) } label: { Label("Check and repair", systemImage: "arrow.clockwise") }
                Button(role: .destructive) { removing = item } label: { Label("Remove", systemImage: "trash") }
            } label: { Image(systemName: "ellipsis").foregroundStyle(WhispletTheme.ink).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Manage \(item.name)")
        } else {
            Button {
                if case .pack(let pack) = item, pack != .cleanup { replacing = pack } else { install([item]) }
            } label: {
                Text(speechItems.contains(item) ? "Switch" : "Get").font(.meeting(15, semibold: true, as: .subheadline)).fixedSize()
                    .foregroundStyle(teal).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).opacity(blocked ? 0.45 : 1)
                .accessibilityLabel("\(speechItems.contains(item) ? "Switch to" : "Download") \(item.name), \(item.size)")
        }
    }
    private func label(_ item: ModelItem, marked: Bool, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: marked ? "checkmark.circle.fill" : "circle").font(.title3)
                .foregroundStyle(marked ? teal : WhispletTheme.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) { title(item) }
                    VStack(alignment: .leading, spacing: 2) { title(item) }
                }
                Text("\(item.size) · \(detail)").font(.footnote).foregroundStyle(WhispletTheme.muted)
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }.padding(.vertical, 8).frame(minHeight: 44).contentShape(Rectangle())
    }
    @ViewBuilder private func title(_ item: ModelItem) -> some View {
        Text(item.name).font(.meeting(16, semibold: true))
        if let tag = item.tag { Text(tag).font(.meeting(13, as: .footnote)).foregroundStyle(teal) }
    }
}
struct ModelsView: View {
    let model: AppModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeading(title: "Models", subtitle: "Choose what runs on this iPhone. Dictation needs one speech model.")
                ModelDownloadPanel(model: model)
                if !model.runtimeDetail.isEmpty { Text(model.runtimeDetail).font(.footnote).foregroundStyle(WhispletTheme.muted) }
            }.padding(20).readableColumn()
        }.background(WhispletTheme.canvas).navigationTitle("Models").navigationBarTitleDisplayMode(.inline).onAppear { model.refreshRuntime() }
    }
}
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var confirmErase = false
    @State private var discarding: RecoveryRecording?
    @AppStorage(InlineReadiness.key, store: InlineReadiness.store) private var inlineReady = false
    var body: some View {
        Form {
            Section(header: formNote("Keyboard")) {
                Button { openWhispletSettings() } label: { LabeledContent("Whisplet keyboard") { formNote("Manage ↗") } }
                Text("Add Whisplet in Settings → General → Keyboard → Keyboards. Enable Full Access for text exchange with the app.").font(.footnote).foregroundStyle(WhispletTheme.muted)
                if #available(iOS 26, *) {
                    LabeledContent("Dictate in the keyboard") { formNote(inlineReady ? "Ready" : "Not ready") }
                    Text("Dictating in the keyboard uses Apple’s on-device speech model with your dictionary and snippets. It skips cleanup and is not saved in History. Until it is ready, the keyboard uses the Whisplet app.").font(.footnote).foregroundStyle(WhispletTheme.muted)
                }
                Toggle("Haptics", isOn: $model.haptics).tint(.green)
            }
            Section(header: formNote("Dictation")) {
                Toggle("Clean up by default", isOn: $model.cleanup).tint(.green)
                if !model.cleanupReady { Text("Without a cleanup model, dictation returns the recognizer’s text.").font(.footnote).foregroundStyle(WhispletTheme.muted) }
                Picker("Writing style", selection: $model.style) { ForEach(WritingStyle.allCases) { Text($0.rawValue).tag($0) } }.tint(WhispletTheme.muted)
                LabeledContent("Language") { formNote("English") }
                Button("Microphone settings") { openWhispletSettings() }
            }
            Section(header: formNote("Models")) {
                NavigationLink { ModelsView(model: model) } label: { LabeledContent("On-device models") { formNote(model.modelsReady ? "Speech ready" : "Setup needed") } }
            }
            if !model.recoveries.isEmpty {
                Section(header: formNote("Unfinished recordings")) {
                    Text("An interrupted recording stays on this iPhone until you retry it or discard it. Successful dictations keep text only.").font(.footnote)
                    ForEach(model.recoveries) { recording in
                        VStack(alignment: .leading) {
                            Text(recording.date.formatted(date: .abbreviated, time: .shortened))
                            // In a Form row, default-style buttons all fire on one tap. Borderless gives each its own target.
                            HStack {
                                Button("Retry transcription") { Task { await model.retry(recording) } }.buttonStyle(.borderless)
                                Spacer()
                                Button("Discard", role: .destructive) { discarding = recording }.buttonStyle(.borderless)
                            }.disabled(model.phase != .idle)
                        }
                    }
                }
            }
            Section(header: formNote("Privacy")) {
                Text("Recordings are processed on this iPhone. Dictation history, dictionary and snippets are saved locally. Whisplet’s models are downloaded only when you request them. iOS may download Apple’s speech model once for the keyboard.").font(.footnote).foregroundStyle(WhispletTheme.muted)
                Button("Erase history, dictionary and snippets", role: .destructive) { confirmErase = true }
            }
            Section {
                Button("Review setup") { model.onboardingComplete = false }
                Text("Whisplet · Personal iOS build").font(.footnote).foregroundStyle(WhispletTheme.muted)
            }
        }.scrollContentBackground(.hidden).background(WhispletTheme.canvas).navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Erase your local library?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase local library", role: .destructive) { model.eraseLibrary() }
            } message: { Text("This permanently removes dictation history, dictionary words and snippets from this iPhone. Installed models and preferences are kept.") }
            .confirmationDialog("Discard this recording?", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }), titleVisibility: .visible, presenting: discarding) { recording in
                Button("Discard recording", role: .destructive) { model.discardRecovery(recording) }
            } message: { _ in Text("This permanently removes what you said from this iPhone.") }
            // Left open, it would keep the keyboard handoff from appearing.
            .onChange(of: model.showsKeyboardHandoff) { _, shown in if shown { discarding = nil } }
    }
}
