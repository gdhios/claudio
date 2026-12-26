import AppKit
import Combine
import XCTest
@testable import Claudio

// MARK: - The bench

/// One coordinator and the fakes it was built with, plus what a test needs
/// to drive it: a clock it moves by hand, and the texts the paste received.
@MainActor
final class DictationBench: AsyncWaiting {
    let engine: FakeSpeechEngine
    let client: FakeTextStreamClient
    let history: DictationHistory
    /// Built in `init` and never cleared: the tests see it as what it is.
    var coordinator: DictationCoordinator { built }
    private var built: DictationCoordinator!

    /// Every text the paste was handed, in order.
    var pasted: [String] = []
    /// The app each of them went to.
    private(set) var pastedInto: [NSRunningApplication?] = []
    /// What the next paste comes to: taken by a field, unless a test says no
    /// field had the cursor.
    var pasteOutcome = PasteOutcome.taken
    /// Every text left on the clipboard rather than pasted, in order.
    private(set) var copied: [String] = []
    /// Whether a dictation was still on screen each time the paste ran: the
    /// panel has to be gone before the keystroke.
    var panelOpenAtPaste: [Bool] = []
    /// The app that had focus when the key went down, `nil` when Claudio
    /// itself did and there is nowhere to paste.
    var targetApp: NSRunningApplication? = .current
    /// That app's name, as the cleanup will be told it. `nil` by default —
    /// an app macOS names nothing — so every other test here reads the prompt
    /// of before there was a destination.
    var targetAppName: String?
    /// Every model a client was asked for: empty proves nothing was asked.
    var clientRequests: [ModelChoice] = []
    /// What the settings hold right now. Changing it mid-dictation is how a
    /// test proves the press already read it.
    var vocabulary: DictationVocabulary
    /// The words the spelling dictionaries don't have.
    var unknownWords: [String] = []
    /// Whether the microphone and speech recognition are already granted.
    let microphoneGranted: Bool
    /// How many times the system prompts were asked for, and how many times
    /// the explanation replaced them.
    var permissionRequests = 0
    var explanations = 0
    /// How many panels were put on screen: nothing is heard without one.
    var panels = 0
    /// Every toast shown under the menu bar, in order.
    private(set) var toasts: [ToastMessage] = []
    /// What plays on the Mac, and the pauser the coordinator tells about
    /// each listening: the commands land in the first, the read under way is
    /// the second's.
    let media: FakeMediaPlayback
    let pauser: MediaPauser

    private var clock = Date(timeIntervalSinceReferenceDate: 800_000_000)
    /// The prompts still waiting for an answer, when the bench holds them
    /// open: that's a press landing while macOS asks for the microphone.
    private var pendingPrompts: [CheckedContinuation<Bool, Never>] = []

