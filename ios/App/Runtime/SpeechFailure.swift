import Foundation

/// A bounded diagnostic without audio, transcript, input values or file paths.
struct SpeechFailure: LocalizedError {
    let stage: String
    let codes: String
    let isCoreMLError: Bool

    init(stage: String, error: Error) {
        self.stage = stage
        var current: NSError? = error as NSError
        var entries: [String] = []
        var messages: [String] = []
        var coreMLError = false
        for _ in 0..<4 {
            guard let value = current else { break }
            entries.append("\(value.domain):\(value.code)")
            if value.domain == "com.apple.CoreML" {
                coreMLError = true
                // Core ML reasons identify the failing operation. Exclude userInfo,
                // paths and unbounded contents; never include audio/transcript data.
                let message = String(value.localizedDescription.prefix(600))
                    .replacingOccurrences(of: #"(?:file://)?/[^\s,;]+"#, with: "<path>", options: .regularExpression)
                messages.append(message)
            }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        codes = entries.joined(separator: " → ")
        isCoreMLError = coreMLError
        // Only fixed stage identifiers and NSError domain/code pairs are persisted.
        if let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let diagnostic = ["stage": stage, "codes": codes, "coreMLMessages": messages.joined(separator: " | "), "time": ISO8601DateFormatter().string(from: Date())]
            if let data = try? JSONSerialization.data(withJSONObject: diagnostic, options: [.sortedKeys]) {
                try? data.write(to: directory.appendingPathComponent("speech-diagnostic.json"), options: .atomic)
            }
        }
    }

    var errorDescription: String? {
        "Speech recognition couldn’t finish. Your recording is saved in Whisplet. Diagnostic: \(stage) [\(codes)]."
    }
}
