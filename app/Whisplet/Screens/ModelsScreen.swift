import AppKit
import SwiftUI

/// Whisplet's model catalog: what each one is for, what it costs in space, and
/// what is installed. Nothing downloads until the user presses a button.
struct ModelsScreen: View {
    @Environment(AppState.self) private var state
    @State private var speechChoice = ModelPack.speech
    /// Nil until the user decides. Suggested only on a first setup.
    @State private var cleanupChoice: Bool?
    @State private var wantsSpeakers = false
    @State private var wantsSummary = false
    @State private var warming: ModelPack?
    @State private var note: String?
    @State private var asking: Question?

    private struct Question {
        let title: String, message: String, button: String
        var destructive = false
        let action: () -> Void
    }

    static let teal = W.dynamic(light: 0x19736F, dark: 0x6CC8C6)

    private var wantsCleanup: Bool { cleanupChoice ?? !state.hasSpeechModel }
    private var speechPacks: [ModelPack] {
        if #available(macOS 15, *) { return [.speech, .compact] }
        return [.speech]
    }
    private var speechInUse: ModelPack? {
        guard state.hasSpeechModel else { return nil }
        return state.installedPacks.contains(.compact) ? .compact : .speech
    }
    /// What the main button would download. Installed roles are never in it.
    private var pending: [ModelPack] {
        var packs: [ModelPack] = []
        if state.isMissing(.recogniser) { packs.append(speechChoice) }
        if wantsCleanup, state.isMissing(.cleanup) { packs.append(.cleanup) }
        if wantsSummary, state.isMissing(.summaries) { packs.append(.summary) }
        return packs
    }
    private var pendingSpeakers: Bool { wantsSpeakers && !state.meetings.speakerModelReady }
    private var pendingBytes: Int64 {
        pending.reduce(0) { $0 + $1.bytes } + (pendingSpeakers ? ModelCatalog.speakerBytes : 0)
    }
    private var everythingInstalled: Bool {
        state.installedModels.allSatisfy { $0.state.isInstalled } && state.meetings.speakerModelReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Models").font(WFont.home(24, .semibold)).foregroundStyle(W.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("Models download once, only when you ask, and then run on this Mac.")
                        .font(WFont.home(14)).foregroundStyle(W.slate)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if !everythingInstalled, !state.isManagingModels { downloadAction }
            }

            if let work = state.modelWork { progress(work) }
            notices

            section("Speech", "Required for dictation and meetings. Choose one.") {
                ForEach(speechPacks, id: \.self) { pack in
                    speechRow(pack)
                    if pack != speechPacks.last { hairline }
                }
            }
            section("Optional", "Dictation works without these.") {
                packRow(.cleanup, chosen: wantsCleanup) { cleanupChoice = !wantsCleanup }
                hairline
                speakerRow
                hairline
                packRow(.summary, chosen: wantsSummary) { wantsSummary.toggle() }
            }

