import XCTest
@testable import Claudio

/// Every action goes through this client: SSE stream parsing decides the
/// displayed and pasted text, the "truncated" badge, and the tokens the spend
/// counter records; the request body decides what the API accepts.
/// These tests pin it against /v1/messages-format transcripts, without
/// touching the network.
final class AnthropicClientTests: XCTestCase {

    /// The expected labels are French: the suite pins the language rather than
    /// inheriting it from the machine, otherwise it fails on an English runner
    /// (CI) and passes on a French Mac.

    override func setUp() {
        super.setUp()
        useLanguage(.french)
    }


    /// Feeds a transcript to the parser, checking along the way that the
    /// fragments delivered as they stream in recompose exactly the final text:
    /// that's what the panel displays during the stream.
    private func parse(_ lines: [String]) throws -> AnthropicClient.StreamParser {
        var parser = AnthropicClient.StreamParser()
        var pieces = ""
        for line in lines {
            if let piece = try parser.consume(line: line) { pieces += piece }
        }
        XCTAssertEqual(pieces, parser.text)
        return parser
    }

    /// An answer with no text at all — a stream Sonnet 5.5 sent Guillaume
    /// several times on 2026-10-03 — is told apart by what came instead:
    /// the stop reason and the content blocks' types, for the panel to say
    /// why it has nothing to show.
    func testAnEmptyAnswerKeepsItsStopReasonAndBlockTypes() throws {
        let parser = try parse([
            #"data: {"type":"message_start","message":{"id":"m","usage":{"input_tokens":58,"output_tokens":2}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":9}}"#,
            #"data: {"type":"message_stop"}"#,
        ])
        XCTAssertEqual(parser.text, "")
        XCTAssertEqual(parser.result.stopReason, "end_turn")
        XCTAssertEqual(parser.result.blockTypes, ["thinking"])
        XCTAssertEqual(parser.result.outputTokens, 9)
        XCTAssertEqual(parser.result.emptyAnswerDescription, "end_turn · thinking · 9 jetons")
        XCTAssertNil(try parse(["data: {\"type\":\"message_stop\"}"]).result.stopReason)
    }

