import SwiftUI

/// The app icon's look as a background: a near-black base, a coral and
/// magenta glow falling from the top like the light in the notch, a cool
/// teal light from the right, and the same fine grain as the lyrics window.
struct BrandBackdrop: View {
    /// 0 is the plain dark base, 1 the full glow.
    var glow: Double = 1

    static let base = [Color(red: 0.110, green: 0.102, blue: 0.129), Color(red: 0.035, green: 0.031, blue: 0.043)]
    static let coral = Color(red: 1.0, green: 0.478, blue: 0.302)
    static let magenta = Color(red: 0.706, green: 0.290, blue: 0.839)
    static let teal = Color(red: 0.122, green: 0.710, blue: 0.678)

    var body: some View {
        ZStack {
            LinearGradient(colors: Self.base, startPoint: .top, endPoint: .bottom)
            GeometryReader { proxy in
                let size = max(proxy.size.width, proxy.size.height)
                ZStack {
                    RadialGradient(
                        colors: [Self.coral.opacity(0.5 * glow), Self.magenta.opacity(0.2 * glow), .clear],
                        center: UnitPoint(x: 0.5, y: 0),
                        startRadius: 0,
                        endRadius: size * 0.75
                    )
                    RadialGradient(
                        colors: [Self.teal.opacity(0.2 * glow), .clear],
                        center: UnitPoint(x: 1, y: 0.4),
                        startRadius: 0,
                        endRadius: size * 0.55
                    )
                }
            }
            if let grain = ArtworkBackdrop.grain {
                Image(decorative: grain, scale: 2)
                    .resizable(resizingMode: .tile)
                    .blendMode(.overlay)
                    .opacity(0.16)
            }
        }
        .clipped()
    }
}
