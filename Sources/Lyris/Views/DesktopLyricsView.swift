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

    var body: some View {
        let appearance = model.preferences.appearance
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            DesktopLyricsContent(
                appearance: appearance,
                artwork: model.player.artwork,
                artworkColor: model.artworkColor,
                primary: primary(moment),
                secondary: secondary(moment, appearance: appearance),
                sweep: model.sweep(moment),
                lineID: moment.index ?? -1,
                isLyric: moment.current.map { !$0.isInterlude } ?? false,
                trackInfo: trackInfo,
                fontName: model.preferences.lyricFontName
            )
        }
        .background { grabArea(appearance) }
        .overlay(alignment: controlsAlignment) {
            if hover.isHovering {
                controls
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if showsLockNotice && !hover.isHovering {
                Text("已锁定，鼠标会穿透。按住 ⌥ 把鼠标移过来，或点菜单栏的 Lyris 图标，都能解锁")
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
                .help("拖动可以移动；不想挡住鼠标就锁定")
        }
    }

    /// Three groups with room between them: playback, the song (like and
    /// playlists), and the bar itself (style, lock, lyrics window, look).
    private var controls: some View {
        HStack(spacing: 0) {
            TransportControls(player: model.player, size: 12, spacing: 16)
                .padding(.horizontal, 14)
            Divider().frame(height: 16)
            // Only signed in to Spotify; without it the group and its
            // divider would leave an empty gap.
            if model.spotify.canSaveCurrentTrack {
                HStack(spacing: 14) {
                    LikeButton(model: model, size: 13)
                    PlaylistMenu(model: model, size: 12)
                }
                .padding(.horizontal, 14)
                Divider().frame(height: 16)
            }
            HStack(spacing: 16) {
                StyleSwitchMenu(current: .desktopLyrics, size: 12)
                // Locked, the bar only shows while ⌥ is held over it.
                let locked = model.preferences.desktopLyricsLocked
                Button {
                    model.preferences.desktopLyricsLocked.toggle()
                } label: {
                    Label(locked ? "解锁" : "锁定（鼠标穿透）", systemImage: locked ? "lock.open" : "lock")
                        .foregroundStyle(locked ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.primary))
                }
                .help(locked ? "解锁：可以拖动、点按" : "锁定：鼠标穿透。按住 ⌥ 把鼠标移过来，或点菜单栏的 Lyris 都能解锁")
                Button {
                    model.openSettings()
                } label: {
                    Label("调整外观", systemImage: "slider.horizontal.3")
                }
                .help("调整外观")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 10)
        .padding(.trailing, controlsAlignment == .top ? 0 : 18)
    }

    private var controlsAlignment: Alignment {
        let appearance = model.preferences.appearance
        return appearance.fitsContentWidth && appearance.alignment == .center ? .top : .topTrailing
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
    var trackInfo = ""
    var fontName = ""

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let frameAlignment = Alignment(horizontal: horizontal, vertical: .center)
        let content = Group {
            if appearance.showsArtwork {
                // The cover sits right beside the text, so centered lyrics
                // and their cover stay together instead of leaving a gap.
                HStack(spacing: 14) {
                    ArtworkView(artwork: artwork, size: appearance.artworkSize, cornerRadius: 10)
                    lines
                        .layoutPriority(1)
                }
            } else {
                lines
            }
        }

        if appearance.fitsContentWidth {
            content
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .frame(minWidth: 320, maxHeight: .infinity)
                .background(LyricsBackground(appearance: appearance, cornerRadius: 24, artworkTint: artworkColor, artwork: artwork))
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
                .animation(.easeOut(duration: 0.25), value: lineID)
        } else {
            content
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .animation(.easeOut(duration: 0.28), value: lineID)
                .padding(.horizontal, 22)
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LyricsBackground(appearance: appearance, cornerRadius: 24, artworkTint: artworkColor, artwork: artwork))
                .padding(8)
        }
    }

    private var horizontal: HorizontalAlignment {
        appearance.alignment == .center ? .center : .leading
    }

    private var lines: some View {
        let style = appearance.textStyle(artwork: artworkColor)
        let primaryFont = LyricFont.font(family: fontName, size: appearance.primaryFontSize, weight: appearance.fontWeight.primary)
        let secondaryFont = LyricFont.font(family: fontName, size: appearance.secondaryFontSize, weight: appearance.fontWeight.secondary)
        let textIsLight = appearance.textIsLight(artwork: artworkColor, colorScheme: colorScheme)
        return VStack(alignment: horizontal, spacing: 3) {
            if appearance.showsTrackInfo, !trackInfo.isEmpty {
                Text(trackInfo)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(style)
                    .opacity(0.68)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            ZStack {
                VStack(alignment: horizontal, spacing: 4) {
                    SweepText.make(primary, progress: isLyric ? sweep : nil, style: style)
                        .font(primaryFont)
                        .lineLimit(1)
                        .minimumScaleFactor(0.42)
                    if appearance.secondLine != .none, !secondary.isEmpty {
                        Text(secondary)
                            .font(secondaryFont)
                            .foregroundStyle(style)
                            .opacity(0.78)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .id(lineID)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 8)),
                    removal: .opacity.combined(with: .offset(y: -8))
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
