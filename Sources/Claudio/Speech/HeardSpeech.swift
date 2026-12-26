import AVFoundation

/// Everything the microphone heard since the dictation started: one channel
/// at 16 kHz, written by the tap and read by the transcription.
final class HeardSpeech: @unchecked Sendable {
    static let rate = 16_000
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(rate),
                                      channels: 1, interleaved: false)

    private let lock = NSLock()
    private var samples: [Float] = []

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        append(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
    }

    func append(_ more: [Float]) { lock.withLock { samples += more } }

    func samples(from start: Int) -> [Float] { lock.withLock { Array(samples[min(start, samples.count)...]) } }
}

/// Where a recording can be cut: in a pause, once it is long enough for the
/// cut to be worth it. A pure value, tested without a microphone.
enum SpeechPause {
    /// One measure of loudness every tenth of a second.
    static let window = HeardSpeech.rate / 10
    /// A recording is left whole up to here: the engine reads a sentence
    /// better with what surrounds it.
    static let shortest = 20 * HeardSpeech.rate
    /// Past this it is cut anyway, at its quietest: reading it again and
    /// again from the start would end up slower than the voice.
    static let longest = 40 * HeardSpeech.rate
    /// How many quiet measures in a row make a pause between two sentences.
    static let quietWindows = 7
    /// Under this loudness, on `AudioLevel`'s scale, nobody is speaking.
    private static let silence: Float = 0.05

    /// Whether there is a voice in there at all: asked to transcribe a
    /// silence, a model makes words up.
    static func hasVoice(_ samples: [Float]) -> Bool { levels(of: samples).contains { $0 > silence } }

    /// Whether `samples` are low enough to be a pause for the voice heard in
    /// `whole`: a breath, a key coming up.
    static func isQuiet(_ samples: [Float], for whole: [Float]) -> Bool {
        let quiet = quiet(in: levels(of: whole))
        return levels(of: samples).allSatisfy { $0 <= quiet }
    }

    /// Quiet for this voice in this room, rather than in absolute.
    private static func quiet(in levels: [Float]) -> Float { max(silence, (levels.max() ?? 0) * 0.35) }

    /// Where to cut, in samples: the middle of the last pause.
    static func cut(in samples: [Float]) -> Int? {
        guard samples.count >= shortest else { return nil }
        let levels = levels(of: samples)
        let quiet = quiet(in: levels)
        var run = 0
        // The last windows are still being spoken: a pause ends before them.
        for index in levels.indices.reversed() {
            run = levels[index] <= quiet ? run + 1 : 0
            if run == quietWindows, index * window >= shortest / 2 { return (index + quietWindows / 2) * window }
        }
        guard samples.count >= longest else { return nil }
        let tail = levels.indices.suffix(100).dropLast(5)
        return tail.min { levels[$0] < levels[$1] }.map { $0 * window + window / 2 }
    }

    private static func levels(of samples: [Float]) -> [Float] {
        samples.withUnsafeBufferPointer { all in
            stride(from: 0, to: all.count, by: window).map { start in
                AudioLevel.level(of: UnsafeBufferPointer(rebasing: all[start..<min(start + window, all.count)]))
            }
        }
    }
}
