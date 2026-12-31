import Darwin
import Foundation

/// A bounded, thread-safe tail of a child process's output.
///
/// Bounded two ways on purpose: retained lines are capped, and so is the
/// in-progress line, because a server that emits a megabyte with no newline
/// would otherwise grow this buffer without limit. Only the server's own
/// diagnostics land here — prompts, transcripts and generated text are never
/// written to it, and nothing here is ever written to disk.
final class LogTail: @unchecked Sendable {
    private let lineLimit: Int
    private let partialLimit: Int
    private var lines: [String] = []
    private var partial = ""
    private let lock = NSLock()

    init(lineLimit: Int = 200, partialLimit: Int = 4096) {
        self.lineLimit = lineLimit
        self.partialLimit = partialLimit
    }

    func append(_ chunk: String) {
        lock.lock()
        defer { lock.unlock() }
        partial += chunk
        while let newline = partial.firstIndex(of: "\n") {
            lines.append(String(partial[partial.startIndex..<newline]))
            partial = String(partial[partial.index(after: newline)...])
            if lines.count > lineLimit { lines.removeFirst(lines.count - lineLimit) }
        }
        // Newline-free flood: keep only the most recent characters.
        if partial.count > partialLimit {
            partial = String(partial.suffix(partialLimit))
        }
    }

    func snapshot(_ count: Int = 15) -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.suffix(count).joined(separator: "\n")
    }
}

/// Read-only inspection of who is listening on a loopback port.
///
/// This exists so the runtime never talks to a listener it does not own. It
/// reads PIDs and nothing else: `lsof -t` prints bare process IDs, so no command
/// line, argument or environment of any process is ever captured. Nothing here
/// signals, modifies or inspects the contents of a foreign process.
enum PortOwnership {
    /// PIDs listening on 127.0.0.1:`port`. Empty when nothing is bound yet.
    static func listenerPIDs(port: Int) -> [pid_t] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-t", "-i", "@127.0.0.1:\(port)", "-sTCP:LISTEN", "-P", "-n"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice

        do { try task.run() } catch { return [] }
        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        task.waitUntilExit()

        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: { $0.isNewline })
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// True when `pid` is `owner` or was forked by it. One level is enough:
    /// llama-server does not daemonize, so the listener is the child itself or
    /// a worker it spawned directly.
    static func isOwned(_ pid: pid_t, by owner: pid_t) -> Bool {
        if pid == owner { return true }
        return parentPID(of: pid) == owner
    }

    /// Parent PID only. Read-only, and again no command line is read.
    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
        guard result == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}

