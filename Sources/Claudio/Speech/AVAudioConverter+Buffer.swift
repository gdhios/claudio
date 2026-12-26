import AVFoundation

extension AVAudioConverter {
    /// The microphone rarely speaks the format a recognizer wants; this is
    /// the one place the two meet. A buffer that can't be converted is
    /// dropped rather than sent malformed: a hole in the sound costs a word,
    /// a bad buffer costs the session.
    func converted(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        // The block runs synchronously inside `convert`, on this thread,
        // and is asked for the one buffer we already hold: `nonisolated`
        // says so, since the audio types carry no `Sendable` of their own.
        nonisolated(unsafe) let source = buffer
        nonisolated(unsafe) var offered = false
        var error: NSError?
        convert(to: output, error: &error) { _, status in
            if offered {
                status.pointee = .noDataNow
                return nil
            }
            offered = true
            status.pointee = .haveData
            return source
        }
        guard error == nil, output.frameLength > 0 else { return nil }
        return output
    }
}
