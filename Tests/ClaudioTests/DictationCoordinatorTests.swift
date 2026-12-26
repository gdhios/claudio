import AppKit
import Combine
import XCTest
@testable import Claudio

/// The dictation cycle, from the key going down to the text landing in the
/// app — with no microphone, no network, no pasteboard, no keystroke and no
/// window. The engine replays a fixed list of events, the model is a fake
/// client, the paste is a closure that only remembers what it was handed,
/// and the panel is never built.
@MainActor
final class DictationCoordinatorTests: XCTestCase {

    // MARK: - The whole cycle

    /// What a held press does: the partials show up while the key is down,
    /// the release closes the microphone, the model makes the transcript
    /// readable, and it's the cleaned-up text that gets pasted.
    func testAHeldPressPastesTheCleanedUpText() async throws {
        let bench = DictationBench()
        let coordinator = bench.coordinator

        coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(coordinator.session)
        let log = bench.watch(session)
        await bench.settle { session.transcript == "bonjour" }
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(bench.panels, 1)

        bench.hold(for: 1)
        coordinator.keyUp()
        XCTAssertEqual(bench.engine.stops, 1)
        await coordinator.cycle?.value

        XCTAssertEqual(log.phases, [.listening, .finishing, .cleaning, .pasting])
        XCTAssertEqual(session.cleanedText, "Bonjour.")
        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertNil(session.note)
        // Pasted: the panel has nothing left to say and closes itself.
        XCTAssertNil(coordinator.session)
    }

    /// The microphone's loudness goes to the waveform, newest last, and
    /// leaves the transcript alone.
    func testLevelsFeedTheWaveformNotTheTranscript() async throws {
        let bench = DictationBench(events: [.level(0.25), .partial("bon"), .level(0.75), .final("bon")])
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { session.levels.values.last == 0.75 }
        XCTAssertEqual(Array(session.levels.values.suffix(2)), [0.25, 0.75])
        XCTAssertEqual(session.transcript, "bon")
    }

    // MARK: - What was playing

