import Foundation

// Value types crossing the runtime boundary. Every one is Sendable, so the app
// lane can move results between actors without ceremony.

/// Which text model ran an operation.
public enum TextModelRole: String, Sendable, Codable, CaseIterable {
    /// S1-mini: transcript normalization.
    case cleanup
    /// Gemma 4 E4B: summaries and semantic transforms.
    case summary

    public var displayName: String {
        switch self {
        case .cleanup: return "S1-mini"
        case .summary: return "Gemma 4 E4B"
        }
    }
}

/// Where a token count came from. Recorded because the fallback is an estimate
/// and the caller deserves to know which one it got.
public enum TokenCountSource: String, Sendable, Codable {
    /// Exact count from the server that will run the request.
    case server
    /// Conservative character estimate, used only when /tokenize is unavailable.
    case heuristic
}

/// Timings for one operation. Model load is always reported separately from the
/// operation itself, so a cold run never masquerades as a fast warm one.
public struct RuntimeTimings: Sendable, Equatable, Codable {
    /// Time spent loading or starting the model. `nil` when it was already warm.
    public let modelLoadMs: Double?
    /// The operation itself, load excluded.
    public let operationMs: Double
    /// The honest answer, not inferred from duration.
    public let wasWarm: Bool

    public init(modelLoadMs: Double?, operationMs: Double, wasWarm: Bool) {
        self.modelLoadMs = modelLoadMs
        self.operationMs = operationMs
        self.wasWarm = wasWarm
    }

    public var totalMs: Double { (modelLoadMs ?? 0) + operationMs }
}

public struct SpeechWord: Sendable, Equatable, Codable {
    public var text: String
    public var start: Double
    public var end: Double
}

public struct MeetingSpeechSegment: Sendable, Equatable, Codable {
    public var start: Double
    public var end: Double
    public var speaker: String
    public var text: String
}

public struct MeetingSpeechResult: Sendable {
    public var segments: [MeetingSpeechSegment]
    public var loadSeconds: Double
    public var operationSeconds: Double
}

/// A bounded local retry suggestion, kept separate from the original transcript.
/// Times describe the retried audio window, including boundary context.
public struct SpeechRecoverySegment: Sendable, Equatable, Codable {
    public let text: String
    public let start: Double
    public let end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct TranscriptionResult: Sendable, Equatable, Codable {
    public let text: String
    public let words: [SpeechWord]
    public let warnings: [String]
    public let recoverySegments: [SpeechRecoverySegment]
    public let confidence: Float
    public let audioSeconds: Double
    public let timings: RuntimeTimings

    public init(text: String, confidence: Float, audioSeconds: Double, timings: RuntimeTimings, words: [SpeechWord] = [], warnings: [String] = [], recoverySegments: [SpeechRecoverySegment] = []) {
        self.recoverySegments = recoverySegments
        self.warnings = warnings
        self.words = words
        self.text = text
        self.confidence = confidence
        self.audioSeconds = audioSeconds
        self.timings = timings
    }
}

public struct TextGenerationResult: Sendable, Equatable, Codable {
    /// The model's output.
    public let text: String
    /// The caller's input, preserved verbatim so a bad result is always recoverable.
    public let sourceText: String
    public let model: TextModelRole
    public let inputTokens: Int
    public let tokenCountSource: TokenCountSource
    /// How many requests the input was split across. 1 unless chunking kicked in.
    public let chunks: Int
    /// The S1 control line that was sent. Cleanup only; `nil` for summary/transform.
    public let controlLine: String?
    public let timings: RuntimeTimings

    public init(
        text: String,
        sourceText: String,
        model: TextModelRole,
        inputTokens: Int,
        tokenCountSource: TokenCountSource,
        chunks: Int,
        controlLine: String?,
        timings: RuntimeTimings
    ) {
        self.text = text
        self.sourceText = sourceText
        self.model = model
        self.inputTokens = inputTokens
        self.tokenCountSource = tokenCountSource
        self.chunks = chunks
        self.controlLine = controlLine
        self.timings = timings
    }
}

/// S1-mini control-line axes, from the model card. These are the trained axes;
/// they are not free text.
public struct CleanupOptions: Sendable, Equatable, Codable {
    public enum Styling: String, Sendable, Codable, CaseIterable {
        case casual
        case semiCasual = "semi-casual"
        case semiFormal = "semi-formal"
        case formal
    }

    public enum Structure: String, Sendable, Codable, CaseIterable {
        case prose
        case lists
    }

    public enum Context: String, Sendable, Codable, CaseIterable {
        case general
        case email
    }

    public var styling: Styling
    public var structure: Structure
    public var context: Context

    public init(styling: Styling, structure: Structure, context: Context) {
        self.styling = styling
        self.structure = structure
        self.context = context
    }

    /// The documented sensible default from the model card.
    public static let `default` = CleanupOptions(
        styling: .semiFormal, structure: .prose, context: .general)

    /// The control line prefixed to the user turn. Format is part of the trained
    /// input; do not reorder or reword it.
    public var controlLine: String {
        "[Styling: \(styling.rawValue)] [Structure: \(structure.rawValue)] [Context: \(context.rawValue)]"
    }
}

/// Explicit semantic transforms. Every one is grounded in the source text and
/// requires deliberate user action — none of these happen to ordinary dictation.
public enum TransformKind: String, Sendable, Codable, CaseIterable {
    case summary
    case bulletPoints
    case actionItems
    case email
    /// A conventional-style commit subject and body, from a spoken description
    /// of a change. Deliberately tightly bounded.
    case commitMessage
    /// Rewrite jargon-heavy text in plain English without dropping any fact.
    case plainEnglish

    public var displayName: String {
        switch self {
        case .summary: return "Summary"
        case .bulletPoints: return "Bullet points"
        case .actionItems: return "Action items"
        case .email: return "Email"
        case .commitMessage: return "Commit message"
        case .plainEnglish: return "Plain English"
        }
    }

    /// True when an empty result is a legitimate outcome rather than a failure.
    /// Only extraction can honestly come back empty.
    public var mayBeEmpty: Bool { self == .actionItems }
}
