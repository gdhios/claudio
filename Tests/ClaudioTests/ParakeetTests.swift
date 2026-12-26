import XCTest
@testable import Claudio

/// What surrounds Parakeet: where a recording is cut, how its text grows,
/// and when it takes Apple's place. The model itself never runs here.
final class ParakeetTests: XCTestCase {
    private func voice(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(HeardSpeech.rate))).map { sin(Float($0) * 0.1) * 0.3 }
    }
    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * Double(HeardSpeech.rate)))
    }

    // MARK: - Where to cut

    func testAShortRecordingIsLeftWhole() {
        XCTAssertNil(SpeechPause.cut(in: voice(8) + silence(1) + voice(8)))
    }

    func testALongOneIsCutInItsLastPause() throws {
        let cut = try XCTUnwrap(SpeechPause.cut(in: voice(14) + silence(1) + voice(8)))
        XCTAssertEqual(Double(cut) / Double(HeardSpeech.rate), 14.5, accuracy: 0.5)
    }

    func testAVoiceThatNeverPausesIsCutAnyway() throws {
        XCTAssertNil(SpeechPause.cut(in: voice(30)))
        XCTAssertNotNil(SpeechPause.cut(in: voice(41)))
    }

    func testASilenceHasNoVoice() {
        XCTAssertFalse(SpeechPause.hasVoice(silence(2)))
        XCTAssertTrue(SpeechPause.hasVoice(silence(1) + voice(0.5)))
    }

    // MARK: - The text as it grows

    /// Says how long each recording it is handed lasts.
    private func transcript(of speech: HeardSpeech) -> GrowingTranscript {
        GrowingTranscript(speech: speech) { "\(Int((Double($0.count) / Double(HeardSpeech.rate)).rounded()))" }
    }

    func testTheCurrentStretchIsReadAgainAndTheRestIsNot() async throws {
        let speech = HeardSpeech()
        let transcript = transcript(of: speech)
        let nothing = try await transcript.read()
        XCTAssertNil(nothing)
        speech.append(voice(3))
        let first = try await transcript.read()
        XCTAssertEqual(first, "3")
        let same = try await transcript.read()
        XCTAssertNil(same, "nothing new was said")
        speech.append(voice(12) + silence(1) + voice(7))
        let cut = try await transcript.read()
        XCTAssertEqual(cut, "16 7", "in the pause, and what follows apart")
        speech.append(voice(2))
        let last = try await transcript.finish()
        XCTAssertEqual(last, "16 9")
    }

    /// Read again once the key is up, the same words may come out otherwise.
    func testWhatWasShownStaysWhenNothingMoreIsSaid() async throws {
        let breath = voice(0.3).map { $0 * 0.05 }
        for end in [[], silence(0.3), breath] {
            let text = try await finish(["On se voit demain matin.", "On revoit demain matin."], ending: end)
            XCTAssertEqual(text, "On se voit demain matin.")
        }
    }

    func testAWordSaidSinceIsRead() async throws {
        let low = voice(0.3).map { $0 * 0.05 }
        for end in [voice(0.3), low] {
            let text = try await finish(["On se voit demain", "On se voit demain matin."], ending: end)
            XCTAssertEqual(text, "On se voit demain matin.")
        }
    }

    /// One reading while the key is held, then what is heard before it comes
    /// up. `readings` are what the engine answers, in order.
    private func finish(_ readings: [String], ending end: [Float]) async throws -> String {
        let speech = HeardSpeech()
        let engine = Readings(readings)
        let transcript = GrowingTranscript(speech: speech) { _ in await engine.next() }
        speech.append(voice(1))
        _ = try await transcript.read()
        speech.append(end)
        return try await transcript.finish()
    }

    private actor Readings {
        private var left: [String]
        init(_ readings: [String]) { left = readings }
        func next() -> String { left.removeFirst() }
    }

    func testASilenceIsNeverTranscribed() async throws {
        let speech = HeardSpeech()
        speech.append(silence(3))
        let text = try await transcript(of: speech).finish()
        XCTAssertEqual(text, "")
    }

    // MARK: - When it takes over

    private struct Echo: SampleTranscriber {
        func transcribe(_ samples: [Float], terms: [String]) async throws -> String { "" }
    }

    @MainActor
    private func status(downloaded: Bool, choice: DictationEngineChoice = .parakeet,
                        failing: Bool = false) -> ParakeetStatus {
        ParakeetStatus(source: .init(isDownloaded: { downloaded },
                                     download: { $0(1) },
                                     load: { if failing { throw ModelFailure() } },
                                     unload: {}, transcriber: Echo()),
                       choice: { choice })
    }

    @MainActor
    func testItIsLoadedWhenItIsThereAndNeverDownloadedUnasked() async {
        let there = status(downloaded: true)
        there.follow()
        XCTAssertNil(there.transcriber, "Apple's listens until it is loaded")
        await there.work?.value
        XCTAssertNotNil(there.transcriber)

        let absent = status(downloaded: false)
        absent.follow()
        await absent.work?.value
        XCTAssertEqual(absent.state, .absent)
        XCTAssertNil(absent.transcriber)
        absent.download()
        await absent.work?.value
        XCTAssertEqual(absent.state, .ready)
    }

    /// Back and forth while it loads: the last choice wins, and Apple's
    /// leaves nothing in memory.
    @MainActor
    func testTheLastChoiceWinsWhileItLoads() async {
        let log = LoadLog()
        var choice = DictationEngineChoice.parakeet
        let status = ParakeetStatus(source: .init(isDownloaded: { true }, download: { _ in },
                                                  load: { await log.load() }, unload: { await log.unload() },
                                                  transcriber: Echo()),
                                    choice: { choice })
        status.follow()
        await Task.yield()
        choice = .apple
        status.follow()
        choice = .parakeet
        status.follow()
        await status.work?.value
        XCTAssertEqual(status.state, .ready)
        status.follow()
        choice = .apple
        status.follow()
        await status.work?.value
        XCTAssertEqual(status.state, .absent)
        let isLoaded = await log.isLoaded
        XCTAssertFalse(isLoaded)
    }

    private actor LoadLog {
        private(set) var isLoaded = false
        func load() async { for _ in 0..<5 { await Task.yield() }; isLoaded = true }
        func unload() { isLoaded = false }
    }

    @MainActor
    func testAppleStaysTheEngineOtherwise() async {
        let apple = status(downloaded: true, choice: .apple)
        apple.follow()
        await apple.work?.value
        XCTAssertNil(apple.transcriber)
        let broken = status(downloaded: true, failing: true)
        broken.follow()
        await broken.work?.value
        XCTAssertNil(broken.transcriber)
        guard case .failed = broken.state else { return XCTFail("the failure is said") }
    }
}
