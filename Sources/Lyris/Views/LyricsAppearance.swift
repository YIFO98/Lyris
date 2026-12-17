import AppKit
import LyrisKit
import SwiftUI

/// Look of the desktop lyrics.
struct LyricsAppearance: Equatable, Codable {
    enum Background: String, Codable, CaseIterable, Identifiable {
        /// Colors of the cover in a soft mesh, like the lyrics window.
        case artwork
        /// Liquid Glass on macOS 26, frosted material before that.
        case glass
        /// Native Metal optical glass lens (curved bezel refraction, chromatic rim & Fresnel glint).
        case prism
        case frosted
        /// The app icon's coral, magenta and teal glow.
        case brand
        case solid
        case none

        var id: Self { self }

        var title: String {
            switch self {
            case .artwork: tr("封面渐变", "Cover gradient")
            case .glass: tr("液态玻璃", "Liquid Glass")
            case .prism: tr("光学玻璃", "Prism Glass")
            case .frosted: tr("磨砂", "Frosted")
            case .brand: tr("刘海光", "Notch glow")
            case .solid: tr("纯色", "Solid")
            case .none: tr("无背景", "No background")
            }
        }
    }

    enum ColorChoice: String, Codable, CaseIterable, Identifiable {
        case automatic
        case artwork
        case custom

        var id: Self { self }

        var title: String {
            switch self {
            case .automatic: tr("自动", "Automatic")
            case .artwork: tr("跟随封面", "Match cover")
            case .custom: tr("自选", "Custom")
            }
        }
    }

    /// Light or dark glass and frost. Following the system in dark mode
    /// puts dark glass over light windows, which reads grey toward the
    /// clear end; picking light keeps it white there.
    enum Shade: String, Codable, CaseIterable, Identifiable {
        case system
        case light
        case dark

        var id: Self { self }

        var title: String {
            switch self {
            case .system: tr("跟随系统", "Match system")
            case .light: tr("浅色", "Light")
            case .dark: tr("深色", "Dark")
            }
        }
    }

    enum SecondLine: String, Codable, CaseIterable, Identifiable {
        /// The translation, or the next line when there is none.
        case translation
        case next
        case none

        var id: Self { self }

        var title: String {
            switch self {
            case .translation: tr("翻译", "Translation")
            case .next: tr("下一句", "Next line")
            case .none: tr("不显示", "Off")
            }
        }
    }

    enum Alignment: String, Codable, CaseIterable, Identifiable {
        case center
        case leading

        var id: Self { self }

        var title: String {
            switch self {
            case .center: tr("居中", "Center")
            case .leading: tr("靠左", "Left")
            }
        }
    }

    enum FontWeight: String, Codable, CaseIterable, Identifiable {
        case light
        case regular
        case medium
        case bold

        var id: Self { self }

        var title: String {
            switch self {
            case .light: tr("细", "Light")
            case .regular: tr("常规", "Regular")
            case .medium: tr("中等", "Medium")
            case .bold: tr("粗", "Bold")
            }
        }

        var primary: Font.Weight {
            switch self {
            case .light: .light
            case .regular: .regular
            case .medium: .medium
            case .bold: .bold
            }
        }

        /// The second line is one step lighter.
        var secondary: Font.Weight {
            switch self {
            case .light: .light
            case .regular: .regular
            case .medium: .regular
            case .bold: .semibold
            }
        }
    }

    /// What keeps the lyrics readable over a bright window.
    enum Legibility: String, Codable, CaseIterable, Identifiable {
        /// Outline without a background, soft shadow with one.
        case automatic
        case shadow
        case outline
        /// A soft dark plate right behind the text.
        case backing
        case none

        var id: Self { self }

        var title: String {
            switch self {
            case .automatic: tr("自动", "Automatic")
            case .shadow: tr("柔和阴影", "Soft shadow")
            case .outline: tr("描边", "Outline")
            case .backing: tr("衬底", "Backing")
            case .none: tr("不加", "None")
            }
        }
    }

    static let defaultWidth: Double = 760
    static let widthRange: ClosedRange<Double> = 420...1_600
    static let fontSizeRange: ClosedRange<Double> = 16...56
    static let overallOpacityRange: ClosedRange<Double> = 0.2...1

