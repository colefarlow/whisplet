import Foundation
import Observation

@Observable
final class MeetingStore {
    let root: URL
    private(set) var meetings: [MeetingRecord] = []
    /// A meeting that is not saved yet. Clears when every meeting is.
    private(set) var saveProblem: String?
    /// Something that could not be opened. Saving a meeting never fixes it, so only the person clears it.
    private(set) var loadProblem: String?
    var problem: String? { saveProblem ?? loadProblem }
    /// Meetings whose latest version is not on disk yet.
    private(set) var unsaved: Set<UUID> = []
    private let discard: (URL) throws -> Void

    init(root: URL = AppPaths.root.appendingPathComponent("Meetings", isDirectory: true),
         discard: @escaping (URL) throws -> Void = MeetingStore.discard) {
        self.root = root
        self.discard = discard
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
                do {
                    var record = try JSONDecoder().decode(MeetingRecord.self, from: Data(contentsOf: folder.appendingPathComponent("meeting.json")))
                    guard record.id.uuidString == folder.lastPathComponent else { continue }
                    if [.starting, .recording, .paused, .processing].contains(record.status) {
                        record.status = .interrupted
                        record.issue = "Whisplet stopped before this meeting finished. The saved audio is available for processing."
                    }
                    meetings.append(record)
                } catch {
                    loadProblem = "A saved meeting could not be opened. Its files have been preserved."
                }
            }
            meetings.sort { $0.createdAt > $1.createdAt }
        } catch { loadProblem = "Meeting storage is unavailable: \(error.localizedDescription)" }
    }

    func directory(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func save(_ meeting: MeetingRecord) throws {
        let directory = directory(for: meeting.id)
        let index = meetings.firstIndex { $0.id == meeting.id }
        // A known meeting keeps its edit even when the write fails, so it can be retried.
        if let index { meetings[index] = meeting }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(meeting).write(to: directory.appendingPathComponent("meeting.json"), options: .atomic)
            if index == nil { meetings.insert(meeting, at: 0) }
            unsaved.remove(meeting.id)
            if unsaved.isEmpty { saveProblem = nil }
        } catch {
            unsaved.insert(meeting.id)
            saveProblem = "The meeting could not be saved: \(error.localizedDescription). Keep Whisplet open and retry."
            throw error
        }
    }
    func dismissLoadProblem() { loadProblem = nil }
    /// For a meeting that was never created, so nothing waits to be retried.
    func abandon(_ id: UUID) {
        unsaved.remove(id)
        if unsaved.isEmpty { saveProblem = nil }
    }

    /// Discards the meeting's whole folder. If that fails the meeting stays listed.
    func delete(_ id: UUID) throws {
        do { try discard(directory(for: id)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {} // A start that could not be saved has no folder.
        meetings.removeAll { $0.id == id }
        abandon(id)
    }
    /// A Mac can put it back from the Trash. An iPhone has none, so there it is gone.
    static func discard(_ folder: URL) throws {
        #if os(macOS)
        try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        #else
        try FileManager.default.removeItem(at: folder)
        #endif
    }
}
