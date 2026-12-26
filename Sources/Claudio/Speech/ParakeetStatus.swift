import Foundation

/// Which engine turns the voice into text. Stored: cases are added, never
/// renamed.
enum DictationEngineChoice: String, CaseIterable, Sendable {
    /// macOS's own, always there. The default.
    case apple
    /// Parakeet Ultra, downloaded once, on this Mac like Apple's.
    case parakeet

    /// Names, which no language translates.
    var title: String {
        switch self {
        case .apple: "Apple"
        case .parakeet: "Parakeet"
        }
    }
}

/// Where Parakeet stands on this Mac: asked for or not, downloaded or not,
/// loaded or not. Settings shows it, and a dictation asks it for the engine:
/// anything short of ready leaves the dictation to Apple's.
@MainActor
final class ParakeetStatus: ObservableObject {
    enum State: Equatable {
        /// Not on this Mac, or not asked for.
        case absent
        /// From 0 to 1.
        case downloading(Double)
        /// Read from the disk: some seconds the first time, one after that.
        case loading
        case ready
        case failed(String)
    }

    /// What it takes to have the model, so that a test needs none.
    struct Source: Sendable {
        var isDownloaded: @Sendable () -> Bool
        var download: @Sendable (@escaping @Sendable (Double) -> Void) async throws -> Void
        var load: @Sendable () async throws -> Void
        var unload: @Sendable () async -> Void
        var transcriber: SampleTranscriber

        static let system = Source(isDownloaded: { ParakeetModel.isDownloaded },
                                   download: { try await ParakeetModel.download(progress: $0) },
                                   load: { try await ParakeetModel.shared.load() },
                                   unload: { await ParakeetModel.shared.unload() },
                                   transcriber: ParakeetModel.shared)
    }

    static let shared = ParakeetStatus()

    @Published private(set) var state: State = .absent
    private let source: Source
    private let choice: @MainActor () -> DictationEngineChoice
    private(set) var work: Task<Void, Never>?

    init(source: Source = .system,
         choice: @escaping @MainActor () -> DictationEngineChoice = { AppSettings.dictationEngine }) {
        self.source = source
        self.choice = choice
    }

    /// The engine a dictation starting now should use, `nil` for Apple's.
    var transcriber: SampleTranscriber? {
        choice() == .parakeet && state == .ready ? source.transcriber : nil
    }

    /// Follows the setting: at launch, and whenever it changes. Loads a
    /// model that is there, lets go of one no longer wanted, and never
    /// downloads. A download under way carries on, and reads the setting
    /// when it ends.
    func follow() {
        if case .downloading = state { return }
        guard choice() == .parakeet else {
            state = .absent
            return run { [source] in await source.unload() }
        }
        guard state != .ready else { return }
        guard source.isDownloaded() else { return state = .absent }
        state = .loading
        run { try await self.load() }
    }

    /// The download Settings' button asks for, then the loading.
    func download() {
        if case .downloading = state { return }
        state = .downloading(0)
        run { [source] in
            try await source.download { part in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = state else { return }
                    state = .downloading(part)
                }
            }
            guard self.choice() == .parakeet else { return self.state = .absent }
            self.state = .loading
            try await self.load()
        }
    }

    private func load() async throws {
        try await source.load()
        // The setting changed meanwhile: the step after this one has it.
        guard !Task.isCancelled else { return }
        state = .ready
    }

    /// One step at a time, in the order asked: loading can't be interrupted,
    /// so what follows waits for its end. A step replaced before its turn is
    /// skipped, and one replaced meanwhile no longer touches the state.
    private func run(_ steps: @escaping @MainActor () async throws -> Void) {
        let previous = work
        previous?.cancel()
        work = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await steps()
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error.localizedDescription)
            }
        }
    }
}
