import AppKit
import LyrisKit
import SwiftUI

/// The island at the top of the screen. On every display it is flat
/// against the top edge with straight sides, black at the top as if it
/// grew out of a camera housing, and rounded only at the bottom. It does
/// not flare outward where it meets the edge (on a light or translucent
/// menu bar the flares read as two small sharp points) and it does not
/// float below the edge (a gap there looks like a part not fitted).
struct IslandView: View {
    let model: AppModel
    let state: IslandState

    @Environment(\.rendersStatically) private var rendersStatically

    private var display: DisplayDescriptor? { state.display }
    private var metrics: IslandMetrics { model.preferences.islandSize.metrics }
    private var notchHeight: CGFloat { display.map { IslandLayout.notchSize(on: $0).height } ?? 0 }

    private var usesNotchBlend: Bool { model.preferences.islandHasBlackTop }

    var body: some View {
        let metrics = metrics
        let lyricWidth = model.preferences.islandFitsLyrics ? state.lyricWidth : nil
        let compact = display.map { IslandLayout.compactSize(on: $0, metrics: metrics, lyricWidth: lyricWidth) } ?? .zero
        let expanded = display.map { IslandLayout.expandedSize(on: $0, metrics: metrics, showsQueue: state.showsQueue) } ?? .zero
        let size = state.isExpanded ? expanded : compact
        let bottomRadius: CGFloat = state.isExpanded ? IslandLayout.expandedCornerRadius : IslandLayout.compactCornerRadius
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: 0,
            style: .continuous
        )

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if model.preferences.islandBackdrop == .prism {
                    // Draw outer shadow behind the glass (punched out inside) so
                    // SwiftUI never rasterizes `.glassEffect` offscreen and the
                    // drop shadow never greys out the transparent crystal interior.
                    IslandOuterShadow(
                        shape: shape,
                        opacity: state.isExpanded ? 0.34 : 0.18,
                        radius: state.isExpanded ? IslandLayout.shadowRadius : 8,
                        y: state.isExpanded ? IslandLayout.shadowDrop : 3
                    )
                    islandBackdropView(shape: shape, size: size)
                } else {
                    islandBackdropView(shape: shape, size: size)
                        // The panel is sized for this shadow (IslandLayout.shadowMargin):
                        // a larger one is cut off by the panel's edge in a straight line.
                        .shadow(
                            color: .black.opacity(state.isExpanded ? 0.34 : 0.18),
                            radius: state.isExpanded ? IslandLayout.shadowRadius : 8,
                            y: state.isExpanded ? IslandLayout.shadowDrop : 3
                        )
                }
                Group {
                    if state.isExpanded {
                        expandedContent
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    } else {
                        compactContent(metrics: metrics, width: compact.width)
                            .transition(.opacity)
                    }
                }
                .shadow(
                    color: model.preferences.islandBackdrop == .prism ? .black.opacity(0.32) : .clear,
                    radius: model.preferences.islandBackdrop == .prism ? 2 : 0,
                    y: model.preferences.islandBackdrop == .prism ? 0.8 : 0
                )
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(shape)
            }
            .frame(width: size.width, height: size.height)
            .offset(y: state.isDodging ? -(size.height + 16) : 0)
            .scaleEffect(x: state.isDodging ? 0.94 : 1, y: state.isDodging ? 0.86 : 1, anchor: .top)
            .opacity(state.isDodging ? 0 : 1)
            .allowsHitTesting(!state.isDodging)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: state.isExpanded)
        .animation(
            state.isDodging
                ? .spring(response: 0.24, dampingFraction: 0.88)
                : .spring(response: 0.34, dampingFraction: 0.84),
            value: state.isDodging
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: state.showsQueue)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.preferences.islandSize)
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: lyricWidth)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func islandBackdropView(shape: UnevenRoundedRectangle, size: CGSize) -> some View {
        let style = model.preferences.islandBackdrop
        if style == .black {
            shape.fill(Color.black)
        } else if style == .prism {
            // Keep `.glassEffect` unclipped and unshadowed so macOS WindowServer
            // renders true live optical refraction (just like Card & Desktop lyrics).
            let hasHardwareNotch = display?.notch != nil
            let blend = usesNotchBlend
            let capEnd = max(0.16, min(0.72, notchHeight / max(size.height, 1)))
            let fadeEnd = min(0.92, capEnd + (state.isExpanded ? 0.14 : 0.18))
            let cornerRadius = state.isExpanded ? IslandLayout.expandedCornerRadius : IslandLayout.compactCornerRadius
            ZStack {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *), !rendersStatically {
                    Color.clear
                        .glassEffect(Glass.regular, in: shape)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
                #else
                shape.fill(.ultraThinMaterial)
                #endif

                PrismGlassSurface(
                    mode: .overlayRim,
                    cornerRadius: cornerRadius,
                    level: 0.25,
                    tint: nil,
                    artwork: model.player.artwork,
                    flatTopCorners: true
                )
                .clipShape(shape)

                if blend {
                    // On notched MacBooks, melt the physical camera housing cleanly
                    // into the crystal glass below; on external monitors without a
                    // notch, keep only a light smoked top veil so the glass shines through.
                    let topOpacity: Double = hasHardwareNotch ? 1.0 : 0.32
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(topOpacity), location: 0),
                            .init(color: .black.opacity(topOpacity), location: capEnd),
                            .init(color: .black.opacity(topOpacity * 0.28), location: (capEnd + fadeEnd) / 2),
                            .init(color: .clear, location: fadeEnd),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(shape)
                }
            }
        } else {
            let blend = usesNotchBlend
            let capEnd = max(0.16, min(0.78, notchHeight / max(size.height, 1)))
            let fadeEnd = min(0.98, capEnd + (state.isExpanded ? 0.24 : 0.30))
            ZStack {
                Group {
                    switch style {
                    case .artwork:
                        Color.black
                        ArtworkBackdrop(artwork: model.player.artwork, shade: 0.08)
                    case .brand:
                        Color.black
                        BrandBackdrop()
                    case .black, .prism:
                        Color.black
                    }
                }
                .clipShape(shape)

                if blend {
                    // Pure black across the physical camera housing height,
                    // melting seamlessly into the skin below.
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: capEnd),
                            .init(color: .black.opacity(0.36), location: (capEnd + fadeEnd) / 2),
                            .init(color: .clear, location: fadeEnd),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(shape)
                }

                shape.stroke(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: blend ? .clear : .white.opacity(0.12), location: capEnd),
                            .init(color: (model.artworkColor ?? .white).opacity(0.34), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.2
                )
                .clipShape(shape)
            }
        }
    }

    // MARK: Compact

    /// Where no camera housing sits in the middle of the top row, the
    /// song is named there, whatever the top looks like.
    private var namesSongInTopBar: Bool { display.map(IslandLayout.namesSong(on:)) ?? false }

    private var songName: String {
        guard let track = model.player.track else { return "" }
        return track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
    }

    private var resolvedCompactHeartStyle: IslandCompactHeartStyle {
        model.preferences.islandCompactHeart.resolved(namesSongInTopBar: namesSongInTopBar)
    }

    private var isCurrentTrackLiked: Bool {
        model.isCurrentTrackLiked == true
    }

    private var showsInteractiveCompactHeart: Bool {
        model.preferences.islandTrigger == .click && model.canLikeCurrentTrack
    }

    private var compactLikeHelp: String {
        let saved = isCurrentTrackLiked
        let music = model.player.source == .appleMusic
        let title = music
            ? (saved ? tr("取消喜爱", "Remove from Favorites") : tr("喜爱这首歌", "Add to Favorites"))
            : (saved ? tr("从喜欢的歌曲中移除", "Remove from Liked Songs") : tr("加入喜欢的歌曲", "Add to Liked Songs"))
        return model.likeMessage ?? title
    }

    @ViewBuilder
    private func compactHeartGlyph(size: CGFloat, interactive: Bool) -> some View {
        let saved = isCurrentTrackLiked
        if interactive {
            Button {
                guard model.isCurrentTrackLiked != nil, !model.isUpdatingLike else { return }
                model.toggleLike()
            } label: {
                Image(systemName: saved ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(saved ? BrandBackdrop.coral : .white.opacity(0.38))
                    .contentTransition(.symbolEffect(.replace))
                    .padding(.horizontal, 3)
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(compactLikeHelp)
            .accessibilityLabel(compactLikeHelp)
        } else if saved {
            Image(systemName: "heart.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(BrandBackdrop.coral)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func compactTopBarTitle(
        heartStyle: IslandCompactHeartStyle,
        interactiveHeart: Bool,
        liked: Bool
    ) -> some View {
        if heartStyle == .titleDot, (interactiveHeart || liked), let track = model.player.track {
            HStack(spacing: interactiveHeart ? 2 : 5) {
                Text(track.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                compactHeartGlyph(size: 10, interactive: interactiveHeart)
                    .fixedSize()
                    .layoutPriority(1)
                if !track.artist.isEmpty {
                    Text(track.artist)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.82))
        } else {
            Text(songName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private func compactRightWing(
        wing: CGFloat,
        heartStyle: IslandCompactHeartStyle,
        interactiveHeart: Bool,
        liked: Bool
    ) -> some View {
        let bars = EqualizerBars(isPlaying: model.player.isPlaying, color: model.artworkColor ?? .white)
        if heartStyle == .besideBars && (interactiveHeart || liked) {
            HStack(spacing: IslandLayout.compactBesideBarsSpacing(wingWidth: wing, interactive: interactiveHeart)) {
                compactHeartGlyph(size: 10.5, interactive: interactiveHeart)
                    .fixedSize()
                bars
            }
        } else {
            bars
        }
    }

    private func compactContent(metrics: IslandMetrics, width: CGFloat) -> some View {
        // The wings shrink with a narrowed island; the cover and the bars
        // stay inside them instead of sliding under the camera housing.
        let wing = display.map { min(metrics.wingWidth, IslandLayout.wingWidth(on: $0, compactWidth: width)) } ?? metrics.wingWidth
        let heartStyle = resolvedCompactHeartStyle
        let liked = isCurrentTrackLiked
        let interactiveHeart = showsInteractiveCompactHeart
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ArtworkView(artwork: model.player.artwork, size: max(16, min(24, notchHeight - 8)), cornerRadius: 5)
                    .overlay(alignment: .bottomTrailing) {
                        if heartStyle == .coverBadge && liked {
                            ZStack {
                                Circle()
                                    .fill(Color.black.opacity(0.88))
                                    .frame(width: 13, height: 13)
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(BrandBackdrop.coral)
                            }
                            .offset(x: 3, y: 3)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                    .frame(width: wing)
                if namesSongInTopBar {
                    compactTopBarTitle(heartStyle: heartStyle, interactiveHeart: interactiveHeart, liked: liked)
                        .frame(maxWidth: .infinity)
                } else {
                    Spacer(minLength: 0)
                }
                compactRightWing(wing: wing, heartStyle: heartStyle, interactiveHeart: interactiveHeart, liked: liked)
                    .frame(width: wing)
            }
            .frame(height: notchHeight)
            CompactLyricLines(model: model, metrics: metrics, state: state)
                .padding(.horizontal, 16)
                .frame(height: metrics.shelfHeight)
                .padding(.bottom, 2)
        }
        .overlay(alignment: .bottom) {
            LikeNoticeFlash(model: model, compact: true)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
        }
        .contentShape(Rectangle())
        .onTapGesture { state.isExpanded = true }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(tr("展开播放控制", "Expand playback controls"))
    }

    // MARK: Expanded

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.frame(height: max(notchHeight - 4, 4))
            HStack(spacing: 12) {
                ArtworkView(artwork: model.player.artwork, size: 46, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.player.track?.title ?? "")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(model.player.track?.artist ?? "")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        OnlineArtworkHint(model: model, compact: true)
                    }
                }
                Spacer(minLength: 8)
                FullTransport(model: model, size: 14, spacing: 14)
                Divider().frame(height: 22).overlay(Color.white.opacity(0.15))
                HStack(spacing: 12) {
                    LikeButton(model: model, size: 13)
                    PlaylistMenu(model: model, size: 13)
                    QueueButton(isOn: Binding(get: { state.showsQueue }, set: { state.showsQueue = $0 }), size: 13)
                    DevicesMenu(model: model, size: 13)
                    StyleSwitchMenu(model: model, current: .island, size: 13)
                    SettingsGearButton(model: model, surface: .island, size: 13.5)
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
            ExpandedLyricLines(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
            PlaybackProgress(
                player: model.player,
                interactive: true,
                showsTimes: true,
                tint: .white,
                accessory: AnyView(VolumeBar(model: model, width: 110, size: 11, tint: .white))
            )
            if state.showsQueue {
                UpNextList(model: model, rowHeight: 22, fontSize: 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: IslandLayout.queueHeight - 14)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            VolumeFlash(model: model)
                .padding(.bottom, 4)
        }
        .overlay(alignment: .bottom) {
            LikeNoticeFlash(model: model)
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
        }
        // Opened by a click, closed by one: anywhere that is not a button
        // or a slider (those take the click first). Opened by hovering, it
        // closes when the pointer leaves, and a click changes nothing.
        .contentShape(Rectangle())
        .onTapGesture {
            if model.preferences.islandTrigger == .click { state.isExpanded = false }
        }
        .accessibilityAction(.escape) { state.isExpanded = false }
    }
}

/// Lyric and translation (or the next line) under the camera housing.
/// Long lines scroll instead of shrinking or being cut off.
private struct CompactLyricLines: View {
    let model: AppModel
    let metrics: IslandMetrics
    let state: IslandState

    var body: some View {
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            let duration = model.lineDuration(moment)
            let primary = primary(moment)
            let secondary = moment.current == nil ? "" : model.secondLine(moment)
            ZStack {
                VStack(spacing: 2) {
                    MarqueeText(
                        text: primary,
                        font: LyricFont.font(family: model.preferences.lyricFontName, size: metrics.primaryFontSize, weight: .semibold),
                        duration: duration,
                        sweep: model.sweep(moment)
                    )
                    .foregroundStyle(.white.opacity(moment.current == nil ? 0.7 : 1))
                    if !secondary.isEmpty {
                        MarqueeText(
                            text: secondary,
                            font: LyricFont.font(family: model.preferences.lyricFontName, size: metrics.secondaryFontSize, weight: .medium),
                            duration: duration
                        )
                        .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .id(moment.index ?? -1)
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.25), value: moment.index)
            .onChange(of: TextWidth.islandLines(primary, secondary, metrics: metrics, family: model.preferences.lyricFontName), initial: true) { _, width in
                state.lyricWidth = width
            }
        }
    }

    private func primary(_ moment: LyricMoment) -> String {
        if let line = moment.current {
            return line.isInterlude ? "♪" : line.text
        }
        return model.statusLine()
    }
}

/// Current line plus translation or the next line, for the expanded island.
private struct ExpandedLyricLines: View {
    let model: AppModel

    var body: some View {
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            let duration = model.lineDuration(moment)
            let fontName = model.preferences.lyricFontName
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 3) {
                    MarqueeText(
                        text: primaryText(moment),
                        font: LyricFont.font(family: fontName, size: 17, weight: .semibold),
                        duration: duration,
                        alignment: .leading,
                        sweep: model.sweep(moment)
                    )
                    if moment.current == nil && model.lyrics.state == .notFound {
                        ManualSearchHint(model: model, size: 12.5)
                            .foregroundStyle(.white.opacity(0.75))
                    } else if moment.current == nil && model.isUnsyncedLyrics {
                        UnsyncedLyricsActions(model: model, size: 12.5)
                            .foregroundStyle(.white.opacity(0.78))
                    } else {
                        MarqueeText(
                            text: model.secondLine(moment),
                            font: LyricFont.font(family: fontName, size: 13, weight: .medium),
                            duration: duration,
                            alignment: .leading
                        )
                        .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .id(moment.index ?? -1)
                .transition(.opacity.combined(with: .offset(y: 4)))
            }
            .animation(.easeOut(duration: 0.25), value: moment.index)
        }
    }

    private func primaryText(_ moment: LyricMoment) -> String {
        if let line = moment.current {
            return line.isInterlude ? "♪" : line.text
        }
        return model.statusLine()
    }
}

extension Color {
    /// Brightens a cover tint so it reads on black.
    func lifted() -> Color {
        let color = NSColor(self).usingColorSpace(.sRGB) ?? .white
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(saturation, 0.6), brightness: max(brightness, 0.85))
    }
}

/// Outer drop shadow for the flat-top Dynamic Island when using translucent
/// Prism Glass: punches out the interior so the shadow never darkens the glass
/// or forces `.glassEffect` into an offscreen raster layer.
private struct IslandOuterShadow: View {
    let shape: UnevenRoundedRectangle
    var opacity: Double
    var radius: CGFloat
    var y: CGFloat

    var body: some View {
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity(opacity), radius: radius, y: y)
            .mask {
                ZStack {
                    Rectangle().padding(-(radius * 3 + abs(y)))
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// Measures a line in the system font, the way SwiftUI draws it.
enum TextWidth {
    /// Width the island's two lines need on one line each, plus the side
    /// padding, in steps of 8 points so the island does not twitch.
    static func islandLines(_ primary: String, _ secondary: String, metrics: IslandMetrics, family: String = "") -> CGFloat {
        let first = of(primary, size: metrics.primaryFontSize, weight: .semibold, family: family)
        let second = of(secondary, size: metrics.secondaryFontSize, weight: .medium, family: family)
        let width = max(first, second) + 32 + 6
        return (width / 8).rounded(.up) * 8
    }

    static func of(_ text: String, size: CGFloat, weight: NSFont.Weight, family: String = "") -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = LyricFont.nsFont(family: family, size: size, weight: weight)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}
