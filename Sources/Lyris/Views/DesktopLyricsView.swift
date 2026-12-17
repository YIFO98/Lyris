import AppKit
import LyrisKit
import SwiftUI

/// Large lyric bar that can sit anywhere on a display. Its glass, opacity,
/// type size and colors come from `LyricsAppearance`. Controls appear on
/// hover; hiding it on a display is in the right-click menu. When locked it
/// lets every click through.
struct DesktopLyricsView: View {
    let model: AppModel
    let hover: HoverState

    /// Shown for a few seconds after locking, so it is clear how to undo.
    @State private var showsLockNotice = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let appearance = model.preferences.appearance
        VStack(spacing: 0) {
            if hover.showsQueue && hover.queueAbove { queuePanel(appearance) }
            lyricsBar(appearance)
                .frame(height: appearance.desktopHeight)
            if hover.showsQueue && !hover.queueAbove { queuePanel(appearance) }
        }
        .overlay(alignment: .top) {
            if showsLockNotice && !hover.isHovering {
                Text(tr("已锁定，鼠标会穿透。按住 ⌥ 把鼠标移过来，或点菜单栏的 Lyris 图标，都能解锁", "Locked: clicks pass through. Hold ⌥ and move the pointer here, or click the Lyris icon in the menu bar, to unlock"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
                    .padding(.top, 6)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: hover.isHovering)
        .animation(.easeOut(duration: 0.25), value: showsLockNotice)
        .onChange(of: model.preferences.desktopLyricsLocked) { _, locked in
            showsLockNotice = locked
        }
        .task(id: showsLockNotice) {
            guard showsLockNotice else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { showsLockNotice = false }
        }
    }

    /// "队列" under the bar, or above it when the bar sits low.
    private func queuePanel(_ appearance: LyricsAppearance) -> some View {
        let width = min(model.preferences.desktopLyricsWidth, DesktopQueueLayout.maximumWidth)
        return UpNextList(model: model, rowHeight: 24, fontSize: 12.5)
            .foregroundStyle(appearance.background == .none ? AnyShapeStyle(Color.white) : appearance.textStyle(artwork: model.artworkColor))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(width: width - 16, height: DesktopQueueLayout.height - 8)
            .background {
                // With no background the list still needs one to be read.
                let look = appearance.background == .none ? Self.queueFallback : appearance
                LyricsBackground(appearance: look, cornerRadius: 18, artworkTint: model.artworkColor, artwork: model.player.artwork)
                    .background(OuterShadow(cornerRadius: 18, opacity: 0.22, radius: 5, y: 2))
            }
            .frame(maxWidth: .infinity, alignment: appearance.alignment == .center ? .center : .leading)
            .padding(.horizontal, 8)
            .padding(hover.queueAbove ? .top : .bottom, 8)
            .environment(\.colorScheme, appearance.colorScheme(system: colorScheme))
            .transition(.opacity)
    }

    private static var queueFallback: LyricsAppearance {
        var look = LyricsAppearance()
        look.background = .solid
        look.backgroundOpacity = 0.82
        return look
    }

    private func lyricsBar(_ appearance: LyricsAppearance) -> some View {
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            let primary = primary(moment)
            let secondary = secondary(moment, appearance: appearance)
            // Fitted to the line, the bar has no empty glass on either side;
            // the panel stays full width and is clear around it.
            let fit = model.preferences.desktopFitsLyrics
                ? DesktopFit.width(
                    primary: primary,
                    secondary: secondary,
                    trackInfo: trackInfo,
                    fontName: model.preferences.lyricFontName,
                    appearance: appearance,
                    maximum: model.preferences.desktopLyricsWidth
                )
                : nil
            DesktopLyricsContent(
                appearance: appearance,
                artwork: model.player.artwork,
                artworkColor: model.artworkColor,
                primary: primary,
                secondary: secondary,
                sweep: model.sweep(moment),
                lineID: moment.index ?? -1,
                isLyric: moment.current.map { !$0.isInterlude } ?? false,
                castsShadow: true,
                trackInfo: trackInfo,
                hidesTrackInfo: hover.isHovering,
                fontName: model.preferences.lyricFontName
            )
            // Faded to stay out of the way; clear again under the pointer.
            .opacity(hover.isHovering ? 1 : appearance.overallOpacity)
            .animation(.easeOut(duration: 0.2), value: hover.isHovering)
            .overlay(alignment: .bottom) {
                VolumeFlash(model: model)
                    .padding(.bottom, 2)
            }
            .overlay(alignment: .bottom) {
                LikeNoticeFlash(model: model)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 8)
            }
            .background { grabArea(appearance) }
            .overlay(alignment: .bottom) {
                // No line plays, so the room under the status is free.
                if hover.isHovering && moment.current == nil
                    && (model.lyrics.state == .notFound || model.isUnsyncedLyrics)
                    && !model.preferences.desktopLyricsLocked {
                    Group {
                        if model.isUnsyncedLyrics {
                            UnsyncedLyricsActions(model: model, size: 12)
                        } else {
                            ManualSearchHint(model: model, size: 12)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.regularMaterial))
                    .environment(\.colorScheme, controlColorScheme(for: appearance))
                    .padding(.bottom, 6)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if hover.isHovering {
                    controls(for: appearance)
                        .transition(.opacity)
                }
            }
            // Under the pointer a fitted bar widens so the whole control
            // bar fits, up to the width set in settings.
            .frame(width: hover.isHovering ? fit.map { max($0, min(Self.controlBarWidth, model.preferences.desktopLyricsWidth)) } : fit)
            .frame(maxWidth: .infinity, alignment: appearance.alignment == .center ? .center : .leading)
            .animation(.spring(response: 0.45, dampingFraction: 0.88), value: fit)
            .animation(.spring(response: 0.4, dampingFraction: 0.9), value: hover.isHovering)
        }
    }

    /// With no background, clicks between the letters fall through to the
    /// window below, so the bar could hardly be grabbed. While unlocked an
    /// almost invisible layer covers the bar and catches them; on hover it
    /// shows a faint outline of the area that drags. Locked, nothing is
    /// drawn and every click passes through.
    @ViewBuilder
    private func grabArea(_ appearance: LyricsAppearance) -> some View {
        if appearance.background == .none && !model.preferences.desktopLyricsLocked {
            let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
            shape
                // Just above zero alpha, which the window server treats as
                // empty and lets clicks through.
                .fill(Color.black.opacity(hover.isHovering ? 0.14 : 0.015))
                .overlay {
                    if hover.isHovering {
                        shape.strokeBorder(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    }
                }
                .padding(8)
                .help(tr("拖动可以移动；不想挡住鼠标就锁定", "Drag to move. Lock it to keep it out of the pointer’s way"))
        }
    }

    /// Like Spotify's player bar: shuffle, previous, play, next, repeat;
    /// the volume bar; the song (heart, playlists), the queue, the device
    /// and more playback; then the bar itself (style, lock, look). Adapts
    /// its tint and color scheme to blend seamlessly with the lyric card.
    private func controls(for appearance: LyricsAppearance) -> some View {
        let scheme = controlColorScheme(for: appearance)
        return ViewThatFits(in: .horizontal) {
            controlBar(full: true, appearance: appearance, scheme: scheme)
            controlBar(full: false, appearance: appearance, scheme: scheme)
        }
        .environment(\.colorScheme, scheme)
        .padding(.top, 10)
        .padding(.horizontal, 18)
    }

    private func controlColorScheme(for appearance: LyricsAppearance) -> ColorScheme {
        switch appearance.background {
        case .artwork, .brand:
            return .dark
        case .prism where appearance.tint == .artwork:
            return .dark
        case .solid:
            let fill = appearance.resolvedTint(artwork: model.artworkColor) ?? .black
            return fill.isLight ? .light : .dark
        case .prism, .frosted:
            return appearance.colorScheme(system: colorScheme)
        case .none:
            return colorScheme
        }
    }

    /// Compact full control bar fits cleanly even on narrower desktop lyrics.
    static let controlBarWidth: CGFloat = 510

    private func controlBar(full: Bool, appearance: LyricsAppearance, scheme: ColorScheme) -> some View {
        let isDark = scheme == .dark
        return HStack(spacing: 0) {
            HStack(spacing: full ? 10 : 8) {
                if full {
                    FullTransport(model: model, size: 11.5, spacing: 10)
                } else {
                    TransportControls(player: model.player, size: 11.5, spacing: 8)
                }
            }
            .padding(.horizontal, full ? 11 : 9)
            if model.player.volume != nil {
                Divider().frame(height: 15)
                VolumeBar(model: model, width: full ? 62 : 48, size: 11.5)
                    .padding(.horizontal, full ? 10 : 8)
            }
            Divider().frame(height: 15)
            // The heart and playlists show only when they work (signed in
            // to Spotify, or Apple Music); the rest always.
            HStack(spacing: full ? 10 : 8) {
                if model.player.track != nil {
                    LikeButton(model: model, size: 12)
                    if full { PlaylistMenu(model: model, size: 11.5) }
                }
                QueueButton(isOn: Binding(get: { hover.showsQueue }, set: { hover.showsQueue = $0 }), size: 11.5)
                DevicesMenu(model: model, size: 11.5)
            }
            .padding(.horizontal, full ? 10 : 8)
            Divider().frame(height: 15)
            HStack(spacing: full ? 11 : 9) {
                StyleSwitchMenu(model: model, current: .desktopLyrics, size: 11.5)
                // Locked, the bar only shows while ⌥ is held over it.
                let locked = model.preferences.desktopLyricsLocked
                Button {
                    model.preferences.desktopLyricsLocked.toggle()
                } label: {
                    Label(locked ? tr("解锁", "Unlock") : tr("锁定（鼠标穿透）", "Lock (click-through)"), systemImage: locked ? "lock.open" : "lock")
                        .foregroundStyle(locked ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.primary))
                }
                .help(locked ? tr("解锁：可以拖动、点按", "Unlock: drag and click again") : tr("锁定：鼠标穿透。按住 ⌥ 把鼠标移过来，或点菜单栏的 Lyris 都能解锁", "Lock: clicks pass through. Hold ⌥ and move the pointer here, or click Lyris in the menu bar, to unlock"))
                SettingsGearButton(model: model, surface: .desktopLyrics, size: 12)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(.horizontal, full ? 10 : 8)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .padding(.vertical, 7)
        .background {
            if appearance.background == .none {
                Capsule().fill(.regularMaterial)
            } else {
                Capsule()
                    .fill(isDark ? Color.black.opacity(0.28) : Color.white.opacity(0.45))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                                lineWidth: 0.5
                            )
                    )
            }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var trackInfo: String {
        guard model.preferences.appearance.showsTrackInfo, let track = model.player.track else { return "" }
        return track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
    }

    private func primary(_ moment: LyricMoment) -> String {
        if let line = moment.current {
            return line.isInterlude ? "♪" : line.text
        }
        return model.statusLine()
    }

    private func secondary(_ moment: LyricMoment, appearance: LyricsAppearance) -> String {
        guard moment.current != nil else { return "" }
        switch appearance.secondLine {
        case .translation: return model.secondLine(moment)
        case .next: return model.secondLine(moment, preferTranslation: false)
        case .none: return ""
        }
    }
}

/// Width of desktop lyrics fitted to the current line: both lines on one
/// line each, the cover and the padding, at least wide enough for the hover
/// bar and at most the width set in settings. In steps of 16 points so the
/// bar does not twitch between similar lines.
enum DesktopQueueLayout {
    /// Extra panel height while the queue list shows.
    static let height: CGFloat = 228
    static let maximumWidth: CGFloat = 520
}

enum DesktopFit {
    static let minimumWidth: CGFloat = 360

    static func width(
        primary: String,
        secondary: String,
        trackInfo: String = "",
        fontName: String = "",
        appearance: LyricsAppearance,
        maximum: CGFloat
    ) -> CGFloat {
        let weight = appearance.fontWeight.nsWeight
        let first = TextWidth.of(primary, size: appearance.primaryFontSize, weight: weight, family: fontName)
        let second = appearance.secondLine == .none ? 0 : TextWidth.of(secondary, size: appearance.secondaryFontSize, weight: weight, family: fontName)
        let info = appearance.showsTrackInfo ? TextWidth.of(trackInfo, size: 12, weight: .medium) : 0
        // A little slack for the outline or halo around the letters.
        var content = max(first, second, info) + 8
        if appearance.showsArtwork { content += appearance.artworkSize + 14 }
        let outer = content + 22 * 2 + 8 * 2
        let stepped = (outer / 16).rounded(.up) * 16
        return min(max(stepped, minimumWidth), max(maximum, minimumWidth))
    }
}

extension LyricsAppearance.FontWeight {
    /// For measuring text: the first line's weight, also used for the
    /// lighter second line so the estimate errs wide.
    var nsWeight: NSFont.Weight {
        switch self {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .bold: .bold
        }
    }
}

/// The desktop lyrics drawn from plain values, shared by the live panel and
/// the preview in Settings.
struct DesktopLyricsContent: View {
    let appearance: LyricsAppearance
    let artwork: Artwork?
    let artworkColor: Color?
    let primary: String
    let secondary: String
    /// Sung part of the line, nil when the sweep is off.
    let sweep: Double?
    let lineID: Int
    var isLyric = true
    /// The bar draws its own shadow, outside its shape only (the panel has
    /// none); the settings preview leaves it out.
    var castsShadow = false
    /// "Song · Artist" above the line, empty when off.
    var trackInfo = ""
    /// Fades out the track info row while hover controls sit along the top edge.
    var hidesTrackInfo = false
    /// Lyric font family, empty for the system font.
    var fontName = ""

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let frameAlignment = Alignment(horizontal: horizontal, vertical: .center)
        Group {
            if appearance.showsArtwork {
                // The cover sits right beside the text, so centered lyrics
                // and their cover stay together instead of leaving a gap.
                HStack(spacing: 14) {
                    ArtworkView(artwork: artwork, size: appearance.artworkSize, cornerRadius: 10)
                    lines
                        .layoutPriority(1)
                }
                .frame(maxWidth: .infinity, alignment: frameAlignment)
            } else {
                lines
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
            }
        }
        .animation(.easeOut(duration: 0.28), value: lineID)
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LyricsBackground(appearance: appearance, cornerRadius: 24, artworkTint: artworkColor, artwork: artwork)
                .background {
                    if castsShadow && appearance.background != .none {
                        OuterShadow(cornerRadius: 24, opacity: 0.22, radius: 5, y: 2)
                    }
                }
        }
        .padding(8)
        .environment(\.colorScheme, appearance.colorScheme(system: colorScheme))
    }

    private var horizontal: HorizontalAlignment {
        appearance.alignment == .center ? .center : .leading
    }

    private var lines: some View {
        let style = appearance.textStyle(artwork: artworkColor)
        let primaryFont = LyricFont.font(family: fontName, size: appearance.primaryFontSize, weight: appearance.fontWeight.primary)
        let secondaryFont = LyricFont.font(family: fontName, size: appearance.secondaryFontSize, weight: appearance.fontWeight.secondary)
        let textIsLight = appearance.textIsLight(artwork: artworkColor, colorScheme: appearance.colorScheme(system: colorScheme))
        return VStack(alignment: horizontal, spacing: 3) {
            if appearance.showsTrackInfo, !trackInfo.isEmpty {
                Text(trackInfo)
                    .font(.system(size: 12, weight: textIsLight ? .medium : .semibold))
                    .foregroundStyle(style)
                    .opacity(hidesTrackInfo ? 0 : (textIsLight ? 0.72 : 0.78))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            ZStack {
                VStack(alignment: horizontal, spacing: 4) {
                    SweepText.make(
                        primary,
                        progress: isLyric ? sweep : nil,
                        style: style,
                        dimmed: textIsLight ? SweepText.dimmed : 0.54
                    )
                    .font(primaryFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.42)
                    if appearance.secondLine != .none, !secondary.isEmpty {
                        Text(secondary)
                            .font(secondaryFont)
                            .foregroundStyle(style)
                            .opacity(textIsLight ? 0.80 : 0.84)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .id(lineID)
                // Old line out fast, new line in after it, so they never overlap.
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 8)).animation(.easeOut(duration: 0.24).delay(0.08)),
                    removal: .opacity.animation(.easeIn(duration: 0.08))
                ))
            }
        }
        .lyricLegibility(
            appearance.resolvedLegibility,
            halo: textIsLight ? .black : .white,
            strong: appearance.background == .none
        )
    }
}
