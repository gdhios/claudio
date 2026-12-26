import Foundation

/// A text cut into the pieces two texts are compared by. A pure value.
enum TextTokens {

    /// The text cut for comparing: words (letters and digits), runs of
    /// spaces, line breaks one by one, and every other character on its
    /// own: a comma, an apostrophe, an emoji (never split, a `Character`
    /// being one whole). Joined back, the tokens are the text.
    static func of(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentClass: CharacterClass?
        for character in text {
            let characterClass = CharacterClass(character)
            if characterClass == currentClass, characterClass.runs {
                current.append(character)
            } else {
                if !current.isEmpty { tokens.append(current) }
                current = String(character)
                currentClass = characterClass
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private enum CharacterClass {
        case letter, space, lineBreak, mark

        init(_ character: Character) {
            if character.isLetter || character.isNumber {
                self = .letter
            } else if character.isNewline {
                self = .lineBreak
            } else if character.isWhitespace {
                self = .space
            } else {
                self = .mark
            }
        }

        /// Letters run into a word, spaces into a gap; a line break or a
        /// mark stands alone.
        var runs: Bool { self == .letter || self == .space }
    }
}
