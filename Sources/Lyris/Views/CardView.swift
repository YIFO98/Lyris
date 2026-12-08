import AppKit
import LyrisKit
import SwiftUI

enum CardLayout {
    /// Panel size; the card itself is 6 points smaller on each side.
    static let size = CGSize(width: 376, height: 136)
    static let cornerRadius: CGFloat = 20
    /// Extra panel height while the queue list shows under the card.
    static let queueHeight: CGFloat = 196
}

/// A compact now-playing card: the cover on the left; song, the current
/// line, its translation and a seek bar beside it. Controls replace the
/// song name while the pointer is over the card. Its background has its
/// own settings, apart from the desktop lyrics.
struct CardView: View {
    let model: AppModel
    let hover: HoverState

    var body: some View {
        VStack(spacing: 6) {
            if hover.showsQueue && hover.queueAbove { queuePanel }
            card
            if hover.showsQueue && !hover.queueAbove { queuePanel }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: hover.isHovering)
    }

    /// "队列" under the card (above it when the card sits low), on the same
    /// background.
    private var queuePanel: some View {
        let appearance = model.preferences.cardAppearance.lyrics
        let artwork = model.artworkColor
        return UpNextList(model: model, rowHeight: 22, fontSize: 11.5)
            .foregroundStyle(appearance.textStyle(artwork: artwork))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: CardLayout.size.width - 12, height: CardLayout.queueHeight - 6)
            .background(LyricsBackground(appearance: appearance, cornerRadius: 16, artworkTint: artwork, artwork: model.player.artwork))
            .background(OuterShadow(cornerRadius: 16, opacity: 0.28, radius: 4, y: 2))
            .environment(\.colorScheme, (appearance.background == .artwork || appearance.background == .brand) ? .dark : appearance.colorScheme(system: colorScheme))
            .transition(.opacity)
    }

    private var card: some View {
        let appearance = model.preferences.cardAppearance.lyrics
        let artwork = model.artworkColor
        let text = appearance.textStyle(artwork: artwork)

        return HStack(alignment: .center, spacing: 12) {
            ArtworkView(artwork: model.player.artwork, size: 64, cornerRadius: 12)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            VStack(alignment: .leading, spacing: 3) {
                ZStack(alignment: .leading) {
                    if hover.isHovering {
                        controls
                            .transition(Self.swap)
                    } else {
                        caption
                            .transition(Self.swap)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 18)
                CardLyricLines(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                PlaybackProgress(
                    player: model.player,
                    interactive: true,
                    showsTimes: true,
                    tint: (appearance.background == .artwork || appearance.background == .brand) ? .white : artwork ?? .white,
                    // Under the pointer the volume bar sits between the times.
                    accessory: hover.isHovering ? AnyView(VolumeBar(model: model, width: 82, size: 10)) : nil
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .foregroundStyle(text)
        .padding(12)
        .frame(width: CardLayout.size.width - 12, height: CardLayout.size.height - 12)
        .clipped()
        .background(LyricsBackground(appearance: appearance, cornerRadius: CardLayout.cornerRadius, artworkTint: artwork, artwork: model.player.artwork))
        .background(OuterShadow(cornerRadius: CardLayout.cornerRadius, opacity: 0.28, radius: 4, y: 2))
        .environment(\.colorScheme, (appearance.background == .artwork || appearance.background == .brand) ? .dark : appearance.colorScheme(system: colorScheme))
        .overlay(alignment: .bottomTrailing) {
            VolumeFlash(model: model)
                .padding(.trailing, 14)
                .padding(.bottom, 10)
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    /// The outgoing row is gone before the incoming one shows, so the song
    /// name and the controls never sit on top of each other.
    static let swap = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.06)),
        removal: .opacity.animation(.easeIn(duration: 0.06))
    )

    private var caption: some View {
        HStack(spacing: 6) {
            Group {
                if let track = model.player.track {
                    let artistPart = track.artist.isEmpty ? "" : " · " + track.artist
                    Text(track.title)
                        .fontWeight(.medium)
                        .foregroundColor(.primary.opacity(0.74))
                    + Text(artistPart)
                        .fontWeight(.regular)
                        .foregroundColor(.primary.opacity(0.46))
                } else {
                    Text("Lyris")
                        .foregroundColor(.primary.opacity(0.6))
                }
            }
            .font(.system(size: 11))
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
            LikeButton(model: model, size: 11)
        }
    }

    /// Spotify's order: shuffle, previous, play, next, repeat; then the
    /// song (heart, playlists), the queue, the device, style switcher and
    /// dedicated macOS Settings gear button. The volume bar is in the row
    /// of times below.
    private var controls: some View {
        HStack(spacing: 6) {
            FullTransport(model: model, size: 10.5, spacing: 7)
            Spacer(minLength: 4)
            HStack(spacing: 7.5) {
                LikeButton(model: model, size: 11)
                PlaylistMenu(model: model, size: 11)
                QueueButton(isOn: Binding(get: { hover.showsQueue }, set: { hover.showsQueue = $0 }), size: 11)
                DevicesMenu(model: model, size: 11)
                StyleSwitchMenu(model: model, current: .card, size: 11)
                SettingsGearButton(model: model, surface: .card, size: 11.5)
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 11, weight: .semibold))
            .opacity(0.88)
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CardLyricLines: View {
    let model: AppModel

    var body: some View {
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            let fontName = model.preferences.lyricFontName
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    SweepText.make(primary(moment), progress: model.sweep(moment))
                        .font(LyricFont.font(family: fontName, size: 15, weight: .semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                        .fixedSize(horizontal: false, vertical: true)
                    let secondary = moment.current == nil ? "" : model.secondLine(moment)
                    if !secondary.isEmpty {
                        // Clean, light system sans-serif for the translation so a
                        // heavy/display lyric font never turns the small card cluttered.
                        Text(secondary)
                            .font(.system(size: 11.5, weight: .regular))
                            .opacity(0.60)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(moment.index ?? -1)
                // Old line out fast, new line in after it: in the small card
                // two crossfading lines read as one smudge.
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 5)).animation(.easeOut(duration: 0.22).delay(0.08)),
                    removal: .opacity.animation(.easeIn(duration: 0.08))
                ))
            }
            .clipped()
            .animation(.easeOut(duration: 0.22), value: moment.index)
        }
    }

    private func primary(_ moment: LyricMoment) -> String {
        if let line = moment.current {
            return line.isInterlude ? "♪" : line.text
        }
        switch model.lyrics.state {
        case .loading: return tr("正在找歌词…", "Looking for lyrics…")
        case .notFound: return tr("没有找到歌词", "No lyrics found")
        case .failed(let message): return message
        case .loaded(let document) where document.kind == .instrumental: return tr("纯音乐，请欣赏", "Instrumental. Enjoy")
        case .loaded(let document) where document.kind == .unsynced: return tr("这份歌词没有时间轴", "These lyrics have no timing")
        default: return "♪"
        }
    }
}