    var background: Background = .glass
    /// The one slider for glass and frosted: 0 is the clearest glass or
    /// the thinnest material, 1 a solid plate (`GlassLevel`, `FrostLevel`).
    var frost: Double = 0.25
    var backgroundOpacity: Double = 0.9
    var tint: ColorChoice = .automatic
    var tintColor = RGBAColor(red: 0.12, green: 0.12, blue: 0.14)
    var fontSize: Double = 28
    var textColor: ColorChoice = .automatic
    var customTextColor = RGBAColor(red: 1, green: 1, blue: 1)
    var fontWeight: FontWeight = .medium
    var legibility: Legibility = .automatic
    var alignment: Alignment = .center
    var secondLine: SecondLine = .translation
    var showsArtwork = false
    var showsTrackInfo = true
    /// The whole bar, words included, for watching or working behind it.
    /// Full again while the pointer is over it.
    var overallOpacity: Double = 1
    var shade: Shade = .system
    /// 2 since round 3, when the cover became off by default.
    var revision = 2

    init() {}

    private enum LegacyKeys: String, CodingKey {
        case shadow
    }

    // Settings saved by an older build may miss newer keys; each missing key
    // keeps its default instead of throwing the whole look away.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LyricsAppearance()
        background = (try? container.decodeIfPresent(Background.self, forKey: .background)) ?? defaults.background
        frost = (try? container.decodeIfPresent(Double.self, forKey: .frost)) ?? defaults.frost
        backgroundOpacity = (try? container.decodeIfPresent(Double.self, forKey: .backgroundOpacity)) ?? defaults.backgroundOpacity
        tint = (try? container.decodeIfPresent(ColorChoice.self, forKey: .tint)) ?? defaults.tint
        tintColor = (try? container.decodeIfPresent(RGBAColor.self, forKey: .tintColor)) ?? defaults.tintColor
        fontSize = (try? container.decodeIfPresent(Double.self, forKey: .fontSize)) ?? defaults.fontSize
        textColor = (try? container.decodeIfPresent(ColorChoice.self, forKey: .textColor)) ?? defaults.textColor
        customTextColor = (try? container.decodeIfPresent(RGBAColor.self, forKey: .customTextColor)) ?? defaults.customTextColor
        fontWeight = (try? container.decodeIfPresent(FontWeight.self, forKey: .fontWeight)) ?? defaults.fontWeight
        if let legibility = try? container.decodeIfPresent(Legibility.self, forKey: .legibility) {
            self.legibility = legibility
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let shadow = (try? legacy.decodeIfPresent(Bool.self, forKey: .shadow)) ?? true
            legibility = shadow ? .automatic : .none
        }
        alignment = (try? container.decodeIfPresent(Alignment.self, forKey: .alignment)) ?? defaults.alignment
        secondLine = (try? container.decodeIfPresent(SecondLine.self, forKey: .secondLine)) ?? defaults.secondLine
        let revision = (try? container.decodeIfPresent(Int.self, forKey: .revision)) ?? 1
        // Looks saved before round 3 had the cover on by default; testing
        // showed it leaves a gap beside centered lyrics, so it starts off.
        showsArtwork = revision < 2
            ? false
            : (try? container.decodeIfPresent(Bool.self, forKey: .showsArtwork)) ?? defaults.showsArtwork
        showsTrackInfo = (try? container.decodeIfPresent(Bool.self, forKey: .showsTrackInfo)) ?? defaults.showsTrackInfo
        overallOpacity = (try? container.decodeIfPresent(Double.self, forKey: .overallOpacity)) ?? defaults.overallOpacity
        shade = (try? container.decodeIfPresent(Shade.self, forKey: .shade)) ?? defaults.shade
        self.revision = defaults.revision
    }

    // MARK: Metrics

    var primaryFontSize: CGFloat { CGFloat(fontSize) }
    var secondaryFontSize: CGFloat { max(12, CGFloat(fontSize) * 0.58) }

    /// Height of the desktop lyrics panel, from the type size.
    var desktopHeight: CGFloat {
        let primary = primaryFontSize * 1.3
        let secondary = secondLine == .none ? 0 : secondaryFontSize * 1.3 + 4
        let trackInfo: CGFloat = showsTrackInfo ? 18 : 0
        let backing: CGFloat = resolvedLegibility == .backing ? 12 : 0
        return (primary + secondary + trackInfo + backing + 30 + 16).rounded()
    }

    var artworkSize: CGFloat {
        min(64, max(36, desktopHeight - 16 - 26))
    }

    // MARK: Colors

    func resolvedTint(artwork: Color?) -> Color? {
        switch tint {
        case .automatic: background == .solid ? .black : nil
        case .artwork: artwork ?? .black
        case .custom: tintColor.color
        }
    }

    func textStyle(artwork: Color?) -> AnyShapeStyle {
        switch textColor {
        case .artwork:
            return AnyShapeStyle(artwork ?? .white)
        case .custom:
            return AnyShapeStyle(customTextColor.color)
        case .automatic:
            switch background {
            case .none:
                return AnyShapeStyle(Color.white)
            case .solid:
                let fill = resolvedTint(artwork: artwork) ?? .black
                return AnyShapeStyle(fill.isLight ? Color.black : Color.white)
            case .artwork, .brand:
                return AnyShapeStyle(Color.white)
            case .prism where tint == .artwork:
                return AnyShapeStyle(Color.white)
            case .glass, .prism, .frosted:
                return AnyShapeStyle(.primary)
            }
        }
    }

    var material: Material {
        switch FrostLevel(frost).materialStep {
        case 0: .ultraThinMaterial
        case 1: .thinMaterial
        case 2: .regularMaterial
        case 3: .thickMaterial
        default: .ultraThickMaterial
        }
    }

    /// What the main slider in Settings moves for this background: the
    /// glass or frost level, or the background opacity.
    var usesLevelSlider: Bool { background == .glass || background == .prism || background == .frosted }

    /// The color scheme the background and automatic text follow: the
    /// chosen shade for glass and frost, the system's otherwise.
    func colorScheme(system: ColorScheme) -> ColorScheme {
        if background == .prism && tint == .artwork { return .dark }
        guard background == .glass || background == .prism || background == .frosted else { return system }
        switch shade {
        case .system: return system
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// The choice with `automatic` worked out.
    var resolvedLegibility: Legibility {
        guard legibility == .automatic else { return legibility }
        return background == .none ? .outline : .shadow
    }

    /// True when the lyrics are drawn in a light color.
    func textIsLight(artwork: Color?, colorScheme: ColorScheme) -> Bool {
        switch textColor {
        case .artwork: return (artwork ?? .white).isLight
        case .custom: return customTextColor.color.isLight
        case .automatic:
            switch background {
            case .none, .artwork, .brand: return true
            case .prism where tint == .artwork: return true
            case .solid: return !(resolvedTint(artwork: artwork) ?? .black).isLight
            case .glass, .prism, .frosted: return colorScheme == .dark
            }
        }
    }
}

/// Background of the card. It has no transparent option and keeps at least
/// half opacity, so the card stays readable on any window.
struct CardAppearance: Equatable, Codable {
    enum Background: String, Codable, CaseIterable, Identifiable {
        case artwork
        case glass
        case prism
        case frosted
        case brand
        case solid

        var id: Self { self }

        var title: String {
            switch self {
            case .artwork: tr("封面渐变", "Cover gradient")
            case .glass: tr("液态玻璃", "Liquid Glass")
            case .prism: tr("光学玻璃", "Prism Glass")
            case .frosted: tr("磨砂", "Frosted")
            case .brand: tr("刘海光", "Notch glow")
            case .solid: tr("纯色", "Solid")
            }
        }
    }

    static let opacityRange: ClosedRange<Double> = 0.35...1

    var background: Background = .artwork
    var frost: Double = 0.25
    var opacity: Double = 0.92
    var tint: LyricsAppearance.ColorChoice = .automatic
    var tintColor = RGBAColor(red: 0.12, green: 0.12, blue: 0.14)
    var shade: LyricsAppearance.Shade = .system
    /// 2 since round 5, when the cover gradient became the default.
    var revision = 2

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CardAppearance()
        let revision = (try? container.decodeIfPresent(Int.self, forKey: .revision)) ?? 1
        // Round 5 testing asked for the lyrics-window look on the card; a
        // card saved before that switches to it once.
        background = revision < 2
            ? defaults.background
            : (try? container.decodeIfPresent(Background.self, forKey: .background)) ?? defaults.background
        self.revision = defaults.revision
        frost = (try? container.decodeIfPresent(Double.self, forKey: .frost)) ?? defaults.frost
        opacity = (try? container.decodeIfPresent(Double.self, forKey: .opacity)) ?? defaults.opacity
        tint = (try? container.decodeIfPresent(LyricsAppearance.ColorChoice.self, forKey: .tint)) ?? defaults.tint
        tintColor = (try? container.decodeIfPresent(RGBAColor.self, forKey: .tintColor)) ?? defaults.tintColor
        shade = (try? container.decodeIfPresent(LyricsAppearance.Shade.self, forKey: .shade)) ?? defaults.shade
    }

    /// The same settings in the form `LyricsBackground` draws.
    var lyrics: LyricsAppearance {
        var look = LyricsAppearance()
        switch background {
        case .artwork: look.background = .artwork
        case .glass: look.background = .glass
        case .prism: look.background = .prism
        case .frosted: look.background = .frosted
        case .brand: look.background = .brand
        case .solid: look.background = .solid
        }
        look.frost = frost
        look.backgroundOpacity = min(max(opacity, Self.opacityRange.lowerBound), Self.opacityRange.upperBound)
        look.tint = tint
        look.tintColor = tintColor
        look.shade = shade
        return look
    }
}

