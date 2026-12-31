import AppKit
import LyrisKit
import SwiftUI

/// Lightweight native reminder window shown at most once per version per app
/// session when a background update check finds an unskipped release.
@MainActor
final class UpdatePromptWindowController: NSWindowController, NSWindowDelegate {
    private let updater: UpdateController

    init(model: AppModel) {
        self.updater = model.updater

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("lyris.updatePrompt")
        window.title = tr("发现新版本", "Software Update")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)

        super.init(window: window)
        window.delegate = self

        let rootView = UpdatePromptView(
            model: model,
            onDismiss: { [weak self] in
                self?.dismissForSession()
            }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = [.minSize]
        window.contentView = hostingView
        window.setContentSize(NSSize(width: 460, height: 420))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show() {
        guard let window else { return }
        centerOnActiveScreen(window)
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func dismissForSession() {
        updater.dismissPromptForSession()
        window?.close()
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(
            x: round(visible.midX - size.width / 2),
            y: round(visible.midY - size.height / 2 + 24)
        ))
    }

    func windowWillClose(_ notification: Notification) {
        updater.dismissPromptForSession()
        Task { @MainActor in
            NSApp.refreshLyrisActivationPolicy()
        }
    }
}