            ownFiles
        }
        .frame(maxWidth: 860, alignment: .leading)
        // A read. Opening this screen must never reconfigure the runtime,
        // because that would cancel a dictation in flight.
        .task { await state.refreshModels() }
        .alert(asking?.title ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
               presenting: asking) { question in
            Button(question.button, role: question.destructive ? .destructive : nil, action: question.action)
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }

    // MARK: - Status

    private func progress(_ work: ModelWork) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(work.title).font(WFont.home(15, .semibold)).foregroundStyle(W.ink)
                Spacer(minLength: 0)
                if let fraction = work.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                        .font(WFont.home(14)).monospacedDigit().foregroundStyle(W.slate)
                }
                if work.canCancel {
                    Button("Stop") { state.cancelModelWork() }.buttonStyle(SecondaryButtonStyle())
                }
            }
            Group {
                if let fraction = work.fraction { ProgressView(value: fraction) } else { ProgressView() }
            }
            .progressViewStyle(.linear).tint(Self.teal).accessibilityLabel(work.title)
            Text(work.detail.isEmpty ? "Dictation and meetings are paused until this finishes." : work.detail)
                .font(WFont.home(13)).foregroundStyle(W.slate).lineLimit(1).truncationMode(.middle)
        }
        .padding(20).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(W.mist))
    }

    @ViewBuilder private var notices: some View {
        if let problem = state.modelProblem {
            notice("exclamationmark.circle", problem) { state.modelProblem = nil }
        }
        // On a first setup the missing speech model is the point of the page, not a fault.
        if !state.isManagingModels, !state.isMissing(.recogniser), let problem = state.runtimeProblem {
            notice("exclamationmark.circle", problem)
        }
        if !state.hasInferenceHelper {
            notice("wrench.and.screwdriver", "Speech models work in this copy of Whisplet. Cleanup, summaries and Transforms are unavailable until you reinstall the app.")
        }
        if let note { notice("info.circle", note) { self.note = nil } }
        if state.hasSpeechModel, state.runtimeProblem == nil, !state.isManagingModels,
            !(state.hasMicrophoneAccess && state.hasAccessibilityAccess) {
            HStack(spacing: 14) {
                Text("Your speech model is installed. Allow access on Home to start dictating.")
                    .font(WFont.home(14)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
                Button("Continue on Home") { state.show(.dictate) }.buttonStyle(PrimaryButtonStyle())
            }
        }
    }

    private func notice(_ symbol: String, _ text: String, dismiss: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Self.teal).accessibilityHidden(true)
            Text(text).font(WFont.home(14)).foregroundStyle(W.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let dismiss { Button("Dismiss", action: dismiss).buttonStyle(.plain).font(WFont.home(13)).foregroundStyle(W.slate) }
        }
        .padding(16).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(W.mist))
    }

    // MARK: - Catalog

    private func section<Rows: View>(_ title: String, _ detail: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(WFont.editorial(20)).foregroundStyle(W.ink).accessibilityAddTraits(.isHeader)
                Text(detail).font(WFont.home(13)).foregroundStyle(W.slate)
            }
            VStack(spacing: 0) { rows() }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(W.mist))
        }
    }

    private var hairline: some View { Rectangle().fill(W.line).frame(height: 1).padding(.leading, 50) }

    private func speechRow(_ pack: ModelPack) -> some View {
        let inUse = speechInUse
        let mark: RowMark = inUse == pack ? .installed("In use")
            : (inUse == nil ? .choice(speechChoice == pack, single: true) : .idle)
        return CatalogRow(title: pack.title, copy: pack.copy, size: formattedBytes(pack.bytes),
            source: ModelCatalog.source(pack), mark: mark, enabled: state.canManageModels, choose: { speechChoice = pack }) {
            if inUse == pack { manageMenu(pack) }
            else if inUse != nil {
                Button("Switch…") {
                    asking = Question(title: "Switch to \(pack.title)?",
                        message: "Whisplet downloads \(formattedBytes(pack.bytes)) and replaces the speech model in its own folder, including one you imported. Your recordings and transcripts stay as they are.",
                        button: "Download and switch") { state.installModels([pack], replacing: true) }
                }
                .buttonStyle(SecondaryButtonStyle()).disabled(!state.canManageModels)
            }
        }
    }

    private func packRow(_ pack: ModelPack, chosen: Bool, toggle: @escaping () -> Void) -> some View {
        let missing = state.isMissing(pack.role)
        return CatalogRow(title: pack.title, copy: pack.copy,
            size: formattedBytes(pack.bytes), source: ModelCatalog.source(pack),
            mark: missing ? .choice(chosen, single: false) : .installed("Installed"),
            enabled: state.canManageModels, choose: toggle) {
            if !missing { manageMenu(pack) }
        }
    }

    private var speakerRow: some View {
        CatalogRow(title: "Speaker separation", copy: ("Meetings", "Labels who said what in a transcript.",
            "Meetings need it. Dictation does not use it. The 22 MB “Separate more speakers” models are separate: add them from a recording in Meetings."), size: "About " + formattedBytes(ModelCatalog.speakerBytes),
            source: ModelCatalog.speakerSource,
            mark: state.meetings.speakerModelReady ? .installed("Installed") : .choice(wantsSpeakers, single: false),
            enabled: state.canManageModels, choose: { wantsSpeakers.toggle() }) {
            if state.meetings.speakerModelReady { speakerMenu }
        }
    }

    private var speakerMenu: some View {
        menu("Speaker separation") {
            Button("Check and repair…") {
                asking = Question(title: "Check speaker separation?",
                    message: "Whisplet checks each file and downloads only missing or damaged ones, up to \(formattedBytes(ModelCatalog.speakerBytes)).",
                    button: "Check and repair") { state.installModels([], speakers: true) }
            }
            Divider()
            Button("Remove…", role: .destructive) {
                asking = Question(title: "Remove speaker separation?",
                    message: "You can't record, import or transcribe meetings until you install it again. Dictation, saved recordings and transcripts stay as they are. The “Separate more speakers” models are kept.",
                    button: "Remove", destructive: true) { removeSpeakers() }
            }
        }
    }

    private func removeSpeakers() {
        guard state.canManageModels else {
            state.modelProblem = "Speaker separation was not removed because Whisplet was in use. Try again when it finishes."
            return
        }
        state.meetings.removeSpeakerModel(MeetingSpeakerModel.remove, isInstalled: MeetingSpeakerModel.isInstalled)
        state.modelProblem = state.meetings.problem
        wantsSpeakers = false
    }

    private func manageMenu(_ pack: ModelPack) -> some View {
        menu(pack.title) {
            Button(warming == pack ? "Loading…" : "Load now") {
                warming = pack
                Task { note = await state.warm(pack.role); warming = nil }
            }.disabled(warming != nil)
            Button("Reinstall or update…") {
                asking = Question(title: "Reinstall \(pack.title)?",
                    message: "Whisplet checks its copy and downloads up to \(formattedBytes(pack.bytes)) to match the version this app uses. A model you imported for this job is replaced in Whisplet's folder.",
                    button: "Reinstall") { state.installModels([pack], replacing: true) }
            }
            Button("Use my own file…") { locate(pack.role) }
            Divider()
            Button("Remove…", role: .destructive) {
                asking = Question(title: "Remove \(pack.title)?",
                    message: "\(pack.removalEffect) This deletes Whisplet's copy only. You can install it again here.",
                    button: "Remove", destructive: true) { state.removeModel(pack) }
            }
        }
    }

    private func menu<Items: View>(_ title: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) { Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle()) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(!state.canManageModels)
            .help("Manage \(title)").accessibilityLabel("Manage \(title)")
    }

    // MARK: - Actions

    private var downloadAction: some View {
        let enabled = state.canManageModels && (!pending.isEmpty || pendingSpeakers)
        return VStack(alignment: .trailing, spacing: 6) {
            Button("Download and install") {
                // Keeps the choice on screen if a later download needs another try.
                cleanupChoice = wantsCleanup
                note = nil
                state.installModels(pending, speakers: pendingSpeakers)
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(!enabled).opacity(enabled ? 1 : 0.45)
            .help(state.canManageModels ? "Each file is checked before Whisplet uses it." : "Finish the current dictation or meeting first.")
            Text(pendingBytes == 0 ? "Select a model to add" : "\(formattedBytes(pendingBytes)) total")
                .font(WFont.home(13)).monospacedDigit().foregroundStyle(W.slate)
        }
        .fixedSize()
    }

    private var ownFiles: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(W.line).frame(height: 1)
            Text("Already have a model?").font(WFont.home(14, .semibold)).foregroundStyle(W.ink).padding(.top, 8)
            Text("Whisplet copies it into its own folder and leaves your original alone.")
                .font(WFont.home(13)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Menu("Use my own file") {
                    Button("Speech model folder…") { locate(.recogniser) }
                    Button("Cleanup model…") { locate(.cleanup) }
                    Button("Summary model…") { locate(.summaries) }
                }
                .fixedSize().disabled(!state.canManageModels)
                Button("Show models folder") {
                    AppPaths.ensureDirectories()
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.models])
                }.buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private func locate(_ role: RuntimeModel.Role) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = role != .recogniser
        panel.canChooseDirectories = role == .recogniser
        panel.allowsMultipleSelection = false
        panel.prompt = "Use this"
        panel.message = role == .recogniser
            ? "Choose the folder containing the Core ML speech model."
            : "Choose the .gguf file for \(role.title.lowercased())."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !state.isMissing(role) else { state.importModel(url, for: role); return }
        asking = Question(title: "Replace the installed model?",
            message: "Whisplet's current \(role.title.lowercased()) model is replaced by a copy of \(url.lastPathComponent).",
            button: "Replace") { state.importModel(url, for: role) }
    }
}