/// A color that can be stored in preferences.
struct RGBAColor: Equatable, Codable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(_ color: Color) {
        let resolved = NSColor(color).usingColorSpace(.sRGB) ?? .white
        red = Double(resolved.redComponent)
        green = Double(resolved.greenComponent)
        blue = Double(resolved.blueComponent)
        alpha = Double(resolved.alphaComponent)
    }
}

extension Color {
    /// Rough perceived brightness, to pick black or white text.
    var isLight: Bool {
        let color = NSColor(self).usingColorSpace(.sRGB) ?? .black
        let luminance = 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent
        return luminance > 0.6
    }
}

// MARK: - Background

/// The panel background drawn from the appearance settings. Opacity applies
/// to the background only, never to the lyrics.
struct LyricsBackground: View {
    let appearance: LyricsAppearance
    let cornerRadius: CGFloat
    var artworkTint: Color?
    var artwork: Artwork?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let tint = appearance.resolvedTint(artwork: artworkTint)
        ZStack {
            switch appearance.background {
            case .artwork:
                // A thin material underneath keeps the lyrics readable when
                // the gradient is turned see-through.
                shape.fill(.ultraThinMaterial)
                ArtworkBackdrop(artwork: artwork, shade: 0.14)
                    .clipShape(shape)
                    .opacity(appearance.backgroundOpacity)
                shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            case .brand:
                shape.fill(.ultraThinMaterial)
                BrandBackdrop()
                    .clipShape(shape)
                    .opacity(appearance.backgroundOpacity)
                shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
            case .glass:
                glass(shape: shape, tint: tint)
            case .prism:
                prism(shape: shape, tint: tint)
            case .frosted:
                frosted(shape: shape, tint: tint)
            case .solid:
                shape.fill(tint ?? .black)
                shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5)
            case .none:
                Color.clear
            }
        }
        .opacity(appearance.background == .solid ? appearance.backgroundOpacity : 1)
        .allowsHitTesting(false)
    }

    /// One level from see-through to solid (`GlassLevel`): the glass fills
    /// in along the slider, then a tint builds up. Always the regular glass,
    /// never `.clear`, whose built-in dimming greys light windows; no white
    /// haze and no window shadow under it either.
    @ViewBuilder
    private func glass(shape: RoundedRectangle, tint: Color?) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let level = GlassLevel(appearance.frost)
            let chosen = level.tintOpacity > 0 ? tint?.opacity(level.tintOpacity) : nil
            ZStack {
                Color.clear
                    .glassEffect(Glass.regular.tint(chosen), in: shape)
                    .opacity(level.layerOpacity)
                // Automatic: a plain white or black layer. A white glass
                // tint comes out grey, which is what this slider avoids.
                if tint == nil && level.tintOpacity > 0 {
                    shape.fill((colorScheme == .dark ? Color.black : Color.white).opacity(level.tintOpacity))
                }
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(level.rimOpacity * 1.6),
                            .white.opacity(level.rimOpacity * 0.4),
                            .white.opacity(level.rimOpacity),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            }
        } else {
            frosted(shape: shape, tint: tint)
        }
        #else
        frosted(shape: shape, tint: tint)
        #endif
    }

    /// Native Metal curved-bezel optical glass lens.
    ///
    /// - With `tint == .artwork`: full GPU refractive lens over the live album
    ///   cover (7-tap spectral chromatic dispersion + curved bevel + Fresnel rim).
    /// - With `tint == .automatic` / `.custom`: layers the Metal sculpted bezel,
    ///   chromatic prism rim, Fresnel glow, and pointer-tracking light glint over
    ///   macOS WindowServer glass (`Glass.regular` on macOS 26+, frosted material earlier).
    @ViewBuilder
    private func prism(shape: RoundedRectangle, tint: Color?) -> some View {
        if appearance.tint == .artwork {
            ZStack {
                shape.fill(.ultraThinMaterial)
                PrismGlassSurface(
                    mode: .refractiveBackdrop,
                    cornerRadius: cornerRadius,
                    level: appearance.frost,
                    tint: nil,
                    artwork: artwork
                )
                .clipShape(shape)
            }
        } else {
            ZStack {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    let level = GlassLevel(appearance.frost)
                    Color.clear
                        .glassEffect(Glass.regular, in: shape)
                        .opacity(max(0.28, level.layerOpacity))
                } else {
                    shape.fill(appearance.material)
                        .opacity(FrostLevel(appearance.frost).opacity * 0.85)
                }
                #else
                shape.fill(appearance.material)
                    .opacity(FrostLevel(appearance.frost).opacity * 0.85)
                #endif

                PrismGlassSurface(
                    mode: .overlayRim,
                    cornerRadius: cornerRadius,
                    level: appearance.frost,
                    tint: tint,
                    artwork: artwork
                )
                .clipShape(shape)
            }
        }
    }

    /// The material gets thicker and the plate more solid along the slider.
    @ViewBuilder
    private func frosted(shape: RoundedRectangle, tint: Color?) -> some View {
        let level = FrostLevel(appearance.frost)
        ZStack {
            shape.fill(appearance.material)
            if let tint {
                shape.fill(tint.opacity(0.3))
            }
        }
        .opacity(level.opacity)
        shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
    }
}

