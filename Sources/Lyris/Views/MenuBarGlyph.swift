import AppKit

/// The menu-bar icon: the notch from the app icon, with its light strip
/// cut out, above a bright lyric line and a dimmer one. A template image,
/// so macOS tints it for light and dark menu bars.
enum MenuBarGlyph {
    static let size = NSSize(width: 18, height: 18)

    static let image: NSImage = {
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            notch().fill()
            NSBezierPath(roundedRect: NSRect(x: 2.25, y: 9.75, width: 13.5, height: 2.25), xRadius: 1.125, yRadius: 1.125).fill()
            NSColor.black.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: NSRect(x: 4.75, y: 14, width: 8.5, height: 1.75), xRadius: 0.875, yRadius: 0.875).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lyris"
        return image
    }()

    /// The notch hangs from the top edge, flaring out at the top corners
    /// like the screen's own notch. Coordinates run top-down.
    private static func notch() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 1, y: 2))
        path.line(to: NSPoint(x: 17, y: 2))
        path.quarter(to: NSPoint(x: 15.75, y: 3.25), corner: NSPoint(x: 15.75, y: 2))
        path.line(to: NSPoint(x: 15.75, y: 4.5))
        path.quarter(to: NSPoint(x: 13.25, y: 7), corner: NSPoint(x: 15.75, y: 7))
        path.line(to: NSPoint(x: 4.75, y: 7))
        path.quarter(to: NSPoint(x: 2.25, y: 4.5), corner: NSPoint(x: 2.25, y: 7))
        path.line(to: NSPoint(x: 2.25, y: 3.25))
        path.quarter(to: NSPoint(x: 1, y: 2), corner: NSPoint(x: 2.25, y: 2))
        path.close()
        // The light strip, cut out of the notch.
        path.append(NSBezierPath(roundedRect: NSRect(x: 6, y: 3.75, width: 6, height: 1), xRadius: 0.5, yRadius: 0.5))
        path.windingRule = .evenOdd
        return path
    }
}

private extension NSBezierPath {
    /// A quarter circle from the current point to `end`, whose tangents meet
    /// at `corner`.
    func quarter(to end: NSPoint, corner: NSPoint) {
        let k: CGFloat = 0.5523
        let start = currentPoint
        curve(
            to: end,
            controlPoint1: NSPoint(x: start.x + (corner.x - start.x) * k, y: start.y + (corner.y - start.y) * k),
            controlPoint2: NSPoint(x: end.x + (corner.x - end.x) * k, y: end.y + (corner.y - end.y) * k)
        )
    }
}
