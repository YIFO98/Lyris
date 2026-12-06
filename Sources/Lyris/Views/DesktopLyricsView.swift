import AppKit
import LyrisKit
import SwiftUI

/// Large lyric bar that can sit anywhere on a display. Its glass, opacity,
/// type size and colors come from `LyricsAppearance`. Controls appear on
/// hover; when locked it lets every click through.
struct DesktopLyricsView: View {
    let model: AppModel
    let hover: HoverState
    var onHide: () -> Void = {}

    var body: some View {
        let appearance = model.preferences.appearance
        TimelineView(.animation(minimumInterval: appearance.karaoke ? 1.0 / 30 : 0.1, paused: !model.player.isPlaying)) { _ in
            let moment = model.moment()
            DesktopLyricsContent(
                appearance: appearance,
                artwork: model.player.artwork,
                artworkColor: model.artworkColor,
                primary: primary(moment),
                secondary: secondary(moment, appearance: appearance),
                progress: moment.current == nil ? 0 : moment.progress,
                lineID: moment.index ?? -1,
                isLyric: moment.current.map { !$0.isInterlude } ?? false
            )
        }
        .overlay(alignment: .topTrailing) {
            if hover.isHovering {
                controls
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: hover.isHovering)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            TransportControls(player: model.player, size: 11, spacing: 12)
            Divider().frame(height: 14)
            HStack(spacing: 10) {
                LikeButton(model: model, size: 11)
                Button {
                    model.preferences.desktopLyricsLocked = true
                } label: {
                    Label("锁定（鼠标穿透，可在菜单栏解锁）", systemImage: "lock")
                }
                Button {
                    model.openLyricsWindow()
                } label: {
                    Label("打开歌词窗口", systemImage: "quote.bubble")
                }
                Button {
                    model.openSettings()
                } label: {
                    Label("调整外观", systemImage: "slider.horizontal.3")
                }
                Button(action: onHide) {
                    Label("这块屏幕不再显示", systemImage: "xmark")
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 12)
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
    let progress: Double
    let lineID: Int
    var isLyric = true

    var body: some View {
        let style = appearance.textStyle(artwork: artworkColor)
        let horizontal: HorizontalAlignment = appearance.alignment == .center ? .center : .leading
        let primaryFont = Font.system(size: appearance.primaryFontSize, weight: .semibold)

        HStack(spacing: 14) {
            if appearance.showsArtwork {
                ArtworkView(artwork: artwork, size: appearance.artworkSize, cornerRadius: 10)
            }
            ZStack {
                VStack(alignment: horizontal, spacing: 4) {
                    if appearance.karaoke && isLyric {
                        KaraokeText(text: primary, font: primaryFont, style: style, progress: progress)
                    } else {
                        Text(primary)
                            .font(primaryFont)
                            .foregroundStyle(style)
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                    }
                    if appearance.secondLine != .none, !secondary.isEmpty {
                        Text(secondary)
                            .font(.system(size: appearance.secondaryFontSize, weight: .medium))
                            .foregroundStyle(style)
                            .opacity(0.72)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: horizontal, vertical: .center))
                .id(lineID)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 8)),
                    removal: .opacity.combined(with: .offset(y: -8))
                ))
            }
            .animation(.easeOut(duration: 0.28), value: lineID)
        }
        .lyricShadow(opacity: shadowOpacity)
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LyricsBackground(appearance: appearance, cornerRadius: 24, artworkTint: artworkColor))
        .padding(8)
    }

    private var shadowOpacity: Double {
        guard appearance.shadow else { return 0 }
        return appearance.background == .none ? 0.6 : 0.22
    }
}
