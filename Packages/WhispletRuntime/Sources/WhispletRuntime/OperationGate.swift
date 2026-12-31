import Foundation

/// A FIFO admission gate for runtime operations.
///
/// This is the mechanism that actually serializes work. An `actor` protects
/// state between suspensions but does not make a multi-step operation atomic, so
/// without this two dictations overlapping in time would load the speech model
/// twice and share one `AsrManager`.
///
/// `cancel()` and `status()` deliberately stay outside the gate so the app can
/// always interrupt and always paint UI, even while a cold load is running.
actor OperationGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            // Hand the gate straight to the next waiter in arrival order, so a
            // steady stream of requests cannot starve one that has been waiting.
            waiters.removeFirst().resume()
        }
    }

    /// Test hook: whether anything currently holds the gate.
    var held: Bool { isBusy }
}
