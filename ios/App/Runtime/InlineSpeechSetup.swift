import AVFoundation
import Speech

/// Keeps the keyboard's vocabulary in step with the app, or keeps the keyboard off it.
@MainActor
enum InlineVocabularySharing {
    private static var shared: InlineVocabulary?
    static var isCurrent: Bool { shared != nil }

    static func publish(_ vocabulary: InlineVocabulary) {
        guard vocabulary != shared else { return }
        let wasOn = InlineReadiness.isOn
        // Off first, so a failed or interrupted save can never leave old words in use.
        InlineReadiness.isOn = false
        shared = nil
        do {
            try vocabulary.save()
            shared = vocabulary
            InlineReadiness.isOn = wasOn
        } catch { InlineVocabulary.remove() }
    }
}

/// Gets Apple's US English speech model ready for the keyboard, beside the normal setup and never blocking it.
@available(iOS 26, *)
@MainActor
enum InlineSpeechSetup {
    private static var refreshing = false
    private static var microphoneGranted: Bool { AVAudioApplication.shared.recordPermission == .granted }

    /// Reads the microphone permission without asking for it. The keyboard stays on the app route until everything is ready.
    static func refresh() async {
        if !microphoneGranted { InlineSpeech.enabled = false }
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let installed = await install()
        InlineSpeech.enabled = installed && microphoneGranted && InlineVocabularySharing.isCurrent
    }

    /// Reserves and downloads the model once. Never releases another language to make room.
    static func install() async -> Bool {
        guard let transcriber = await InlineSpeech.transcriber() else { return false }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(10)) }
            guard !Task.isCancelled else { return false }
            if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try? await request.downloadAndInstall() }
            if await AssetInventory.status(forModules: [transcriber]) == .installed { return true }
        }
        return false
    }
}
