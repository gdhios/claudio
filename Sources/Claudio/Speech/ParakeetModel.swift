import FluidAudio
import Foundation

/// What turns recorded speech into text, all of it at once.
protocol SampleTranscriber: Sendable {
    /// `samples` are one channel at 16 kHz. `terms` are the spellings to lean
    /// towards.
    func transcribe(_ samples: [Float], terms: [String]) async throws -> String
}

/// Parakeet Ultra, on this Mac's Neural Engine: a second engine for
/// dictation, for those who download it. It punctuates, leans towards the
/// speaker's vocabulary, and reads ten seconds of speech in about a tenth of
/// one.
///
/// Nothing is downloaded unless Settings asks for it, and nothing leaves the
/// Mac afterwards.
actor ParakeetModel: SampleTranscriber {
    static let shared = ParakeetModel()

    /// In Claudio's own Application Support folder: the library's default is
    /// one every app using it shares, and any of them could empty.
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Claudio/Models/parakeet-ultra")

    static var isDownloaded: Bool { AsrModels.modelsExist(at: directory, version: .ultra) }

    /// The hint handed over for every language dictation offers: write in
    /// Latin letters. All Latin languages mean just that to the library, but
    /// French, which also forbids English words as tokens: "so" among them,
    /// and "soir" came out "sort", "source" "surce", with every French voice
    /// macOS has (0.18.8).
    private static let latinScript = Language.spanish

    private var manager: AsrManager?
    private var terms: [String] = []

    /// Fetches the model, about 600 MB. `progress` goes from 0 to 1.
    static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        _ = try await AsrModels.download(to: directory, version: .ultra) { progress($0.fractionCompleted) }
    }

    /// Reads the model from the disk, never from the network. The first time
    /// on a Mac takes some seconds, while the system prepares it.
    func load() async throws {
        guard manager == nil else { return }
        let models = try AsrModels.loadLocal(from: Self.directory, version: .ultra)
        let manager = AsrManager()
        try await manager.loadModels(models)
        self.manager = manager
        terms = []
        // A first pass on silence: it pays for what the first dictation
        // would otherwise wait for.
        _ = try? await transcribe([Float](repeating: 0, count: HeardSpeech.rate), terms: [])
    }

    func unload() { manager = nil }

    func transcribe(_ samples: [Float], terms: [String]) async throws -> String {
        guard let manager else { throw AsrUnavailable() }
        if terms != self.terms {
            await manager.setCustomVocabulary(terms.map { CustomVocabularyTerm(text: $0) })
            self.terms = terms
        }
        var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
        return try await manager.transcribe(samples, decoderState: &state, language: Self.latinScript).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct AsrUnavailable: LocalizedError {
        var errorDescription: String? { loc("Parakeet n'est pas chargé", en: "Parakeet isn't loaded") }
    }
}
