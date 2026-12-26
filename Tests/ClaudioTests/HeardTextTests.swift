import XCTest
@testable import Claudio

/// What is done to a transcript on the Mac, before any model.
@MainActor
final class HeardTextTests: XCTestCase {
    private let vocabulary = DictationVocabulary(parsing: "Twilee\nQonto\nClaranet\nOkonoma\nLinear\nTiime\nRoyal Canin")

    private func spelled(_ text: String, known: [String] = []) -> String {
        vocabulary.applyingSounds(to: text) { !known.contains($0) }
    }

    func testATermIsWrittenAsTypedHoweverItWasSpelled() {
        for heard in ["Twilie", "twilie", "Twiely", "Twilit", "Twilly", "Twily"] {
            XCTAssertEqual(spelled("Et \(heard), ça avance ?"), "Et Twilee, ça avance ?")
        }
        XCTAssertEqual(spelled("Le compte Conto de Oconoma chez Claranette."), "Le compte Qonto de Okonoma chez Claranet.")
    }

    func testAWordOfTheLanguageIsLeftAlone() {
        XCTAssertEqual(spelled("Un compto linear.", known: ["linear"]), "Un compto linear.")
        XCTAssertEqual(spelled("Tim est là."), "Tim est là.", "too short to tell")
        XCTAssertEqual(spelled("Twilio"), "Twilio", "another sound")
    }

    func testTwoTermsThatSoundTheSameSettleNothing() {
        let vocabulary = DictationVocabulary(parsing: "Mathieu\nMatthieu")
        XCTAssertEqual(vocabulary.applyingSounds(to: "Matieu") { _ in true }, "Matieu")
    }

    func testATermOfSeveralWordsMayBeOneLetterOff() {
        XCTAssertEqual(spelled("Chez Vetsource ou Royal Camin.", known: ["Chez", "ou", "Royal"]),
                       "Chez Vetsource ou Royal Canin.")
        XCTAssertEqual(spelled("royal camin, royal Canain", known: ["royal"]), "Royal Canin, Royal Canin")
    }

    func testOnlyAMisheardWordBesideTheTermsOwnIsTouched() {
        let known = ["Royal", "royal", "Canine", "Le", "un"]
        for text in ["Un camin.", "Royal, Camin", "Royal Canine", "Royal Kremlo", "Le Camin royal"] {
            XCTAssertEqual(spelled(text, known: known), text)
        }
        let close = DictationVocabulary(parsing: "Royal Canin\nRoyal Canon")
        XCTAssertEqual(close.applyingSounds(to: "Royal Canun") { $0 == "Canun" }, "Royal Canun")
    }

    func testEnglishSaidInAFrenchDictationIsReadAsEnglish() {
        let vocabulary = DictationVocabulary(parsing: "Individualis\nTwilee")
        func tidied(_ text: String) -> String {
            HeardText.tidied(text, language: .frFR, vocabulary: vocabulary) { word, language in
                word == "twilie" || word == "individually" && language == .frFR
            }
        }
        XCTAssertEqual(tidied("We will meet them individually next week about twilie."),
                       "We will meet them individually next week about Twilee.")
        XCTAssertEqual(tidied("On en parle avec individually demain matin."), "On en parle avec Individualis demain matin.")
    }

    func testTheLanguageSpokenIsTheOneStartedUnlessClearlyEnglish() {
        for text in ["On se voit demain matin.", "Le meeting avec la team US est décalé.", "Twilit", "Individually.", ""] {
            XCTAssertEqual(HeardText.spokenLanguage(of: text, startedIn: .frFR), .frFR, text)
        }
        XCTAssertEqual(HeardText.spokenLanguage(of: "Oh yes, okay, no problem.", startedIn: .frFR), .enUS)
        XCTAssertEqual(HeardText.spokenLanguage(of: "On se voit demain.", startedIn: .enGB), .enGB)
    }

    // MARK: - Hesitations

    private func dropped(_ text: String, _ language: DictationLanguage = .frFR) -> String {
        HeardText.droppingHesitations(in: text, language: language)
    }

    func testHesitationsAreDropped() {
        XCTAssertEqual(dropped("Euh, je viens demain."), "Je viens demain.")
        XCTAssertEqual(dropped("Oui, euh, je sais pas. Um Ouais. Uh Ok."), "Oui, je sais pas. Ouais. Ok.")
        XCTAssertEqual(dropped("C'est bon euh..."), "C'est bon")
        XCTAssertEqual(dropped("Um, I'll be there.", .enUS), "I'll be there.")
    }

    func testWordsThatOnlyLookLikeOneStay() {
        for text in ["Un humain heureux.", "Uma vient demain.", "Un album."] { XCTAssertEqual(dropped(text), text) }
        XCTAssertEqual(dropped("Wir treffen uns um drei.", .deDE), "Wir treffen uns um drei.")
    }

    // MARK: - In a dictation

    /// The whole path without a model: heard, tidied, pasted.
    func testADictationAsSaidIsPastedTidiedAndAsksNoModel() async {
        let bench = DictationBench(events: [.final("Euh, j'ai appelé twilie ce matin.")], vocabulary: "Twilee",
                                   hasClient: false)
        bench.unknownWords = ["twilie"]
        await bench.dictate(output: .asSaid)
        XCTAssertEqual(bench.pasted, ["J'ai appelé Twilee ce matin."])
        XCTAssertEqual(bench.clientRequests, [])
    }
}
