import AppKit

/// What became of a text sent to another app with ⌘V.
enum PasteOutcome: Equatable, Sendable {
    /// The app read the text off the clipboard: the paste found a field.
    case taken
    /// Nobody read it — no field had the cursor. The text stays on the
    /// clipboard, ready for a ⌘V in the right place.
    case ready
    /// Nobody read it, and something else was copied meanwhile: that copy is
    /// the user's, and wins.
    case replaced
}

/// A text put on the clipboard as a promise: the clipboard asks for it only
/// when an app reads it, which is how Claudio knows whether a ⌘V landed. An
/// app without a cursor in a field never asks. Accessibility can't tell:
/// Chrome, Slack and the Claude app don't say which element has focus.
///
/// Marked transient, by the convention of nspasteboard.org: the clipboard
/// histories, macOS's own included, read every new content within
/// milliseconds, and would pass for the paste.
@MainActor
final class PasteOffer: NSObject, NSPasteboardItemDataProvider {
    private nonisolated let text: String
    private let pasteboard: NSPasteboard
    private(set) var isRead = false
    /// The clipboard's count once the text is on it: another one means
    /// something else was copied since.
    private(set) var changeCount = 0

    /// What the clipboard held before, to be put back once the text is read.
    private let previous: PasteboardSnapshot?
    /// The last offer made: what the clipboard holds while one is under way.
    private static weak var latest: PasteOffer?

    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    init(_ text: String, on pasteboard: NSPasteboard, replacing previous: PasteboardSnapshot? = nil) {
        self.text = text
        self.previous = previous
        self.pasteboard = pasteboard
        super.init()
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.string])
        item.setData(Data(), forType: Self.transientType)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        changeCount = pasteboard.changeCount
        Self.latest = self
    }

    /// AppKit asks on the main thread, from its run loop.
    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                                provideDataForType type: NSPasteboard.PasteboardType) {
        item.setString(text, forType: type)
        MainActor.assumeIsolated { isRead = true }
    }

    /// What `pasteboard` will hold once the paste under way is over, `nil`
    /// when there is none: the clipboard of before when an app has read the
    /// text, the text itself until then. For a dictation or a selection
    /// coming right behind, which puts the clipboard aside too: reading the
    /// promise would pass for the paste.
    static func contentToCome(on pasteboard: NSPasteboard) -> PasteboardSnapshot? {
        guard let latest, latest.pasteboard.name == pasteboard.name,
              latest.changeCount == pasteboard.changeCount else { return nil }
        return latest.isRead ? latest.previous ?? PasteboardSnapshot(text: latest.text)
                             : PasteboardSnapshot(text: latest.text)
    }

    /// Waits until the text is read, or until `timeout` has gone by, or
    /// something else is copied over it.
    func outcome(within timeout: Duration) async -> PasteOutcome {
        let deadline = ContinuousClock.now + timeout
        while !isRead, pasteboard.changeCount == changeCount, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: Constants.pasteReadPollInterval) } catch { break }
        }
        if isRead { return .taken }
        return pasteboard.changeCount == changeCount ? .ready : .replaced
    }

    /// The text for good, no longer a promise nor transient: it outlives
    /// Claudio, and a clipboard history may keep it.
    func keep() {
        guard pasteboard.changeCount == changeCount else { return }
        changeCount = pasteboard.setText(text)
    }
}