// MARK: - Catalog copy

private typealias CatalogCopy = (tag: String, summary: String, detail: String)

extension ModelPack {
    var title: String {
        switch self {
        case .speech: return "Parakeet Standard"
        case .compact: return "Parakeet Compact"
        case .cleanup: return "S1-mini by Superwhisper"
        case .summary: return "Gemma 4 E4B"
        }
    }
    /// Speech tags say how the two compare. Optional tags say what the model is for.
    fileprivate var copy: CatalogCopy {
        switch self {
        case .speech: return ("Recommended", "Best for everyday speech. 25 languages.",
            "Parakeet TDT 0.6B v3 with its standard encoder.")
        case .compact: return ("Smallest", "Saves space, may be less accurate. 25 languages.",
            "Parakeet TDT 0.6B v3 with its encoder compressed to 4-bit.")
        case .cleanup: return ("Dictation cleanup", "Tidies punctuation, removes hesitation. English only.",
            "Runs after your speech is transcribed. Without it, dictation is inserted as it was heard.")
        case .summary: return ("Summaries and rewriting", "Powers Transforms, notes and meeting summaries.",
            "The largest download here. Dictation does not need it.")
        }
    }
    var removalEffect: String {
        switch self {
        case .speech, .compact: return "Dictation and meeting transcripts stop working until you install a speech model."
        case .cleanup: return "Dictation is inserted as it was heard."
        case .summary: return "Summaries and transforms stop working."
        }
    }
}

