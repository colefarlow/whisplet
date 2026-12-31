import Foundation

/// What has to finish before Whisplet may exit.
///
/// Closing the main window is not quitting: the menu bar item, the dictation
/// shortcut, the runtime and the retention sweep all keep running. Only a real
/// termination runs this, and it is bounded so a wedged child process cannot
/// leave the app hanging in the Dock forever.
@MainActor
struct ShutdownSequence {
    /// Flush anything unsaved. Synchronous and quick.
    var flush: () -> Void
    /// Stop owned child processes. May take a moment; must not take forever.
    var stopRuntime: () async -> Void
    /// How long to wait for `stopRuntime` before giving up and exiting anyway.
    var limit: Duration = .seconds(3)
    /// Injectable so tests do not really sleep.
    var timeout: (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    enum Result: Equatable {
        case finished
        /// The runtime did not stop in time. Exiting anyway is the right call:
        /// the user's data was flushed first, and the next launch reclaims any
        /// child process that is still recorded.
        case timedOut
    }

    func run() async -> Result {
        // Data first, so a slow runtime can never cost the user their text.
        flush()

        // Not a task group: a group waits for every child before it returns, so
        // work that ignores cancellation would hold the quit past the limit.
        return await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Result, Never>? = continuation
            func finish(_ result: Result) {
                waiting?.resume(returning: result)
                waiting = nil
            }
            Task { await stopRuntime(); finish(.finished) }
            Task { await timeout(limit); finish(.timedOut) }
        }
    }
}
