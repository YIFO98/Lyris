import Foundation

/// One slider from see-through glass to a solid frosted plate, like the
/// Liquid Glass slider in System Settings › Appearance. Always the regular
/// glass: the clear variant lays its own grey dimming over the backdrop
/// (measured on macOS 26 in CI: a white page under it drops from 247 to
/// about 185 in light mode), which is the grey haze seen over light
/// windows. Regular glass stays white over white.
///
/// 0 is the clearest: the glass at `minimumOpacity`, so mostly its edge and
/// light show. Up to `solidAt` the glass fills in; past it a tint builds up
/// toward a solid plate at 1.
public struct GlassLevel: Equatable, Sendable {
    /// Opacity of the glass layer itself.
    public var layerOpacity: Double
    /// Opacity of the tint laid over the glass (the chosen color, or a
    /// neutral one matching light or dark mode).
    public var tintOpacity: Double
    /// Opacity of the thin bright rim.
    public var rimOpacity: Double

    public static let minimumOpacity = 0.15
    public static let solidAt = 0.7
    public static let maximumTint = 0.45

    public init(_ level: Double) {
        let level = min(max(level, 0), 1)
        if level < Self.solidAt {
            layerOpacity = Self.minimumOpacity + (1 - Self.minimumOpacity) * level / Self.solidAt
            tintOpacity = 0
        } else {
            layerOpacity = 1
            tintOpacity = Self.maximumTint * (level - Self.solidAt) / (1 - Self.solidAt)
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
