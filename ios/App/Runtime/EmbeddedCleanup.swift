import Foundation
import llama

/// Serial, in-process S1-mini inference. Nothing is sent to a server.
actor EmbeddedCleanup {
    enum Failure: LocalizedError {
        case inputTooLong, modelLoad, template, tokenization, context, grammar, decode, incomplete

        var errorDescription: String? {
            switch self {
            case .inputTooLong: "This dictation is too long for local cleanup."
            case .modelLoad: "The cleanup model could not be loaded."
            case .template: "The cleanup model has an unsupported chat template."
            case .tokenization: "The cleanup model could not read this dictation."
            case .context: "There is not enough memory to start local cleanup."
            case .grammar: "Source-preserving cleanup could not be prepared."
            case .decode: "Local cleanup could not finish."
            case .incomplete: "Cleanup did not preserve the complete dictation."
            }
        }
    }

    private static let backend: Void = {
        // Parser diagnostics can include grammar terminals (the private transcript).
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()
    private static let contextTokens = 4096
    private static let outputTokens = 2048
    private static let systemPrompt = """
        You are a text normalizer for speech-to-text transcripts. The input begins \
        with a control line specifying the styling, structure, and context settings; \
        clean the transcript to match those settings and output only the cleaned text.
        """

    func clean(_ text: String, modelURL: URL, style: String = "Formal") async throws -> String {
        try Task.checkCancellation()
        guard text.utf8.count <= 16_384 else { throw Failure.inputTooLong }
        let constraint = CleanupConstraint(text)
        if constraint.words.isEmpty { return "" }
        let cancellation = CleanupCancellation()
        return try await withTaskCancellationHandler {
            try run(text, modelURL: modelURL, style: style, constraint: constraint, cancellation: cancellation)
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func run(_ text: String, modelURL: URL, style: String, constraint: CleanupConstraint,
                     cancellation: CleanupCancellation) throws -> String {
        _ = Self.backend
        try cancellation.check()
        let callbackData = Unmanaged.passUnretained(cancellation).toOpaque()
        var modelParameters = llama_model_default_params()
        // Keyboard dictation can finish while this host is in the background,
        // where submitting Metal work is forbidden. CPU is safe in both states.
        modelParameters.n_gpu_layers = 0
        modelParameters.progress_callback_user_data = callbackData
        modelParameters.progress_callback = { _, data in
            guard let data else { return true }
            return !Unmanaged<CleanupCancellation>.fromOpaque(data).takeUnretainedValue().isCancelled
        }
        guard let model = modelURL.path.withCString({ llama_model_load_from_file($0, modelParameters) }) else {
            try cancellation.check()
            throw Failure.modelLoad
        }
        defer { llama_model_free(model) }
        try cancellation.check()
        guard let vocabulary = llama_model_get_vocab(model) else { throw Failure.tokenization }
        let prompt = try makePrompt(text, model: model, style: style)
        var tokens = [llama_token](repeating: 0, count: Self.contextTokens)
        let count = prompt.withCString { input in
            llama_tokenize(vocabulary, input, Int32(prompt.utf8.count), &tokens,
                           Int32(tokens.count), true, true)
        }
        guard count > 0 else { throw Failure.inputTooLong }
        guard Int(count) + Self.outputTokens <= Self.contextTokens else { throw Failure.inputTooLong }
        tokens = Array(tokens.prefix(Int(count)))

        var parameters = llama_context_default_params()
        parameters.n_ctx = UInt32(Self.contextTokens)
        parameters.n_batch = 256
        parameters.n_ubatch = 256
        parameters.offload_kqv = false
        parameters.op_offload = false
        parameters.n_threads = Int32(min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 1)))
        parameters.n_threads_batch = parameters.n_threads
        parameters.abort_callback_data = callbackData
        parameters.abort_callback = { data in
            guard let data else { return false }
            return Unmanaged<CleanupCancellation>.fromOpaque(data).takeUnretainedValue().isCancelled
        }
        guard let context = llama_init_from_model(model, parameters) else { throw Failure.context }
        defer { llama_free(context) }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw Failure.grammar }
        defer { llama_sampler_free(sampler) }
        guard let grammar = constraint.grammar.withCString({ llama_sampler_init_grammar(vocabulary, $0, "root") }) else {
            throw Failure.grammar
        }
        llama_sampler_chain_add(sampler, grammar)
        guard let greedy = llama_sampler_init_greedy() else { throw Failure.grammar }
        llama_sampler_chain_add(sampler, greedy)

        // batch_get_one tracks positions in this fresh, single-sequence context.
        for start in stride(from: 0, to: tokens.count, by: 256) {
            try cancellation.check()
            let status = tokens.withUnsafeMutableBufferPointer { buffer in
                llama_decode(context, llama_batch_get_one(buffer.baseAddress!.advanced(by: start),
                                                         Int32(min(256, buffer.count - start))))
            }
            try cancellation.check()
            guard status == 0 else { throw Failure.decode }
        }
        var bytes: [UInt8] = []
        for _ in 0..<Self.outputTokens {
            try cancellation.check()
            var token = llama_sampler_sample(sampler, context, -1)
            guard token >= 0 else { throw Failure.decode }
            if llama_vocab_is_eog(vocabulary, token) {
                guard let result = String(bytes: bytes, encoding: .utf8), constraint.accepts(result) else {
                    throw Failure.incomplete
                }
                try cancellation.check()
                return result
            }
            var piece = [CChar](repeating: 0, count: 256)
            var length = llama_token_to_piece(vocabulary, token, &piece, Int32(piece.count), 0, false)
            if length < 0, length >= -16_384 {
                piece = [CChar](repeating: 0, count: Int(-length))
                length = llama_token_to_piece(vocabulary, token, &piece, Int32(piece.count), 0, false)
            }
            guard length >= 0, Int(length) <= piece.count else { throw Failure.decode }
            bytes.append(contentsOf: piece.prefix(Int(length)).map { UInt8(bitPattern: $0) })
            guard bytes.count <= 32_768 else { throw Failure.incomplete }
            let status = withUnsafeMutablePointer(to: &token) {
                llama_decode(context, llama_batch_get_one($0, 1))
            }
            try cancellation.check()
            guard status == 0 else { throw Failure.decode }
        }
        throw Failure.incomplete
    }

    private func makePrompt(_ text: String, model: OpaquePointer, style: String = "Formal") throws -> String {
        guard let template = llama_model_chat_template(model, nil) else { throw Failure.template }
        let templateText = String(cString: template)
        // S1-mini is trained on Qwen3. The C template API does not expose Jinja
        // kwargs; explicitly reproduce enable_thinking=false after its chat prefix.
        guard templateText.contains("<|im_start|>"), templateText.contains("enable_thinking") else {
            throw Failure.template
        }
        let styling: String
        switch style {
        case "Casual": styling = "semi-formal"
        case "Very casual": styling = "casual"
        default: styling = "formal"
        }
        let user = "[Styling: \(styling)] [Structure: prose] [Context: general]\n\(text)"
        return try Self.systemPrompt.withCString { system in
            try user.withCString { content in
                try "system".withCString { systemRole in
                    try "user".withCString { userRole in
                        let messages = [llama_chat_message(role: systemRole, content: system),
                                        llama_chat_message(role: userRole, content: content)]
                        var buffer = [CChar](repeating: 0, count: 40_960)
                        let size = llama_chat_apply_template(template, messages, messages.count, true,
                                                             &buffer, Int32(buffer.count))
                        guard size > 0, Int(size) <= buffer.count else { throw Failure.template }
                        let formatted = String(decoding: buffer.prefix(Int(size)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
                        guard formatted.hasSuffix("<|im_start|>assistant\n") else { throw Failure.template }
                        return formatted + "<think>\n\n</think>\n\n"
                    }
                }
            }
        }
    }
}

/// Callbacks may run on llama worker threads while cancellation arrives elsewhere.
private final class CleanupCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws {
        if isCancelled { throw CancellationError() }
    }
}
