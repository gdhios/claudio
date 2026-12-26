import SwiftUI

/// Where Parakeet stands, under the engine picker: the download to start,
/// its progress, or that it is ready. Until then Apple's engine dictates.
struct ParakeetRow: View {
    @ObservedObject var status: ParakeetStatus

    var body: some View {
        switch status.state {
        case .absent:
            row(loc("Pas encore téléchargé : Apple écoute en attendant.",
                    en: "Not downloaded yet: Apple's engine listens meanwhile.")) {
                Button(loc("Télécharger", en: "Download")) { status.download() }
            }
        case .downloading(let part):
            row(loc("Téléchargement…", en: "Downloading…")) {
                ProgressView(value: part).frame(width: 120)
            }
        case .loading:
            row(loc("Chargement…", en: "Loading…")) { ProgressView().controlSize(.small) }
        case .ready:
            row(loc("Prêt.", en: "Ready.")) { EmptyView() }
        case .failed(let reason):
            row(loc("Parakeet n'a pas pu être chargé : \(reason)", en: "Parakeet couldn't be loaded: \(reason)")) {
                Button(loc("Réessayer", en: "Try again")) { status.download() }
            }
        }
    }

    private func row(_ text: String, @ViewBuilder accessory: () -> some View) -> some View {
        HStack {
            Text(text).settingsNote()
            Spacer()
            accessory()
        }
    }
}
