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
                isLyric: moment.current.map { !$0.isInterlude } ?? false
            )
        }
        .background { grabArea(appearance) }
        .overlay(alignment: .topTrailing) {
            if hover.isHovering {
                controls
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: hover.isHovering)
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
                Button {
                    model.preferences.desktopLyricsLocked = true
                } label: {
                    Label("锁定（鼠标穿透，可在菜单栏解锁）", systemImage: "lock")
                }
                .help("锁定：鼠标穿透，可在菜单栏解锁")
                Button {
                    model.openLyricsWindow()
                } label: {
                    Label("打开歌词窗口", systemImage: "quote.bubble")
                }
                .help("打开歌词窗口")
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
        .padding(.trailing, 18)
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
        .background(LyricsBackground(appearance: appearance, cornerRadius: 24, artworkTint: artworkColor, artwork: artwork))
        .padding(8)
    }

    private var horizontal: HorizontalAlignment {
        appearance.alignment == .center ? .center : .leading
    }

    private var lines: some View {
        let style = appearance.textStyle(artwork: artworkColor)
        let primaryFont = Font.system(size: appearance.primaryFontSize, weight: appearance.fontWeight.primary)
        let textIsLight = appearance.textIsLight(artwork: artworkColor, colorScheme: colorScheme)
        return ZStack {
            VStack(alignment: horizontal, spacing: 4) {
                SweepText.make(primary, progress: isLyric ? sweep : nil, style: style)
                    .font(primaryFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.42)
                if appearance.secondLine != .none, !secondary.isEmpty {
                    Text(secondary)
                        .font(.system(size: appearance.secondaryFontSize, weight: appearance.fontWeight.secondary))
                        .foregroundStyle(style)
                        .opacity(0.78)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .lyricLegibility(
                appearance.resolvedLegibility,
                halo: textIsLight ? .black : .white,
                strong: appearance.background == .none
            )
            .id(lineID)
            .transition(.asymmetric(
                insertion: .opacity.combined(with: .offset(y: 8)),
                removal: .opacity.combined(with: .offset(y: -8))
            ))
        }
    }
}
