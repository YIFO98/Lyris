import AppKit

/// The menu-bar icon: the letter L with a note's flag on its stem (chosen
/// by the owner, 2026-12-09), plus an optional live lyric strip capped to
/// `maxWidth` so it never collides with the MacBook camera notch. Long lines glide smoothly along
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
        let x = bounds.minX
        let y = bounds.minY + 1

        // The L: stem and foot, each 2 points thick and on whole points,
        // so they stay sharp on a 1x display.
        let letter = NSBezierPath()
        letter.append(NSBezierPath(roundedRect: NSRect(x: x + 4, y: y + 2, width: 2, height: 12), xRadius: 1, yRadius: 1))
        letter.append(NSBezierPath(roundedRect: NSRect(x: x + 4, y: y + 12, width: 10, height: 2), xRadius: 1, yRadius: 1))
        letter.fill()

        // A note's flag sweeping down from the top of the stem.
        let flag = NSBezierPath()
        flag.move(to: NSPoint(x: x + 5, y: y + 2))
        flag.curve(
            to: NSPoint(x: x + 11, y: y + 8),
            controlPoint1: NSPoint(x: x + 6.2, y: y + 4),
            controlPoint2: NSPoint(x: x + 10.8, y: y + 4.4)
        )
        flag.curve(
            to: NSPoint(x: x + 9.9, y: y + 8.1),
            controlPoint1: NSPoint(x: x + 11, y: y + 8.8),
            controlPoint2: NSPoint(x: x + 10, y: y + 8.8)
        )
        flag.curve(
            to: NSPoint(x: x + 5, y: y + 5.9),
            controlPoint1: NSPoint(x: x + 9.5, y: y + 6.4),
            controlPoint2: NSPoint(x: x + 7.4, y: y + 6)
        )
        flag.close()
        flag.fill()
    }
}
