import Foundation

/// Every failure the runtime can produce, each carrying what the app needs to
/// tell the user what to do about it. There is deliberately no `.unknown`.
public enum RuntimeError: Error, Sendable, Equatable, CustomStringConvertible {
    case notConfigured
    case modelFolderUnreadable(URL, String)
    case modelMissing(role: String, expected: String, searched: URL)
    case stagingFailed(URL, String)
    case serverExecutableMissing(URL)
    case serverStartFailed(role: TextModelRole, detail: String)
    case serverUnhealthy(role: TextModelRole, afterSeconds: Double)
    case noAvailablePort(ClosedRange<Int>)
    case speechModelLoadFailed(String)
    case audioTooShort(seconds: Double)
    case audioInvalid(String)
    /// The caller passed empty text to a text operation.
    case emptyInput(String)
    case inputTooLong(tokens: Int, limit: Int)
    case sentenceTooLong(tokens: Int, limit: Int)
    case outputTruncated(role: TextModelRole)
    case emptyOutput(role: TextModelRole)
    case requestFailed(role: TextModelRole, detail: String)
    case cancelled
    case shutdownInProgress

    public var description: String {
        switch self {
        case .notConfigured:
            return "The runtime has no model folder yet. Choose your models folder in Settings."

        case .modelFolderUnreadable(let url, let detail):
            return "Cannot read the models folder at \(url.path): \(detail)."

        case .modelMissing(let role, let expected, let searched):
            return """
                The \(role) model is missing. Expected \(expected) inside \(searched.path). \
                Point Settings at the folder that contains it.
                """

        case .stagingFailed(let url, let detail):
            return "Could not prepare the model staging folder at \(url.path): \(detail)."

        case .serverExecutableMissing(let url):
            return """
                The bundled inference server is missing at \(url.path). \
                The app bundle is incomplete — reinstall Whisplet.
                """

        case .serverStartFailed(let role, let detail):
            return "The \(role.displayName) server failed to start: \(detail)."

        case .serverUnhealthy(let role, let seconds):
            return """
                The \(role.displayName) server did not become ready within \
                \(Int(seconds))s. The model file may be corrupt or too large for available memory.
                """

        case .noAvailablePort(let range):
            return """
                No free local port in \(range.lowerBound)–\(range.upperBound). \
                Something else is using them all; Whisplet will not take a port it does not own.
                """

        case .speechModelLoadFailed(let detail):
            return """
                The speech model failed to load: \(detail). \
                Check that the parakeet-tdt-0.6b-v3 folder is complete.
                """

        case .audioTooShort(let seconds):
            return String(
                format: "That recording is only %.2fs. Hold the shortcut a moment longer.", seconds)

        case .audioInvalid(let detail):
            return "The audio could not be transcribed: \(detail)."

        case .emptyInput(let operation):
            return "There is no text to \(operation)."

        case .inputTooLong(let tokens, let limit):
            return """
                The text is \(tokens) tokens, over the \(limit)-token limit for cleanup. \
                Shorten it, or enable splitting on paragraph boundaries. \
                Whisplet will not truncate it silently.
                """

        case .sentenceTooLong(let tokens, let limit):
            return """
                One sentence alone is \(tokens) tokens, over the \(limit)-token limit. \
                Splitting mid-sentence would lose meaning, so Whisplet stopped. Shorten that sentence.
                """

        case .outputTruncated(let role):
            return """
                \(role.displayName) hit its output limit and the result is incomplete. \
                Your original text is unchanged.
                """

        case .emptyOutput(let role):
            return "\(role.displayName) returned nothing usable. Your original text is unchanged."

        case .requestFailed(let role, let detail):
            return """
                The \(role.displayName) request failed: \(detail). \
                Whisplet runs entirely on this Mac — there is no cloud fallback by design.
                """

        case .cancelled:
            return "Cancelled."

        case .shutdownInProgress:
            return "The runtime is shutting down."
        }
    }

    /// True when retrying the same operation could plausibly succeed without the
    /// user changing anything.
    public var isRetryable: Bool {
        switch self {
        case .serverStartFailed, .serverUnhealthy, .requestFailed, .noAvailablePort:
            return true
        default:
            return false
        }
    }
}
