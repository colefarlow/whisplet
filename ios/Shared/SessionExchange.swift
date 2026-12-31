import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum SessionPhase: String, Codable, Sendable {
    case requested, recording, processing, ready, claimed, inserted, cancelled, failed, expired
    var isTerminal: Bool { [.inserted, .cancelled, .failed, .expired].contains(self) }
}

enum SessionCommand: String, Codable, Sendable { case start, stop, cancel }

struct SessionEnvelope: Codable, Equatable, Sendable, Identifiable {
    let version: Int
    let id: UUID
    let createdAt: Date
    var expiresAt: Date
    var updatedAt: Date
    var phase: SessionPhase
    var command: SessionCommand?
    var resultText: String?
    var message: String?
    var processingSeconds: Double? = nil
    var resultWordCount: Int? = nil

    /// An unanswered Start must not turn the microphone on when Whisplet is opened much later.
    func isStaleRequest(now: Date = Date()) -> Bool { phase == .requested && now.timeIntervalSince(createdAt) >= 120 }
}

enum SessionExchangeError: LocalizedError {
    case unavailable, busy, staleSession, invalidTransition, invalidResult, invalidFile
    var errorDescription: String? {
        switch self {
        case .unavailable: "Shared storage is unavailable. Enable Full Access for Whisplet in Keyboard Settings."
        case .busy: "Finish or cancel the current session before starting another."
        case .staleSession: "This session has expired or was replaced. Start a new recording."
        case .invalidTransition: "The session changed. Review its current state before trying again."
        case .invalidResult: "No text was returned. Try recording again."
        case .invalidFile: "The shared session could not be read. Open Whisplet to recover."
        }
    }
}

/// One versioned mailbox. Every read/modify/write holds a process-shared advisory lock.
/// The app and extension must use this API rather than writing the JSON directly.
final class SessionExchangeStore: @unchecked Sendable {
    static let appGroupIdentifier = "group.org.example.whisplet.ios"
    /// The longest recording the keyboard may ask for, and how long finished words wait for Insert.
    static let sessionLifetime: TimeInterval = 10 * 60
    /// The app stops a recording at its limit. This much later, nobody did.
    static let recordingGrace: TimeInterval = 30
    private let directory: URL
    private var file: URL { directory.appendingPathComponent("session-v1.json") }
    private var availabilityFile: URL { directory.appendingPathComponent("availability.json") }
    private struct Availability: Codable { var updatedAt: Date; var active: Bool; var endRequested: Bool }

    func publishAvailability(active: Bool, now: Date = Date()) throws {
        try locked {
            let previous = (try? Data(contentsOf: availabilityFile)).flatMap { try? JSONDecoder().decode(Availability.self, from: $0) }
            let value = Availability(updatedAt: now, active: active, endRequested: active && (previous?.endRequested ?? false))
            try JSONEncoder().encode(value).write(to: availabilityFile, options: .atomic)
        }
    }
    func canStartWithoutOpening(now: Date = Date()) -> Bool {
        (try? locked {
            let value = try JSONDecoder().decode(Availability.self, from: Data(contentsOf: availabilityFile))
            return value.active && !value.endRequested && now.timeIntervalSince(value.updatedAt) >= 0 && now.timeIntervalSince(value.updatedAt) < 2
        }) ?? false
    }
    func requestEndSession() throws {
        try locked {
            let value = Availability(updatedAt: Date(), active: false, endRequested: true)
            try JSONEncoder().encode(value).write(to: availabilityFile, options: .atomic)
        }
    }
    func endSessionRequested() -> Bool {
        (try? locked { try JSONDecoder().decode(Availability.self, from: Data(contentsOf: availabilityFile)).endRequested }) ?? false
    }

