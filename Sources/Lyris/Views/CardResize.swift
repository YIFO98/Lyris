import AppKit
import LyrisKit
import SwiftUI

/// What a drag on one of the card's edges reports.
enum CardResizeEvent {
    case began
    /// The edges being dragged and how far the pointer has moved since
    /// the drag began, in screen points (y up).
    case changed(CardResizeEdges, CGSize)
    case ended
}

/// Invisible bands along the card's edges and at its corners. Dragging one
/// resizes the card; everywhere else a drag still moves it.
struct CardResizeHandles: View {
    let onEvent: (CardResizeEvent) -> Void
    /// The band under the pointer, or nil. macOS lets only the frontmost
    /// app change the cursor, and Lyris is rarely that, so the card shows
    /// the edge itself instead.
    var onHover: (CardResizeEdges?) -> Void = { _ in }

    /// Thickness of an edge band and side of a corner square. Half of a
    /// band lies in the panel's transparent margin.
    private static let band: CGFloat = 12
    private static let corner: CGFloat = 18

    var body: some View {
        let band = Self.band, corner = Self.corner
        ZStack {
            grip(.top)
                .frame(height: band)
                .padding(.horizontal, corner)
                .frame(maxHeight: .infinity, alignment: .top)
            grip(.bottom)
                .frame(height: band)
                .padding(.horizontal, corner)
                .frame(maxHeight: .infinity, alignment: .bottom)
            grip(.left)
                .frame(width: band)
                .padding(.vertical, corner)
                .frame(maxWidth: .infinity, alignment: .leading)
            grip(.right)
                .frame(width: band)
                .padding(.vertical, corner)
                .frame(maxWidth: .infinity, alignment: .trailing)
            grip([.top, .left])
                .frame(width: corner, height: corner)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            grip([.top, .right])
                .frame(width: corner, height: corner)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            grip([.bottom, .left])
                .frame(width: corner, height: corner)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            grip([.bottom, .right])
                .frame(width: corner, height: corner)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .accessibilityHidden(true)
    }

    private func grip(_ edges: CardResizeEdges) -> some View {
        CardResizeGrip(edges: edges, onEvent: onEvent, onHover: onHover)
    }
}

/// One band or corner. A real AppKit view, so a drag that starts here
/// resizes the card instead of moving its panel.
private struct CardResizeGrip: NSViewRepresentable {
    let edges: CardResizeEdges
    let onEvent: (CardResizeEvent) -> Void
    let onHover: (CardResizeEdges?) -> Void

    func makeNSView(context: Context) -> CardResizeGripView {
        let view = CardResizeGripView()
        view.edges = edges
        view.onEvent = onEvent
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: CardResizeGripView, context: Context) {
        view.edges = edges
        view.onEvent = onEvent
        view.onHover = onHover
    }
}

/// One drag on an edge, from mouse down to mouse up. It listens for the
/// pointer by itself and does not belong to the view the drag began in:
/// the card's layout changes as it is resized, and a drag tied to a view
/// that SwiftUI replaced on the way stopped halfway.
@MainActor
private final class CardResizeDrag {
    static var current: CardResizeDrag?

    private let edges: CardResizeEdges
    private let start: NSPoint
    private let onEvent: (CardResizeEvent) -> Void
    private let onEnd: () -> Void
    private var monitor: Any?

    static func begin(edges: CardResizeEdges, onEvent: @escaping (CardResizeEvent) -> Void, onEnd: @escaping () -> Void) {
        current?.finish()
        current = CardResizeDrag(edges: edges, onEvent: onEvent, onEnd: onEnd)
    }

    private init(edges: CardResizeEdges, onEvent: @escaping (CardResizeEvent) -> Void, onEnd: @escaping () -> Void) {
        self.edges = edges
        self.onEvent = onEvent
        self.onEnd = onEnd
        // Screen coordinates: the panel moves under the pointer as it is
        // resized, so positions inside the window would feed back.
        start = NSEvent.mouseLocation
        onEvent(.began)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let isUp = event.type == .leftMouseUp
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                if isUp {
                    self.finish()
                } else {
                    self.moved()
                }
                return true
            }
            // Handled here; the view under the pointer has nothing to add.
            return handled ? nil : event
        }
    }

    private func moved() {
        let now = NSEvent.mouseLocation
        onEvent(.changed(edges, CGSize(width: now.x - start.x, height: now.y - start.y)))
    }

    func finish() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        onEvent(.ended)
        onEnd()
        if CardResizeDrag.current === self { CardResizeDrag.current = nil }
    }
}

final class CardResizeGripView: NSView {
    var edges: CardResizeEdges = []
    var onEvent: ((CardResizeEvent) -> Void)?
    var onHover: ((CardResizeEdges?) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        // The card's panel never becomes key, so cursor rectangles do not
        // apply; the cursor is set by hand while the pointer is here. That
        // only takes effect while Lyris is the active app; `onHover` lets
        // the card mark the edge the rest of the time.
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    private var cursor: NSCursor {
        let horizontal = edges.contains(.left) || edges.contains(.right)
        let vertical = edges.contains(.top) || edges.contains(.bottom)
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch (edges.contains(.top), edges.contains(.bottom), edges.contains(.left), edges.contains(.right)) {
            case (true, _, true, _): position = .topLeft
            case (true, _, _, true): position = .topRight
            case (_, true, true, _): position = .bottomLeft
            case (_, true, _, true): position = .bottomRight
            case (true, _, _, _): position = .top
            case (_, true, _, _): position = .bottom
            case (_, _, true, _): position = .left
            default: position = .right
            }
            return NSCursor.frameResize(position: position, directions: .all)
        }
        if horizontal && vertical { return .crosshair }
        return horizontal ? .resizeLeftRight : .resizeUpDown
    }

    override func mouseEntered(with event: NSEvent) {
        cursor.set()
        onHover?(edges)
    }

    override func mouseMoved(with event: NSEvent) {
        cursor.set()
        // After a drag ends here no "entered" follows.
        if CardResizeDrag.current == nil { onHover?(edges) }
    }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    override func mouseExited(with event: NSEvent) {
        guard CardResizeDrag.current == nil else { return }
        NSCursor.arrow.set()
        onHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let onEvent else { return }
        let onHover = onHover
        onHover?(edges)
        CardResizeDrag.begin(edges: edges, onEvent: onEvent) {
            NSCursor.arrow.set()
            onHover?(nil)
        }
    }
}
