import Foundation
import Observation

@Observable
final class MeetingStore {
    let root: URL
    private(set) var meetings: [MeetingRecord] = []
    private(set) var problem: String?
    /// Meetings whose latest version is not on disk yet.
    private(set) var unsaved: Set<UUID> = []

    init(root: URL = AppPaths.root.appendingPathComponent("Meetings", isDirectory: true)) {
        self.root = root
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
                    problem = "A saved meeting could not be opened. Its files have been preserved."
                }
            }
            meetings.sort { $0.createdAt > $1.createdAt }
        } catch { problem = "Meeting storage is unavailable: \(error.localizedDescription)" }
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
            if unsaved.isEmpty { problem = nil }
        } catch {
            unsaved.insert(meeting.id)
            problem = "The meeting could not be saved: \(error.localizedDescription). Keep Whisplet open and retry."
            throw error
        }
    }
    /// For a meeting that was never created, so nothing waits to be retried.
    func abandon(_ id: UUID) { unsaved.remove(id) }
}
