import Foundation

// The app side of the boundary with the local inference runtime. The runtime
// lane owns the implementation; this file is what the app codes against so the
// two can be built independently. Nothing here fakes a result.

struct TranscriptionResult: Equatable {
    var text: String
    var modelName: String
    /// The operation itself, with model loading excluded.
    var seconds: Double
    /// Time spent loading the model, when it had to be loaded. Kept separate so
    /// a cold start is visible rather than hidden inside the operation.
    var loadSeconds: Double?
    var wasWarm: Bool = true
    var warnings: [String] = []
    var dictionaryHits: [UUID: Int] = [:]
    var vocabularyText: String?
    var recoveredPassages: [RecoveredPassage] = []
}

struct TextResult: Equatable {
    var text: String
    var modelName: String
    var seconds: Double
    var loadSeconds: Double?
    var wasWarm: Bool = true
}

/// Mirrors `WhispletRuntime.TransformKind`, plus `cleanUp` which is a separate
/// entry point there rather than a transform.
enum TransformKind: String, Codable, CaseIterable, Identifiable {
    case cleanUp, summary, bulletPoints, actionItems, email, commitMessage, plainEnglish

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cleanUp: return "Clean up"
        case .summary: return "Summarise"
        case .bulletPoints: return "Bullet it"
        case .actionItems: return "Pull out the actions"
        case .email: return "Make it an email"
        case .commitMessage: return "Commit message"
        case .plainEnglish: return "Plain English"
        }
    }

    var detail: String {
        switch self {
        case .cleanUp: return "Removes hesitation and repeated starts, improves punctuation, and preserves your words."
        case .summary: return "A short summary. The original is always kept."
        case .bulletPoints: return "Turns a rambling paragraph into a tight list."
        case .actionItems: return "Lists what somebody actually has to do."
        case .email: return "Greeting, body, sign-off, no invented facts."
        case .commitMessage: return "Imperative subject under 60 characters plus a body."
        case .plainEnglish: return "Strips jargon without changing the meaning."
        }
    }

    /// Cleanup runs on the small model; everything else is a deliberate,
    /// slower request to the larger one.
    var isExplicitRequest: Bool { self != .cleanUp }
}

/// What the app needs to know about a model without caring how it loads.
struct RuntimeModel: Identifiable, Equatable {
    enum Role: String, CaseIterable {
        case recogniser, cleanup, summaries
        var title: String {
            switch self {
            case .recogniser: return "Recogniser"
            case .cleanup: return "Cleanup"
            case .summaries: return "Summaries"
            }
        }
    }

    enum State: Equatable {
        case missing
        case installed(bytes: Int64)
        case loaded(bytes: Int64, coldLoadSeconds: Double?)

        var isInstalled: Bool {
            if case .missing = self { return false }
            return true
        }
    }

    var id: String { role.rawValue + "/" + name }
    var role: Role
    var name: String
    var state: State
    /// Where the file actually is, when it is installed.
    var location: URL?
}

/// Errors the app is expected to show the user and offer a way out of. Anything
/// the runtime cannot do must arrive as one of these, never as a silent
/// fallback that changes the text.
enum RuntimeError: LocalizedError, Equatable {
    case notIntegrated
    case notConfigured
    case modelMissing(RuntimeModel.Role)
    case cancelled
    case inputTooLong(limit: Int)
    case emptyResult
    case audioTooShort
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notIntegrated:
            return "The local inference runtime is not part of this build yet."
        case .notConfigured:
            return "Whisplet has not been pointed at a models folder yet."
        case .audioTooShort:
            return "That was too short to transcribe."
        case .modelMissing(let role):
            return "No \(role.title.lowercased()) model is installed."
        case .cancelled:
            return "Cancelled."
        case .inputTooLong(let limit):
            return "That is longer than the model can take in one go (about \(limit) characters)."
        case .emptyResult:
            return "The model returned nothing usable, so your original text was kept."
        case .failed(let detail):
            return detail
        }
    }

    /// What the user can actually do about it, in one line.
    var recoverySuggestion: String? {
        switch self {
        case .notIntegrated:
            return "Recording and history work. Transcription needs the runtime."
        case .notConfigured:
            return "Choose your models on the Models screen."
        case .audioTooShort:
            return "Hold the key a little longer and speak."
        case .modelMissing:
            return "Install or locate a model on the Models screen."
        case .cancelled:
            return nil
        case .inputTooLong:
            return "Summarise a shorter selection."
        case .emptyResult, .failed:
            return "Your text is safe. Try again, or keep the original."
        }
    }
}

// MARK: - The boundary

protocol TranscriptionService: AnyObject {
    /// Transcribes an audio file already on disk. Throws `RuntimeError` only.
    func transcribe(audioAt url: URL) async throws -> TranscriptionResult
    func transcribe(audioAt url: URL, vocabulary: [DictionaryEntry]) async throws -> TranscriptionResult
}

extension TranscriptionService {
    func transcribe(audioAt url: URL, vocabulary: [DictionaryEntry]) async throws -> TranscriptionResult {
        try await transcribe(audioAt: url)
    }
}

protocol TextTransformService: AnyObject {
    /// Cleanup, driven by the style axes rather than free text. `category` is
    /// what selects the model's email context.
    func cleanUp(_ text: String, controls: StyleControls,
                 category: StyleProfile.Category) async throws -> TextResult
    /// Everything the user asks for explicitly.
    func transform(_ text: String, kind: TransformKind) async throws -> TextResult
}

protocol RuntimeStatusService: AnyObject {
    /// What is installed right now, read from disk.
    func models() async -> [RuntimeModel]
    /// Abandons work in flight. A result produced after this must never be
    /// published, which is what stops a stale insertion.
    func cancel() async
    /// Stops any child process this runtime started. Never touches processes it
    /// did not start.
    func shutdown() async
}

typealias LocalRuntime = TranscriptionService & TextTransformService & RuntimeStatusService

/// Stands in until the runtime package is integrated. It does not pretend to
/// work: every call throws `.notIntegrated`, which the UI shows as a real,
/// explained state rather than a spinner that never ends.
final class UnintegratedRuntime: LocalRuntime {
    func transcribe(audioAt url: URL) async throws -> TranscriptionResult {
        throw RuntimeError.notIntegrated
    }

    func cleanUp(_ text: String, controls: StyleControls,
                 category: StyleProfile.Category) async throws -> TextResult {
        throw RuntimeError.notIntegrated
    }

    func transform(_ text: String, kind: TransformKind) async throws -> TextResult {
        throw RuntimeError.notIntegrated
    }

    func models() async -> [RuntimeModel] {
        ModelInventory.scan()
    }

    func cancel() async {}
    func shutdown() async {}
}
