import Foundation

/// Transient result feedback, independent of the saved in-app recovery.
/// Hover pauses dismissal; leaving starts the countdown afresh.
@MainActor
final class HUDDismissal {
    private let sleep: (Duration) async throws -> Void
    private var task: Task<Void, Never>?
    private var revision = 0
    private var isResult = false
    private var delay = Duration.seconds(3)
    private var isHovered = false
    private var dismiss: (() -> Void)?

    init(sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    @discardableResult
    func update(for phase: SessionPhase, dismiss: @escaping () -> Void) -> Task<Void, Never>? {
        cancelPending()
        self.dismiss = dismiss
        switch phase {
        case .delivered, .needsAttention: isResult = true
        case .idle, .listening, .transcribing, .cleaning: isResult = false
        }
        // Text that was not pasted comes with a reason, which takes longer to read.
        if case .needsAttention(let recovery) = phase, recovery.isTranscriptionReady {
            delay = .seconds(5)
        } else {
            delay = .seconds(3)
        }
        return schedule()
    }

    @discardableResult
    func setHovered(_ hovered: Bool) -> Task<Void, Never>? {
        guard isHovered != hovered else { return task }
        isHovered = hovered
        cancelPending()
        return schedule()
    }

    func cancel() {
        cancelPending()
        isResult = false
        isHovered = false
        dismiss = nil
    }

    private func cancelPending() {
        revision += 1
        task?.cancel()
        task = nil
    }

    private func schedule() -> Task<Void, Never>? {
        guard isResult, !isHovered, let dismiss else { return nil }
        let mine = revision
        let sleep = self.sleep
        let delay = self.delay
        let pending = Task { @MainActor [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled, let self, self.revision == mine else { return }
            self.isResult = false
            self.dismiss = nil
            self.task = nil
            dismiss()
        }
        task = pending
        return pending
    }
}
