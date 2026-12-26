import AppKit
import NaturalLanguage

/// What is done to a transcript before anything else reads it, on this Mac
/// and at once: the hesitations dropped, the speaker's words spelled their
/// way. For a dictation without a cleanup model, it is all there is between
/// the voice and the paste.
enum HeardText {
    static func tidied(_ heard: String, language: DictationLanguage, vocabulary: DictationVocabulary,
                       isUnknown: (String, DictationLanguage) -> Bool = isMisspelled) -> String {
        let spoken = spokenLanguage(of: heard, startedIn: language)
        return vocabulary.applyingSounds(to: vocabulary.applyingReplacements(
            to: droppingHesitations(in: heard, language: language))) { isUnknown($0, spoken) }
    }

    /// English, when that is clearly what was said whatever the dictation was
    /// started in: Parakeet writes the language it hears, and "individually"
    /// is no misspelling because French doesn't have it. One word alone is
    /// never clear: what a name reads as changes from one macOS to the next.
    static func spokenLanguage(of text: String, startedIn language: DictationLanguage) -> DictationLanguage {
        let started = NLLanguage(String(language.rawValue.prefix(2)))
        guard started != .english, text.split(whereSeparator: \.isWhitespace).count > 1 else { return language }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [started, .english]
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 1)[.english, default: 0] > 0.8 ? .enUS : language
    }

    /// One on its own, with the comma or the period that follows it.
    private static let hesitation = #"(?<![\p{L}\p{N}'’-])(?:euh+|heu+|uh+|um+|hum+)(?![\p{L}\p{N}'’-])(?:\.{3}|[,.…])?\s*"#

    /// Only French and English: "um" is a word in German.
    static func droppingHesitations(in text: String, language: DictationLanguage) -> String {
        guard ["fr", "en"].contains(language.rawValue.prefix(2)) else { return text }
        let kept = text.replacingOccurrences(of: hesitation, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "Euh, je viens" starts with "Je".
        guard let first = text.first, first.isUppercase, let next = kept.first else { return kept }
        return next.uppercased() + kept.dropFirst()
    }

    /// Whether the language doesn't have this word, by the Mac's own
    /// spelling dictionaries. `false` where there is none for it.
    static func isMisspelled(_ word: String, in language: DictationLanguage) -> Bool {
        let checker = NSSpellChecker.shared
        let code = String(language.rawValue.prefix(2))
        guard checker.availableLanguages.contains(where: { $0.hasPrefix(code) }) else { return false }
        return checker.checkSpelling(of: word, startingAt: 0, language: code, wrap: false,
                                     inSpellDocumentWithTag: 0, wordCount: nil).length > 0
    }
}