private enum ModelCatalog {
    static let speakerBytes: Int64 = 98_000_000
    static let speakerSource = URL(string: "https://huggingface.co/FluidInference/diar-streaming-sortformer-coreml")

    static func source(_ pack: ModelPack) -> URL? { sources[pack.rawValue] }

    /// The publisher's page for each pinned download, read from the bundled
    /// manifest so a link never names a different source than the download.
    private static let sources: [String: URL] = {
        struct Asset: Decodable { let role: String, url: URL }
        guard let file = Bundle.main.url(forResource: "model-manifest", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let assets = try? JSONDecoder().decode([Asset].self, from: data) else { return [:] }
        return assets.reduce(into: [:]) { pages, asset in
            guard pages[asset.role] == nil, let cut = asset.url.absoluteString.range(of: "/resolve/") else { return }
            pages[asset.role] = URL(string: String(asset.url.absoluteString[..<cut.lowerBound]))
        }
    }()
}

// MARK: - Row

private enum RowMark { case installed(String), choice(Bool, single: Bool), idle }

private struct CatalogRow<Trailing: View>: View {
    let title: String
    let copy: CatalogCopy
    let size: String
    let source: URL?
    let mark: RowMark
    let enabled: Bool
    let choose: () -> Void
    @ViewBuilder var trailing: Trailing
    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: 10) {
            if case .choice(let chosen, single: _) = mark {
                Button(action: choose) { content }.buttonStyle(.plain).disabled(!enabled)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
            } else { content.accessibilityElement(children: .combine) }
            trailing
            Button { showsDetails = true } label: {
                Image(systemName: "info.circle").font(.system(size: 14)).foregroundStyle(W.slate)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Details and source").accessibilityLabel("Details and source for \(title)")
            .popover(isPresented: $showsDetails, arrowEdge: .bottom) { details }
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 9)
    }

    private var content: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 18)).frame(width: 20, height: 20)
                .foregroundStyle(marked ? ModelsScreen.teal : W.slate).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(WFont.home(15, .semibold)).foregroundStyle(W.ink)
                    Text(copy.tag).font(WFont.home(12, .semibold)).foregroundStyle(ModelsScreen.teal)
                    if case .installed(let status) = mark {
                        Text(status).font(WFont.home(12)).foregroundStyle(W.slate)
                    }
                }
                Text(copy.summary).font(WFont.home(13)).foregroundStyle(W.slate)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(size).font(WFont.home(14)).monospacedDigit().foregroundStyle(W.ink).fixedSize()
        }
        .contentShape(Rectangle())
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(copy.detail).font(WFont.home(13)).foregroundStyle(W.slate).fixedSize(horizontal: false, vertical: true)
            if let source {
                Link(destination: source) { Label("Source and terms", systemImage: "arrow.up.right") }
                    .font(WFont.home(13)).foregroundStyle(ModelsScreen.teal)
                    .accessibilityLabel("Source and terms for \(title)")
            }
        }
        .frame(width: 260, alignment: .leading).padding(16)
    }

    private var marked: Bool {
        switch mark {
        case .installed: return true
        case .choice(let chosen, single: _): return chosen
        case .idle: return false
        }
    }
    private var symbol: String {
        switch mark {
        case .installed: return "checkmark.circle.fill"
        case .choice(let chosen, single: true): return chosen ? "largecircle.fill.circle" : "circle"
        case .choice(let chosen, single: false): return chosen ? "checkmark.square.fill" : "square"
        case .idle: return "circle.dotted"
        }
    }
}
