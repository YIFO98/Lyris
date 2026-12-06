import AppKit
import SwiftUI

/// Look of the desktop lyrics. The card uses the same background settings.
struct LyricsAppearance: Equatable, Codable {
    enum Background: String, Codable, CaseIterable, Identifiable {
        /// Liquid Glass on macOS 26, frosted material before that.
        case glass
        case frosted
        case solid
        case none

        var id: Self { self }

        var title: String {
            switch self {
            case .glass: "液态玻璃"
            case .frosted: "磨砂"
            case .solid: "纯色"
            case .none: "无背景"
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
            case .automatic: "自动"
            case .artwork: "跟随封面"
            case .custom: "自选"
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
            case .translation: "翻译"
            case .next: "下一句"
            case .none: "不显示"
            }
        }
    }

    enum Alignment: String, Codable, CaseIterable, Identifiable {
        case center
        case leading

        var id: Self { self }

        var title: String {
            switch self {
            case .center: "居中"
            case .leading: "靠左"
            }
        }
    }

    static let defaultWidth: Double = 760
    static let widthRange: ClosedRange<Double> = 420...1_600
    static let fontSizeRange: ClosedRange<Double> = 16...56

    var background: Background = .glass
    /// 0 is clear glass or the thinnest material, 1 the thickest.
    var frost: Double = 0.5
    var backgroundOpacity: Double = 0.9
    var tint: ColorChoice = .automatic
    var tintColor = RGBAColor(red: 0.12, green: 0.12, blue: 0.14)
    var fontSize: Double = 28
    var textColor: ColorChoice = .automatic
    var customTextColor = RGBAColor(red: 1, green: 1, blue: 1)
    var shadow = true
    var alignment: Alignment = .center
    var secondLine: SecondLine = .translation
    /// Fills the line from left to right as it is sung.
    var karaoke = false
    var showsArtwork = true

    init() {}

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
        shadow = (try? container.decodeIfPresent(Bool.self, forKey: .shadow)) ?? defaults.shadow
        alignment = (try? container.decodeIfPresent(Alignment.self, forKey: .alignment)) ?? defaults.alignment
        secondLine = (try? container.decodeIfPresent(SecondLine.self, forKey: .secondLine)) ?? defaults.secondLine
        karaoke = (try? container.decodeIfPresent(Bool.self, forKey: .karaoke)) ?? defaults.karaoke
        showsArtwork = (try? container.decodeIfPresent(Bool.self, forKey: .showsArtwork)) ?? defaults.showsArtwork
    }

    // MARK: Metrics

    var primaryFontSize: CGFloat { CGFloat(fontSize) }
    var secondaryFontSize: CGFloat { max(12, CGFloat(fontSize) * 0.58) }

    /// Height of the desktop lyrics panel, from the type size.
    var desktopHeight: CGFloat {
        let primary = primaryFontSize * 1.3
        let secondary = secondLine == .none ? 0 : secondaryFontSize * 1.3 + 4
        return (primary + secondary + 30 + 16).rounded()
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
            case .glass, .frosted:
                return AnyShapeStyle(.primary)
            }
        }
    }

    var material: Material {
        switch frost {
        case ..<0.2: .ultraThinMaterial
        case ..<0.4: .thinMaterial
        case ..<0.6: .regularMaterial
        case ..<0.8: .thickMaterial
        default: .ultraThickMaterial
        }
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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let tint = appearance.resolvedTint(artwork: artworkTint)
        ZStack {
            switch appearance.background {
            case .glass:
                glass(shape: shape, tint: tint)
            case .frosted:
                frosted(shape: shape, tint: tint)
            case .solid:
                shape.fill(tint ?? .black)
                shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5)
            case .none:
                Color.clear
            }
        }
        .opacity(appearance.background == .none ? 1 : appearance.backgroundOpacity)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func glass(shape: RoundedRectangle, tint: Color?) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let base: Glass = appearance.frost < 0.35 ? .clear : .regular
            Color.clear.glassEffect(base.tint(tint?.opacity(0.35)), in: shape)
        } else {
            frosted(shape: shape, tint: tint)
        }
        #else
        frosted(shape: shape, tint: tint)
        #endif
    }

    @ViewBuilder
    private func frosted(shape: RoundedRectangle, tint: Color?) -> some View {
        shape.fill(appearance.material)
        if let tint {
            shape.fill(tint.opacity(0.3))
        }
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

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(text)
                .font(font)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, alignment: alignment)
            ScrollingLine(text: text, font: font, duration: duration)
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
                    Text(text)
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

/// A lyric line that fills with full color as it is sung.
struct KaraokeText: View {
    let text: String
    let font: Font
    let style: AnyShapeStyle
    let progress: Double

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(style)
            .lineLimit(1)
            .minimumScaleFactor(0.42)
            .opacity(0.42)
            .overlay(alignment: .leading) {
                Text(text)
                    .font(font)
                    .foregroundStyle(style)
                    .lineLimit(1)
                    .minimumScaleFactor(0.42)
                    .mask(alignment: .leading) {
                        GeometryReader { proxy in
                            Rectangle().frame(width: proxy.size.width * min(max(progress, 0), 1))
                        }
                    }
            }
    }
}

extension View {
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
