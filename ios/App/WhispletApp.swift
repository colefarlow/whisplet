import SwiftUI

@main
struct WhispletApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let runtime: IOSRuntime
    @State private var model: AppModel
    @State private var bridge: KeyboardSessionBridge
    @State private var keyboardDestination: String?
    @State private var destinationAfterHandoff: String?

    init() {
        WhispletTheme.registerFonts()
        let runtime = IOSRuntime()
        self.runtime = runtime
        let appModel = AppModel(runtime: runtime)
        _model = State(initialValue: appModel)
        _bridge = State(initialValue: KeyboardSessionBridge(model: appModel))
        appModel.didSave = { [weak appModel] in if let appModel { Self.shareVocabulary(appModel) } }
        Self.shareVocabulary(appModel)
    }

    /// The keyboard applies the same words without seeing history.
    private static func shareVocabulary(_ model: AppModel) {
        InlineVocabularySharing.publish(InlineVocabulary(terms: model.dictionary.map { .init(term: $0.term, soundsLike: $0.soundsLike) },
            snippets: Dictionary(model.snippets.map { ($0.trigger, $0.text) }, uniquingKeysWith: { _, latest in latest })))
    }

    private func prepareInlineSpeech() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--synthetic-speech-check") { return }
        #endif
        guard #available(iOS 26, *), scenePhase == .active else { return }
        // Tries again if an earlier save failed.
        Self.shareVocabulary(model)
        Task { await InlineSpeechSetup.refresh() }
    }

    var body: some Scene {
        WindowGroup {
            WhispletRootView(model: model, showsErrors: !model.showsKeyboardHandoff)
                .task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--synthetic-speech-check") {
                        await runtime.runSyntheticSpeechCheck()
                        return
                    }
                    #endif
                    await bridge.run()
                }
                .onChange(of: scenePhase, initial: true) {
                    prepareInlineSpeech()
                    if scenePhase == .background { runtime.enteredBackground() }
                }
                .onChange(of: model.microphoneGranted) { prepareInlineSpeech() }
                .onOpenURL { url in
                    guard url.scheme == "whisplet-local" else { return }
                    if url.host == "session" {
                        bridge.tick()
                        // During a meeting, say why dictation must wait instead of offering to start it.
                        if let hold = model.meetingHold { model.errorMessage = hold } else { model.showsKeyboardHandoff = true }
                    }
                    else if let host = url.host, ["settings", "dictionary", "style", "history"].contains(host) {
                        // A finished handoff left open would hide the page. Keep one that is active or has an error to read.
                        if model.showsKeyboardHandoff, model.phase == .idle, !model.keyboardStartPending, model.errorMessage == nil {
                            destinationAfterHandoff = host
                            model.showsKeyboardHandoff = false
                        } else { keyboardDestination = host }
                    }
                }
                // A sheet left open would keep the handoff from appearing.
                .onChange(of: model.showsKeyboardHandoff) { _, shown in if shown { keyboardDestination = nil } }
                .sheet(isPresented: Binding(get: { keyboardDestination != nil }, set: { if !$0 { keyboardDestination = nil } })) {
                    NavigationStack {
                        Group {
                            switch keyboardDestination {
                            case "dictionary": DictionaryView(model: model)
                            case "style": StyleView(model: model)
                            case "history": HomeView(model: model)
                            default: SettingsView(model: model)
                            }
                        }
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { keyboardDestination = nil } } }
                    }
                }
                .fullScreenCover(isPresented: $model.showsKeyboardHandoff, onDismiss: {
                    if !model.showsKeyboardHandoff, let next = destinationAfterHandoff { keyboardDestination = next }
                    destinationAfterHandoff = nil
                }) {
                    KeyboardHandoffView(model: model) { model.errorMessage = nil; model.showsKeyboardHandoff = false }
                }
        }
    }
}
