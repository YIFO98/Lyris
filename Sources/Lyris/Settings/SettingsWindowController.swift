import LyrisKit
import AppKit
import SwiftUI

/// AppKit-owned Settings window so the cover/skin backdrop runs edge-to-edge
/// behind the traffic-light buttons with no grey system title-bar strip.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static let autosaveName = "LyrisSettingsWindow"

    init(model: AppModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("lyris.settings")
        window.title = tr("Lyris 设置", "Lyris Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.minSize = NSSize(width: 580, height: 520)
        window.maxSize = NSSize(width: 720, height: 960)
        window.appearance = NSAppearance(named: .darkAqua)

        let hostingView = NSHostingView(rootView: SettingsView(model: model))
        hostingView.sizingOptions = [.minSize]
        window.contentView = hostingView

        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName(Self.autosaveName) {
            window.setContentSize(NSSize(width: 600, height: 660))
            window.center()
        }
        window.setFrameAutosaveName(Self.autosaveName)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show() {
        guard let window else { return }
        if !window.isVisible {
            moveOntoVisibleScreenIfNeeded(window)
        }
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func moveOntoVisibleScreenIfNeeded(_ window: NSWindow) {
        let frame = window.frame
        let isVisible = NSScreen.screens.contains { screen in
            let overlap = screen.visibleFrame.intersection(frame)
            return !overlap.isNull && overlap.width >= 120 && overlap.height >= 80
        }
        guard !isVisible else { return }
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = NSSize(
            width: min(frame.width, visible.width - 40),
            height: min(frame.height, visible.height - 40)
        )
        window.setFrame(
            NSRect(
                x: visible.midX - size.width / 2,
                y: visible.midY - size.height / 2,
                width: size.width,
                height: size.height
            ),
            display: false
        )
    }

    func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            NSApp.refreshLyrisActivationPolicy()
        }
    }
}
