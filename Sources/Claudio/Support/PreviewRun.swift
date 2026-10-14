/// True when the app is running in preview (`--preview <mode>`, the modes
/// `PreviewDelegate` knows and `Scripts/test.sh` renders). A view uses it to
/// avoid asking the network for anything: a preview must render the same
/// screen on every machine, including a CI runner where nothing is listening
/// (TESTING.md, level 2).
enum PreviewRun {
    static let isActive = CommandLine.arguments.contains("--preview")

    /// A preview that only writes its PNG (`--shot`): nobody is meant to see
    /// it. `Scripts/test.sh` renders forty-odd screens in a row on the Mac of
    /// someone at work, and each one used to flash a window and take the
    /// keyboard. Its windows are drawn but never put on screen, and the app
    /// can never become active.
    static let isOffscreen = isActive && CommandLine.arguments.contains("--shot")

    /// The lone keys a preview shows on the dictation shortcuts: none unless
    /// its mode sets one, and never this Mac's. A preview that sets one is
    /// about those rows, and scrolls down to them.
    @MainActor static var dictationLoneKeys: [DictationShortcut: LoneModifierKey] = [:]
}
