import Foundation
import Observation

/// Everything Whisplet keeps, as JSON files in its own Application Support
/// directory. Small enough that loading it all at launch is honest and simple;
/// if history ever outgrows that, this is the one type to change.
@MainActor
@Observable
final class Store {
    private(set) var history: [DictationRecord] = []
    private(set) var notes: [Note] = []
    private(set) var dictionary: [DictionaryEntry] = []
    private(set) var snippets: [Snippet] = []
    private(set) var styles: [StyleProfile] = StyleProfile.defaults
    var scratchpad: String = "" { didSet { schedule(.scratchpad) } }
    private var loadingScratchpad = false

    /// Storage trouble the user needs to know about. A transcript the user
    /// believes is saved must never be silently lost, so both an unreadable
    /// file at launch and a failed write surface here.
    private(set) var storageAlerts: [StorageAlert] = []

    private let root: URL
    private let defaults: UserDefaults
    private var pendingSaves: Set<File> = []
    /// Files whose existing contents could not be read. Writing to one would
    /// replace real data with an empty list, so they are frozen until the user
    /// decides what to do.
    private var writeBlocked: Set<File> = []

    enum File: String, CaseIterable {
        case history = "history.json"
        case notes = "notes.json"
        case dictionary = "dictionary.json"
        case snippets = "snippets.json"
        case styles = "styles.json"
        case scratchpad = "scratchpad.txt"
    }

    /// Where an earlier build's scratchpad lived. Read once during migration
    /// and then left alone; the value is moved, never inspected.
    static func legacyScratchpad(_ defaults: UserDefaults) -> String? {
        guard defaults.bool(forKey: "scratchpad.keepOnThisMac") else { return nil }
        let text = defaults.string(forKey: "scratchpad.text")
        return (text?.isEmpty == false) ? text : nil
    }

    init(root: URL = AppPaths.root, defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Loading and saving

    private func load() {
        history = value(decode([DictationRecord].self, .history), default: [])
        notes = value(decode([Note].self, .notes), default: [])
        dictionary = value(decode([DictionaryEntry].self, .dictionary), default: [])
        snippets = value(decode([Snippet].self, .snippets), default: [])
        if case .loaded(let saved) = decode([StyleProfile].self, .styles), !saved.isEmpty {
            // Keep any category added since the file was written.
            let known = Set(saved.map(\.category))
            styles = saved + StyleProfile.defaults.filter { !known.contains($0.category) }
        } else if case .unreadable = decode([StyleProfile].self, .styles) {
            styles = StyleProfile.defaults
        }
        loadScratchpad()
    }

    private func loadScratchpad() {
        let location = url(.scratchpad)
        guard FileManager.default.fileExists(atPath: location.path) else {
            // An earlier build kept the scratchpad in preferences behind an
            // opt-in switch. Adopt it once, so nothing the user typed is lost.
            scratchpadWithoutSaving(Self.legacyScratchpad(defaults) ?? "")
            if !scratchpad.isEmpty { write(.scratchpad) }
            return
        }
        do {
            scratchpadWithoutSaving(try String(contentsOf: location, encoding: .utf8))
        } catch {
            block(.scratchpad, error)
            scratchpadWithoutSaving("")
        }
    }

    /// Assigns without triggering the save that `didSet` would schedule.
    private func scratchpadWithoutSaving(_ text: String) {
        loadingScratchpad = true
        scratchpad = text
        loadingScratchpad = false
    }

    private func value<T>(_ result: LoadResult<T>, default fallback: T) -> T {
        if case .loaded(let loaded) = result { return loaded }
        return fallback
    }

    enum LoadResult<T> {
        case missing
        case loaded(T)
        case unreadable
    }

    /// Freezes a file and tells the user, rather than letting the next write
    /// replace whatever is really in there.
    private func block(_ file: File, _ error: Error) {
        writeBlocked.insert(file)
        let alert = StorageAlert(
            file: file,
            kind: .unreadable,
            detail: error.localizedDescription,
            path: url(file).path
        )
        if !storageAlerts.contains(where: { $0.file == file && $0.kind == .unreadable }) {
            storageAlerts.append(alert)
        }
        NSLog("Whisplet: \(file.rawValue) is unreadable and is now write-protected: \(error.localizedDescription)")
    }

    private func url(_ file: File) -> URL { root.appendingPathComponent(file.rawValue) }

    /// A file that is simply absent is a first launch. A file that exists but
    /// cannot be read is different in kind: the user has real data in there, so
    /// nothing is written over it and the problem is shown.
    private func decode<T: Decodable>(_ type: T.Type, _ file: File) -> LoadResult<T> {
        let location = url(file)
        guard FileManager.default.fileExists(atPath: location.path) else { return .missing }
        do {
            let data = try Data(contentsOf: location)
            return .loaded(try JSONDecoder.whisplet.decode(type, from: data))
        } catch {
            block(file, error)
            return .unreadable
        }
    }

    /// Coalesces rapid edits — typing in the scratchpad should not write on
    /// every keystroke.
    private func schedule(_ file: File) {
        guard !loadingScratchpad else { return }
        guard pendingSaves.insert(file).inserted else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard pendingSaves.remove(file) != nil else { return }
            write(file)
        }
    }

