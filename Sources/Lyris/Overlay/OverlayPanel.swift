import AppKit
import SwiftUI

/// Borderless, non-activating panel for the island and floating lyrics.
/// It never takes keyboard focus away from the app in front.
final class OverlayPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        allowsToolTipsWhenApplicationIsInactive = true
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// AppKit normally pushes windows below the menu bar. The island has to
    /// sit on the very top edge, next to the camera housing.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Hosting view that reports pointer enter/exit even while Lyris is in the
/// background, and accepts the first click without activating the app.
final class OverlayHostingView: NSHostingView<AnyView> {
    var onHoverChange: ((Bool) -> Void)?
    /// Scroll amount in volume points, positive when the wheel or the
    /// fingers move up. Returns false to let the scroll pass on.
    var onScroll: ((CGFloat) -> Bool)?
    private var trackingArea: NSTrackingArea?

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChange?(true)
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChange?(false)
        super.mouseExited(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        var delta = event.scrollingDeltaY
        // Natural scrolling flips the sign; undo it so "up" is always up.
        if event.isDirectionInvertedFromDevice { delta = -delta }
        // A trackpad reports points, a mouse wheel lines.
        let amount = event.hasPreciseScrollingDeltas ? delta / 8 : delta * 5
        if onScroll?(amount) != true {
            super.scrollWheel(with: event)
        }
    }
}