/// One llama.cpp server this runtime started and owns.
///
/// Ownership is the whole point of this type. It only ever handles a `Process`
/// it launched itself, so there is no code path that can signal a process
/// belonging to anything else — including separately installed services. It
/// also refuses to hand out a usable endpoint until it has confirmed that the
/// process listening on the port is that same child.
actor LlamaServer {
    let role: TextModelRole
    /// The port the child was told to bind. Set before the child is confirmed,
    /// so it is not safe to send anything to.
    private(set) var port: Int?
    /// The port on which this runtime's own child has been confirmed to be
    /// listening and healthy. Only this is safe to send user text to.
    private(set) var verifiedPort: Int?
    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private let logTail = LogTail()
    /// Startup cost, recorded here and handed out by `takeLoadCost()` once.
    private var pendingLoadMs: Double?
    /// The start currently in flight. A second caller awaits this rather than
    /// spawning a rival child and orphaning the first. `Task` is a value type, so
    /// it is paired with a token to tell one start apart from the next.
    private var startInFlight: (token: UInt64, task: Task<Void, Error>)?
    private var nextStartToken: UInt64 = 0
    /// One session for this server's lifetime, invalidated in `stop()`. Building
    /// one per request leaks a delegate queue and thread on every dictation.
    private var client: LlamaClient?
    /// Durable record of the child, so a later launch can clean up after a crash.
    private var registry: OwnedChildRegistry?

    init(role: TextModelRole) { self.role = role }

    /// The client for the verified endpoint, or nil until one exists.
    func verifiedClient() -> LlamaClient? { verifiedPort == nil ? nil : client }

    var isRunning: Bool {
        guard let process else { return false }
        return process.isRunning
    }

    /// Start the server if it is not already up.
    ///
    /// `isCancelled` is polled throughout startup so a cancelled or superseded
    /// request stops waiting immediately instead of spinning until the timeout.
    func start(
        executable: URL,
        modelFile: URL,
        contextSize: Int,
        maxOutputTokens: Int,
        portRange: ClosedRange<Int>,
        startupTimeout: Duration,
        registry: OwnedChildRegistry?,
        requestTimeout: Duration,
        isCancelled: @escaping @Sendable () async -> Bool = { false }
    ) async throws {
        if isRunning, verifiedPort != nil { return }

        // Single-flight. `verifiedPort` stays nil for the whole startup wait, so
        // without this a second caller arriving in that window would spawn a
        // rival child, overwrite `process`, and leave the first one running with
        // nothing tracking it.
        if let existing = startInFlight {
            try? await existing.task.value
            if isRunning, verifiedPort != nil { return }
        }

        let task = Task<Void, Error> {
            try await self.performStart(
                executable: executable, modelFile: modelFile, contextSize: contextSize,
                maxOutputTokens: maxOutputTokens, portRange: portRange,
                startupTimeout: startupTimeout, registry: registry,
                requestTimeout: requestTimeout, isCancelled: isCancelled)
        }
        nextStartToken &+= 1
        let startToken = nextStartToken
        startInFlight = (startToken, task)
        defer { if startInFlight?.token == startToken { startInFlight = nil } }
        try await task.value
    }

    private func performStart(
        executable: URL,
        modelFile: URL,
        contextSize: Int,
        maxOutputTokens: Int,
        portRange: ClosedRange<Int>,
        startupTimeout: Duration,
        registry: OwnedChildRegistry?,
        requestTimeout: Duration,
        isCancelled: @Sendable () async -> Bool
    ) async throws {
        self.registry = registry

        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw RuntimeError.serverExecutableMissing(executable)
        }
        guard FileManager.default.fileExists(atPath: modelFile.path) else {
            throw RuntimeError.modelMissing(
                role: role.rawValue, expected: modelFile.lastPathComponent,
                searched: modelFile.deletingLastPathComponent())
        }
        if await isCancelled() { throw RuntimeError.cancelled }

        let chosenPort = try Self.claimPort(in: portRange)
        let started = DispatchTime.now()

        let task = Process()
        task.executableURL = executable
        task.arguments = Self.arguments(
            role: role, modelFile: modelFile, port: chosenPort, contextSize: contextSize,
            maxOutputTokens: maxOutputTokens)

        // A bundled server must not inherit a proxy that would reroute loopback
        // traffic through something external.
        var environment = ProcessInfo.processInfo.environment
        for key in [
            "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy",
        ] {
            environment.removeValue(forKey: key)
        }
        environment["NO_PROXY"] = "127.0.0.1,localhost"
        // A fresh key per launch. It goes through the environment, not argv,
        // because any local process can read another's arguments with ps.
        let apiKey = Self.makeAPIKey()
        environment["LLAMA_API_KEY"] = apiKey
        task.environment = environment

        let out = Pipe()
        let err = Pipe()
        task.standardOutput = out
        task.standardError = err
        task.standardInput = FileHandle.nullDevice

        // Drain both pipes continuously. A child that fills a pipe nobody reads
        // blocks forever, and llama-server is chatty at startup.
        let tail = logTail
        for pipe in [out, err] {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                // Empty means end of file: the child is gone. A handler left in
                // place is called again at once, forever.
                if data.isEmpty { handle.readabilityHandler = nil; return }
                tail.append(String(decoding: data, as: UTF8.self))
            }
        }

        do {
            try task.run()
        } catch {
            throw RuntimeError.serverStartFailed(role: role, detail: error.localizedDescription)
        }

        self.process = task
        self.stdoutPipe = out
        self.stderrPipe = err
        self.port = chosenPort
        self.client = LlamaClient(port: chosenPort, timeout: requestTimeout, apiKey: apiKey)

        // Durable ownership record, written before the wait: if the app dies
        // during startup, the next launch can still clean this child up.
        if let identity = ProcessIdentity.current(pid: task.processIdentifier) {
            registry?.record(role: role, child: identity)
        }

        try await waitUntilOwnedAndHealthy(
            port: chosenPort, ownerPID: task.processIdentifier,
            timeout: startupTimeout, isCancelled: isCancelled)

        // Final identity recheck. `stop()` or a reconfigure could have run while
        // the wait above was suspended; publishing readiness now would leave
        // `status()` reporting `.loaded` with no process behind it.
        guard process === task else { throw RuntimeError.cancelled }

        self.verifiedPort = chosenPort
        pendingLoadMs =
            Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
    }

    /// The startup cost, once. Consuming clears it, so a warm request never
    /// reports a load it did not pay for.
    func takeLoadCost() -> Double? {
        defer { pendingLoadMs = nil }
        return pendingLoadMs
    }

    /// Stop the server. Only ever touches the `Process` this actor launched.
    func stop() async {
        // Cancel any start still waiting, so it cannot resume and republish
        // readiness after this teardown.
        startInFlight?.task.cancel()
        startInFlight = nil
        client?.invalidate()
        client = nil

        guard let task = process else {
            registry?.clear(role: role)
            port = nil
            verifiedPort = nil
            pendingLoadMs = nil
            return
        }

        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil

        if task.isRunning {
            task.terminate()  // SIGTERM
            var waited = 0
            while task.isRunning, waited < 10 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            if task.isRunning {
                // Still ours, still alive after 1s. It holds nothing worth saving,
                // and quitting has about 3s in all. `Process.processIdentifier`
                // is the PID of the child we launched, nothing else.
                kill(task.processIdentifier, SIGKILL)
            }
        }
        // An overlapping stop finished first, and a new child may be in place.
        guard process === task else { return }
        registry?.clear(role: role)

        try? stdoutPipe?.fileHandleForReading.close()
        try? stderrPipe?.fileHandleForReading.close()

        process = nil
        stdoutPipe = nil
        stderrPipe = nil
        port = nil
        verifiedPort = nil
        pendingLoadMs = nil
    }

    /// The last few diagnostic lines, for surfacing a startup failure.
    func recentLog() -> String { logTail.snapshot() }

    /// Wait until *our* child is the process listening on the port and it
    /// answers /health.
    ///
    /// The order matters. Probing a port and then launching a child leaves a gap
    /// in which anything could bind it first, so a healthy answer alone proves
    /// nothing about who is answering. Ownership is checked before health is
    /// even asked for, and user text is only ever sent to a `verifiedPort`.
    private func waitUntilOwnedAndHealthy(
        port: Int,
        ownerPID: pid_t,
        timeout: Duration,
        isCancelled: @Sendable () async -> Bool
    ) async throws {
        let owned = process
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let started = ContinuousClock.now

        while ContinuousClock.now < deadline {
            // After every suspension in this loop, confirm we are still waiting
            // on the same child. A stop or reconfigure mid-wait must end the
            // wait, not let it resume and publish readiness for a dead process.
            guard process === owned, let owned else { throw RuntimeError.cancelled }
            // Explicit cancellation checks. Without these a cancelled task turns
            // a `try?`-swallowed sleep into a tight probing loop that runs until
            // the deadline.
            let superseded = await isCancelled()
            if Task.isCancelled || superseded {
                await stop()
                throw RuntimeError.cancelled
            }

            if !owned.isRunning {
                let detail = logTail.snapshot(10)
                await stop()
                throw RuntimeError.serverStartFailed(
                    role: role, detail: "process exited during startup. \(detail)")
            }

            // Cheap check first: until something is actually accepting
            // connections there is nothing to identify, and spawning lsof every
            // 250 ms for up to three minutes is pure waste.
            guard !Self.isPortFree(port) else {
                do { try await Task.sleep(for: .milliseconds(250)) } catch {
                    await stop()
                    throw RuntimeError.cancelled
                }
                continue
            }

            let listeners = PortOwnership.listenerPIDs(port: port)
            if listeners.isEmpty {
                // Not bound yet; the child is still loading the model.
                do { try await Task.sleep(for: .milliseconds(250)) } catch {
                    await stop()
                    throw RuntimeError.cancelled
                }
                continue
            }

            guard listeners.contains(where: { PortOwnership.isOwned($0, by: ownerPID) }) else {
                // Somebody else won the race for this port. Their process is
                // left completely alone; ours is stopped and the caller is told.
                await stop()
                throw RuntimeError.serverStartFailed(
                    role: role,
                    detail:
                        "another process bound 127.0.0.1:\(port) first. Whisplet will not send "
                        + "your text to a server it does not own.")
            }

            let healthy = await (client?.isHealthy() ?? false)
            guard process === owned else { throw RuntimeError.cancelled }
            if healthy { return }

            do { try await Task.sleep(for: .milliseconds(250)) } catch {
                await stop()
                throw RuntimeError.cancelled
            }
        }

        let seconds = Double((ContinuousClock.now - started).components.seconds)
        await stop()
        throw RuntimeError.serverUnhealthy(role: role, afterSeconds: seconds)
    }

    /// Server flags, for local inference.
    ///
    /// `-m` with an absolute path and no `-hf`: there is no remote model
    /// resolution path. `--host 127.0.0.1`: loopback only. `--no-ui`: no
    /// browser surface. S1-mini additionally needs its thinking branch off.
    /// `--reasoning off` sets the chat template's `enable_thinking` to false and
    /// disables thinking server-side; the model card is explicit that
    /// `--reasoning-budget 0` is not an acceptable substitute.
    static func arguments(
        role: TextModelRole, modelFile: URL, port: Int, contextSize: Int, maxOutputTokens: Int
    ) -> [String] {
        var args = [
            "-m", modelFile.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "-c", String(contextSize),
            "-ngl", "999",  // every layer on the Metal GPU
            "--temp", "0",
            "--parallel", "1",
            // Measured on llama.cpp 10360 and 11669 (v0.7.0): a request's own
            // max_tokens is honored even when it exceeds this, so -n is the
            // default for requests that do not set one rather than a cap on
            // those that do. It is still set to match the client ceiling so the
            // two can never disagree.
            "-n", String(maxOutputTokens),
            "--no-ui",
            "--jinja",
        ]
        if role == .cleanup {
            args += ["--reasoning", "off"]
        }
        return args
    }

    /// 32 random bytes as hex. Only this runtime and its child ever hold it.
    static func makeAPIKey() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    /// Find a port nothing is listening on.
    ///
    /// This is a first filter, not a guarantee — the binding race is closed by
    /// the ownership check in `waitUntilOwnedAndHealthy`. Skip listeners we do not own.
    static func claimPort(in range: ClosedRange<Int>) throws -> Int {
        for candidate in range where isPortFree(candidate) { return candidate }
        throw RuntimeError.noAvailablePort(range)
    }

    static func isPortFree(_ port: Int) -> Bool {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        guard handle >= 0 else { return false }
        defer { close(handle) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bound == 0
    }
}