    /// Music talking over the voice is what makes dictation hard: whatever
    /// plays is paused while the key is down, and resumed on release — after
    /// the microphone has closed, so the music coming back is never heard as
    /// speech, and before the paste, which doesn't need silence.
    func testWhatPlaysPausesWhileTheKeyIsHeldAndResumesOnRelease() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.media.commands == [.pause] }
        XCTAssertEqual(bench.media.commands, [.pause])

        bench.hold(for: 1)
        bench.coordinator.keyUp()
        XCTAssertEqual(bench.media.commands, [.pause, .play])
        XCTAssertEqual(bench.media.microphoneClosesAtResume, [1])
        XCTAssertTrue(bench.pasted.isEmpty)

        await bench.coordinator.cycle?.value
        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertEqual(bench.media.commands, [.pause, .play])
        XCTAssertEqual(bench.media.reads, 1)
    }

    /// Nothing playing, nothing sent: above all no play at the end, which
    /// would start music that was paused before anyone dictated.
    func testNothingPlayingSendsNoCommandAtAll() async {
        let bench = DictationBench(playing: false)
        await bench.dictate()
        XCTAssertEqual(bench.media.reads, 1)
        XCTAssertEqual(bench.media.commands, [])
    }

    /// The microphone never waits for the state: it opens on the press, the
    /// read still out, and the pause follows whenever the answer comes.
    func testTheMicrophoneOpensWithoutWaitingForTheRead() async {
        let bench = DictationBench(readsWait: true)
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 && bench.media.reads == 1 }
        XCTAssertEqual(bench.engine.starts, 1)
        XCTAssertEqual(bench.media.commands, [])

        bench.media.answerRead()
        await bench.pauser.read?.value
        XCTAssertEqual(bench.media.commands, [.pause])
        bench.coordinator.escape()
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// Over before the state was read — Esc on the spot: the answer finds the
    /// microphone closed, and nothing is paused for it. Music that went on
    /// playing needs no resume.
    func testAReadAnsweredAfterTheEndPausesNothing() async {
        let bench = DictationBench(readsWait: true)
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 && bench.media.reads == 1 }
        let read = bench.pauser.read
        bench.coordinator.escape()

        bench.media.answerRead()
        await read?.value
        XCTAssertEqual(bench.media.reads, 1)
        XCTAssertEqual(bench.media.commands, [])
    }

    /// Same for a microphone that fails the moment it opens.
    func testAReadAnsweredAfterAnImmediateFailurePausesNothing() async {
        let bench = DictationBench(events: [.failed(.microphoneDenied)], readsWait: true)
        bench.coordinator.keyDown(language: .frFR)
        let read = bench.pauser.read
        await bench.coordinator.cycle?.value

        bench.media.answerRead()
        await read?.value
        XCTAssertEqual(bench.media.commands, [])
    }

    /// A late answer belongs to the press that asked. The next dictation has
    /// its own read, and only that one pauses anything.
    func testALateReadNeverPausesForTheNextDictation() async {
        let bench = DictationBench(readsWait: true)
        bench.coordinator.keyDown(language: .frFR)
        let first = bench.pauser.read
        await bench.settle { bench.engine.starts == 1 && bench.media.reads == 1 }
        bench.coordinator.escape()
        bench.coordinator.keyDown(language: .frFR)
        let second = bench.pauser.read
        await bench.settle { bench.engine.starts == 2 && bench.media.reads == 2 }

        bench.media.answerRead()
        await first?.value
        XCTAssertEqual(bench.media.commands, [])

        bench.media.answerRead()
        await second?.value
        XCTAssertEqual(bench.media.commands, [.pause])
        bench.coordinator.escape()
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// Esc resumes what the press paused, and a second one — or the panel
    /// closing, or quitting, which all end in the same place — resumes
    /// nothing more.
    func testEscapeResumesExactlyOnce() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.media.commands == [.pause] }

        bench.coordinator.escape()
        bench.coordinator.escape()
        bench.coordinator.dismiss()
        XCTAssertEqual(bench.media.commands, [.pause, .play])
        XCTAssertEqual(bench.media.microphoneClosesAtResume, [1])
    }

    /// A tap locks the dictation rather than dropping it: still listening,
    /// so the music stays paused with the key up.
    func testATapKeepsTheMusicPausedWhileItListens() async throws {
        let bench = DictationBench()
        try await bench.lock()
        XCTAssertEqual(bench.media.commands, [.pause])
    }

    /// A dictation that fails keeps its panel up for a few seconds to be
    /// read; the music doesn't wait for it to close, and its closing resumes
    /// nothing more.
    func testAFailureResumesAtOnceAndOnlyOnce() async throws {
        let bench = DictationBench(durations: .init(empty: .milliseconds(50), failure: .milliseconds(50)))
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.media.commands == [.pause] }

        bench.engine.say(.failed(.recognizer("timeout")))
        await bench.cycleEnds()
        XCTAssertEqual(session.phase,
                       .error(SpeechEngineError.recognizer("timeout").localizedDescription))
        XCTAssertEqual(bench.media.commands, [.pause, .play])

        await bench.wait { bench.coordinator.session == nil }
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// Nothing heard is an end like any other: resumed once, not again when
    /// "Nothing heard" leaves the screen.
    func testNothingHeardResumesOnce() async throws {
        let bench = DictationBench(events: [.partial("  "), .final("   ")],
                          durations: .init(empty: .milliseconds(50), failure: .milliseconds(50)))
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.finish()
        XCTAssertEqual(session.phase, .empty)
        XCTAssertEqual(bench.media.commands, [.pause, .play])

        await bench.wait { bench.coordinator.session == nil }
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// A press during a dictation starts a fresh one: the first resumes what
    /// it paused, and the second reads the state for itself.
    func testANewPressResumesThenReadsAgain() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.media.commands == [.pause] }

        bench.coordinator.keyDown(language: .enUS)
        XCTAssertEqual(bench.media.commands, [.pause, .play])
        await bench.pauser.read?.value
        XCTAssertEqual(bench.media.reads, 2)
        XCTAssertEqual(bench.media.commands, [.pause, .play, .pause])
    }

    /// Switched off in Settings: the state isn't even read, and nothing is
    /// ever sent.
    func testWithTheSettingOffNothingIsReadNorSent() async {
        let bench = DictationBench(pausesMedia: false)
        await bench.dictate()
        bench.coordinator.escape()
        XCTAssertEqual(bench.media.reads, 0)
        XCTAssertEqual(bench.media.commands, [])
    }

    /// A press that only asks for the microphone listens to nothing, so it
    /// has no business pausing anything.
    func testNothingIsReadWhileAskingForTheMicrophone() async {
        let bench = DictationBench(microphoneGranted: false)
        bench.coordinator.keyDown(language: .frFR)
        await bench.coordinator.permission?.value
        XCTAssertEqual(bench.media.reads, 0)
        XCTAssertEqual(bench.media.commands, [])
    }

    /// The engine is started in the session's language, which is the
    /// shortcut's: that's the whole point of the second one.
    func testTheEngineListensInTheLanguageOfThePress() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .enUS)
        await bench.settle { bench.engine.starts == 1 }
        XCTAssertEqual(bench.engine.startedLocales.map(\.identifier), ["en-US"])
    }

    /// Raw and cleaned both enter the history, even though only the cleaned
    /// one was pasted: the transcript is the one thing a bad cleanup can't
    /// take away.
    func testTheHistoryKeepsTheRawNextToTheCleanedText() async {
        let bench = DictationBench()
        await bench.dictate()
        let entry = bench.history.recents.entries.first
        XCTAssertEqual(entry?.raw, "bonjour")
        XCTAssertEqual(entry?.cleaned, "Bonjour.")
        XCTAssertEqual(entry?.language, DictationLanguage.frFR.rawValue)
    }

    /// The dictation Guillaume kept losing: the words were said, the model
    /// was still working on them, and closing the panel took them away. The
    /// transcript now enters the history before the model is asked anything,
    /// so what survives is what was spoken — cleaned up or not.
    func testClosingThePanelWhileTheModelWorksKeepsWhatWasSaid() async {
        let bench = DictationBench(cleanupParks: true)
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 }
        await bench.readAnswered()
        bench.hold(for: 1)
        bench.coordinator.keyUp()
        await bench.settle { bench.client.calls == 1 }
        XCTAssertEqual(bench.coordinator.session?.phase, .cleaning)

        bench.coordinator.dismiss()  // the panel's close button, or Esc

        let entry = bench.history.recents.entries.first
        XCTAssertEqual(bench.history.recents.entries.count, 1)
        XCTAssertEqual(entry?.raw, "bonjour")
        XCTAssertNil(entry?.cleaned, "nothing came back from the model")
    }

    /// Before the microphone has even closed, the words on screen are words
    /// said. Esc, the close button, a press that starts another dictation:
    /// none of them pastes, and none of them throws away what was heard —
    /// "Recent dictations" is where it waits.
    func testEscapeWhileSpeakingKeepsWhatWasHeard() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.coordinator.session?.transcript == "bonjour" }

        bench.coordinator.escape()

        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertEqual(bench.history.recents.entries.count, 1)
        let entry = bench.history.recents.entries.first
        XCTAssertEqual(entry?.raw, "bonjour")
        XCTAssertNil(entry?.cleaned)
        XCTAssertEqual(entry?.language, DictationLanguage.frFR.rawValue)
    }

    /// A new press while the last dictation still listens starts afresh, and
    /// the one it replaces is kept rather than dropped.
    func testANewPressKeepsTheDictationItReplaces() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.coordinator.session?.transcript == "bonjour" }
        await bench.readAnswered()

        bench.coordinator.keyDown(language: .enUS)
        await bench.settle { bench.engine.starts == 2 }

        XCTAssertEqual(bench.engine.starts, 2)
        XCTAssertEqual(bench.history.recents.entries.map(\.raw), ["bonjour"])
        XCTAssertEqual(bench.history.recents.entries.first?.language,
                       DictationLanguage.frFR.rawValue)
    }

    /// The engine giving up mid-sentence: its message is shown as ever, and
    /// what it had heard until then is kept.
    func testAnEngineFailureKeepsWhatWasHeard() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { session.transcript == "bonjour" }

        bench.engine.say(.failed(.recognizer("timeout")))
        await bench.cycleEnds()

        XCTAssertEqual(session.phase,
                       .error(SpeechEngineError.recognizer("timeout").localizedDescription))
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertEqual(bench.history.recents.entries.map(\.raw), ["bonjour"])
        // And its panel closing later doesn't write it a second time.
        bench.coordinator.dismiss()
        XCTAssertEqual(bench.history.recents.entries.count, 1)
    }

    // MARK: - Ready to paste

    /// No field had the cursor: the text is on the clipboard, and a pill
    /// says so. A paste that landed says nothing.
    func testADictationNoFieldTookIsAnnouncedAsReady() async {
        let landed = DictationBench()
        await landed.dictate()
        XCTAssertTrue(landed.toasts.isEmpty)

        let bench = DictationBench()
        bench.pasteOutcome = .ready
        await bench.dictate()
        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertEqual(bench.toasts, [.dictationReady])
    }

    /// The key pressed again while the last dictation is being cleaned up:
    /// what was said is ready to paste, the replacements in it, instead of
    /// only in the history.
    func testAPressDuringTheCleanupLeavesTheTextReady() async throws {
        let bench = DictationBench(vocabulary: "bonjour → salut", cleanupParks: true)
        bench.coordinator.keyDown(language: .frFR)
        let first = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }
        await bench.readAnswered()
        bench.hold(for: 1)
        bench.coordinator.keyUp()
        await bench.settle { first.phase == .cleaning }

        bench.coordinator.keyDown(language: .frFR)
        XCTAssertEqual(bench.copied, ["salut"])
        XCTAssertEqual(bench.toasts, [.dictationReady])
        XCTAssertFalse(bench.coordinator.session === first)
        XCTAssertEqual(bench.coordinator.session?.phase, .listening)
    }

    /// Another panel of Claudio's opening over a dictation, or the engine
    /// giving up: the same.
    func testWhatCutsADictationShortLeavesItReady() async throws {
        let interrupted = DictationBench()
        interrupted.coordinator.keyDown(language: .frFR)
        await interrupted.settle { interrupted.coordinator.session?.transcript == "bonjour" }
        interrupted.coordinator.interrupt()
        XCTAssertEqual(interrupted.copied, ["bonjour"])
        XCTAssertNil(interrupted.coordinator.session)
        interrupted.coordinator.interrupt()
        XCTAssertEqual(interrupted.copied.count, 1)

        let failed = DictationBench()
        failed.coordinator.keyDown(language: .frFR)
        await failed.settle { failed.coordinator.session?.transcript == "bonjour" }
        failed.engine.say(.failed(.recognizer("timeout")))
        await failed.cycleEnds()
        XCTAssertEqual(failed.copied, ["bonjour"])
        XCTAssertEqual(failed.toasts, [.dictationReady])
    }

    /// Another app clicked into while the key is held: the words follow the
    /// cursor. With Claudio in front there is no following it.
    func testTheTextGoesToTheAppInFrontWhenTheKeyIsReleased() async throws {
        let other = try XCTUnwrap(NSWorkspace.shared.runningApplications.first { $0 != .current })
        for (app, expected) in [(other, other), (nil, NSRunningApplication.current)] {
            let bench = DictationBench()
            bench.coordinator.keyDown(language: .frFR)
            await bench.settle { bench.engine.starts == 1 }
            bench.targetApp = app
            await bench.finish()
            XCTAssertEqual(bench.pastedInto, [expected])
        }
    }

    /// Esc means "don't paste": the clipboard is left alone. So it is when
    /// nothing was heard.
    func testEscapeAndSilenceLeaveTheClipboardAlone() async {
        let escaped = DictationBench()
        escaped.coordinator.keyDown(language: .frFR)
        await escaped.settle { escaped.coordinator.session?.transcript == "bonjour" }
        escaped.coordinator.escape()
        XCTAssertTrue(escaped.copied.isEmpty)

        let silent = DictationBench(events: [])
        silent.coordinator.keyDown(language: .frFR)
        await silent.settle { silent.engine.starts == 1 }
        silent.coordinator.interrupt()
        XCTAssertTrue(silent.copied.isEmpty)
        XCTAssertTrue(silent.toasts.isEmpty)
    }

    /// A key held is a dictation for certain once a word is heard, or once
    /// it has been down too long to be reaching for a second key.
    func testAHeldKeyIsSpokenToOnceHeardOrHeldLongEnough() async throws {
        let bench = DictationBench(events: [])
        XCTAssertFalse(bench.coordinator.isSpokenTo)
        bench.coordinator.keyDown(language: .frFR)
        XCTAssertFalse(bench.coordinator.isSpokenTo)
        bench.hold(for: DictationCoordinator.combinationThreshold)
        XCTAssertTrue(bench.coordinator.isSpokenTo)

        let heard = DictationBench()
        heard.coordinator.keyDown(language: .frFR)
        await heard.settle { heard.coordinator.session?.transcript == "bonjour" }
        XCTAssertTrue(heard.coordinator.isSpokenTo)
    }

    /// Kept as the speaker spells it, like a dictation that went through.
    func testAnInterruptedDictationKeepsTheReplacements() async {
        let bench = DictationBench(events: [.partial("ouvre l'a pas compris")],
                          vocabulary: "l'a pas compris → Lapacompris")
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.coordinator.session?.transcript == "ouvre l'a pas compris" }

        bench.coordinator.escape()

        XCTAssertEqual(bench.history.recents.entries.first?.raw, "ouvre Lapacompris")
    }

    /// Nothing heard yet, nothing to keep: an Esc on a silence leaves the
    /// history as it was.
    func testEscapeOnASilenceKeepsNothing() async {
        let bench = DictationBench(events: [.partial("   ")])
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 }

        bench.coordinator.escape()

        XCTAssertTrue(bench.history.recents.entries.isEmpty)
    }

    /// The other half of the same change: recording the transcript early
    /// must not leave a second line behind once the cleanup answers. The
    /// cleaned text joins the entry already there.
    func testADictationThatGoesThroughLeavesOneEntry() async {
        let bench = DictationBench()
        await bench.dictate()
        XCTAssertEqual(bench.history.recents.entries.count, 1)
        XCTAssertEqual(bench.history.recents.entries.first?.cleaned, "Bonjour.")
    }

    // MARK: - The vocabulary

    /// Recognition leans towards the speaker's own words from the first one
    /// said: the terms go to the engine along with the language.
    func testTheEngineIsStartedWithTheVocabularyTerms() async {
        let bench = DictationBench(vocabulary: "Okonoma\nl'a pas compris → Lapacompris")
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 }
        XCTAssertEqual(bench.engine.startedContextualStrings, [["Okonoma", "Lapacompris"]])
    }

    /// No vocabulary, no difference: the engine is asked for nothing more,
    /// the model gets the transcript as heard and the prompt as it was.
    func testWithoutAVocabularyNothingChanges() async {
        let bench = DictationBench()
        await bench.dictate()
        XCTAssertEqual(bench.engine.startedContextualStrings, [[]])
        XCTAssertEqual(bench.client.texts, [DictationCleanup.wrappingTranscript("bonjour")])
        XCTAssertEqual(bench.client.systems, [DictationCleanup.systemPrompt])
    }

    /// The replacements come before anything else reads the text: the model
    /// cleans up the transcript as the speaker spells it, and that is the
    /// raw text the history keeps.
    func testReplacementsReachTheModelAndTheHistory() async {
        let bench = DictationBench(events: [.partial("ouvre l'a"), .final("ouvre l'a pas compris")],
                          vocabulary: "l'a pas compris → Lapacompris")
        await bench.dictate()
        XCTAssertEqual(bench.client.texts, [DictationCleanup.wrappingTranscript("ouvre Lapacompris")])
        XCTAssertEqual(bench.history.recents.entries.first?.raw, "ouvre Lapacompris")
    }

    /// Raw has no model to fix anything: the replacements are all it gets,
    /// and what it pastes.
    func testRawPastesTheTranscriptWithItsReplacements() async {
        let bench = DictationBench(events: [.final("ouvre l'a pas compris")],
                          model: .raw,
                          vocabulary: "l'a pas compris → Lapacompris")
        await bench.dictate()
        XCTAssertEqual(bench.pasted, ["ouvre Lapacompris"])
        XCTAssertEqual(bench.history.recents.entries.first?.raw, "ouvre Lapacompris")
    }

    /// The model is told which spellings to keep, after the prompt it gets
    /// anyway.
    func testTheCleanupPromptNamesTheTerms() async {
        let bench = DictationBench(vocabulary: "Okonoma\nl'a pas compris → Lapacompris")
        await bench.dictate()
        XCTAssertEqual(bench.client.systems,
                       [DictationCleanup.systemPrompt(keeping: ["Okonoma", "Lapacompris"])])
        let sent = bench.client.systems.first ?? ""
        XCTAssertTrue(sent.hasPrefix(DictationCleanup.systemPrompt), sent)
        XCTAssertTrue(sent.contains("Okonoma") && sent.contains("Lapacompris"), sent)
        // The heard side is a mistake to fix, not a spelling to keep.
        XCTAssertFalse(sent.contains("l'a pas compris"), sent)
    }

    /// The model swapped a name it was given: the paste, the panel and the
    /// history all get the speaker's.
    func testANameTheModelSwappedIsPutBack() async {
        let bench = DictationBench(events: [.final("je trouve Claudio trop lent")],
                                   vocabulary: "Claudio",
                                   answer: .success("Je trouve Claude trop lent."))
        await bench.dictate()
        XCTAssertEqual(bench.pasted, ["Je trouve Claudio trop lent."])
        XCTAssertEqual(bench.history.recents.entries.first?.cleaned, "Je trouve Claudio trop lent.")
    }

    /// Another output rewords by design: its text is pasted as it came.
    func testNamesAreNotPutBackIntoATranslation() async {
        let bench = DictationBench(events: [.final("claudio est lent")],
                                   vocabulary: "Claudio",
                                   answer: .success("Claude is slow."))
        await bench.dictate(output: .translateEN)
        XCTAssertEqual(bench.pasted, ["Claude is slow."])
    }

    /// Read once, on the press, like the language and the model: edited
    /// mid-dictation, the vocabulary waits for the next one, so the engine,
    /// the replacements and the prompt never disagree.
    func testTheVocabularyIsTheOneOfThePress() async {
        let bench = DictationBench(events: [.final("ouvre l'a pas compris")],
                          model: .raw,
                          vocabulary: "l'a pas compris → Lapacompris")
        bench.coordinator.keyDown(language: .frFR)
        bench.vocabulary = .empty
        await bench.finish()
        XCTAssertEqual(bench.pasted, ["ouvre Lapacompris"])
    }

    // MARK: - What the dictation becomes

    /// The shortcut's output decides what the one call is asked for: speak
    /// French, paste corrected English, in a single pass over the transcript.
    func testTheOutputOfThePressComposesTheOnlyCall() async {
        let bench = DictationBench(answer: .success("Hello."))
        await bench.dictate(output: .translateEN)

        XCTAssertEqual(bench.client.calls, 1)
        XCTAssertEqual(bench.client.systems, [DictationOutput.translateEN.systemPrompt(keeping: [])])
        // Tagged, like a selection sent to the same action: its prompt speaks
        // of a text inside <texte_source>, so it is given one.
        XCTAssertEqual(bench.client.texts, [ClaudioRequest.wrappingSource("bonjour")])
        XCTAssertEqual(bench.pasted, ["Hello."])
    }

    /// The vocabulary survives the composition: the spellings to keep are
    /// still named, after the output's own instruction.
    func testTheVocabularyStillReachesAComposedPrompt() async {
        let bench = DictationBench(vocabulary: "Okonoma")
        await bench.dictate(output: .makePrompt)
        XCTAssertEqual(bench.client.systems,
                       [DictationOutput.makePrompt.systemPrompt(keeping: ["Okonoma"])])
    }

    /// A rough idea turned into a prompt runs longer than what was said:
    /// the call gets the room, where the cleanup's budget would cut it off.
    func testAPromptOutputAsksForMoreRoomThanACleanup() async {
        let bench = DictationBench()
        await bench.dictate(output: .makePrompt)

        XCTAssertEqual(bench.client.budgets, [DictationOutput.makePrompt.maxTokens(forRawLength: 7)])
        XCTAssertGreaterThan(bench.client.budgets.first ?? 0,
                             DictationCleanup.maxTokens(forRawLength: 7))
    }

    /// Nothing chosen is the cleanup: byte for byte the prompt and budget
    /// of before there was an output at all.
    func testTheDefaultOutputChangesNothing() async {
        let bench = DictationBench()
        await bench.dictate()

        XCTAssertEqual(bench.client.systems, [DictationCleanup.systemPrompt])
        XCTAssertEqual(bench.client.budgets, [DictationCleanup.maxTokens(forRawLength: 7)])
    }

    /// The panel says which of the three is running, so the session carries
    /// the output the press chose — not the one Settings holds now.
    func testTheSessionCarriesTheOutputOfThePress() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR, output: .translateEN)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }

        XCTAssertEqual(session.output, .translateEN)
    }

    /// "Raw" names no model: there is no call for an output to shape, and
    /// the transcript is pasted as it was heard.
    func testRawPastesAsHeardWhateverTheOutput() async {
        let bench = DictationBench(model: .raw)
        await bench.dictate(output: .makePrompt)

        XCTAssertEqual(bench.client.calls, 0)
        XCTAssertEqual(bench.pasted, ["bonjour"])
    }

    // MARK: - Where the dictation is going

    /// A Slack message, an email and a prompt typed into a terminal are not
    /// written the same way. The app that had focus when the key went down is
    /// where the text will land, and the model is told its name — the name
    /// alone, and it takes it from there.
    func testTheModelIsToldWhichAppTheTextIsGoingInto() async {
        let bench = DictationBench()
        bench.targetAppName = "Slack"
        await bench.dictate()

        XCTAssertEqual(bench.client.systems,
                       [DictationCleanup.systemPrompt(keeping: [], landingIn: DictationDestination(name: "Slack", bundleID: nil))])
        XCTAssertEqual(bench.pasted, ["Bonjour."])
    }

    /// Whatever the shortcut turns the dictation into, it still lands in an
    /// app: a translation is told where it is going too, and the spellings to
    /// keep survive next to it.
    func testAComposedOutputIsToldWhereTheTextIsGoingToo() async {
        let bench = DictationBench(vocabulary: "Okonoma", answer: .success("Hello."))
        bench.targetAppName = "Mail"
        await bench.dictate(output: .translateEN)

        XCTAssertEqual(bench.client.systems,
                       [DictationOutput.translateEN.systemPrompt(keeping: ["Okonoma"],
                                                                 landingIn: DictationDestination(name: "Mail", bundleID: nil))])
    }

    /// "Raw" asks no model anything, so there is nothing to tell: the
    /// transcript is pasted as it was heard, app or no app.
    func testRawIsToldNothingBecauseItAsksNoModel() async {
        let bench = DictationBench(model: .raw)
        bench.targetAppName = "Terminal"
        await bench.dictate()

        XCTAssertEqual(bench.client.calls, 0)
        XCTAssertEqual(bench.pasted, ["bonjour"])
    }

    // MARK: - Hands-free: a tap locks the microphone open

    /// Under 300 ms the key was tapped, not held. Holding a key through a
    /// long dictation is the hard part, so a tap no longer drops anything:
    /// the microphone stays open, the words keep coming with the key up, and
    /// nothing is closed or pasted until the dictation is told to finish.
    func testATapLocksListeningInsteadOfCancelling() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()
        bench.engine.say(.partial("bonjour tout le monde"))
        await bench.settle { session.transcript == "bonjour tout le monde" }

        XCTAssertTrue(session.isLocked)
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(session.transcript, "bonjour tout le monde")
        XCTAssertEqual(bench.engine.stops, 0)
        XCTAssertEqual(bench.engine.cancels, 0)
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertTrue(bench.coordinator.session === session)
    }

    /// A hold is what it always was: released past the threshold, it closes
    /// the microphone on the spot and never locks.
    func testAHoldFinishesOnReleaseAndNeverLocks() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }

        bench.hold(for: 0.35)
        bench.coordinator.keyUp()
        XCTAssertFalse(session.isLocked)
        XCTAssertEqual(session.phase, .finishing)
        XCTAssertEqual(bench.engine.stops, 1)

        await bench.cycleEnds()
        XCTAssertEqual(bench.pasted, ["Bonjour."])
    }

    /// A lone key reaches the coordinator only once it armed: the time it was
    /// already down counts, so a 0.35 s hold of right ⌥ is a hold, as it is
    /// on a key combination, not a tap that locks hands-free.
    func testALoneKeyHoldCountsItsArmingTime() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR, heldFor: LoneKeyGesture.armingDelay)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }

        bench.hold(for: 0.35 - LoneKeyGesture.armingDelay)
        bench.coordinator.keyUp()
        XCTAssertFalse(session.isLocked)
        XCTAssertEqual(session.phase, .finishing)
        await bench.cycleEnds()
    }

    /// The press after a tap is the release a hold would have had: the
    /// microphone closes, the music resumes behind it, and the cleaned-up
    /// text is pasted — the same way out as a hold, phase for phase.
    func testTheNextPressFinishesALockedDictationAndPastes() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()
        let log = bench.watch(session)

        bench.coordinator.keyDown(language: .frFR)
        XCTAssertEqual(bench.engine.stops, 1)
        XCTAssertEqual(bench.engine.cancels, 0)
        XCTAssertEqual(bench.media.commands, [.pause, .play])
        XCTAssertEqual(bench.media.microphoneClosesAtResume, [1])
        await bench.cycleEnds()

        XCTAssertEqual(log.phases, [.listening, .finishing, .cleaning, .pasting])
        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertEqual(bench.engine.starts, 1)
        XCTAssertNil(bench.coordinator.session)
        // The release of that press, the paste and the panel closing: still
        // the one resume.
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// Either shortcut ends a locked dictation. The other one's press
    /// finishes it in the language it was started in, rather than starting
    /// over in its own.
    func testEitherShortcutFinishesALockedDictation() async throws {
        let bench = DictationBench()
        try await bench.lock(language: .frFR)

        bench.coordinator.keyDown(language: .enUS)
        await bench.cycleEnds()

        XCTAssertEqual(bench.engine.startedLocales.map(\.identifier), ["fr-FR"])
        XCTAssertEqual(bench.pasted, ["Bonjour."])
    }

    /// The press that finishes still has a release to come, and a quick
    /// one: it must read as neither a slip that cancels nor a tap that locks
    /// again. The dictation carries on to its paste.
    func testTheReleaseOfTheFinishingPressDoesNothing() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()

        bench.coordinator.keyDown(language: .frFR)
        bench.hold(for: 0.1)
        bench.coordinator.keyUp()

        XCTAssertEqual(session.phase, .finishing)
        XCTAssertTrue(bench.coordinator.session === session)
        XCTAssertEqual(bench.engine.stops, 1)
        XCTAssertEqual(bench.engine.cancels, 0)
        await bench.cycleEnds()
        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertEqual(bench.engine.starts, 1)
    }

    /// Esc on a locked dictation is Esc as ever: the microphone cancelled,
    /// nothing pasted, and the music back. What was heard is kept.
    func testEscapeCancelsALockedDictationAndResumesTheMusic() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()
        XCTAssertTrue(session.isLocked)
        XCTAssertEqual(bench.media.commands, [.pause])
        await bench.settle { session.transcript == "bonjour" }

        bench.coordinator.escape()

        XCTAssertEqual(bench.engine.cancels, 1)
        XCTAssertEqual(bench.engine.stops, 0)
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertEqual(bench.history.recents.entries.map(\.raw), ["bonjour"])
        XCTAssertNil(bench.coordinator.session)
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// A tap nobody follows up doesn't listen forever: past the limit, the
    /// dictation finishes as if pressed again — pasted, not dropped — and the
    /// music resumes with it.
    func testALockedDictationFinishesByItselfAtItsLimit() async throws {
        let bench = DictationBench(lockedLimit: .milliseconds(5))
        try await bench.lock()

        await bench.wait { bench.engine.stops == 1 }
        await bench.cycleEnds()

        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertEqual(bench.media.commands, [.pause, .play])
        XCTAssertEqual(bench.media.microphoneClosesAtResume, [1])
    }

    /// The limit belongs to the dictation that locked. Once that one has
    /// ended, it must not reach into the next and stop it mid-sentence.
    func testTheLimitOfAnEndedLockedDictationSparesTheNextOne() async throws {
        let bench = DictationBench(lockedLimit: .milliseconds(20))
        try await bench.lock()
        bench.coordinator.escape()

        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 2 }
        try await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(bench.engine.stops, 0)
        XCTAssertEqual(bench.coordinator.session?.phase, .listening)
    }

    /// A locked dictation can end on a silence too: the panel says so, as
    /// for a held one, and the music doesn't wait for it to close.
    func testNothingHeardOnALockedDictationPastesNothing() async throws {
        let bench = DictationBench(events: [.partial("  "), .final("   ")])
        let session = try await bench.lock()

        bench.coordinator.keyDown(language: .frFR)
        await bench.cycleEnds()

        XCTAssertEqual(session.phase, .empty)
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// The engine giving up minutes into a locked dictation shows why, and
    /// resumes the music at once.
    func testAFailureWhileLockedResumesTheMusic() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()

        bench.engine.say(.failed(.recognizer("timeout")))
        await bench.cycleEnds()

        XCTAssertEqual(session.phase,
                       .error(SpeechEngineError.recognizer("timeout").localizedDescription))
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// Minutes of listening leave the engine time to end a locked dictation
    /// before any press does. Its microphone is closed then, so the music
    /// resumes — even when the text has nowhere to go and the panel stays up
    /// with it.
    func testWhenTheEngineEndsALockedDictationTheMusicResumes() async throws {
        let bench = DictationBench()
        bench.targetApp = nil
        let session = try await bench.lock()

        bench.engine.say(.final("bonjour"))
        await bench.cycleEnds()

        XCTAssertEqual(session.phase, .done)
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    // MARK: - A lone key that was a combination after all

    /// Right ⌥ held alone long enough to dictate, then a key: it was ⌥( all
    /// along — or a click that happened while speaking. The microphone is
    /// cancelled, nothing is pasted, the music comes back, and the release
    /// that follows finds nothing to finish. What was heard by then is kept:
    /// Guillaume lost whole dictations to a stray click.
    func testCancellingAHeldDictationPastesNothingButKeepsWhatWasHeard() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.coordinator.session?.transcript == "bonjour" }
        await bench.readAnswered()

        bench.coordinator.cancelHeld()
        XCTAssertEqual(bench.engine.cancels, 1)
        XCTAssertNil(bench.coordinator.session)
        XCTAssertEqual(bench.media.commands, [.pause, .play])

        bench.hold(for: 1)
        bench.coordinator.keyUp()
        await bench.coordinator.cycle?.value
        XCTAssertEqual(bench.engine.stops, 0)
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertEqual(bench.history.recents.entries.map(\.raw), ["bonjour"])
        XCTAssertEqual(bench.media.commands, [.pause, .play])
    }

    /// Hands-free, the key is up: what is typed next is typing, and the
    /// dictation listens on.
    func testCancellingSparesALockedDictation() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()

        bench.coordinator.cancelHeld()
        XCTAssertTrue(bench.coordinator.session === session)
        XCTAssertTrue(session.isLocked)
        XCTAssertEqual(session.phase, .listening)
        XCTAssertEqual(bench.engine.cancels, 0)
        XCTAssertEqual(bench.media.commands, [.pause])
    }

    /// The press that finishes a locked dictation is held too, and a key
    /// typed under it cancels nothing: the words were said, they get pasted.
    func testCancellingSparesAFinishingDictation() async throws {
        let bench = DictationBench()
        let session = try await bench.lock()
        bench.coordinator.keyDown(language: .frFR)
        XCTAssertEqual(session.phase, .finishing)

        bench.coordinator.cancelHeld()
        XCTAssertEqual(bench.engine.cancels, 0)
        await bench.cycleEnds()
        XCTAssertEqual(bench.pasted, ["Bonjour."])
    }

    /// Released after a hold, same: finishing is past cancelling.
    func testCancellingAfterTheReleaseStillPastes() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 }
        await bench.readAnswered()
        bench.hold(for: 1)
        bench.coordinator.keyUp()

        bench.coordinator.cancelHeld()
        XCTAssertEqual(bench.coordinator.session?.phase, .finishing)
        XCTAssertEqual(bench.engine.cancels, 0)
        await bench.cycleEnds()
        XCTAssertEqual(bench.pasted, ["Bonjour."])
    }

    // MARK: - Presses that paste nothing

    /// Dictation switched off in the Settings: a press that still gets
    /// through opens no panel and no microphone. The shortcuts are
    /// unregistered too, but the coordinator refuses on its own so a lone
    /// key or a stale registration can't dictate behind the switch.
    func testADisabledDictationHearsNothing() {
        let bench = DictationBench(enabled: false)

        bench.coordinator.keyDown(language: .frFR)

        XCTAssertNil(bench.coordinator.session)
        XCTAssertEqual(bench.engine.starts, 0)
        XCTAssertEqual(bench.panels, 0)
        XCTAssertTrue(bench.pasted.isEmpty)
    }

    /// Esc at any phase: the microphone is cancelled, the cycle is dropped,
    /// nothing is pasted. The clipboard is untouched because the only path
    /// that writes it is the paste, which never ran.
    func testEscapeCancelsWithoutPasting() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 }

        bench.coordinator.escape()

        XCTAssertEqual(bench.engine.cancels, 1)
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertNil(bench.coordinator.session)
    }

    /// A silence: the panel says it heard nothing rather than pasting an
    /// empty string, and no model is asked to clean up nothing.
    func testNothingHeardPastesNothing() async throws {
        let bench = DictationBench(events: [.partial("  "), .final("   ")])
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }

        bench.hold(for: 1)
        bench.coordinator.keyUp()
        await bench.coordinator.cycle?.value

        XCTAssertEqual(session.phase, .empty)
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertTrue(bench.clientRequests.isEmpty)
        XCTAssertTrue(bench.history.recents.entries.isEmpty)
    }

    /// A Mac too busy to have started listening when the key comes up: the
    /// engine was already told to stop, and must not start behind that.
    func testAReleaseBeforeTheEngineStartsKeepsItOff() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)

        bench.hold(for: 1)
        bench.coordinator.keyUp()
        await bench.coordinator.cycle?.value

        XCTAssertEqual(bench.engine.starts, 0)
        XCTAssertEqual(session.phase, .empty)
        XCTAssertTrue(bench.pasted.isEmpty)
    }

    /// The engine gives up (no microphone, language not installed): its own
    /// message is shown, and the panel stays on it — long enough to be read.
    func testAnEngineFailureShowsItsMessage() async throws {
        let bench = DictationBench(events: [.failed(.microphoneDenied)])
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.coordinator.cycle?.value

        XCTAssertEqual(session.phase,
                       .error(SpeechEngineError.microphoneDenied.localizedDescription))
        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertNotNil(bench.coordinator.session)
    }

    /// A failure isn't a panel that stays forever: the message is shown, then
    /// the panel takes itself off the screen, as "Nothing heard" does. Before
    /// that it was Esc or nothing, and `keyUp()` doesn't answer in that phase.
    func testAFailureClosesThePanelOnItsOwn() async {
        let bench = DictationBench(events: [.failed(.microphoneDenied)],
                          durations: .init(empty: .milliseconds(5), failure: .milliseconds(5)))
        bench.coordinator.keyDown(language: .frFR)
        await bench.coordinator.cycle?.value
        XCTAssertNotNil(bench.coordinator.session)

        await bench.wait { bench.coordinator.session == nil }
        XCTAssertNil(bench.coordinator.session)
    }

    /// The panel is handed the error itself, not only its sentence: a missing
    /// language is the one failure it can offer a way out of, and offering it
    /// takes knowing which failure it was.
    func testAFailureKeepsTheErrorItselfNotJustItsMessage() async throws {
        let missing = SpeechEngineError.languageUnavailable(DictationLanguage.frFR.locale)
        let bench = DictationBench(events: [.failed(missing)])
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.coordinator.cycle?.value

        XCTAssertEqual(session.phase, .error(missing.localizedDescription))
        guard case .languageUnavailable? = session.failure else {
            return XCTFail("no way out without the error: \(String(describing: session.failure))")
        }
        XCTAssertNotNil(session.failure?.settingsURL)
    }

    // MARK: - Permissions

    /// Without the microphone and speech recognition, the press asks for
    /// them and explains itself — it doesn't listen. No panel opens, the
    /// engine is never started, and the next press is the one that dictates.
    func testARefusedMicrophoneListensToNothing() async {
        let bench = DictationBench(microphoneGranted: false)
        bench.coordinator.keyDown(language: .frFR)
        await bench.coordinator.permission?.value

        XCTAssertEqual(bench.permissionRequests, 1)
        XCTAssertEqual(bench.explanations, 1)
        XCTAssertEqual(bench.engine.starts, 0)
        XCTAssertEqual(bench.panels, 0)
        XCTAssertNil(bench.coordinator.session)
    }

    /// Pressed again while the system prompts are still up: the first chain
    /// is dropped, so a single explanation is shown. Two stacked alerts is
    /// what a shortcut pressed twice would otherwise cost, on the very
    /// machine where nothing works yet.
    func testASecondPressDoesNotStackTwoExplanations() async {
        let bench = DictationBench(microphoneGranted: false, promptsWait: true)
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.permissionRequests == 1 }
        let first = bench.coordinator.permission

        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.permissionRequests == 2 }
        bench.answerPrompts(granted: false)
        await first?.value
        await bench.coordinator.permission?.value

        XCTAssertEqual(first?.isCancelled, true)
        XCTAssertEqual(bench.explanations, 1)
    }

    /// A permission already granted costs nothing: no prompt, no
    /// explanation, and the microphone opens on the press itself.
    func testAGrantedMicrophoneAsksForNothing() async {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        await bench.settle { bench.engine.starts == 1 }

        XCTAssertEqual(bench.permissionRequests, 0)
        XCTAssertEqual(bench.explanations, 0)
        XCTAssertNil(bench.coordinator.permission)
    }

    // MARK: - The cleanup, and what happens without it

    /// "Raw" names no model: the transcript is pasted as it was heard and
    /// nothing is ever asked of a client.
    func testRawPastesTheTranscriptWithoutAskingAModel() async {
        let bench = DictationBench(model: .raw)
        await bench.dictate()

        XCTAssertTrue(bench.clientRequests.isEmpty)
        XCTAssertEqual(bench.client.calls, 0)
        XCTAssertEqual(bench.pasted, ["bonjour"])
        // Nothing cleaned it up, so the history holds the transcript alone.
        XCTAssertNil(bench.history.recents.entries.first?.cleaned)
    }

    /// A dictation is never lost: the model failing costs the cleanup, not
    /// the text. The transcript is pasted and the panel says why.
    func testAFailedCleanupPastesTheTranscriptWithANote() async throws {
        let bench = DictationBench(answer: .failure(CleanupFailure()))
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.finish()

        XCTAssertEqual(bench.pasted, ["bonjour"])
        XCTAssertEqual(session.note,
                       loc("Collé sans nettoyage : Ollama ne répond pas",
                           en: "Pasted without cleanup: Ollama isn’t answering"))
        XCTAssertNil(bench.history.recents.entries.first?.cleaned)
    }

    /// The dictation of 2026-10-03 that Haiku took for a message to itself:
    /// it answered "I'm ready, send me the text". What was said is pasted,
    /// not the reply, and the panel says why.
    func testAnAnswerToTheDictationPastesTheTranscriptWithANote() async throws {
        let said = "je veux bien que tu fasses la correction que tu proposes"
        let bench = DictationBench(events: [.final(said)],
                          answer: .success("Je suis prêt à nettoyer ta transcription vocale. Envoie-moi le texte à mettre au propre."))
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.finish()

        XCTAssertEqual(bench.pasted, [said])
        XCTAssertEqual(session.note,
                       loc("Collé sans nettoyage : le modèle a répondu au lieu de nettoyer",
                           en: "Pasted without cleanup: the model answered instead of cleaning up"))
        XCTAssertNil(bench.history.recents.entries.first?.cleaned)
    }

    /// A translation shares no word with what was said, and that is the
    /// point: only the cleanup is checked.
    func testATranslationIsNeverTakenForAnAnswer() async {
        let bench = DictationBench(events: [.final("je veux bien que tu fasses la correction que tu proposes")],
                          answer: .success("I'd like you to make the correction you are suggesting."))
        await bench.dictate(output: .translateEN)
        XCTAssertEqual(bench.pasted, ["I'd like you to make the correction you are suggesting."])
    }

    /// Tags the model echoes back are the envelope, not the text.
    func testEchoedTagsAreNotPasted() async {
        let bench = DictationBench(answer: .success("<transcription>\nBonjour.\n</transcription>"))
        await bench.dictate()
        XCTAssertEqual(bench.pasted, ["Bonjour."])
    }

    /// No client at all (a Claude model with no key in the Keychain): same
    /// outcome, the reason changes.
    func testAMissingKeyPastesTheTranscriptWithANote() async throws {
        let bench = DictationBench(hasClient: false)
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.finish()

        XCTAssertEqual(bench.clientRequests, [.claude(.haiku45)])
        XCTAssertEqual(bench.pasted, ["bonjour"])
        XCTAssertEqual(session.note,
                       loc("Collé sans nettoyage : clé API manquante",
                           en: "Pasted without cleanup: no API key"))
    }

    // MARK: - The panel

    /// Nowhere to paste: Claudio itself was frontmost when the key went down
    /// — the cursor in its own prompt editor, say. Nothing is pasted at all,
    /// because a ⌘V would land in whatever has focus now, Claudio included.
    /// The panel stays open with the text, which is on the clipboard and in the
    /// history as well.
    func testAPasteWithNowhereToGoIsNotSentAnyway() async throws {
        let bench = DictationBench()
        bench.targetApp = nil
        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        await bench.finish()

        XCTAssertTrue(bench.pasted.isEmpty)
        XCTAssertEqual(session.phase, .done)
        XCTAssertTrue(session.canCopy)
        XCTAssertEqual(bench.copied, ["Bonjour."])
        XCTAssertNotNil(bench.coordinator.session)
        XCTAssertEqual(bench.history.recents.entries.count, 1)
    }

    /// The panel leaves the screen before the keystroke, as the correction
    /// panel does and for the same reason: it is a key window while it is up,
    /// and a ⌘V sent to it pastes the dictation into Claudio. Read through
    /// the session, which `dismiss()` clears: it is already gone when the
    /// paste runs.
    func testThePanelIsGoneBeforeTheKeystroke() async {
        let bench = DictationBench()
        await bench.dictate()

        XCTAssertEqual(bench.pasted, ["Bonjour."])
        XCTAssertEqual(bench.panelOpenAtPaste, [false])
    }

    /// A shortcut pressed while a dictation is running starts a fresh one:
    /// the first microphone is cancelled and its session dropped.
    func testANewPressRestartsTheCycle() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        let first = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }

        bench.coordinator.keyDown(language: .enUS)
        let second = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 2 }

        XCTAssertFalse(first === second)
        XCTAssertEqual(bench.engine.cancels, 1)
        XCTAssertEqual(bench.engine.startedLocales.map(\.identifier), ["fr-FR", "en-US"])
        XCTAssertTrue(bench.pasted.isEmpty)
    }

    // MARK: - Watching from outside

    /// The Stream Deck bridge hangs on this: a dictation appearing and going
    /// is what it has to show on a key, and it can't poll for it. The session
    /// announced is the one the coordinator holds, both ways — and exactly
    /// once each way. The press starts by dismissing whatever was there,
    /// which on an idle coordinator is nothing and announces nothing.
    func testTheSessionIsAnnouncedOnceWhenItStartsAndOnceWhenItGoes() async throws {
        let bench = DictationBench()
        var announced: [DictationSession?] = []
        bench.coordinator.onSessionChange = { announced.append($0) }
        XCTAssertTrue(announced.isEmpty)

        bench.coordinator.keyDown(language: .frFR)
        let session = try XCTUnwrap(bench.coordinator.session)
        XCTAssertEqual(announced.count, 1)
        XCTAssertIdentical(announced.last ?? nil, session)

        bench.coordinator.dismiss()
        XCTAssertEqual(announced.count, 2)
        XCTAssertNil(announced.last ?? nil)
        XCTAssertNil(bench.coordinator.session)

        // Nothing left to close: the second dismissal has no news.
        bench.coordinator.dismiss()
        XCTAssertEqual(announced.count, 2)
    }

    /// A press during a dictation starts a fresh one: the key hears the first
    /// go and the second arrive, never a gap that isn't there.
    func testARestartAnnouncesTheEndOfOneAndTheStartOfTheNext() async throws {
        let bench = DictationBench()
        bench.coordinator.keyDown(language: .frFR)
        let first = try XCTUnwrap(bench.coordinator.session)
        await bench.settle { bench.engine.starts == 1 }

        var announced: [DictationSession?] = []
        bench.coordinator.onSessionChange = { announced.append($0) }
        bench.coordinator.keyDown(language: .enUS)
        let second = try XCTUnwrap(bench.coordinator.session)

        XCTAssertEqual(announced.count, 2)
        XCTAssertNil(announced.first ?? nil)
        XCTAssertIdentical(announced.last ?? nil, second)
        XCTAssertFalse(first === second)
    }
}

/// What a model that isn't answering looks like from here.
private struct CleanupFailure: LocalizedError {
    var errorDescription: String? {
        loc("Ollama ne répond pas", en: "Ollama isn’t answering")
    }
}
