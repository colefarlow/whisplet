import Foundation

// The persisted shapes. Everything Whisplet keeps is plain Codable JSON in the
// app's own Application Support directory, so it can be inspected and deleted
// by hand.

/// One finished dictation. Text is kept until the user deletes it. Audio is
/// separate and expires on its own schedule; `audioFile` going nil never
/// removes anything here.
struct DictationRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var startedAt: Date
    /// Length of the recording itself, in seconds.
    var duration: TimeInterval
    /// Straight from the recogniser, before any cleanup. Kept so a bad cleanup
    /// is always recoverable.
    var rawText: String
    /// After cleanup. Nil when cleanup did not run or failed.
    var cleanedText: String?
    /// What was actually inserted, if anything was.
    var insertedText: String?
    var targetApp: TargetApp?
    var models: ModelsUsed
    var timings: StageTimings
    var outcome: Outcome
    /// File name only, never a path. Resolved inside `AppPaths.audio`.
    var audioFile: String?
    /// Which dictionary entries and snippets fired on this dictation. Recorded
    /// so the counts on those screens come from real use.
    var dictionaryHitsApplied: [UUID: Int] = [:]
    var snippetUsesApplied: [UUID: Int] = [:]
    var reviewWarnings: [String]?
    var recoveredPassages: [RecoveredPassage]?
    /// When Whisplet found this recording without an entry. Its audio is kept
    /// for the full retention period from here, not from when it was made.
    var recoveredAt: Date?

    /// `pastePosted` is deliberately not called "inserted": Whisplet posted a
    /// paste to a revalidated target, which is not the same as proof the text
    /// landed. Nothing in the UI claims more than this.
    enum Outcome: String, Codable {
        case pastePosted, copiedByUser, heldForRecovery, cancelled, failed

        var title: String {
            switch self {
            case .pastePosted: return "Sent"
            case .copiedByUser: return "Copied"
            case .heldForRecovery: return "Kept here"
            case .cancelled: return "Cancelled"
            case .failed: return "Failed"
            }
        }

        /// Earlier builds wrote `pasteDelivered`. Decode it rather than failing
        /// the whole history file over a renamed case.
        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            switch raw {
            case "pasteDelivered": self = .pastePosted
            default:
                guard let value = Outcome(rawValue: raw) else { self = .heldForRecovery; return }
                self = value
            }
        }
    }

    /// The text the user would want: cleaned if we have it, raw otherwise.
    var bestText: String { cleanedText ?? rawText }

    var wordCount: Int {
        bestText.split { $0 == " " || $0.isNewline }.count
    }
}

struct TargetApp: Codable, Equatable {
    var bundleIdentifier: String
    var name: String
}

/// Which models produced this record. Empty strings are never written; a stage
/// that did not run is absent.
struct ModelsUsed: Codable, Equatable {
    var recogniser: String?
    var cleanup: String?
}

/// Measured, not estimated. A stage that did not run stays nil.
struct StageTimings: Codable, Equatable {
    /// The recogniser's own work, model loading excluded.
    var transcribeSeconds: Double?
    var cleanupSeconds: Double?
    /// Time spent loading models for this dictation. Nil when everything was
    /// already warm. Reported separately so a cold start is never disguised.
    var modelLoadSeconds: Double?
    var wasWarm: Bool?
    /// Wall time from the user finishing speaking to the text being posted or
    /// handed back for recovery, taken from a monotonic clock. This is what the
    /// dictation actually felt like, so it includes model loading, queueing and
    /// the paste-consumption wait — not just the sum of the inference stages.
    var endToEndSeconds: Double?

    /// Kept for history written by earlier builds, which stored only the sum of
    /// the inference stages under this name.
    var totalSeconds: Double?

    /// What the UI shows. The real end-to-end figure when there is one.
    var reportedSeconds: Double? { endToEndSeconds ?? totalSeconds }
}

struct Note: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var title: String = ""
    var body: String = ""
    /// Set when the body came from summarising something, so the original is
    /// still reachable.
    var sourceRecordID: UUID?
    var sourceText: String?
}

struct DictionaryEntry: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var addedAt: Date = Date()
    /// What the user wants written.
    var term: String
    /// What the recogniser tends to produce instead. Matched whole-word,
    /// case-insensitively, during post-processing.
    var soundsLike: String
    var hits: Int = 0
    /// Missing in older files: preserves the explicitly configured replacement.
    var usesAudio: Bool?
    var examples: [PronunciationExample]?
    var enabled: Bool?
    var isAcoustic: Bool { usesAudio == true }
    var isEnabled: Bool { enabled != false }
    var positiveExamples: [[[Float]]] { (examples ?? []).filter { !$0.isContrast }.map(\.frames) }
    var contrastExamples: [[[Float]]] { (examples ?? []).filter(\.isContrast).map(\.frames) }
    var canDistinguish: Bool {
        PronunciationFingerprint.canDistinguish(positives: positiveExamples, negatives: contrastExamples)
    }
}

struct PronunciationExample: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var isContrast: Bool
    var frames: [[Float]]
}

struct Snippet: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    /// Matched as a whole phrase, never inside a longer word.
    var trigger: String
    var body: String
    var uses: Int = 0
}

/// Cleanup settings per app category. These map onto the cleanup model's
/// control axes rather than being free-text instructions.
struct StyleProfile: Codable, Identifiable, Equatable {
    var id: String { category.rawValue }
    var category: Category
    var controls: StyleControls

    enum Category: String, Codable, CaseIterable {
        case messaging, email, code, everythingElse

        var title: String {
            switch self {
            case .messaging: return "Messages"
            case .email: return "Email"
            case .code: return "Code"
            case .everythingElse: return "Everything else"
            }
        }
    }

    static let defaults: [StyleProfile] = Category.allCases.map { category in
        switch category {
        case .messaging: return StyleProfile(category: category, controls: .init(capitalisation: .sentence, punctuation: .light))
        case .email: return StyleProfile(category: category, controls: .init(capitalisation: .sentence, punctuation: .full))
        case .code: return StyleProfile(category: category, controls: .init(capitalisation: .asSpoken, punctuation: .none))
        case .everythingElse: return StyleProfile(category: category, controls: .init(capitalisation: .sentence, punctuation: .full))
        }
    }
}

/// The axes the cleanup model is actually controlled by. There are only two,
/// and they are the two the runtime's `CleanupOptions` can express. Filler
/// removal and explicit spoken corrections are handled by the constrained
/// cleanup policy; ambiguous wording is preserved.
struct StyleControls: Codable, Equatable, Hashable {
    var capitalisation: Capitalisation = .sentence
    var punctuation: Punctuation = .full

    enum Capitalisation: String, Codable, CaseIterable {
        case sentence, lower, asSpoken
        var title: String {
            switch self {
            case .sentence: return "Sentence case"
            case .lower: return "All lower case"
            case .asSpoken: return "Leave as spoken"
            }
        }
    }

    enum Punctuation: String, Codable, CaseIterable {
        case full, light, none
        var title: String {
            switch self {
            case .full: return "Full punctuation"
            case .light: return "Light punctuation"
            case .none: return "No punctuation"
            }
        }
    }
}

/// Separate suggestions from bounded audio retries; never silently stitched
/// into the original transcript or automatically inserted.
struct RecoveredPassage: Codable, Equatable {
    var text: String
    var start: Double
    var end: Double
}
