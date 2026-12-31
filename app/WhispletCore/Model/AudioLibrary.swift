import Foundation

/// Owns the audio directory. Every entry point takes a *file name*, never a
/// path, and refuses anything that could resolve outside the directory it was
/// handed — including the case where that directory is itself a symlink.
enum AudioLibrary {
    /// A name is acceptable only if it is a single path component with no
    /// separators and no relative parts. `..`, `a/b` and absolute paths are all
    /// rejected before they reach the file system.
    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 255 else { return false }
        guard !name.hasPrefix(".") else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        guard name != ".", name != ".." else { return false }
        return (name as NSString).pathComponents.count == 1
    }

    static func url(forFileNamed name: String, in directory: URL = AppPaths.audio) -> URL? {
        guard isSafeFileName(name) else { return nil }
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    static func newFileName(for id: UUID) -> String { "\(id.uuidString).caf" }

    /// The audio directory must be a real directory, not a link to one. A
    /// symlinked Audio folder is the one case where every file name inside it
    /// looks legitimate while actually living somewhere else entirely, so it is
    /// refused outright rather than resolved and compared.
    ///
    /// `attributesOfItem` deliberately does not follow links: a symlink reports
    /// `.typeSymbolicLink` here and fails the check.
    static func isSafeDirectory(_ directory: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeDirectory
    }

    /// True only for a regular file sitting directly inside a directory that is
    /// itself safe. The parent is compared *lexically*, never through
    /// `resolvingSymlinksInPath`, because resolving both sides is exactly what
    /// lets a symlinked parent compare equal to itself.
    static func isOwnedRegularFile(_ url: URL, in directory: URL) -> Bool {
        guard isSafeDirectory(directory) else { return false }
        let lexicalParent = url.deletingLastPathComponent().standardizedFileURL.path
        guard lexicalParent == directory.standardizedFileURL.path else { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeRegular
    }

    enum DeleteOutcome: Equatable {
        /// The file is gone. Either we removed it, or it was already missing.
        case removed
        case alreadyMissing
        /// The reference itself can never be used. Nothing was deleted.
        case unsafeReference
        /// Recoverable: permissions, a busy volume, a read-only disk. The
        /// caller must keep its pointer so the next sweep can try again.
        case failed(String)
    }

    /// Deletes one owned recording. Never touches a transcript.
    static func delete(fileNamed name: String, in directory: URL = AppPaths.audio) -> DeleteOutcome {
        guard let target = url(forFileNamed: name, in: directory), isSafeDirectory(directory) else {
            return .unsafeReference
        }
        guard FileManager.default.fileExists(atPath: target.path) else { return .alreadyMissing }
        guard isOwnedRegularFile(target, in: directory) else { return .unsafeReference }
        do {
            try FileManager.default.removeItem(at: target)
            return .removed
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func fileSize(ofFileNamed name: String, in directory: URL = AppPaths.audio) -> Int64? {
        guard let target = url(forFileNamed: name, in: directory),
              isOwnedRegularFile(target, in: directory),
              let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        else { return nil }
        return attributes[.size] as? Int64
    }

    /// Safe to hand to an audio player. Same rules as deletion.
    static func playableURL(forFileNamed name: String, in directory: URL = AppPaths.audio) -> URL? {
        guard let target = url(forFileNamed: name, in: directory),
              isOwnedRegularFile(target, in: directory)
        else { return nil }
        return target
    }
}

/// Removes expired recordings. It only ever considers audio a history record
/// still points at, and it never deletes a transcript.
struct RetentionSweeper {
    var directory: URL = AppPaths.audio

    struct Outcome: Equatable {
        /// Audio is genuinely gone; the record's `audioFile` can be cleared.
        var clearedAudio: [UUID] = []
        var deletedFiles: [String] = []
        /// The reference was unusable. Nothing was deleted; the pointer is
        /// cleared because retrying it can never help.
        var invalidReferences: [UUID] = []
        /// Deletion failed for a recoverable reason. The pointer is KEPT so the
        /// next sweep tries again instead of stranding the file forever.
        var retryLater: [UUID] = []
        var problems: [String] = []
    }

    /// `now` and `directory` are injectable so the boundaries can be tested
    /// without waiting a week.
    func sweep(records: [DictationRecord], retention: AudioRetention, now: Date = Date()) -> Outcome {
        var outcome = Outcome()
        guard let maximumAge = retention.maximumAge else { return outcome }

        for record in records {
            guard let name = record.audioFile else { continue }
            // Age is measured from when the recording was made.
            guard now.timeIntervalSince(record.startedAt) >= maximumAge else { continue }

            switch AudioLibrary.delete(fileNamed: name, in: directory) {
            case .removed:
                outcome.clearedAudio.append(record.id)
                outcome.deletedFiles.append(name)
            case .alreadyMissing:
                // Nothing to delete and nothing to retry.
                outcome.clearedAudio.append(record.id)
            case .unsafeReference:
                outcome.invalidReferences.append(record.id)
                outcome.problems.append("Refused to act on an unsafe audio reference (\(name)).")
            case .failed(let reason):
                outcome.retryLater.append(record.id)
                outcome.problems.append("Could not delete expired audio (\(name)): \(reason)")
            }
        }
        return outcome
    }
}
