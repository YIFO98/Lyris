import AppKit
import LyrisKit
import SwiftUI

enum CardLayout {
    static let size = CGSize(width: 340, height: 154)
    static let cornerRadius: CGFloat = 22
}

/// A small now-playing card: cover, song, the current line and its
/// translation. Controls replace the song name while the pointer is over it.
/// Its background has its own settings, apart from the desktop lyrics.
struct CardView: View {
    let model: AppModel
    let hover: HoverState

    var body: some View {
        let appearance = model.preferences.cardAppearance.lyrics
        let artwork = model.artworkColor
        let text = appearance.textStyle(artwork: artwork)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ArtworkView(artwork: model.player.artwork, size: 40, cornerRadius: 9)
                ZStack(alignment: .leading) {
                    if hover.isHovering {
                        controls
                            .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.player.track?.title ?? "")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(model.player.track?.artist ?? "")
                                .font(.system(size: 11))
                                .opacity(0.65)
                        }
                        .lineLimit(1)
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !hover.isHovering {
                    LikeButton(model: model, size: 13)
                        .buttonStyle(.plain)
                }
            }
            CardLyricLines(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            PlaybackProgress(player: model.player, interactive: true, showsTimes: false, tint: artwork ?? .white)
        }
        .foregroundStyle(text)
        .padding(14)
        .frame(width: CardLayout.size.width - 12, height: CardLayout.size.height - 12)
        .background(LyricsBackground(appearance: appearance, cornerRadius: CardLayout.cornerRadius, artworkTint: artwork))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: hover.isHovering)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            TransportControls(player: model.player, size: 12, spacing: 14)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                LikeButton(model: model, size: 12)
                Button {
                    model.openLyricsWindow()
                } label: {
                    Label("打开歌词窗口", systemImage: "quote.bubble")
                }
                .help("打开歌词窗口")
                Button {
                    model.openSettings()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                .help("设置")
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 11.5, weight: .semibold))
            .opacity(0.75)
            .buttonStyle(.plain)
        }
    }
}

private struct CardLyricLines: View {
    let model: AppModel

    var body: some View {
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    SweepText.make(primary(moment), progress: model.sweep(moment))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                    let secondary = moment.current == nil ? "" : model.secondLine(moment)
                    if !secondary.isEmpty {
                        Text(secondary)
                            .font(.system(size: 12, weight: .medium))
                            .opacity(0.65)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .id(moment.index ?? -1)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 6)),
                    removal: .opacity.combined(with: .offset(y: -6))
                ))
            }
            .animation(.easeOut(duration: 0.25), value: moment.index)
        }
    }

    private func primary(_ moment: LyricMoment) -> String {
        if let line = moment.current {
            return line.isInterlude ? "♪" : line.text
        }
        switch model.lyrics.state {
        case .loading: return "正在找歌词…"
        case .notFound: return "没有找到歌词"
        case .failed(let message): return message
        case .loaded(let document) where document.kind == .instrumental: return "纯音乐，请欣赏"
        case .loaded(let document) where document.kind == .unsynced: return "这份歌词没有时间轴"
        default: return "♪"
        }
    }
}
