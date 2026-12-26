import AppKit

/// Where a text goes back to once Claudio is done with it: the app that had
/// focus when the cycle started, and the clipboard as it was then. Captured
/// before anything shows on screen, replayed when the text is ready.
struct PasteTarget {
    /// The app to give focus back to, `nil` when Claudio itself was
    /// frontmost: there is then nowhere to paste.
    var app: NSRunningApplication?
    /// The clipboard as it was, put back after the paste. `nil` leaves the
    /// pasted text on it: a recent dictation, a result copied on purpose.
    var clipboard: PasteboardSnapshot?
    /// That app's name as macOS shows it, `nil` when it has none. A snapshot
    /// like the clipboard's, taken with the app itself: what a dictation is
    /// cleaned up for — a Slack message, an email — is known here and nowhere
    /// else by the time the model is asked.
    var appName: String?
    /// That app's bundle identifier, snapshot like the name. The name is what
    /// the model is told; the identifier is what says whether the app is a
    /// place for prose at all — it is stable where a localized name is not.
    var appBundleID: String?
}

/// The one path that puts a text into another app: activate it, write the
/// pasteboard, simulate ⌘V, restore the clipboard — once the app took the
/// text, and only then. Shared by the correction cycle and by dictation, so
/// a result and a dictation land the same way.
@MainActor
enum PasteBack {
    /// The app to paste back into: the frontmost one, unless it's Claudio.
    static func frontmostApp() -> NSRunningApplication? {
        let frontmost = NSWorkspace.shared.frontmostApplication
        return frontmost?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : frontmost
    }

    /// Everything worth remembering before the panel opens.
    static func captureTarget() -> PasteTarget {
        let app = frontmostApp()
        return PasteTarget(app: app,
                           clipboard: PasteboardSnapshot.capture(),
                           appName: app?.localizedName,
                           appBundleID: app?.bundleIdentifier)
    }

    /// Pastes into the target, then puts the clipboard back — unless no
    /// field took the text: it then stays there, ready for a ⌘V. Putting the
    /// clipboard back regardless is what used to lose it.
    static func paste(_ text: String, into target: PasteTarget) async -> PasteOutcome {
        target.app?.activate()
        try? await Task.sleep(for: Constants.activationDelay)
        return await send(text, restoring: target.clipboard, on: .general) {
            Keystroke.simulate(virtualKey: Keystroke.keyV, flags: .maskCommand)
        }
    }

    /// The clipboard's part of it, on any pasteboard and any keystroke.
    static func send(_ text: String, restoring clipboard: PasteboardSnapshot?, on pasteboard: NSPasteboard,
                     within timeout: Duration = Constants.pasteReadTimeout,
                     restoreDelay: Duration = Constants.clipboardRestoreDelay,
                     keystroke: () -> Void) async -> PasteOutcome {
        let offer = PasteOffer(text, on: pasteboard, replacing: clipboard)
        keystroke()

        let outcome = await offer.outcome(within: timeout)
        // An app may read it more than once: what comes next waits a little.
        if outcome == .taken { try? await Task.sleep(for: restoreDelay) }
        if outcome == .taken, let clipboard {
            clipboard.restore(to: pasteboard, ifUnchangedSince: offer.changeCount)
        } else {
            offer.keep()
        }
        return outcome
    }
}

/// Everything a cycle does outside Claudio's own window: make sure the app
/// is allowed to paste at all, remember where the text came from, put it
/// back there. Injected as one value, so a test can be handed a harmless one
/// and run a whole cycle without a permission, a pasteboard or a keystroke.
@MainActor
struct PasteService {
    /// Accessibility, without which nothing can be pasted anywhere. Asks for
    /// it and explains itself when it's missing.
    var isAllowed: @MainActor () -> Bool
    var capture: @MainActor () -> PasteTarget
    var paste: @MainActor (String, PasteTarget) async -> PasteOutcome
    /// Leaves a text on the clipboard when there is no pasting it.
    var copy: @MainActor (String) -> Void

    static let system = PasteService(isAllowed: AccessibilityPermission.ensureGranted,
                                     capture: PasteBack.captureTarget,
                                     paste: PasteBack.paste,
                                     copy: { NSPasteboard.general.setText($0) })
}
