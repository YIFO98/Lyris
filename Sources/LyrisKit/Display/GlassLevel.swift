import Foundation

/// One slider from see-through glass to a solid frosted plate, like the
/// Liquid Glass slider in System Settings › Appearance. 0 is the clearest:
/// the glass itself fades until only its edge and light remain. Around a
/// quarter it is full clear glass; past the middle it becomes the regular,
/// frostier glass and a tint builds up toward a solid plate at 1.
public struct GlassLevel: Equatable, Sendable {
    public enum Variant: Equatable, Sendable {
        case clear
        case regular
    }

    public var variant: Variant
    /// Opacity of the glass layer itself.
    public var layerOpacity: Double
    /// Opacity of the tint laid over the glass (the chosen color, or a
    /// neutral one matching light or dark mode).
    public var tintOpacity: Double
    /// Opacity of the thin bright rim.
    public var rimOpacity: Double

    public static let fadeEnd = 0.2
    public static let regularStart = 0.55

    public init(_ level: Double) {
        let level = min(max(level, 0), 1)
        if level < Self.fadeEnd {
            variant = .clear
            layerOpacity = 0.35 + 0.65 * level / Self.fadeEnd
            tintOpacity = 0
        } else if level < Self.regularStart {
            variant = .clear
            layerOpacity = 1
            tintOpacity = 0.15 * (level - Self.fadeEnd) / (Self.regularStart - Self.fadeEnd)
        } else {
            variant = .regular
            layerOpacity = 1
            tintOpacity = 0.15 + 0.5 * (level - Self.regularStart) / (1 - Self.regularStart)
        }
        rimOpacity = 0.22 + 0.2 * level
    }
}

/// The same slider for the frosted background: the material goes from the
/// thinnest to the thickest and the plate from see-through to solid.
public struct FrostLevel: Equatable, Sendable {
    /// 0 (ultra thin) to 4 (ultra thick).
    public var materialStep: Int
    public var opacity: Double

    public init(_ level: Double) {
        let level = min(max(level, 0), 1)
        materialStep = min(4, Int(level * 5))
        opacity = 0.5 + 0.5 * level
    }
}
