import Foundation

/// The speaker's own names, held through the cleanup. The prompt lists them,
/// and a model still swaps one for a likelier neighbour now and then:
/// "Claudio" heard right came back "Claude". Whatever the prompt obtains,
/// a term of the vocabulary that was in the transcript isn't traded for
/// another word.
///
/// A pure value, tested without a model. Only the cleanup output goes
/// through it: a translation or a structured prompt is free to reword.
enum CleanupNames {

    /// `cleaned` with each term the model traded for another word put back.
    ///
    /// Both texts are lined up word by word, and only a like-for-like swap is
    /// undone: as many words in as out, every one that went belonging to a
    /// term. A term that is simply gone stays gone — the speaker may have
    /// corrected themselves — and nothing else in the text is touched.
    static func restoring(_ terms: [String], in cleaned: String, from raw: String) -> String {
        let said = CorrectionDiff.tokens(in: raw).filter(isWord)
        let spelled = spellings(of: terms, in: said)
        guard !spelled.isEmpty else { return cleaned }

        var tokens = CorrectionDiff.tokens(in: cleaned)
        let places = tokens.indices.filter { isWord(tokens[$0]) }
        let before = said.map(folded)
        let after = places.map { folded(tokens[$0]) }

        for gap in gaps(from: before, to: after)
        where gap.removed.count == gap.added.count && gap.removed.allSatisfy({ spelled[$0] != nil }) {
            for (old, new) in zip(gap.removed, gap.added) {
                tokens[places[new]] = spelled[old] ?? tokens[places[new]]
            }
        }
        return tokens.joined()
    }

    /// The words of `said` that belong to a term, by position, each as the
    /// vocabulary spells it.
    private static func spellings(of terms: [String], in said: [String]) -> [Int: String] {
        let heard = said.map(folded)
        var spelled: [Int: String] = [:]
        for term in terms {
            let words = CorrectionDiff.tokens(in: term).filter(isWord)
            guard !words.isEmpty, words.count <= heard.count else { continue }
            let wanted = words.map(folded)
            for start in 0...(heard.count - wanted.count)
            where Array(heard[start..<start + wanted.count]) == wanted {
                for (offset, word) in words.enumerated() { spelled[start + offset] = word }
            }
        }
        return spelled
    }

    /// The places where the two texts part, between the words they share:
    /// the positions that went, and those that came instead.
    private static func gaps(from before: [String], to after: [String]) -> [(removed: Range<Int>, added: Range<Int>)] {
        var removed = Set<Int>()
        var added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var gaps: [(removed: Range<Int>, added: Range<Int>)] = []
        var old = 0
        var new = 0
        while old < before.count || new < after.count {
            let (oldStart, newStart) = (old, new)
            while removed.contains(old) { old += 1 }
            while added.contains(new) { new += 1 }
            if old > oldStart || new > newStart {
                gaps.append((oldStart..<old, newStart..<new))
            } else {
                old += 1
                new += 1
            }
        }
        return gaps
    }

    private static func isWord(_ token: String) -> Bool {
        token.first.map { $0.isLetter || $0.isNumber } ?? false
    }

    /// Case and accents aside: "Twilee" and "twilee" are the same name.
    private static func folded(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