// MARK: - Text

/// One line that scrolls sideways when it is wider than its space, so a
/// long lyric can be read in full instead of shrinking or being cut off.
/// It waits a moment, scrolls through within `duration`, then holds.
struct MarqueeText: View {
    let text: String
    let font: Font
    var duration: TimeInterval = 4
    var alignment: Alignment = .center
    /// Sung part of the line; nil shows plain text.
    var sweep: Double?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            SweepText.make(text, progress: sweep)
                .font(font)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: alignment)
            ScrollingLine(text: text, font: font, duration: duration, sweep: sweep)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// The overflowing case of `MarqueeText`: starts at the beginning of the
/// line, then slides to its end.
private struct ScrollingLine: View {
    let text: String
    let font: Font
    let duration: TimeInterval
    let sweep: Double?

    @State private var textWidth: CGFloat = 0
    @State private var scrolled = false

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { proxy in
                    let overflow = max(0, textWidth - proxy.size.width)
                    SweepText.make(text, progress: sweep)
                        .font(font)
                        .lineLimit(1)
                        .fixedSize()
                        .background(
                            GeometryReader { textProxy in
                                Color.clear
                                    .onAppear { textWidth = textProxy.size.width }
                                    .onChange(of: textProxy.size.width) { _, width in textWidth = width }
                            }
                        )
                        .offset(x: scrolled ? -overflow : 0)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                        .onChange(of: overflow > 0, initial: true) { _, overflows in
                            guard overflows, !scrolled else { return }
                            // About 28 points a second, finishing before the
                            // line ends.
                            let travel = max(1.2, min(duration * 0.75, Double(overflow) / 28))
                            withAnimation(.linear(duration: travel).delay(min(0.9, duration * 0.15))) {
                                scrolled = true
                            }
                        }
                }
            }
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: scrolled ? .clear : .black, location: 0),
                        .init(color: .black, location: 0.05),
                        .init(color: .black, location: 0.93),
                        .init(color: scrolled ? .black : .clear, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
    }
}

