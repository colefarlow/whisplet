import Foundation

/// The trained prompts. These are part of the models' input format, not tuning
/// knobs — reproduced verbatim from the S1-mini model card. Paraphrasing them degrades or garbles output.
enum Prompts {
    /// S1-mini system prompt, verbatim.
    static let cleanupSystem = """
        You are a text normalizer for speech-to-text transcripts. The input begins \
        with a control line specifying the styling, structure, and context settings; \
        clean the transcript to match those settings and output only the cleaned text.
        """

    /// Summarization, grounded strictly in the source.
    static let summarySystem = """
        You summarize text. Use only facts stated in the source text. \
        Do not add, infer, or invent any detail that is not present in the source. \
        If the source does not state something, leave it out. \
        Output only the summary, with no preamble.
        """

    /// Explicit semantic transforms. Every one is constrained to the source text,
    /// because a transform that invents content is worse than no transform.
    static func system(for kind: TransformKind) -> String {
        let grounding = """
            Use only facts stated in the source text. Do not add, infer, or invent any \
            detail that is not present in the source. Preserve names, numbers, dates and \
            quantities exactly as given.
            """
        switch kind {
        case .summary:
            return summarySystem
        case .bulletPoints:
            return """
                You rewrite text as a bullet list. \(grounding) \
                Output only the bullet list, with no preamble.
                """
        case .actionItems:
            // Spelled out because every model tested listed ideas, questions,
            // plain facts and quoted instructions as tasks under the shorter
            // wording. "None" rather than nothing: an empty reply was the
            // instruction models ignored most.
            return """
                You extract action items from text. \(grounding) \
                An action item is a task the source says someone will do, is assigned to do, \
                or is asked to do. Do not list ideas or proposals, questions, facts or status \
                updates, things that already happened, or things someone must not do. \
                An instruction quoted from another document or message is not an action item \
                unless the speaker agrees to carry it out. \
                If the source contains no action items, output exactly: None. \
                Output only the list, with no preamble.
                """
        case .email:
            return """
                You rewrite text as an email body. \(grounding) \
                Keep the sender's meaning and every specific detail. \
                Output only the email body, with no subject line and no preamble.
                """
        case .commitMessage:
            // Deliberately subject-line only. Given room for a body the model
            // invents implementation detail the speaker never mentioned — an
            // observed failure, not a hypothetical one.
            return """
                You write Git commit subject lines from a spoken description of a change. \(grounding) \
                Output exactly one imperative subject line of at most 72 characters. \
                Do not write a body, a bullet list, an explanation or a code fence. \
                Do not mention any file, mechanism, motivation or compatibility concern that the \
                source does not state. \
                Output only that one line, with no preamble.
                """
        case .plainEnglish:
            return """
                You rewrite text in plain English. \(grounding) \
                Replace jargon and roundabout phrasing with everyday words. \
                Keep every fact, name, number and qualifier from the source — simplifying the \
                wording must never drop or soften a detail. \
                Output only the rewritten text, with no preamble.
                """
        }
    }

    /// Output ceiling per transform. A commit message is short by definition, so
    /// it gets a tight cap; a plain-English rewrite tracks input length and needs
    /// the same headroom as cleanup.
    static func maxOutputTokens(for kind: TransformKind) -> Int {
        switch kind {
        case .commitMessage: return 256
        case .plainEnglish: return 2048
        case .summary, .bulletPoints, .actionItems, .email: return 1024
        }
    }

    /// Output ceiling for cleanup. Cleanup output tracks input length, so it
    /// needs headroom above the ~1000-token input cap.
    static let cleanupMaxOutputTokens = 2048

    /// The server's own `-n` default, set to the largest ceiling any request to
    /// that server can ask for.
    ///
    /// Measured on llama.cpp 10360 and 11669 (v0.7.0): a request's own
    /// `max_tokens` is honored even when it exceeds the server's `-n`, so this
    /// is a default rather than a cap.
    /// Keeping the two in step means a valid bounded request is never shortened
    /// by a stale server flag.
    static func serverOutputCeiling(for role: TextModelRole) -> Int {
        switch role {
        case .cleanup:
            return cleanupMaxOutputTokens
        case .summary:
            return TransformKind.allCases.map(maxOutputTokens(for:)).max() ?? cleanupMaxOutputTokens
        }
    }
}