    /// Writes immediately. Used on quit and by tests.
    func flush() {
        let pending = pendingSaves
        pendingSaves.removeAll()
        pending.forEach(write)
    }

    private func write(_ file: File) {
        // Never replace a file whose real contents we could not read.
        guard !writeBlocked.contains(file) else { return }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            switch file {
            case .history: try encode(history, to: file)
            case .notes: try encode(notes, to: file)
            case .dictionary: try encode(dictionary, to: file)
            case .snippets: try encode(snippets, to: file)
            case .styles: try encode(styles, to: file)
            case .scratchpad: try scratchpad.write(to: url(file), atomically: true, encoding: .utf8)
            }
            storageAlerts.removeAll { $0.file == file && $0.kind == .writeFailed }
        } catch {
            let alert = StorageAlert(file: file, kind: .writeFailed,
                                     detail: error.localizedDescription, path: url(file).path)
            storageAlerts.removeAll { $0.file == file && $0.kind == .writeFailed }
            storageAlerts.append(alert)
            NSLog("Whisplet: could not save \(file.rawValue): \(error.localizedDescription)")
        }
    }

    /// The user wants Whisplet to try again. After a failed save, memory is the
    /// newest copy and is simply written. A file that could not be read is read
    /// once more, and whatever was made meanwhile is added to it.
    func retryStorage(for file: File) {
        if writeBlocked.remove(file) != nil {
            storageAlerts.removeAll { $0.file == file && $0.kind == .unreadable }
            switch file {
            case .history: history = adding(history, to: file)
            case .notes: notes = adding(notes, to: file)
            case .dictionary: dictionary = adding(dictionary, to: file)
            case .snippets: snippets = adding(snippets, to: file)
            case .styles:
                // Only a style the user changed outranks the one in the file.
                let merged = adding(styles.filter { !StyleProfile.defaults.contains($0) }, to: file)
                styles = StyleProfile.defaults.map { style in merged.first { $0.id == style.id } ?? style }
            case .scratchpad:
                let typed = scratchpad
                loadScratchpad()
                if !typed.isEmpty {
                    scratchpadWithoutSaving(scratchpad.isEmpty ? typed : typed + "\n\n" + scratchpad)
                }
            }
        }
        // Does nothing if the file is still unreadable.
        write(file)
    }

    private func adding<T: Codable & Identifiable>(_ mine: [T], to file: File) -> [T] {
        let ids = Set(mine.map(\.id))
        return mine + value(decode([T].self, file), default: []).filter { !ids.contains($0.id) }
    }

    /// True when this file is frozen because its contents could not be read.
    func isWriteBlocked(_ file: File) -> Bool { writeBlocked.contains(file) }

    private func encode<T: Encodable>(_ value: T, to file: File) throws {
        let data = try JSONEncoder.whisplet.encode(value)
        try data.write(to: url(file), options: .atomic)
    }

    // MARK: - History

    func add(_ record: DictationRecord) {
        history.insert(record, at: 0)
        schedule(.history)
    }

    /// Launch only, before anything can record. A recording no entry points at,
    /// after a crash or from an older build, gets an entry that can transcribe
    /// it, or is removed when the user keeps no audio.
    func recoverRecordings(in directory: URL = AppPaths.audio, retention: AudioRetention, now: Date = Date()) {
        // Without a readable history every recording would look abandoned.
        guard !isWriteBlocked(.history) else { return }
        let known = Set(history.compactMap(\.audioFile))
        for recording in AudioLibrary.recordings(in: directory) where !known.contains(recording.name) {
            if retention == .none {
                // Another copy of Whisplet could still be using a fresh one.
                guard now.timeIntervalSince(recording.changed) > 600 else { continue }
                _ = AudioLibrary.delete(fileNamed: recording.name, in: directory)
                continue
            }
            // Nothing readable means nothing to transcribe. Left where it is.
            guard let seconds = AudioLibrary.duration(ofFileNamed: recording.name, in: directory) else { continue }
            let record = DictationRecord(
                startedAt: recording.created, duration: seconds, rawText: "", models: ModelsUsed(),
                timings: StageTimings(), outcome: .failed, audioFile: recording.name,
                reviewWarnings: ["Whisplet closed before this was transcribed. Choose Retry transcript to get the words."],
                recoveredAt: now)
            history.insert(record, at: history.firstIndex { $0.startedAt < record.startedAt } ?? history.endIndex)
            schedule(.history)
        }
    }

    func update(_ record: DictationRecord) {
        guard let index = history.firstIndex(where: { $0.id == record.id }) else { return }
        history[index] = record
        schedule(.history)
    }

    /// Deletes the transcript and, with it, any audio it owned. This is the
    /// only path that removes text, and it is always user-initiated.
    func deleteRecord(_ id: UUID) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        let record = history.remove(at: index)
        if let file = record.audioFile {
            _ = AudioLibrary.delete(fileNamed: file)
        }
        schedule(.history)
    }

    /// Applies a completed retention sweep. Only records whose audio is really
    /// gone lose their pointer; a recoverable failure keeps it so the next
    /// sweep retries. No transcript is affected either way.
    func applyRetention(_ outcome: RetentionSweeper.Outcome) {
        let clear = Set(outcome.clearedAudio + outcome.invalidReferences)
        guard !clear.isEmpty || !outcome.problems.isEmpty else { return }
        for index in history.indices where clear.contains(history[index].id) {
            history[index].audioFile = nil
        }
        if !clear.isEmpty { schedule(.history) }
        for problem in outcome.problems {
            let alert = StorageAlert(file: .history, kind: .retention, detail: problem, path: AppPaths.audio.path)
            if !storageAlerts.contains(where: { $0.detail == problem }) { storageAlerts.append(alert) }
        }
    }

    func dismissAlert(_ id: UUID) {
        storageAlerts.removeAll { $0.id == id }
    }

    func recordsToday(now: Date = Date(), calendar: Calendar = .current) -> [DictationRecord] {
        history.filter { calendar.isDate($0.startedAt, inSameDayAs: now) }
    }

    // MARK: - Notes

    @discardableResult
    func addNote(_ note: Note) -> Note {
        notes.insert(note, at: 0)
        schedule(.notes)
        return note
    }

    /// Saves an edited note, adding it if it was still a draft. A note with
    /// nothing in it is dropped rather than left cluttering the list.
    func updateNote(_ note: Note) {
        let isEmpty = note.title.trimmed.isEmpty && note.body.trimmed.isEmpty
        guard let index = notes.firstIndex(where: { $0.id == note.id }) else {
            guard !isEmpty else { return }
            var fresh = note
            fresh.updatedAt = Date()
            addNote(fresh)
            return
        }
        guard !isEmpty else {
            notes.remove(at: index)
            schedule(.notes)
            return
        }
        var updated = note
        updated.updatedAt = Date()
        notes[index] = updated
        schedule(.notes)
    }

    func deleteNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
        schedule(.notes)
    }

    // MARK: - Dictionary

    func addDictionaryEntry(term: String, soundsLike: String, usesAudio: Bool = false) {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = soundsLike.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !heard.isEmpty else { return }
        dictionary.insert(DictionaryEntry(term: term, soundsLike: heard, usesAudio: usesAudio), at: 0)
        schedule(.dictionary)
    }

    func saveDictionaryEntry(_ entry: DictionaryEntry) {
        guard !entry.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !entry.soundsLike.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if dictionary.contains(where: { $0.id == entry.id }) { updateDictionaryEntry(entry) }
        else { dictionary.insert(entry, at: 0); schedule(.dictionary) }
    }

    func updateDictionaryEntry(_ entry: DictionaryEntry) {
        guard let index = dictionary.firstIndex(where: { $0.id == entry.id }) else { return }
        dictionary[index] = entry
        schedule(.dictionary)
    }

    func deleteDictionaryEntry(_ id: UUID) {
        dictionary.removeAll { $0.id == id }
        schedule(.dictionary)
    }

    func recordDictionaryHits(_ counts: [UUID: Int]) {
        guard !counts.isEmpty else { return }
        for (id, count) in counts {
            guard let index = dictionary.firstIndex(where: { $0.id == id }) else { continue }
            dictionary[index].hits += count
        }
        schedule(.dictionary)
    }

    // MARK: - Snippets

    /// Both halves must have real content. A blank body would otherwise turn
    /// the trigger into a delete: `TextPostProcessor` would replace the spoken
    /// phrase with nothing.
    @discardableResult
    func addSnippet(trigger: String, body: String) -> Bool {
        let trigger = trigger.trimmed
        let body = body.trimmed
        guard !trigger.isEmpty, !body.isEmpty else { return false }
        snippets.insert(Snippet(trigger: trigger, body: body), at: 0)
        schedule(.snippets)
        return true
    }

    /// Saves an edited snippet. A snippet edited down to a blank body is
    /// removed rather than kept as a delete rule.
    @discardableResult
    func updateSnippet(_ snippet: Snippet) -> Bool {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else {
            return addSnippet(trigger: snippet.trigger, body: snippet.body)
        }
        guard !snippet.trigger.trimmed.isEmpty, !snippet.body.trimmed.isEmpty else {
            snippets.remove(at: index)
            schedule(.snippets)
            return false
        }
        var cleaned = snippet
        cleaned.trigger = snippet.trigger.trimmed
        cleaned.body = snippet.body.trimmed
        snippets[index] = cleaned
        schedule(.snippets)
        return true
    }

    func deleteSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        schedule(.snippets)
    }

    func recordSnippetUses(_ counts: [UUID: Int]) {
        guard !counts.isEmpty else { return }
        for (id, count) in counts {
            guard let index = snippets.firstIndex(where: { $0.id == id }) else { continue }
            snippets[index].uses += count
        }
        schedule(.snippets)
    }

    // MARK: - Styles

    func style(for category: StyleProfile.Category) -> StyleProfile {
        styles.first { $0.category == category } ?? StyleProfile(category: category, controls: StyleControls())
    }

    func updateStyle(_ profile: StyleProfile) {
        if let index = styles.firstIndex(where: { $0.category == profile.category }) {
            styles[index] = profile
        } else {
            styles.append(profile)
        }
        schedule(.styles)
    }
}

