import AppKit
import SwiftUI

/// What a pill under the menu bar says: a sentence and its icon. A recent
/// dictation pasted or copied, a text no field took.
struct ToastMessage: Equatable, Sendable {
    let text: String
    let symbolName: String
}

extension ToastMessage {
    /// A dictation no field took, or one cut short: on the clipboard.
    static var dictationReady: ToastMessage {
        ToastMessage(text: loc("Dictée prête à coller : ⌘V", en: "Dictation ready to paste: ⌘V"),
                     symbolName: "doc.on.clipboard")
    }

    /// The same, for the answer of an action.
    static var textReady: ToastMessage {
        ToastMessage(text: loc("Texte prêt à coller : ⌘V", en: "Text ready to paste: ⌘V"),
                     symbolName: "doc.on.clipboard")
    }
}

/// The pill itself: an icon and a sentence, in the panels' dark theme.
struct ToastView: View {
    let message: ToastMessage

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: message.symbolName)
                .foregroundStyle(ClaudioTheme.accent)
            Text(message.text)
                .foregroundStyle(.primary)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(ClaudioTheme.panelBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(ClaudioTheme.panelBorder))
        .fixedSize()
    }
}

/// A window that never takes the keyboard: it shows up right after a ⌘V,
/// and a key window of Claudio's is exactly where a ⌘V must never land.
private final class ToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Shows a `ToastView` under the menu bar, on the screen the mouse is on, for
/// a moment. Clicks go through it; a new one replaces the last.
@MainActor
final class Toast {
    static let shared = Toast()

    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?

    func show(_ message: ToastMessage, for duration: Duration = .milliseconds(1800)) {
        hiding?.cancel()
        panel?.orderOut(nil)

        let host = NSHostingView(rootView: ToastView(message: message))
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        let panel = ToastPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.contentView = host

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                         y: visible.maxY - size.height - 12))
        }
        if !panel.orderInUnseenIfShooting(key: false) {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        }
        self.panel = panel
        // Gone in a moment, and never focused: VoiceOver has to be told.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: message.text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])

        hiding = Task { [weak self, weak panel] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let panel else { return }
            await NSAnimationContext.runAnimationGroup { $0.duration = 0.3; panel.animator().alphaValue = 0 }
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
            if self?.panel === panel { self?.panel = nil }
        }
    }
}