    /// An ordinary response, as the API sends it: named events, blank lines
    /// between them, a ping in the middle.
    private let ordinaryResponse = [
        "event: message_start",
        #"data: {"type":"message_start","message":{"id":"msg_01X","type":"message","role":"assistant","content":[],"model":"claude-haiku-4-5","usage":{"input_tokens":58,"output_tokens":2}}}"#,
        "",
        "event: content_block_start",
        #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
        "",
        "event: ping",
        #"data: {"type": "ping"}"#,
        "",
        "event: content_block_delta",
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Bonjour"}}"#,
        "",
        "event: content_block_delta",
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" tout le monde."}}"#,
        "",
        "event: content_block_stop",
        #"data: {"type":"content_block_stop","index":0}"#,
        "",
        "event: message_delta",
        #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":12}}"#,
        "",
        "event: message_stop",
        #"data: {"type":"message_stop"}"#
    ]

    func testOrdinaryResponseGivesTextAndTokens() throws {
        let parser = try parse(ordinaryResponse)
        XCTAssertEqual(parser.text, "Bonjour tout le monde.")
        XCTAssertFalse(parser.truncated)
        // Input comes from message_start; output is cumulative and the last
        // message_delta wins: 12 replaces the initial 2, it doesn't add to it.
        XCTAssertEqual(parser.inputTokens, 58)
        XCTAssertEqual(parser.outputTokens, 12)

        let result = parser.result
        XCTAssertEqual(result.text, "Bonjour tout le monde.")
        XCTAssertEqual(result.inputTokens, 58)
        XCTAssertEqual(result.outputTokens, 12)
        XCTAssertFalse(result.truncated)
    }

    /// `stop_reason: max_tokens` is what lights up the "Truncated response"
    /// badge and the "Retry +" button.
    func testTruncationIsDetected() throws {
        let parser = try parse([
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Début de rép"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens","stop_sequence":null},"usage":{"output_tokens":400}}"#
        ])
        XCTAssertTrue(parser.truncated)
        XCTAssertEqual(parser.text, "Début de rép")
        XCTAssertEqual(parser.outputTokens, 400)
    }

    /// An error signaled mid-stream (overload...) must interrupt with the
    /// API's message, not blend into the text.
    func testAnErrorMidStreamInterrupts() {
        var parser = AnthropicClient.StreamParser()
        _ = try? parser.consume(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Déb"}}"#)
        XCTAssertThrowsError(try parser.consume(
            line: #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        )) { error in
            XCTAssertEqual(error.localizedDescription, "Erreur de flux : Overloaded")
        }
    }

    /// A stream cut off before tokens are announced doesn't invent any: the
    /// spend counter then records nothing rather than an estimate.
    func testAStreamCutOffAnnouncesNoTokens() throws {
        let parser = try parse([
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Bonj"}}"#
        ])
        XCTAssertEqual(parser.text, "Bonj")
        XCTAssertEqual(parser.inputTokens, 0)
        XCTAssertEqual(parser.outputTokens, 0)
    }

    /// The real stream carries lines that hold nothing (event names, comments,
    /// unexpected JSON): they must neither crash nor write anything.
    func testStrayLinesAreIgnored() throws {
        let parser = try parse([
            "event: content_block_delta",
            "",
            ": keep-alive",
            "data: pas du JSON",
            #"data: {"sans_type":1}"#,
            #"data: {"type":"evenement_inconnu"}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{}"}}"#
        ])
        XCTAssertEqual(parser.text, "")
        XCTAssertFalse(parser.truncated)
    }

    // MARK: - HTTP Errors

    /// HTTP errors arrive as plain JSON, not SSE: the API's message must come
    /// out of it to display in the panel.
    func testTheHTTPErrorMessageIsExtracted() {
        let json = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        XCTAssertEqual(AnthropicClient.apiErrorMessage(from: json), "invalid x-api-key")

        // Unreadable response: show what was received rather than nothing.
        let raw = Data("mauvaise passerelle".utf8)
        XCTAssertEqual(AnthropicClient.apiErrorMessage(from: raw), "mauvaise passerelle")
    }

    /// The statuses a user actually encounters carry a message that says what
    /// to do, not a raw code.
    func testCommonHTTPErrorsSpeakPlainly() {
        XCTAssertEqual(AnthropicError.http(status: 401, message: "x").localizedDescription,
                       "Clé API invalide ou révoquée (401). Vérifie-la dans les Réglages.")
        XCTAssertTrue(AnthropicError.http(status: 429, message: "x").localizedDescription.contains("429"))
        XCTAssertTrue(AnthropicError.http(status: 529, message: "x").localizedDescription.contains("529"))
        XCTAssertTrue(AnthropicError.http(status: 500, message: "boom").localizedDescription.contains("boom"))
    }

    // MARK: - Request Body

    func testTheRequestBodyIsWhatTheAPIExpects() throws {
        let body = AnthropicClient.makeBody(text: "Bonjour", system: "Corrige.",
                                            model: .haiku45, maxTokens: 512)
        XCTAssertEqual(body["model"] as? String, "claude-haiku-4-5")
        XCTAssertEqual(body["max_tokens"] as? Int, 512)
        XCTAssertEqual(body["system"] as? String, "Corrige.")
        XCTAssertEqual(body["stream"] as? Bool, true)
        let messages = body["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.count, 1)
        XCTAssertEqual(messages?.first?["role"], "user")
        XCTAssertEqual(messages?.first?["content"], "Bonjour")
        // And it must go out over the network exactly as it is.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: body))
    }

    /// `temperature` is accepted by Haiku 4.5 but rejected (400) by the 5
    /// models: sending it to the wrong model would break all of its actions.
    func testTemperatureOnlyGoesToHaiku() {
        for model in ClaudioModel.bundled + [ClaudioModel(id: "claude-haiku-9")] {
            let body = AnthropicClient.makeBody(text: "t", system: "s", model: model, maxTokens: 64)
            if model.supportsTemperature {
                XCTAssertEqual(body["temperature"] as? Double, Constants.temperature, model.id)
            } else {
                XCTAssertNil(body["temperature"], model.id)
            }
        }
        // The guard itself: only Haiku 4.5 supports it today.
        XCTAssertEqual(ClaudioModel.bundled.filter(\.supportsTemperature), [.haiku45])
    }

    /// Thinking is on by default on the 5 models and counts against
    /// `max_tokens`: left alone, Sonnet 5.5 spent the whole 400-token budget
    /// of a card thinking and answered nothing. The body turns it off the
    /// way each model accepts, and sends nothing to a model that has no
    /// such switch — a wrong `thinking` value is a 400 for all its actions.
    func testThinkingIsTurnedOffTheWayEachModelAccepts() {
        func thinking(_ model: ClaudioModel) -> [String: String]? {
            AnthropicClient.makeBody(text: "t", system: "s", model: model, maxTokens: 400)["thinking"] as? [String: String]
        }
        XCTAssertEqual(thinking(.sonnet55), ["type": "between_tools"])
        XCTAssertEqual(thinking(.sonnet5), ["type": "disabled"])
        XCTAssertEqual(thinking(.opus5), ["type": "disabled"])
        XCTAssertNil(thinking(.haiku45))
        XCTAssertNil(thinking(.opus55))
        XCTAssertNil(thinking(ClaudioModel(id: "claude-sonnet-9")))
    }

    /// Opus 5.5 always thinks: it runs at low effort, with headroom on the
    /// budget so the thinking doesn't swallow the text. The others keep the
    /// budget they were given and no `output_config`.
    func testAModelThatAlwaysThinksGetsLowEffortAndHeadroom() {
        let opus = AnthropicClient.makeBody(text: "t", system: "s", model: .opus55, maxTokens: 400)
        XCTAssertEqual(opus["output_config"] as? [String: String], ["effort": "low"])
        XCTAssertEqual(opus["max_tokens"] as? Int, 400 + AnthropicClient.thinkingHeadroom)
        let sonnet = AnthropicClient.makeBody(text: "t", system: "s", model: .sonnet55, maxTokens: 400)
        XCTAssertNil(sonnet["output_config"])
        XCTAssertEqual(sonnet["max_tokens"] as? Int, 400)
    }

    /// A model the app never shipped, called from what the API's list said
    /// of it: thinking off where it can be, low effort and headroom where it
    /// can't, and no effort sent to a model that doesn't take it.
    func testAModelFromTheAPIsListIsCalledByItsCapabilities() {
        func capabilities(disabled: Bool, low: Bool) -> ModelCapabilities {
            ModelCapabilities(
                thinking: .init(supported: true, types: .init(adaptive: .init(supported: true),
                                                              disabled: .init(supported: disabled))),
                effort: .init(supported: low, low: .init(supported: low)))
        }
        let haiku = AnthropicClient.makeBody(
            text: "t", system: "s",
            model: ClaudioModel(id: "claude-haiku-6", capabilities: capabilities(disabled: true, low: true)), maxTokens: 400)
        XCTAssertEqual(haiku["thinking"] as? [String: String], ["type": "disabled"])
        XCTAssertNil(haiku["output_config"])
        XCTAssertEqual(haiku["max_tokens"] as? Int, 400)

        let fable = AnthropicClient.makeBody(
            text: "t", system: "s",
            model: ClaudioModel(id: "claude-fable-6", capabilities: capabilities(disabled: false, low: true)), maxTokens: 400)
        XCTAssertNil(fable["thinking"])
        XCTAssertEqual(fable["output_config"] as? [String: String], ["effort": "low"])
        XCTAssertEqual(fable["max_tokens"] as? Int, 400 + AnthropicClient.thinkingHeadroom)

        let stubborn = AnthropicClient.makeBody(
            text: "t", system: "s",
            model: ClaudioModel(id: "claude-fable-7", capabilities: capabilities(disabled: false, low: false)), maxTokens: 400)
        XCTAssertNil(stubborn["output_config"])
        XCTAssertEqual(stubborn["max_tokens"] as? Int, 400 + AnthropicClient.thinkingHeadroom)
    }
}
