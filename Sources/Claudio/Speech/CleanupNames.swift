import Foundation

/// The speaker's own names, held through the cleanup. The prompt lists them,
/// and a model still swaps one for a likelier neighbour now and then:
/// "Claudio" heard right came back "Claude". A swap that can't be anything
/// but that is undone here; where there is a doubt, the model's text stands.
///
/// A pure value, tested without a model. Only the cleanup output goes
/// through it: a translation or a structured prompt is free to reword.
enum CleanupNames {

    /// `cleaned` with each term the model traded for another word put back.
    ///
    /// Both texts are lined up word by word, and only a like-for-like swap is
    /// undone: as many words in as out, every one that went belonging to a
    /// term. Three swaps are the model's to make, and stay:
    /// - for a word that was said: "à Vetsource demain, non, à Okonoma" is
    ///   the speaker's own correction, however late it comes;
    /// - of a word not spelled as the vocabulary has it: "notion" in lower
    ///   case was heard as the noun, not as the app;
    /// - for part of a longer term: "Claudio code" is "Claude Code" misheard.
    static func restoring(_ terms: [String], in cleaned: String, from raw: String) -> String {
        let said = CorrectionDiff.tokens(in: raw).filter(isWord)
        let spelled = positions(of: terms, in: said, exactly: true)
        guard !spelled.isEmpty else { return cleaned }

        var tokens = CorrectionDiff.tokens(in: cleaned)
        let places = tokens.indices.filter { isWord(tokens[$0]) }
        let before = said.map(folded)
        let after = places.map { folded(tokens[$0]) }
        let wasSaid = Set(before)
        let phrases = terms.filter { CorrectionDiff.tokens(in: $0).filter(isWord).count > 1 }
        let inPhrase = positions(of: phrases, in: after)

        for gap in gaps(from: before, to: after)
        where gap.removed.count == gap.added.count
            && gap.removed.allSatisfy(spelled.contains)
            && !gap.added.contains(where: { wasSaid.contains(after[$0]) || inPhrase.contains($0) }) {
            for (old, new) in zip(gap.removed, gap.added) { tokens[places[new]] = said[old] }
        }
        return tokens.joined()
    }

    /// Where the words of a term stand in `text`, spelled to the letter or
    /// with case and accents aside. A term left with a single letter once its
    /// marks are off, "C#" say, would match every "c'" and is passed over.
    private static func positions(of terms: [String], in text: [String], exactly: Bool = false) -> Set<Int> {
        var positions = Set<Int>()
        for term in terms {
            let words = CorrectionDiff.tokens(in: term).filter(isWord)
            let wanted = exactly ? words : words.map(folded)
            guard wanted.joined().count > 1, wanted.count <= text.count else { continue }
            for start in 0...(text.count - wanted.count)
            where text[start..<start + wanted.count].elementsEqual(wanted) {
                positions.formUnion(start..<start + wanted.count)
            }
        }
        return positions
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
