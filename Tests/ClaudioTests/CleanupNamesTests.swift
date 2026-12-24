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

    /// Put back as the vocabulary spells it, whatever recognition wrote.
    func testTheNameComesBackAsTheVocabularySpellsIt() {
        XCTAssertEqual(restoring(["Claudio"], in: "J'ouvre Claude.", from: "j'ouvre claudio"), "J'ouvre Claudio.")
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
