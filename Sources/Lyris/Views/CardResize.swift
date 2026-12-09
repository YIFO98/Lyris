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
        CardResizeGrip(edges: edges, onEvent: onEvent)
    }
}

/// One band or corner. A real AppKit view, so a drag that starts here
/// resizes the card instead of moving its panel.
private struct CardResizeGrip: NSViewRepresentable {
    let edges: CardResizeEdges
    let onEvent: (CardResizeEvent) -> Void

    func makeNSView(context: Context) -> CardResizeGripView {
        let view = CardResizeGripView()
        view.edges = edges
        view.onEvent = onEvent
        return view
    }

    func updateNSView(_ view: CardResizeGripView, context: Context) {
        view.edges = edges
        view.onEvent = onEvent
    }
}

final class CardResizeGripView: NSView {
    var edges: CardResizeEdges = []
    var onEvent: ((CardResizeEvent) -> Void)?
    /// Pointer position on the screen when the drag began.
    private var start: NSPoint?
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        // The card's panel never becomes key, so cursor rectangles do not
        // apply; the cursor is set by hand while the pointer is here.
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

    override func mouseEntered(with event: NSEvent) { cursor.set() }
    override func mouseMoved(with event: NSEvent) { cursor.set() }
    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    override func mouseExited(with event: NSEvent) {
        if start == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        onEvent?(.began)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        // Screen coordinates: the panel moves under the pointer as it is
        // resized, so positions inside the window would feed back.
        let now = NSEvent.mouseLocation
        onEvent?(.changed(edges, CGSize(width: now.x - start.x, height: now.y - start.y)))
        cursor.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        onEvent?(.ended)
        NSCursor.arrow.set()
    }
}