/// "Light up as it is sung": the sung part of a line in full color, the
/// rest dimmed, with a soft edge a few characters wide. It is plain text,
/// so it wraps, scales down and centers like any other line.
enum SweepText {
    static let dimmed = 0.4
    /// Characters the soft edge spans.
    static let edge = 3.0

    /// `progress` nil gives plain text. Without `style` the text keeps the
    /// foreground style around it.
    static func make(_ string: String, progress: Double?, style: AnyShapeStyle? = nil) -> Text {
        let characters = Array(string)
        guard let progress, !characters.isEmpty else {
            let text = Text(verbatim: string)
            return style.map { text.foregroundStyle($0) } ?? text
        }
        let style = style ?? AnyShapeStyle(.foreground)
        let count = Double(characters.count)
        // The edge runs from before the first character to past the last,
        // so a line starts fully dimmed and ends fully lit.
        let front = min(max(progress, 0), 1) * (count + edge)
        let litEnd = min(characters.count, max(0, Int((front - edge).rounded(.down)) + 1))
        let dimStart = min(characters.count, max(litEnd, Int(front.rounded(.up))))
        var text = Text(verbatim: "")
        if litEnd > 0 {
            text = text + Text(verbatim: String(characters[0..<litEnd])).foregroundStyle(style)
        }
        for index in litEnd..<dimStart {
            let lit = min(1, max(0, (front - Double(index)) / edge))
            let opacity = dimmed + (1 - dimmed) * lit
            text = text + Text(verbatim: String(characters[index])).foregroundStyle(style.opacity(opacity))
        }
        if dimStart < characters.count {
            text = text + Text(verbatim: String(characters[dimStart...])).foregroundStyle(style.opacity(dimmed))
        }
        return text
    }
}

