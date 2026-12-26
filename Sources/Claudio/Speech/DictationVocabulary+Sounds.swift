import Foundation

/// A term heard right and spelled any other way: "Twilie", "Twily" and
/// "Twilit" for "Twilee". Listing every spelling a recognizer may come up
/// with is no job for the speaker.
extension DictationVocabulary {
    /// The transcript with each word that sounds like a term written as that
    /// term. Only a word the language doesn't have (`unknown`) is touched,
    /// and only when a single term sounds like it: "linéaire" stays, whatever
    /// the list says.
    func applyingSounds(to transcript: String, unknown: (String) -> Bool) -> String {
        applyingWordSounds(to: applyingPhraseSounds(to: transcript, unknown: unknown), unknown: unknown)
    }

    /// "Royal Camin" for "Royal Canin". The words around it name the term, so
    /// the one misheard may be a letter off: at least one word is the term's
    /// own, and each other is unknown and close to the word it stands for.
    private func applyingPhraseSounds(to transcript: String, unknown: (String) -> Bool) -> String {
        let phrases = Set(terms).map { (term: $0, words: $0.split(whereSeparator: \.isWhitespace).map(String.init)) }
            .filter { $0.words.count > 1 }
        guard !phrases.isEmpty else { return transcript }
        var result = transcript
        let heard = transcript.matches(of: /[\p{L}\p{M}\p{N}]+/)
        var end = heard.count
        while end > 1 {
            var taken = 1
            for count in Set(phrases.map(\.words.count)).sorted(by: >) where count <= end {
                let run = heard[(end - count)..<end]
                let spaced = zip(run, run.dropFirst()).allSatisfy {
                    transcript[$0.range.upperBound..<$1.range.lowerBound].allSatisfy(\.isWhitespace)
                }
                guard spaced else { continue }
                let words = run.map { String($0.output) }
                let fitting = phrases.filter { Self.isMisheard(words, for: $0.words, unknown: unknown) }
                guard fitting.count == 1, let first = run.first, let last = run.last else { continue }
                result.replaceSubrange(first.range.lowerBound..<last.range.upperBound, with: fitting[0].term)
                taken = count
                break
            }
            end -= taken
        }
        return result
    }

    private static func isMisheard(_ heard: [String], for words: [String], unknown: (String) -> Bool) -> Bool {
        guard heard.count == words.count else { return false }
        let off = zip(heard, words).filter {
            $0.compare($1, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        }
        guard !off.isEmpty, off.count < words.count else { return false }
        return off.allSatisfy { heard, word in
            let sound = sound(of: word)
            return sound.count >= shortestSound && isOneLetterOff(self.sound(of: heard), sound) && unknown(heard)
        }
    }

    /// The same, or one letter changed, added or missing.
    private static func isOneLetterOff(_ lhs: String, _ rhs: String) -> Bool {
        let start = lhs.commonPrefix(with: rhs).count
        let (left, right) = (lhs.dropFirst(start), rhs.dropFirst(start))
        return left == right || left.dropFirst() == right.dropFirst()
            || left.dropFirst() == right || left == right.dropFirst()
    }

    private func applyingWordSounds(to transcript: String, unknown: (String) -> Bool) -> String {
        var terms: [String: String?] = [:]
        for term in Set(self.terms) where !term.contains(where: \.isWhitespace) {
            let sound = Self.sound(of: term)
            guard sound.count >= Self.shortestSound else { continue }
            // Two terms that sound the same: neither can be told apart.
            terms[sound] = terms.keys.contains(sound) ? .some(nil) : term
        }
        guard !terms.isEmpty else { return transcript }
        var result = transcript
        for match in transcript.matches(of: /[\p{L}\p{M}\p{N}]+/).reversed() {
            let word = String(match.output)
            guard let term = terms[Self.sound(of: word)] ?? nil, term != word, unknown(word) else { continue }
            result.replaceSubrange(match.range, with: term)
        }
        return result
    }

    /// Shorter than this, too many words sound alike.
    private static let shortestSound = 4

    /// How a word sounds, roughly, to a French or an English ear: one letter
    /// per sound, double letters once, silent endings gone.
    static func sound(of word: String) -> String {
        var sound = word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        for (spelled, heard) in [("ph", "f"), ("qu", "k"), ("q", "k"), ("ce", "se"), ("ci", "si"), ("cy", "si"),
                                 ("ch", "x"), ("c", "k"), ("y", "i"), ("ee", "i"), ("ie", "i")] {
            sound = sound.replacingOccurrences(of: spelled, with: heard)
        }
        var letters: [Character] = []
        for letter in sound where letter != letters.last { letters.append(letter) }
        while letters.count > shortestSound, let last = letters.last, "estdx".contains(last) { letters.removeLast() }
        return String(letters)
    }
}