/// Something went wrong with storage that the user must be told about.
struct StorageAlert: Identifiable, Equatable {
    enum Kind: Equatable { case unreadable, writeFailed, retention }

    var id: UUID = UUID()
    var file: Store.File
    var kind: Kind
    var detail: String
    var path: String

    var title: String {
        switch kind {
        case .unreadable: return "Whisplet could not read your saved \(file.humanName)"
        case .writeFailed: return "Whisplet could not save your \(file.humanName)"
        case .retention: return "Expired audio could not be removed"
        }
    }

    var advice: String {
        switch kind {
        case .unreadable:
            return "The existing file has been left exactly as it is and nothing new will be written over it. Move it somewhere safe, then choose Try again."
        case .writeFailed:
            return "Recent changes are still in memory but are not on disk. Check free space and permissions, then choose Try again."
        case .retention:
            return "Whisplet kept the reference so it can try again later. Your transcript is unaffected."
        }
    }
}

extension Store.File {
    var humanName: String {
        switch self {
        case .history: return "dictation history"
        case .notes: return "notes"
        case .dictionary: return "dictionary"
        case .snippets: return "snippets"
        case .styles: return "style settings"
        case .scratchpad: return "scratchpad"
        }
    }
}

extension JSONEncoder {
    static var whisplet: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var whisplet: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