    private var lockFile: URL { directory.appendingPathComponent("session-v1.lock") }

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
    }

    static func appGroup() throws -> SessionExchangeStore {
        #if os(iOS)
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw SessionExchangeError.unavailable
        }
        return try SessionExchangeStore(directory: url.appendingPathComponent("SessionExchange", isDirectory: true))
        #else
        throw SessionExchangeError.unavailable
        #endif
    }

    func snapshot(now: Date = Date()) throws -> SessionEnvelope? {
        try locked { try read(now: now) }
    }

    /// A recording started inside the app has no time limit.
    @discardableResult
    func requestStart(inApp: Bool = false, now: Date = Date()) throws -> SessionEnvelope {
        try locked {
            if let old = try read(now: now), !old.phase.isTerminal { throw SessionExchangeError.busy }
            let session = SessionEnvelope(version: 1, id: UUID(), createdAt: now,
                expiresAt: inApp ? .distantFuture : now.addingTimeInterval(Self.sessionLifetime), updatedAt: now,
                phase: .requested, command: .start)
            try write(session)
            return session
        }
    }

    func requestStop(sessionID: UUID, now: Date = Date()) throws {
        try mutate(sessionID, now: now) { session in
            guard session.phase == .recording else { throw SessionExchangeError.invalidTransition }
            session.command = .stop
        }
    }

    func cancel(sessionID: UUID, now: Date = Date()) throws {
        try mutate(sessionID, now: now) { session in
            guard !session.phase.isTerminal else { throw SessionExchangeError.invalidTransition }
            session.phase = .cancelled
            session.command = .cancel
            session.resultText = nil
            session.message = nil
        }
    }

    func transition(sessionID: UUID, to phase: SessionPhase, message: String? = nil, now: Date = Date()) throws {
        try mutate(sessionID, now: now) { session in
            let valid = (session.phase == .requested && phase == .recording)
                || (session.phase == .recording && phase == .processing)
                || ([.requested, .recording, .processing].contains(session.phase) && phase == .failed)
            guard valid else { throw SessionExchangeError.invalidTransition }
            session.phase = phase
            // The limit counts from the microphone, not from the request.
            if phase == .recording { session.expiresAt = max(session.expiresAt, now.addingTimeInterval(Self.sessionLifetime)) }
            session.command = nil
            session.message = message
            if phase == .failed { session.resultText = nil }
        }
    }

    func publishResult(sessionID: UUID, text: String, now: Date = Date()) throws {
        try mutate(sessionID, now: now) { session in
            guard session.phase == .processing else { throw SessionExchangeError.invalidTransition }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf8.count <= 256_000 else { throw SessionExchangeError.invalidResult }
            session.processingSeconds = max(0, now.timeIntervalSince(session.updatedAt))
            session.resultWordCount = text.split(whereSeparator: \.isWhitespace).count
            session.resultText = text
            session.phase = .ready
            session.command = nil
        }
    }

    /// Persist the claim BEFORE using textDocumentProxy. An interrupted insertion remains claimed;
    /// it must never be retried automatically because the host offers no delivery acknowledgement.
    func claimResult(sessionID: UUID, now: Date = Date()) throws -> String {
        var text = ""
        try mutate(sessionID, now: now) { session in
            guard session.phase == .ready, let result = session.resultText else { throw SessionExchangeError.invalidTransition }
            session.phase = .claimed
            text = result
        }
        return text
    }

    func markInserted(sessionID: UUID, now: Date = Date()) throws {
        try mutate(sessionID, now: now) { session in
            guard session.phase == .claimed else { throw SessionExchangeError.invalidTransition }
            session.phase = .inserted
            session.resultText = nil
        }
    }

    private func mutate(_ id: UUID, now: Date, body: (inout SessionEnvelope) throws -> Void) throws {
        try locked {
            guard var session = try read(now: now), session.id == id,
                  session.phase != .expired else { throw SessionExchangeError.staleSession }
            try body(&session)
            // Words already spoken wait their full time, however long the recording was.
            if [.processing, .ready, .claimed].contains(session.phase) { session.expiresAt = now.addingTimeInterval(Self.sessionLifetime) }
            session.updatedAt = now
            try write(session)
        }
    }

    private func read(now: Date) throws -> SessionEnvelope? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        guard data.count <= 300_000,
              var session = try? JSONDecoder().decode(SessionEnvelope.self, from: data),
              session.version == 1, session.expiresAt > session.createdAt,
              session.createdAt <= now.addingTimeInterval(30) else { throw SessionExchangeError.invalidFile }
        if now >= session.expiresAt.addingTimeInterval(session.phase == .recording ? Self.recordingGrace : 0), session.phase != .expired {
            session.phase = .expired
            session.command = nil
            session.resultText = nil
            session.message = nil
            session.updatedAt = now
            try write(session)
        }
        return session
    }

    private func write(_ session: SessionEnvelope) throws {
        let data = try JSONEncoder().encode(session)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        let descriptor = open(lockFile.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw SessionExchangeError.unavailable }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw SessionExchangeError.unavailable }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