/// The playing line with the sweep, redrawn smoothly on its own so the
/// list around it keeps its slower refresh.
struct LiveSweepLine: View {
    let text: String
    var paused = false
    let progress: () -> Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: paused)) { _ in
            SweepText.make(text, progress: progress())
        }
    }
}

extension View {
    /// Keeps lyrics readable over any window behind them. `halo` is the
    /// color that contrasts with the text.
    @ViewBuilder
    func lyricLegibility(_ mode: LyricsAppearance.Legibility, halo: Color, strong: Bool) -> some View {
        switch mode {
        case .shadow:
            shadow(color: halo.opacity(strong ? 0.6 : 0.22), radius: 2.5, y: 1)
        case .outline:
            // Four hard shadows draw a thin outline; a soft one blends it.
            shadow(color: halo.opacity(0.8), radius: 0, x: 0.8, y: 0)
                .shadow(color: halo.opacity(0.8), radius: 0, x: -0.8, y: 0)
                .shadow(color: halo.opacity(0.8), radius: 0, x: 0, y: 0.8)
                .shadow(color: halo.opacity(0.8), radius: 0, x: 0, y: -0.8)
                .shadow(color: halo.opacity(0.35), radius: 3, y: 1)
        case .backing:
            padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(halo.opacity(0.42))
                )
        case .automatic, .none:
            self
        }
    }

    /// Soft shadow that keeps lyrics readable on any wallpaper.
    @ViewBuilder
    func lyricShadow(opacity: Double) -> some View {
        if opacity > 0 {
            shadow(color: .black.opacity(opacity), radius: 2.5, y: 1)
        } else {
            self
        }
    }
}

/// Resolves the user's chosen lyric font family (or the system font when empty).
enum LyricFont {
    struct Preset: Identifiable, Hashable {
        let name: String
        let title: String
        var id: String { name }
    }

    static let presets: [Preset] = [
        Preset(name: "", title: tr("系统默认", "System default")),
        Preset(name: "PingFang SC", title: tr("苹方（现代黑体）", "PingFang (modern sans)")),
        Preset(name: "Songti SC", title: tr("宋体（文艺衬线）", "Songti (literary serif)")),
        Preset(name: "Kaiti SC", title: tr("楷体（温润手写）", "Kaiti (warm brush script)")),
        Preset(name: "Yuanti SC", title: tr("圆体（柔和圆润）", "Yuanti (soft and rounded)")),
        Preset(name: "Menlo", title: tr("等宽（Menlo）", "Monospaced (Menlo)")),
    ]

    static func displayName(for familyName: String) -> String {
        if let preset = presets.first(where: { $0.name == familyName }) {
            return preset.title
        }
        return familyName.isEmpty ? tr("系统默认", "System default") : familyName
    }

    static var installedFamilies: [String] {
        NSFontManager.shared.availableFontFamilies.sorted()
    }

    /// Kaiti and Yuanti are optional macOS fonts that Font Book downloads on
    /// request; until then SwiftUI quietly falls back to the system font.
    static func isInstalled(_ family: String) -> Bool {
        family.isEmpty || NSFontManager.shared.availableFontFamilies.contains(family)
    }

    /// The AppKit font for measuring widths, matching `font(family:size:weight:)`.
    static func nsFont(family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return system }
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: trimmed,
            .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? system
    }

    static func font(family: String, size: CGFloat, weight: Font.Weight) -> Font {
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .system(size: size, weight: weight)
        }
        return .custom(trimmed, size: size).weight(weight)
    }
}
