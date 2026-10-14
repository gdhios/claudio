import AppKit

extension NSWindow {
    /// Brings the window up as usual, unless this run only writes a shot
    /// (`PreviewRun.isOffscreen`): the window is then ordered in fully
    /// transparent and deaf to the mouse, so its views lay out and draw as
    /// they would on screen while nothing shows over the work of whoever is
    /// at the Mac. The shot is drawn from the views, not from the screen, so
    /// the transparency never reaches the PNG.
    ///
    /// Returns `true` when it did so, and the caller skips its fade-in.
    @discardableResult
    func orderInUnseenIfShooting(key: Bool) -> Bool {
        guard PreviewRun.isOffscreen else { return false }
        alphaValue = 0
        ignoresMouseEvents = true
        if key { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
        return true
    }
}