    init(events: [TranscriptEvent] = [.partial("bon"), .partial("bonjour"), .final("bonjour")],
         model: ModelChoice = .claude(.haiku45),
         vocabulary: String = "",
         answer: Result<String, Error> = .success("Bonjour."),
         hasClient: Bool = true,
         microphoneGranted: Bool = true,
         promptsWait: Bool = false,
         playing: Bool = true,
         readsWait: Bool = false,
         pausesMedia: Bool = true,
         enabled: Bool = true,
         durations: PanelMessageDurations = .standard,
         lockedLimit: Duration = DictationCoordinator.longestLockedDictation,
         cleanupParks: Bool = false) {
        self.microphoneGranted = microphoneGranted
        self.vocabulary = DictationVocabulary(parsing: vocabulary)
        let engine = FakeSpeechEngine(events)
        self.engine = engine
        client = FakeTextStreamClient(answer, parks: cleanupParks)
        let media = FakeMediaPlayback(playing: playing, readsWait: readsWait)
        media.microphoneCloses = { engine.stops + engine.cancels }
        self.media = media
        pauser = MediaPauser(playback: media.playback)
        history = DictationHistory(
            defaults: InMemoryDefaults()
        )
        let client = self.client
        built = DictationCoordinator(
            engine: engine,
            model: { model },
            vocabulary: { [weak self] in self?.vocabulary ?? .empty },
            client: { [weak self] choice in
                self?.clientRequests.append(choice)
                return hasClient ? client : nil
            },
            pasting: PasteService(
                isAllowed: { true },
                capture: { [weak self] in
                    PasteTarget(app: self?.targetApp, clipboard: nil, appName: self?.targetAppName)
                },
                paste: { [weak self] text, target in
                    guard let self else { return .taken }
                    pasted.append(text)
                    pastedInto.append(target.app)
                    panelOpenAtPaste.append(coordinator.session != nil)
                    return pasteOutcome
                },
                copy: { [weak self] in self?.copied.append($0) }
            ),
            microphone: MicrophoneGate(
                isGranted: { [weak self] in self?.microphoneGranted ?? false },
                request: { [weak self] in
                    guard let self else { return false }
                    permissionRequests += 1
                    guard promptsWait else { return microphoneGranted }
                    return await withCheckedContinuation { pendingPrompts.append($0) }
                },
                showExplanation: { [weak self] in self?.explanations += 1 }
            ),
            panel: { [weak self] _, _ in
                self?.panels += 1
                return nil
            },
            history: history,
            pauser: pauser,
            pausesMedia: { pausesMedia },
            isEnabled: { enabled },
            notify: { [weak self] in self?.toasts.append($0) },
            durations: durations,
            lockedLimit: lockedLimit,
            now: { [weak self] in self?.clock ?? .distantPast },
            isUnknown: { [weak self] word, _ in self?.unknownWords.contains(word) ?? false }
        )
    }

    /// Answers every system prompt still open, as macOS does when the user
    /// finally clicks.
    func answerPrompts(granted: Bool) {
        let waiting = pendingPrompts
        pendingPrompts = []
        for prompt in waiting { prompt.resume(returning: granted) }
    }

    /// Moves the clock forward: that's how long the key stayed down.
    func hold(for seconds: TimeInterval) { clock += seconds }

    /// A full dictation: press, speak, release, and wait for the text to land.
    func dictate(language: DictationLanguage = .frFR,
                 output: DictationOutput = .cleanup) async {
        coordinator.keyDown(language: language, output: output)
        await finish()
    }

    /// A tap: the key down, the engine started, and the key up again before
    /// the threshold. Hands back the dictation it locked.
    @discardableResult
    func lock(language: DictationLanguage = .frFR) async throws -> DictationSession {
        let starts = engine.starts
        coordinator.keyDown(language: language)
        let session = try XCTUnwrap(coordinator.session)
        await settle { engine.starts == starts + 1 }
        await readAnswered()
        hold(for: 0.1)
        coordinator.keyUp()
        return session
    }

    /// Waits for the cycle under way to end, or fails its test.
    func cycleEnds(file: StaticString = #filePath, line: UInt = #line) async {
        await ends(coordinator.cycle, "the dictation never finished", file: file, line: line)
    }

    /// Releases a press already under way and waits for the cycle to end.
    func finish() async {
        await settle { engine.starts == 1 }
        await readAnswered()
        hold(for: 1)
        coordinator.keyUp()
        await coordinator.cycle?.value
    }

    /// Lets the press's read answer, as it does within a real hold — unless
    /// the test answers it by hand.
    func readAnswered() async {
        guard !media.readsWait else { return }
        await pauser.read?.value
    }

    /// Records every phase the session goes through, in order.
    func watch(_ session: DictationSession) -> PhaseLog {
        let log = PhaseLog()
        log.subscription = session.$phase.sink { log.phases.append($0) }
        return log
    }
}

final class PhaseLog {
    var phases: [DictationSession.Phase] = []
    var subscription: AnyCancellable?
}
