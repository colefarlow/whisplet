import Foundation

enum MeetingMode: String, Codable, CaseIterable, Identifiable {
    case inPerson, remote, file
    var id: String { rawValue }
    var title: String {
        switch self {
        case .inPerson: "In person · microphone"
        case .remote: "Remote · microphone + system audio"
        case .file: "Imported audio file"
        }
    }
    /// The 16 kHz mono tracks in the meeting's folder that get transcribed.
    var trackFiles: [String] {
        switch self {
        case .inPerson: ["mic.caf"]
        case .remote: ["mic.caf", "system.caf"]
        case .file: ["audio.caf"]
        }
    }
}

enum MeetingStatus: String, Codable {
    case starting, recording, paused, processing, ready, interrupted, failed
}

struct MeetingPassage: Codable, Equatable, Identifiable {
    var id: Int
    var start: Double
    var end: Double
    /// Stable identity within this meeting only. Empty means uncertain.
    var speaker: String
    var text: String
}

struct MeetingClaim: Codable, Equatable, Identifiable {
    enum Section: String, Codable, CaseIterable {
        case overview, topics, decisions, actions, questions
        var title: String {
            switch self {
            case .overview: return "Overview"
            case .topics: return "Topics"
            case .decisions: return "Decisions"
            case .actions: return "Action items"
            case .questions: return "Questions discussed"
            }
        }
    }
    var section: Section
    var text: String
    var evidence: [Int]
    var quote: String
    var owner: String?
    var deadline: String?
    var id: String { section.rawValue + evidence.description + text }

    /// Structural grounding, not a guarantee of semantic entailment. The UI
    /// retains the exact quotation so the reader can check the claim.
    func isSupported(by passages: [MeetingPassage]) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !quote.isEmpty, !evidence.isEmpty, Set(evidence).count == evidence.count else { return false }
        let selected = evidence.compactMap { id in passages.first { $0.id == id } }
        guard selected.count == evidence.count,
              selected.contains(where: { $0.text.contains(quote) }) else { return false }
        for value in [owner, deadline].compactMap({ $0 }) where !value.isEmpty {
            guard quote.localizedCaseInsensitiveContains(value) else { return false }
        }
        return true
    }
}

/// What was missing on this device when a version was finished without the summary it would have had.
enum MeetingSummaryGap: String, Codable {
    case model, helper
    var notice: String {
        switch self {
        case .model: "This transcript has no summary because the summary model was not installed. Add it in Models, then choose Generate summary."
        case .helper: "This transcript has no summary because this copy of Whisplet is missing its summary helper. Install Whisplet again, then choose Generate summary."
        }
    }
}

/// Everything one run over a recording produces, replaced and restored as a whole.
struct MeetingVersion: Codable, Equatable {
    var passages: [MeetingPassage]
    var claims: [MeetingClaim] = []
    var speakerNames: [String: String] = [:]
    var modelLoadSeconds: Double?
    var processingSeconds: Double?
    /// How complete this version is, not whether work is running.
    var status: MeetingStatus
    var issue: String?
    var summaryGap: MeetingSummaryGap?
}

