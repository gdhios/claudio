import AVFoundation
import Foundation

/// The Parakeet path of a dictation: the microphone fills a recording, read
/// again several times a second while the key is held, and one last time
/// when it comes up.
extension SpeechRun {
    /// Between two readings. Each takes about a tenth of a second.
    private static let readingPace: Duration = .milliseconds(300)

    func driveParakeet(_ model: SampleTranscriber, terms: [String]) async {
        guard let microphone = makeMicrophone() else { return }
        guard let format = HeardSpeech.format,
              let converter = AVAudioConverter(from: microphone.format, to: format) else {
            sink.fail(.audioEngine(loc("le micro ne peut pas être converti pour la transcription",
                                       en: "the microphone can't be converted for transcription")))
            return
        }
        let speech = HeardSpeech()
        let transcript = GrowingTranscript(speech: speech) {
            try await model.transcribe($0, terms: terms)
        }
        let gate = SpeechGate()
        let sink = self.sink
        nonisolated(unsafe) let resampler = converter
        microphone.tap(bufferSize: 4096, levelsTo: sink) { buffer in
            if let converted = resampler.converted(buffer) { speech.append(converted) }
        }

        let reading = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: Self.readingPace)
                    if let text = try await transcript.read() { sink.emitPartial(text) }
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.recognizerEnded(with: error)
                    gate.open()
                    return
                }
            }
        }
        let teardown = {
            microphone.close()
            reading.cancel()
            gate.open()
        }
        let onStop = { [weak self] in
            microphone.close()
            reading.cancel()
            Task { [weak self] in
                await reading.value
                do {
                    sink.emitFinal(try await transcript.finish())
                } catch {
                    self?.recognizerEnded(with: error)
                }
                gate.open()
            }
            self?.armFinalWatchdog(gate)
        }
        switch adopt(teardown: teardown, onStop: onStop) {
        case .running:
            await startAudio(microphone, until: gate)
        case .stopping:
            sink.emitFinal()
        case .cancelled:
            teardown()
        }
    }
}
