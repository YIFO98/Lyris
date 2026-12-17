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

/// Optical parameters for the native Metal curved-bezel refracting glass lens,
/// mapped from Lyris's single `0...1` clear-to-dense slider (`frost`).
///
/// The curved bezel refraction curve (`pull = bend * (1 - sqrt((2 - x) * x))`),
/// spectral RGB dispersion along the bevel, inner bevel depth shading, Fresnel
/// rim light, and caustic bounce are adapted in native Metal from
/// `bilalgursen/liquid-glass` (MIT License).
public struct PrismGlassOptics: Equatable, Sendable {
    /// Width of the curved glass bevel in points.
    public var bevelWidth: Double
    /// Maximum inward refraction pull at the outer edge, in points.
    public var refractionPull: Double
    /// Share of the refraction pull used for R/G/B chromatic dispersion (`0...0.35`).
    public var dispersion: Double
    /// Frost blur mix (`0` = crystal clear lens, `1` = deeply frosted).
    public var frostMix: Double
    /// Subtle body tint opacity (`0.06...0.52`) to maintain lyric legibility.
    public var bodyTintOpacity: Double
    /// Specular Fresnel & studio rim intensity (`0.55...1.0`).
    public var rimIntensity: Double
    /// Inner bevel depth shading intensity (`0.18...0.42`).
    public var innerShading: Double
    /// Warm caustic & chromatic rim sheen intensity (`0.22...0.58`).
    public var causticIntensity: Double

    public init(_ level: Double) {
        let t = min(max(level, 0), 1)
        bevelWidth = 18.0 + 10.0 * (1.0 - t * 0.35)
        refractionPull = 14.0 - 7.0 * t
        dispersion = 0.28 - 0.14 * t
        frostMix = 0.14 + 0.78 * t
        bodyTintOpacity = 0.06 + 0.44 * t
        rimIntensity = 0.92 - 0.26 * t
        innerShading = 0.36 - 0.14 * t
        causticIntensity = 0.52 - 0.24 * t
    }

    /// Curved bezel displacement at normalized inward depth `x` in `0...1`
    /// (`0` = glass edge, `1` = inner end of bevel where flat center begins).
    public func bezelPull(atNormalizedDepth x: Double) -> Double {
        let clamped = min(max(x, 0), 1)
        return refractionPull * (1.0 - sqrt((2.0 - clamped) * clamped))
    }
}
