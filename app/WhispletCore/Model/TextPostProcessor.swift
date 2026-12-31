import Foundation

/// Dictionary and snippet substitution. This runs on text the recogniser has
/// already produced — it does not bias decoding, and nothing in the UI claims
/// it does. Both passes match whole phrases only, so "cpp" never rewrites the
/// middle of "cppcheck".
struct TextPostProcessor {
    var dictionary: [DictionaryEntry] = []
    var snippets: [Snippet] = []
    var applyDictionary = true
    var expandSnippets = true

    struct Output: Equatable {
        var text: String
        var dictionaryHits: [UUID: Int] = [:]
        var snippetUses: [UUID: Int] = [:]
    }

    func run(on input: String) -> Output {
        var output = Output(text: input)
        if applyDictionary {
            for entry in dictionary where !entry.isAcoustic && entry.isEnabled {
                let (replaced, count) = Self.replaceWholePhrase(entry.soundsLike, with: entry.term, in: output.text)
                if count > 0 {
                    output.text = replaced
                    output.dictionaryHits[entry.id] = count
                }
            }
        }
        if expandSnippets {
            for snippet in snippets {
                let (replaced, count) = Self.replaceWholePhrase(snippet.trigger, with: snippet.body, in: output.text)
                if count > 0 {
                    output.text = replaced
                    output.snippetUses[snippet.id] = count
                }
            }
        }
        return output
    }

    /// Case-insensitive whole-phrase replacement. A match must not be flanked by
    /// a letter, digit or underscore on either side, which is what keeps
    /// substitutions out of the middle of longer words.
    static func replaceWholePhrase(_ phrase: String, with replacement: String, in text: String) -> (String, Int) {
        let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty, !text.isEmpty else { return (text, 0) }

        var result = ""
        result.reserveCapacity(text.count)
        var count = 0
        var index = text.startIndex

        while index < text.endIndex,
              let found = text.range(of: phrase, options: [.caseInsensitive], range: index..<text.endIndex) {
            let beforeOK = found.lowerBound == text.startIndex
                || !isWordCharacter(text[text.index(before: found.lowerBound)])
            let afterOK = found.upperBound == text.endIndex
                || !isWordCharacter(text[found.upperBound])

            if beforeOK && afterOK {
                result += text[index..<found.lowerBound]
                result += replacement
                count += 1
                index = found.upperBound
            } else {
                // Not a whole phrase. Keep everything through this occurrence
                // and carry on looking after it.
                result += text[index..<found.upperBound]
                index = found.upperBound
            }
        }
        result += text[index...]
        return (result, count)
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Which style profile applies to the app the text is going into.
enum StyleRouter {
    static let messagingBundleIDs: Set<String> = [
        "com.apple.MobileSMS", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "net.whatsapp.WhatsApp", "com.apple.iChat", "com.microsoft.teams2"
    ]
    static let emailBundleIDs: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron"
    ]
    static let codeBundleIDs: Set<String> = [
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed", "com.jetbrains.intellij", "com.googlecode.iterm2", "com.apple.Terminal"
    ]

    static func category(for bundleIdentifier: String?) -> StyleProfile.Category {
        guard let bundleIdentifier else { return .everythingElse }
        if messagingBundleIDs.contains(bundleIdentifier) { return .messaging }
        if emailBundleIDs.contains(bundleIdentifier) { return .email }
        if codeBundleIDs.contains(bundleIdentifier) { return .code }
        return .everythingElse
    }
}
