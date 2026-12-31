import Foundation

/// One chat completion, as the server returned it.
struct ChatCompletion: Sendable, Equatable {
    let text: String
    let finishReason: String?
    let elapsedMs: Double

    /// llama.cpp reports `length` when generation stopped at the token cap. That
    /// output is incomplete and must never be handed back as a result.
    var isTruncated: Bool { finishReason == "length" }
}

/// HTTP client for a local llama.cpp server.
///
/// Every request goes to 127.0.0.1. The session is built with an empty
/// `connectionProxyDictionary` so loopback inference traffic can never be routed
/// through an inherited HTTP_PROXY or ALL_PROXY. There is no cloud fallback,
/// by design.
///
/// Every request carries the per-launch key its server was started with, so
/// another local process or a web page cannot drive the server.
final class LlamaClient: @unchecked Sendable {
    let port: Int
    let timeout: Duration
    private let session: URLSession
    private let lock = NSLock()
    private var isStopped = false

    init(port: Int, timeout: Duration, apiKey: String) {
        self.port = port
        self.timeout = timeout

        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = Self.seconds(timeout)
        configuration.timeoutIntervalForResource = Self.seconds(timeout)
        configuration.httpAdditionalHeaders = [
            "Content-Type": "application/json",
            "Authorization": "Bearer \(apiKey)",
        ]
        self.session = URLSession(configuration: configuration)
    }

    /// Fail the requests in flight and refuse new ones, so nobody waits out the
    /// request timeout on a server that is stopping.
    ///
    /// The session itself is only invalidated in `deinit`. Creating a request on an
    /// invalidated session raises, and an operation may still hold this client.
    func invalidate() {
        lock.withLock { isStopped = true }
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    private func checkNotStopped() throws {
        if lock.withLock({ isStopped }) { throw CancellationError() }
    }

    /// Release the session's delegate queue and thread.
    ///
    /// A `URLSession` that is never invalidated keeps both alive. One per
    /// dictation, several times an hour, all day, is a real leak — so a client
    /// lives as long as the server it talks to and is torn down with it.
    deinit {
        session.finishTasksAndInvalidate()
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func isHealthy() async -> Bool {
        var request = URLRequest(url: url("/health"))
        request.httpMethod = "GET"
        request.timeoutInterval = 3
        guard (try? checkNotStopped()) != nil,
            let (_, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse
        else { return false }
        return http.statusCode == 200
    }

    /// Exact token count from the server that will run the request.
    /// Returns nil when the endpoint is unavailable, so the caller can fall back
    /// to a conservative estimate rather than failing outright.
    func tokenCount(of text: String) async -> Int? {
        guard
            let data = try? await post("/tokenize", body: ["content": text]),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let tokens = object["tokens"] as? [Any]
        else { return nil }
        return tokens.count
    }

    /// Greedy, reproducible chat completion.
    ///
    /// temperature 0 / top_k 1 / seed 0 are set explicitly: S1-mini is trained
    /// for greedy decoding and summarization must be reproducible, and the GGUF
    /// metadata carries an inherited temp of 0.6 that some runtimes honor.
    ///
    /// `enable_thinking: false` is sent per request as well as on the server's
    /// template flags — belt and braces, because S1-mini output is unusable with
    /// the thinking branch on.
    func chat(system: String, user: String, maxTokens: Int, role: TextModelRole, grammar: String? = nil) async throws
        -> ChatCompletion {
        var body: [String: Any] = [
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "temperature": 0,
            "top_k": 1,
            "seed": 0,
            "max_tokens": maxTokens,
            "chat_template_kwargs": ["enable_thinking": false],
        ]

        if let grammar { body["grammar"] = grammar }
        let started = DispatchTime.now()
        let data: Data
        do {
            data = try await post("/v1/chat/completions", body: body)
        } catch let error as RuntimeError {
            throw error
        } catch {
            throw RuntimeError.requestFailed(
                role: role,
                detail: "cannot reach the local model on 127.0.0.1:\(port): \(error.localizedDescription)")
        }
        let elapsedMs =
            Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000

        return try Self.parseCompletion(data, role: role, elapsedMs: elapsedMs)
    }

    /// Parse a completion, rejecting anything malformed rather than guessing.
    /// Separated out so tests can exercise it against captured bad payloads.
    static func parseCompletion(_ data: Data, role: TextModelRole, elapsedMs: Double) throws
        -> ChatCompletion {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RuntimeError.requestFailed(role: role, detail: "the server returned malformed JSON")
        }
        if let error = object["error"] as? [String: Any] {
            let message = (error["message"] as? String) ?? "unspecified server error"
            throw RuntimeError.requestFailed(role: role, detail: message)
        }
        guard let choices = object["choices"] as? [[String: Any]], let first = choices.first else {
            throw RuntimeError.requestFailed(
                role: role, detail: "the server returned no completion choices")
        }
        guard let message = first["message"] as? [String: Any],
            let text = message["content"] as? String
        else {
            throw RuntimeError.requestFailed(
                role: role, detail: "the server returned a choice with no message content")
        }
        return ChatCompletion(
            text: text, finishReason: first["finish_reason"] as? String, elapsedMs: elapsedMs)
    }

    private func post(_ path: String, body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try checkNotStopped()
        let (data, _) = try await session.data(for: request)
        return data
    }
}