struct MeetingRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    var title = "Untitled meeting"
    var createdAt = Date()
    var mode: MeetingMode
    var status: MeetingStatus = .recording
    var duration: Double = 0
    var notes = ""
    var passages: [MeetingPassage] = []
    var claims: [MeetingClaim] = []
    var speakerNames: [String: String] = [:]
    /// The one folder this meeting is filed in. Nil, as in older records, means none.
    var folder: String?
    var issue: String?
    var processingSeconds: Double?
    var modelLoadSeconds: Double?
    var summaryGap: MeetingSummaryGap?
    /// The version the shown one replaced, saved in the same file so neither can be lost alone.
    var previous: MeetingVersion? = nil
    /// Every version behind `previous`, next to restore first. Nil, as in older records, means none.
    var earlier: [MeetingVersion]? = nil

    var version: MeetingVersion {
        get {
            MeetingVersion(passages: passages, claims: claims, speakerNames: speakerNames, modelLoadSeconds: modelLoadSeconds,
                           processingSeconds: processingSeconds, status: status, issue: issue, summaryGap: summaryGap)
        }
        set {
            passages = newValue.passages
            claims = newValue.claims
            speakerNames = newValue.speakerNames
            modelLoadSeconds = newValue.modelLoadSeconds
            processingSeconds = newValue.processingSeconds
            status = newValue.status
            issue = newValue.issue
            summaryGap = newValue.summaryGap
        }
    }
    /// The shown version as it is kept. A finished one drops its issue, which is only a notice about a later run.
    private var retired: MeetingVersion {
        var kept = version
        if status == .ready { kept.issue = nil }
        return kept
    }
    /// Adds a version and never drops one. Title, notes and folder belong to the meeting, so they stay.
    mutating func replaceVersion(with new: MeetingVersion) {
        if let previous { earlier = [previous] + (earlier ?? []) }
        previous = retired
        version = new
    }
    /// Shows the previous version and sends the shown one to the back, so repeating it reaches every version.
    mutating func restorePrevious() {
        guard let previous else { return }
        var waiting = (earlier ?? []) + [retired]
        version = previous
        self.previous = waiting.removeFirst()
        earlier = waiting.isEmpty ? nil : waiting
    }

    var speakers: [String] {
        var seen = Set<String>()
        return passages.map(\.speaker).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    /// Who speaks each passage, however the voices are numbered. Nil is an uncertain voice.
    var voiceOrder: [Int?] {
        let speakers = self.speakers
        return passages.map { speakers.firstIndex(of: $0.speaker) }
    }
    func speakerName(_ id: String) -> String {
        if id.isEmpty { return "Uncertain / overlapping voices" }
        if let name = speakerNames[id], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        // Stops at this voice's first passage, so naming every row of a long transcript stays quick.
        let earlier = passages[..<(passages.firstIndex { $0.speaker == id } ?? 0)]
        return "Speaker \(Set(earlier.lazy.map(\.speaker).filter { !$0.isEmpty }).count + 1)"
    }
    static func timestamp(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.isFinite ? seconds : 0))
        return String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
    /// The transcript alone, for pasting elsewhere.
    var transcriptText: String {
        let names = Dictionary(uniqueKeysWithValues: speakers.map { ($0, speakerName($0)) })
        return passages.map { "\(names[$0.speaker] ?? speakerName("")) [\(Self.timestamp($0.start))]\n\($0.text)" }.joined(separator: "\n\n")
    }
    /// The summary alone, for pasting elsewhere.
    var summaryText: String {
        MeetingClaim.Section.allCases.compactMap { section in
            let entries = claims.filter { $0.section == section }
            guard !entries.isEmpty else { return nil }
            return ([section.title] + entries.map { claim in
                "- \(claim.text)\(claim.owner.map { " · Owner: \($0)" } ?? "")\(claim.deadline.map { " · Due: \($0)" } ?? "")"
            }).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
    var markdown: String {
        var lines = ["# \(title)", "", "\(createdAt.formatted()) · \(mode.title)", "", "## Personal notes", "", notes, "", "## Summary", "", "Experimental extractive summary — selected original passages. The model can miss decisions and action items. Review the full transcript and verify categories and speaker labels."]
        for section in MeetingClaim.Section.allCases {
            lines += ["", "### \(section.title)"]
            let entries = claims.filter { $0.section == section }
            if entries.isEmpty { lines.append("No supported item extracted.") }
            for claim in entries {
                let refs = claim.evidence.map { "[\($0)](#passage-\($0))" }.joined(separator: " ")
                lines.append("- \(claim.text)\(claim.owner.map { " · Owner: \($0)" } ?? "")\(claim.deadline.map { " · Due: \($0)" } ?? "") \(refs)")
            }
        }
        lines += ["", "## Transcript"]
        for p in passages {
            lines += ["", "<a id=\"passage-\(p.id)\"></a>", "**[\(Self.timestamp(p.start))–\(Self.timestamp(p.end))] \(speakerName(p.speaker))**", "", p.text]
        }
        return lines.joined(separator: "\n")
    }
}

/// Both audio sources use the same monotonic host-clock timeline.
struct MeetingClock {
    var origin: Double
    private var pausedAt: Double?
    private var removed: Double = 0
    private var resumedAt: Double?
    mutating func pause(at time: Double) { if pausedAt == nil { pausedAt = time } }
    mutating func resume(at time: Double) {
        guard let start = pausedAt else { return }
        removed += max(0, time - start)
        pausedAt = nil
        resumedAt = time
    }
    func position(at time: Double) -> Double? {
        guard pausedAt == nil, time >= origin, time >= (resumedAt ?? origin) else { return nil }
        return max(0, time - origin - removed)
    }
}
