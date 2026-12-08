import AppKit

/// The menu-bar icon: a crisp eighth-note paired with two rhythmic lyric
/// lines, plus an optional live lyric strip capped to `maxWidth` so it never
/// collides with the MacBook camera notch. Long lines glide smoothly along
/// `scrollFraction` within a fixed width so neighboring menu-bar icons never
/// jitter. Rendered as a template image so macOS automatically tints it for
/// light and dark menu bars.
enum MenuBarGlyph {
    static let size = NSSize(width: 18, height: 18)
    private static let lyricFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)

    static let image: NSImage = {
        let image = NSImage(size: size, flipped: true) { _ in
            drawGlyph(in: NSRect(origin: .zero, size: size))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Lyris"
        return image
    }()

    /// True when `lyric` is wider than `maxWidth` and benefits from follow-scrolling.
    static func needsScrolling(lyric: String, maxWidth: CGFloat) -> Bool {
        let trimmed = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let measured = (trimmed as NSString).size(withAttributes: [.font: lyricFont])
        return ceil(measured.width + 2) > max(70, maxWidth)
    }

    /// Composite template image showing the Lyris glyph + live lyric text.
    /// When the text exceeds `maxWidth`, the status item keeps a fixed width
    /// and glides smoothly by `scrollFraction` (`0...1`) to reveal translations.
    static func statusImage(lyric: String?, maxWidth: CGFloat, scrollFraction: Double = 0) -> NSImage {
        let trimmed = (lyric ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return image }

        let measured = (trimmed as NSString).size(withAttributes: [.font: lyricFont])
        let cap = max(70, maxWidth)
        let fullTextWidth = ceil(measured.width + 2)
        let overflows = fullTextWidth > cap
        let viewportWidth = overflows ? cap : fullTextWidth
        let gap: CGFloat = 5
        let totalWidth = size.width + gap + viewportWidth
        let totalSize = NSSize(width: totalWidth, height: size.height)
        let clampedScroll = min(1, max(0, scrollFraction))
        let travel = max(0, fullTextWidth - viewportWidth)
        let xOffset = overflows ? CGFloat(clampedScroll) * travel : 0

        let composite = NSImage(size: totalSize, flipped: true) { _ in
            drawGlyph(in: NSRect(origin: .zero, size: size))

            NSGraphicsContext.current?.saveGraphicsState()
            let clipRect = NSRect(x: size.width + gap, y: 0, width: viewportWidth, height: size.height)
            NSBezierPath(rect: clipRect).addClip()

            let textY = (size.height - measured.height) / 2 - 0.5
            let attributes: [NSAttributedString.Key: Any] = [
                .font: lyricFont,
                .foregroundColor: NSColor.black,
            ]
            (trimmed as NSString).draw(
                at: NSPoint(x: size.width + gap - xOffset, y: textY),
                withAttributes: attributes
            )
            NSGraphicsContext.current?.restoreGraphicsState()
            return true
        }
        composite.isTemplate = true
        composite.accessibilityDescription = "Lyris：\(trimmed)"
        return composite
    }

    private static func drawGlyph(in bounds: NSRect) {
        NSGraphicsContext.current?.saveGraphicsState()
        defer { NSGraphicsContext.current?.restoreGraphicsState() }

        NSColor.black.setFill()

        // 1. Tilted oval notehead (bottom-left)
        let headTransform = AffineTransform(translationByX: bounds.minX + 5.1, byY: bounds.minY + 13.35)
        var rotated = headTransform
        rotated.rotate(byDegrees: -20)
        let head = NSBezierPath(ovalIn: NSRect(x: -2.85, y: -2.05, width: 5.7, height: 4.1))
        head.transform(using: rotated)
        head.fill()

        // 2. Crisp vertical stem
        let stem = NSBezierPath(
            roundedRect: NSRect(x: bounds.minX + 6.45, y: bounds.minY + 2.8, width: 1.7, height: 10.4),
            xRadius: 0.85,
            yRadius: 0.85
        )
        stem.fill()

        // 3. Graceful musical flag sweeping from top of stem
        let flag = NSBezierPath()
        let sx = bounds.minX + 7.3
        let sy = bounds.minY + 2.85
        flag.move(to: NSPoint(x: sx, y: sy))
        flag.curve(
            to: NSPoint(x: bounds.minX + 12.6, y: bounds.minY + 6.7),
            controlPoint1: NSPoint(x: sx + 2.6, y: sy + 0.35),
            controlPoint2: NSPoint(x: bounds.minX + 12.7, y: bounds.minY + 4.8)
        )
        flag.curve(
            to: NSPoint(x: bounds.minX + 11.4, y: bounds.minY + 7.55),
            controlPoint1: NSPoint(x: bounds.minX + 12.5, y: bounds.minY + 7.45),
            controlPoint2: NSPoint(x: bounds.minX + 11.85, y: bounds.minY + 7.7)
        )
        flag.curve(
            to: NSPoint(x: sx + 0.8, y: sy + 2.15),
            controlPoint1: NSPoint(x: bounds.minX + 11.1, y: bounds.minY + 5.95),
            controlPoint2: NSPoint(x: sx + 2.2, y: sy + 2.35)
        )
        flag.close()
        flag.fill()

        // 4. Synchronized lyric lines (active primary + softer translation)
        let primaryLine = NSBezierPath(
            roundedRect: NSRect(x: bounds.minX + 10.1, y: bounds.minY + 9.75, width: 6.6, height: 1.85),
            xRadius: 0.925,
            yRadius: 0.925
        )
        primaryLine.fill()

        NSColor.black.withAlphaComponent(0.55).setFill()
        let secondaryLine = NSBezierPath(
            roundedRect: NSRect(x: bounds.minX + 10.1, y: bounds.minY + 13.0, width: 4.7, height: 1.7),
            xRadius: 0.85,
            yRadius: 0.85
        )
        secondaryLine.fill()
    }
}
