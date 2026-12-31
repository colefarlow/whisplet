import Foundation

/// Whisplet's local inference runtime.
///
/// Owns Parakeet ASR (in-process, Core ML) and two llama.cpp text models it runs
/// as its own loopback child processes. Owns nothing else: no UI, no recording,
/// no permissions, no clipboard, no insertion, no history, no retention. It is
/// handed audio samples and text; it returns typed results.
///
/// Being an actor protects this type's *state* from concurrent mutation. It does
/// **not** serialize an operation end to end: every `await` inside a method is a
/// suspension point at which another call can run. Correctness under reentrancy
/// therefore rests on three real mechanisms, not on the actor declaration:
///
/// 1. An admission gate. Every ordinary operation — warm, transcribe, clean,
///    transform, configure, shutdown — runs one at a time. `cancel()` and
///    `status()` stay outside it so the app can always interrupt and always
///    paint UI.
/// 2. A generation token, captured at entry and re-checked after every
///    suspension including error paths, so superseded work is abandoned rather
///    than published.
/// 3. Single-flight starts and loads inside `SpeechEngine` and `LlamaServer`,
///    so a second caller can never spawn a rival child or duplicate a load.
///
/// Everything runs on this Mac. There is no cloud fallback and no code path that
/// downloads a model.
public actor LocalInferenceRuntime {
    private var configuration: RuntimeConfiguration?
    private var locations: ModelLocations?

    private let speech = SpeechEngine()
    private let cleanupServer = LlamaServer(role: .cleanup)
    private let summaryServer = LlamaServer(role: .summary)

    /// Bumped by `cancel()`, `configure()` and `shutdown()`. Any operation whose
    /// token no longer matches is abandoned rather than allowed to publish.
    private var generation: UInt64 = 0
    private var isShuttingDown = false
    /// Admits one ordinary operation at a time. See the note above.
    private let gate = OperationGate()
    private var registry: OwnedChildRegistry?

    public init() {}

    // MARK: - Configuration

    /// Point the runtime at a models folder and validate what is there.
    ///
    /// Needs only the speech model. A missing text model or server binary is
    /// reported by `status()` or by the text operation that needs it.
    ///
    /// Supersedes anything in flight: work started under the old configuration
    /// is invalidated and will not publish a result.
    @discardableResult
    public func configure(_ configuration: RuntimeConfiguration) async throws -> ModelStatus {
        guard !isShuttingDown else { throw RuntimeError.shutdownInProgress }

        // Bumped *before* waiting for the gate. That is what frees an operation
        // already suspended inside a model load or a server startup: it sees a
        // stale generation, gives up, and releases the gate to us.
        generation &+= 1
        let token = generation

        await gate.acquire()
        do {
            // Re-read after the wait: another configure may have overtaken us,
            // and the older one must not resurrect its configuration.
            guard token == generation, !isShuttingDown else { throw RuntimeError.cancelled }

            self.registry = OwnedChildRegistry(stagingDirectory: configuration.stagingDirectory)
            // Clean up children left behind by a previous run that crashed. Only
            // processes the kernel confirms are the exact ones we recorded.
            self.registry?.reclaimStaleChildren()

            let resolved = Result {
                try ModelLocations.resolve(
                    modelsBaseDirectory: configuration.modelsBaseDirectory,
                    stagingDirectory: configuration.stagingDirectory)
            }

            // Compare the whole configuration, not just the models folder. A new
            // staging directory, server binary, port range or timeout all change
            // what a running child means, so anything already loaded is stale.
            // So it is when the files moved or no longer resolve. Locations are
            // cleared first: a failed configure must not leave old ones ready.
            if self.configuration != configuration || self.locations != (try? resolved.get()) {
                self.configuration = configuration
                self.locations = nil
                await speech.unload()
                await cleanupServer.stop()
                await summaryServer.stop()
            }
            let locations = try resolved.get()

            // Assign only after every await above, and only if still current.
            guard token == generation, !isShuttingDown else { throw RuntimeError.cancelled }
            self.locations = locations

            let result = await statusUnguarded()
            await gate.release()
            return result
        } catch {
            await gate.release()
            throw error
        }
    }

    /// Re-check the model files on disk. Throws with an actionable reason when
    /// speech is unusable, which is what the app shows the user. Files that
    /// changed go through `configure`, so stale weights are unloaded.
    @discardableResult
    public func validateModels() async throws -> ModelStatus {
        guard let configuration else { throw RuntimeError.notConfigured }
        let resolved = try? ModelLocations.resolve(
            modelsBaseDirectory: configuration.modelsBaseDirectory,
            stagingDirectory: configuration.stagingDirectory)
        guard let resolved, resolved == locations else { return try await configure(configuration) }
        return await status()
    }

    /// What the runtime currently has. Never throws, and deliberately does not
    /// take the gate — the app must be able to paint state during a cold load.
    public func status() async -> ModelStatus {
        await statusUnguarded()
    }

    private func statusUnguarded() async -> ModelStatus {
        guard let locations else { return .unconfigured }

        let fm = FileManager.default
        func availability(of url: URL, loaded: Bool) -> ModelStatus.Availability {
            guard fm.fileExists(atPath: url.path) else {
                return .missing("not found at \(url.lastPathComponent)")
            }
            return loaded ? .loaded : .available
        }

        let speechLoaded = await speech.isLoaded
        // Readiness must mean the pinned v3 loader will actually accept the
        // folder. A v2-shaped folder passes a naive file check and then fails on
        // first use, which is a worse experience than saying so up front.
        let speechUsable = ModelLocations.loaderAcceptsParakeet(at: locations.parakeetDirectory)
        // Loaded means a verified, owned server — not merely a live process.
        let cleanupReady = await cleanupServer.verifiedPort != nil
        let summaryReady = await summaryServer.verifiedPort != nil

        let speechAvailability: ModelStatus.Availability =
            speechUsable
            ? availability(of: locations.parakeetSourceDirectory, loaded: speechLoaded)
            : .missing(
                "the folder is not a complete Parakeet v3 model (needs "
                    + ModelLocations.parakeetRequiredEntries.joined(separator: ", ") + ")")

        return ModelStatus(
            speech: speechAvailability,
            cleanup: availability(of: locations.cleanupModelFile, loaded: cleanupReady),
            summary: availability(of: locations.summaryModelFile, loaded: summaryReady),
            locations: locations)
    }

    /// Run one ordinary operation under the admission gate.
    ///
    /// The generation token is validated three times: before waiting, right
    /// after admission so stale work never starts, and again before the result
    /// is published.
    ///
    /// Never call this from inside another gated body: the gate is not
    /// recursive, and doing so would deadlock. Gated entry points delegate to
    /// `perform…` helpers that assume the gate is already held.
    private func withGate<T>(_ body: (UInt64) async throws -> T) async throws -> T {
        // Captured BEFORE waiting for admission. Waiting can last as long as a
        // cold model load, and anything that happens during the wait — Escape, a
        // reconfigure — must invalidate work that was already queued. Capturing
        // after admission would hand a queued operation a fresh token and let it
        // run as though it were new.
        let token = generation

        // Cheap rejection before queueing at all.
        try checkGeneration(token)
        if Task.isCancelled { throw RuntimeError.cancelled }

        await gate.acquire()
        do {
            // Admitted. If the world moved on while we waited, hand the gate
            // straight back without starting any work.
            try checkGeneration(token)
            if Task.isCancelled { throw RuntimeError.cancelled }

            let result = try await body(token)

            // Nothing is published under a superseded generation.
            try checkGeneration(token)
            await gate.release()
            return result
        } catch {
            // Every exit path releases, including the two checks above, so a
            // cancelled operation can never strand the gate. Work that failed
            // because it was superseded reports that, not the broken request.
            let superseded = !isGenerationCurrent(token)
            await gate.release()
            throw superseded ? RuntimeError.cancelled : error
        }
    }

    // MARK: - Warmup

    /// Load the speech model ahead of time, so the first dictation does not pay
    /// for it mid-sentence.
    @discardableResult
    public func warmSpeech() async throws -> RuntimeTimings {
        try await withGate { token in
            let locations = try self.requireLocations()
            try await self.speech.load(from: locations.parakeetDirectory)
            try self.checkGeneration(token)
            // Consume here so the transcription that follows correctly reports warm.
            let loadMs = await self.speech.takeLoadCost()
            return RuntimeTimings(modelLoadMs: loadMs, operationMs: 0, wasWarm: loadMs == nil)
        }
    }

    /// Start a text model ahead of time. Starting a llama server is the slowest
    /// step in the pipeline, so the app should trigger this before the user speaks.
    @discardableResult
    public func warmText(_ role: TextModelRole) async throws -> RuntimeTimings {
        try await withGate { token in
            try await self.startServer(for: role, token: token)
            try self.checkGeneration(token)
            let loadMs = await self.server(for: role).takeLoadCost()
            return RuntimeTimings(modelLoadMs: loadMs, operationMs: 0, wasWarm: loadMs == nil)
        }
    }

    // MARK: - Speech

    /// Transcribe 16 kHz mono samples.
    ///
    /// Rejects anything under 300 ms, empty, or non-finite before touching the
    /// model — those are mis-triggers, not dictation.
    public func transcribe(samples: [Float]) async throws -> TranscriptionResult {
        // Validated before taking the gate: a mis-trigger should not queue behind
        // a cold load just to be rejected.
        try SpeechEngine.validate(samples: samples)
        return try await withGate { token in
            let locations = try self.requireLocations()
            let result = try await self.speech.transcribe(
                samples: samples, modelsDirectory: locations.parakeetDirectory)
            // Core ML is not interruptible, so a cancelled transcription still
            // finishes underneath. What matters is that its result is never
            // published — that is what stops a stale insertion.
            try self.checkGeneration(token)
            return result
        }
    }

    /// Transcribe an audio file. For headless tests and re-processing a saved
    /// recording; live dictation uses the sample overload.
    public func transcribe(fileURL: URL) async throws -> TranscriptionResult {
        try await withGate { token in
            let locations = try self.requireLocations()
            let result = try await self.speech.transcribe(
                fileURL: fileURL, modelsDirectory: locations.parakeetDirectory)
            try self.checkGeneration(token)
            return result
        }
    }

    // MARK: - Text

    /// Normalize a raw transcript with S1-mini.
    ///
    /// This is cleanup, not summarization: meaning, names and numbers stay.
    /// Oversized input is split on paragraph then sentence boundaries, or
    /// rejected with an actionable error. Nothing is truncated silently.
    public func clean(text: String, options: CleanupOptions) async throws -> TextGenerationResult {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw RuntimeError.emptyInput("clean") }
        return try await withGate { token in
            try await self.performClean(text: text, options: options, token: token)
        }
    }

    private func performClean(text: String, options: CleanupOptions, token: UInt64) async throws
        -> TextGenerationResult {
        let configuration = try requireConfiguration()
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)

        try await startServer(for: .cleanup, token: token)
        try checkGeneration(token)

        // The verified client, not a fresh one: the endpoint is only usable once
        // this runtime has confirmed its own child is listening there, and the
        // session is owned by the server so it gets torn down with it.
        guard let client = await cleanupServer.verifiedClient() else {
            throw RuntimeError.serverStartFailed(role: .cleanup, detail: "no verified endpoint")
        }
        let loadMs = await cleanupServer.takeLoadCost()

        let control = options.controlLine
        let limit = configuration.cleanupInputTokenLimit

        let controlTokens = await Self.budget(control, client: client).0
        try checkGeneration(token)
        let (inputTokens, countSource) = await Self.budget(source, client: client)
        try checkGeneration(token)

        let chunks: [String]
        if inputTokens + controlTokens <= limit {
            chunks = [source]
        } else if configuration.chunkOversizedCleanup {
            chunks = try await Self.chunk(
                source, limit: limit, controlTokens: controlTokens, client: client,
                checkStillCurrent: { [weak self] in
                    guard let self else { throw RuntimeError.cancelled }
                    try await self.checkGenerationAsync(token)
                })
        } else {
            throw RuntimeError.inputTooLong(tokens: inputTokens, limit: limit)
        }

        var pieces: [String] = []
        var totalMs = 0.0
        for chunk in chunks {
            try checkGeneration(token)
            let constraint = options.structure == .prose ? CleanupConstraint(chunk) : nil
            if constraint?.words.isEmpty == true { continue }
            let completion: ChatCompletion
            do {
                completion = try await client.chat(
                    system: Prompts.cleanupSystem,
                    user: "\(control)\n\(chunk)",
                    maxTokens: Prompts.cleanupMaxOutputTokens,
                    role: .cleanup,
                    grammar: constraint?.grammar)
            } catch {
                // A shutdown or reconfigure tears the server down mid-request, so
                // the request fails first. Report that honestly as cancellation
                // rather than as an unreachable-model error the user cannot act on.
                try checkGeneration(token)
                throw error
            }
            try checkGeneration(token)
            // A truncated result is incomplete text. Never hand it back as if it
            // were finished — the caller still has the original.
            if completion.isTruncated { throw RuntimeError.outputTruncated(role: .cleanup) }
            totalMs += completion.elapsedMs
            let trimmed = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let constraint, !constraint.accepts(trimmed) {
                throw RuntimeError.requestFailed(role: .cleanup,
                    detail: "Cleanup changed the dictated words. Use the original transcript or try again.")
            }
            if !trimmed.isEmpty { pieces.append(trimmed) }
        }

        // Filler-only input legitimately cleans to an empty string per the model
        // card, so empty is a valid result here rather than a failure. The
        // source is preserved either way.
        return TextGenerationResult(
            text: pieces.joined(separator: "\n\n"),
            sourceText: text,
            model: .cleanup,
            inputTokens: inputTokens,
            tokenCountSource: countSource,
            chunks: chunks.count,
            controlLine: control,
            timings: RuntimeTimings(
                modelLoadMs: loadMs, operationMs: totalMs, wasWarm: loadMs == nil))
    }

    /// Meeting operations share the existing admission gate with dictation.
    /// `moreSpeakers` adds the slower pass that tells more than four voices apart.
    public func transcribeMeeting(files: [URL], speakerModel: URL, moreSpeakers: Bool = false,
                                  progress: @escaping @Sendable (String) async -> Void) async throws -> MeetingSpeechResult {
        try await withGate { token in
            let locations = try self.requireLocations()
            let result = try await MeetingSpeechEngine.process(files: files, speakerModel: speakerModel,
                speech: self.speech, speechModels: locations.parakeetDirectory,
                moreSpeakers: moreSpeakers, progress: progress)
            try self.checkGeneration(token)
            return result
        }
    }

    /// One bounded transcript block, with explicit evidence-bearing JSON output.
    public func meetingSummary(source: String, passages: [Int: String], section: String) async throws -> String {
        guard ["overview", "topics", "decisions", "actions", "questions"].contains(section), !passages.isEmpty else { throw RuntimeError.emptyInput("meeting") }
        return try await withGate { token in
            try await self.startServer(for: .summary, token: token)
            guard let client = await self.summaryServer.verifiedClient() else {
                throw RuntimeError.serverStartFailed(role: .summary, detail: "no verified endpoint")
            }
            let (count, _) = await Self.budget(source, client: client)
            guard count < 9500 else { throw RuntimeError.inputTooLong(tokens: count, limit: 9500) }
            let result = try await client.chat(system: MeetingSummaryPrompt.system(section: section), user: source,
                maxTokens: 3000, role: .summary, grammar: MeetingSummaryPrompt.grammar(passages: passages, section: section))
            try self.checkGeneration(token)
            if result.isTruncated { throw RuntimeError.outputTruncated(role: .summary) }
            return result.text
        }
    }

    /// Summarize text with the summary model, grounded strictly in the source.
    public func summarize(text: String) async throws -> TextGenerationResult {
        try await transform(text: text, kind: .summary)
    }

    /// Shared body for `transform` and `summarize`. Assumes the gate is held —
    /// see `withGate`.
    private func performTransform(text: String, kind: TransformKind, token: UInt64) async throws
        -> TextGenerationResult {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)

        try await startServer(for: .summary, token: token)
        try checkGeneration(token)

        guard let client = await summaryServer.verifiedClient() else {
            throw RuntimeError.serverStartFailed(role: .summary, detail: "no verified endpoint")
        }
        let loadMs = await summaryServer.takeLoadCost()

        let (inputTokens, countSource) = await Self.budget(source, client: client)
        try checkGeneration(token)

        let completion: ChatCompletion
        do {
            completion = try await client.chat(
                system: Prompts.system(for: kind),
                user: source,
                maxTokens: Prompts.maxOutputTokens(for: kind),
                role: .summary)
        } catch {
            try checkGeneration(token)
            throw error
        }
        try checkGeneration(token)

        if completion.isTruncated { throw RuntimeError.outputTruncated(role: .summary) }
        let output = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only extraction can honestly come back empty; for the rest, nothing is
        // a failure rather than a result.
        if output.isEmpty, !kind.mayBeEmpty { throw RuntimeError.emptyOutput(role: .summary) }

        return TextGenerationResult(
            text: output,
            sourceText: text,
            model: .summary,
            inputTokens: inputTokens,
            tokenCountSource: countSource,
            chunks: 1,
            controlLine: nil,
            timings: RuntimeTimings(
                modelLoadMs: loadMs, operationMs: completion.elapsedMs, wasWarm: loadMs == nil))
    }

    /// Apply an explicit semantic transform. Always user-initiated: ordinary
    /// dictation never lands here. The source text is preserved in the result.
    public func transform(text: String, kind: TransformKind) async throws -> TextGenerationResult {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw RuntimeError.emptyInput(kind.displayName.lowercased()) }
        return try await withGate { token in
            try await self.performTransform(text: text, kind: kind, token: token)
        }
    }

    // MARK: - Lifecycle

    /// Invalidate everything in flight.
    ///
    /// Underlying Core ML inference cannot be interrupted, so this does not stop
    /// the computation. It guarantees the result is never published, and it
    /// stops any startup wait immediately — which is what prevents a stale
    /// insertion after the user hits Escape.
    public func cancel() {
        generation &+= 1
    }

    /// Stop everything this runtime owns.
    ///
    /// Only children this runtime started are terminated, identified by the
    /// `Process` objects it holds. No foreign process is ever signalled.
    public func shutdown() async {
        // Set and bumped before waiting for the gate, so an operation suspended
        // in a startup wait or a model load gives up and releases it to us
        // instead of holding it until its own timeout.
        isShuttingDown = true
        generation &+= 1

        // Before the gate: a request in flight holds it for up to the request
        // timeout, and stopping its server is what makes that request fail now.
        async let cleanupStopped: Void = cleanupServer.stop()
        async let summaryStopped: Void = summaryServer.stop()
        _ = await (cleanupStopped, summaryStopped)

        await gate.acquire()
        // Again, for a child launched just as the first stop ran.
        await cleanupServer.stop()
        await summaryServer.stop()
        await speech.unload()
        isShuttingDown = false
        await gate.release()
    }

    // MARK: - Internals

    private func requireConfiguration() throws -> RuntimeConfiguration {
        guard !isShuttingDown else { throw RuntimeError.shutdownInProgress }
        guard let configuration else { throw RuntimeError.notConfigured }
        return configuration
    }

    private func requireLocations() throws -> ModelLocations {
        _ = try requireConfiguration()
        guard let locations else { throw RuntimeError.notConfigured }
        return locations
    }

    /// Re-check after a suspension. This, not the actor declaration, is what
    /// makes reentrancy safe.
    private func checkGeneration(_ token: UInt64) throws {
        guard token == generation, !isShuttingDown else { throw RuntimeError.cancelled }
    }

    /// Same check, reachable from an escaping async closure.
    private func checkGenerationAsync(_ token: UInt64) async throws {
        try checkGeneration(token)
    }

    private func server(for role: TextModelRole) -> LlamaServer {
        switch role {
        case .cleanup: return cleanupServer
        case .summary: return summaryServer
        }
    }

    private func startServer(for role: TextModelRole, token: UInt64) async throws {
        let configuration = try requireConfiguration()
        let locations = try requireLocations()
        let modelFile =
            role == .cleanup ? locations.cleanupModelFile : locations.summaryModelFile

        // Give each server a distinct slice of the range so a slow start on one
        // cannot hand the other the same port.
        let range = Self.portSlice(for: role, in: configuration.portRange)

        do {
            try await server(for: role).start(
                executable: configuration.serverExecutableURL,
                modelFile: modelFile,
                contextSize: configuration.contextSize(for: role),
                // Matches the client ceiling so server and request can never
                // disagree about how long an answer may be.
                maxOutputTokens: Prompts.serverOutputCeiling(for: role),
                portRange: range,
                startupTimeout: configuration.startupTimeout,
                registry: registry,
                requestTimeout: configuration.requestTimeout,
                // Startup can take minutes. Without this, a cancelled dictation
                // would keep waiting on a server nobody is going to use.
                isCancelled: { [weak self] in
                    guard let self else { return true }
                    return await !self.isGenerationCurrent(token)
                })
        } catch let error as RuntimeError {
            throw error
        } catch {
            throw RuntimeError.serverStartFailed(role: role, detail: "\(error)")
        }
    }

    /// Current generation. Internal, so tests can assert that cancellation and
    /// reconfiguration actually invalidate earlier work.
    var currentGeneration: UInt64 { generation }

    /// Whether work tagged with `token` is still allowed to publish a result.
    func isGenerationCurrent(_ token: UInt64) -> Bool { token == generation && !isShuttingDown }

    static func portSlice(for role: TextModelRole, in range: ClosedRange<Int>) -> ClosedRange<Int> {
        let midpoint = range.lowerBound + (range.count / 2)
        switch role {
        case .cleanup: return range.lowerBound...max(range.lowerBound, midpoint - 1)
        case .summary: return min(midpoint, range.upperBound)...range.upperBound
        }
    }

    /// Exact token count when the server can give one, conservative estimate
    /// when it cannot. The result records which it was.
    private static func budget(_ text: String, client: LlamaClient) async -> (Int, TokenCountSource) {
        if let exact = await client.tokenCount(of: text) { return (exact, .server) }
        return (TextChunker.heuristicTokens(text), .heuristic)
    }

    /// Chunking needs async token counts, so pre-measure every candidate and
    /// hand `TextChunker` a synchronous lookup with a safe fallback.
    ///
    /// `checkStillCurrent` runs between measurements: a long document means many
    /// round trips, and a cancelled request must stop making them.
    private static func chunk(
        _ text: String,
        limit: Int,
        controlTokens: Int,
        client: LlamaClient,
        checkStillCurrent: () async throws -> Void
    ) async throws -> [String] {
        var cache: [String: Int] = [:]

        func measure(_ candidate: String) async throws {
            guard cache[candidate] == nil else { return }
            try await checkStillCurrent()
            cache[candidate] =
                await client.tokenCount(of: candidate) ?? TextChunker.heuristicTokens(candidate)
        }

        // Every string TextChunker can ask about: each paragraph, each sentence
        // within an oversized paragraph, and each running accumulation.
        let blocks = TextChunker.paragraphs(text)
        var units: [String] = []
        for block in blocks {
            try await measure(block)
            if (cache[block] ?? 0) + controlTokens <= limit {
                units.append(block)
            } else {
                for sentence in TextChunker.sentences(block) {
                    try await measure(sentence)
                    units.append(sentence)
                }
            }
        }
        var running = ""
        for unit in units {
            let candidate = running.isEmpty ? unit : running + "\n\n" + unit
            try await measure(candidate)
            if !running.isEmpty, (cache[candidate] ?? 0) + controlTokens > limit {
                running = unit
            } else {
                running = candidate
            }
        }

        try await checkStillCurrent()
        let snapshot = cache
        return try TextChunker.chunk(text, limit: limit, controlTokens: controlTokens) { candidate in
            snapshot[candidate] ?? TextChunker.heuristicTokens(candidate)
        }
    }
}
