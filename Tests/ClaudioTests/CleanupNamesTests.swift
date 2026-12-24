import XCTest
@testable import Claudio

/// The cleanup keeps the speaker's names. What is at stake cuts both ways: a
/// name swapped for a likelier one is a wrong name pasted, and a name put
/// back where the speaker had taken it out would be worse.
final class CleanupNamesTests: XCTestCase {

    private func restoring(_ terms: [String], in cleaned: String, from raw: String) -> String {
        CleanupNames.restoring(terms, in: cleaned, from: raw)
    }

    func testASwappedNameIsPutBack() {
        XCTAssertEqual(restoring(["Claudio"], in: "Par contre, je trouve Claude de moins en moins performant.",
                                 from: "par contre je trouve Claudio de moins en moins performant"),
                       "Par contre, je trouve Claudio de moins en moins performant.")
    }

    /// A term may be an ordinary word too. Not spelled as the vocabulary has
    /// it, it was heard as the ordinary one, and the model may fix it.
    func testAnOrdinaryWordIsNotTakenForAName() {
        XCTAssertEqual(restoring(["Notion"], in: "Quelques notions de droit.", from: "quelques notion de droit"),
                       "Quelques notions de droit.")
        XCTAssertEqual(restoring(["Mars"], in: "Ça marche bien.", from: "ça mars bien"), "Ça marche bien.")
        XCTAssertEqual(restoring(["Linear"], in: "La progression est linéaire.", from: "la progression est linear"),
                       "La progression est linéaire.")
    }

    /// "C#" is the letter C once its mark is off, and French is full of them.
    func testATermOfOneLetterHoldsNothing() {
        XCTAssertEqual(restoring(["C#"], in: "Il s'est trompé.", from: "il C'est trompé"), "Il s'est trompé.")
    }

    /// The model followed the vocabulary to a longer name: its word stands.
    func testAWordOfALongerNameStands() {
        XCTAssertEqual(restoring(["Claudio", "Claude Code"], in: "J'ai lancé Claude Code hier.",
                                 from: "j'ai lancé Claudio code hier"),
                       "J'ai lancé Claude Code hier.")
    }

    func testEveryOccurrenceIsPutBack() {
        XCTAssertEqual(restoring(["Claudio"], in: "Claude est lent, et Claude se trompe.",
                                 from: "Claudio est lent et Claudio se trompe"),
                       "Claudio est lent, et Claudio se trompe.")
    }

    /// Half of a name of two words was swapped: that half comes back.
    func testANameOfSeveralWordsIsPutBack() {
        XCTAssertEqual(restoring(["Royal Canin"], in: "Le serveur de Royal Canal.",
                                 from: "le serveur de Royal Canin"),
                       "Le serveur de Royal Canin.")
    }

    /// "Mardi, non, mercredi" goes for names too: the one taken back by the
    /// speaker stays out.
    func testANameTheSpeakerCorrectedStaysOut() {
        XCTAssertEqual(restoring(["Claudio", "Claude"], in: "J'ouvre Claude.",
                                 from: "j'ouvre Claudio euh non Claude"),
                       "J'ouvre Claude.")
        XCTAssertEqual(restoring(["Vetsource"], in: "On en parle demain.",
                                 from: "on en parle à Vetsource non demain"),
                       "On en parle demain.")
    }

    /// The correction may come late, words after the name it takes back: the
    /// name that replaces it was said, so the swap is the speaker's.
    func testANameCorrectedLaterStaysOut() {
        XCTAssertEqual(restoring(["Vetsource", "Okonoma"], in: "Envoie le devis à Okonoma demain matin.",
                                 from: "envoie le devis à Vetsource demain matin non à Okonoma"),
                       "Envoie le devis à Okonoma demain matin.")
        XCTAssertEqual(restoring(["Claudio", "Claude"], in: "Claude est lent.",
                                 from: "Claudio est lent euh non Claude"),
                       "Claude est lent.")
    }

    /// Only the vocabulary is held: the model may still fix a word misheard.
    func testAWordOutsideTheVocabularyIsLeftToTheModel() {
        XCTAssertEqual(restoring(["Claudio"], in: "Claudio corrige la quinte.",
                                 from: "claudio corrige la quinze"),
                       "Claudio corrige la quinte.")
        XCTAssertEqual(restoring(["Claudio"], in: "Je vais chez Vetsource.", from: "je vais chez vource"),
                       "Je vais chez Vetsource.")
    }

    /// A name inside a sentence rewritten around it can't be lined up: the
    /// text is left alone rather than patched at a guess.
    func testAnUnevenSwapIsLeftAlone() {
        XCTAssertEqual(restoring(["Claudio"], in: "J'ouvre cette belle application.", from: "j'ouvre Claudio"),
                       "J'ouvre cette belle application.")
    }

    func testATextThatKeptItsNamesComesBackToTheByte() {
        let cleaned = "Bonjour,\n\nVetsource  passe par « Claudio » : c'est noté…\n"
        XCTAssertEqual(Array(restoring(["Vetsource", "Claudio"], in: cleaned,
                                       from: "bonjour vetsource passe par claudio c'est noté").utf8),
                       Array(cleaned.utf8))
        XCTAssertEqual(restoring([], in: cleaned, from: "bonjour"), cleaned)
        XCTAssertEqual(restoring(["Claudio"], in: "", from: "claudio"), "")
    }
}
