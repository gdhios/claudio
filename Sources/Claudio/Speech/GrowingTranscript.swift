import Foundation

/// The text of a recording that is still growing, by an engine that only
/// reads whole recordings: it is read again from the start of the current
/// stretch each time, and what lies before the last cut is never touched
/// again.
actor GrowingTranscript {
    /// Under this, a stretch says nothing worth showing yet.
    private static let shortest = HeardSpeech.rate / 2
    /// The engine refuses less than a third of a second and guesses badly
    /// under a second: silence makes up the difference.
    private static let padded = HeardSpeech.rate

    private let speech: HeardSpeech
    private let transcribe: @Sendable ([Float]) async throws -> String
    private var settled: [String] = []
    private var start = 0
    /// The last reading of the current stretch, and how much of it it had.
    private var last = (count: 0, text: "")

    init(speech: HeardSpeech, transcribe: @escaping @Sendable ([Float]) async throws -> String) {
        self.speech = speech
        self.transcribe = transcribe
    }

    /// The whole text so far, `nil` when there is nothing new to read.
    func read() async throws -> String? {
        var stretch = speech.samples(from: start)
        guard stretch.count >= Self.shortest, stretch.count > last.count else { return nil }
        if let cut = SpeechPause.cut(in: stretch) {
            let text = try await text(of: Array(stretch[..<cut]))
            settled.append(text)
            start += cut
            last = (0, "")
            stretch = Array(stretch[cut...])
        }
        last = (stretch.count, try await text(of: stretch))
        return joined(with: last.text)
    }

    /// The text of all that was heard, once the microphone is closed.
    ///
    /// The engine may read the same words differently a quarter of a second
    /// later: "On se voit", on screen, was pasted "On revoit". So what was
    /// shown stays unless something was said after it.
    func finish() async throws -> String {
        let stretch = speech.samples(from: start)
        let since = Array(stretch[min(last.count, stretch.count)...])
        guard !last.text.isEmpty else { return joined(with: try await text(of: stretch)) }
        guard SpeechPause.hasVoice(since) else { return joined(with: last.text) }
        let text = try await text(of: stretch)
        // Too low for this voice to be sure of it: another last word proves
        // there was more, the same one that it is all read again.
        if SpeechPause.isQuiet(since, for: stretch), lastWord(text) == lastWord(last.text) {
            return joined(with: last.text)
        }
        return joined(with: text)
    }

    private func lastWord(_ text: String) -> String? { CleanupPlausibility.words(in: text).last }

    private func text(of samples: [Float]) async throws -> String {
        guard SpeechPause.hasVoice(samples) else { return "" }
        let missing = max(0, Self.padded - samples.count)
        return try await transcribe(samples + [Float](repeating: 0, count: missing))
    }

    private func joined(with last: String) -> String {
        (settled + [last]).filter { !$0.isEmpty }.joined(separator: " ")
    }
}
