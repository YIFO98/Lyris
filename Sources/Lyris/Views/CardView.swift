import AppKit
import LyrisKit
import SwiftUI

enum CardLayout {
    /// Panel size the card starts with; the card itself is 6 points
    /// smaller on each side. The user can drag it to other sizes.
    static var size: CGSize { CardGeometry.defaultPanelSize }
    static let cornerRadius: CGFloat = 20
    /// Extra panel height while the queue list shows beside the card.
    static let queueHeight: CGFloat = 196
}

/// The now-playing card. Its edges can be dragged, and it lays itself out
/// for the height it is given (`CardForm`): a low strip, the compact card
/// with the cover beside the lines, two rows with the controls always
/// shown, or a large cover with the lines under it and, with room to
/// spare, the queue. Its background has its own settings, apart from the
/// desktop lyrics.
struct CardView: View {
    let model: AppModel
    let hover: HoverState

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rendersStatically) private var rendersStatically

    /// While an edge is being dragged the size comes from the drag.
    private var panelSize: CGSize { hover.cardSize ?? model.preferences.cardSize }

    var body: some View {
        let content = CardGeometry.contentSize(forPanel: panelSize)
        let inline = CardGeometry.showsInlineQueue(forPanel: panelSize, queueRequested: hover.showsQueue)
        let beside = hover.showsQueue && !inline
        VStack(spacing: 6) {
            if beside && hover.queueAbove { queuePanel(width: content.width) }
            card(content)
            if beside && !hover.queueAbove { queuePanel(width: content.width) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.18), value: hover.isHovering)
    }

    // MARK: Shared

    private var appearance: LyricsAppearance { model.preferences.cardAppearance.lyrics }
    private var onCover: Bool {
        appearance.background == .artwork
            || appearance.background == .brand
            || (appearance.background == .prism && appearance.tint == .artwork)
    }
    private var scheme: ColorScheme { onCover ? .dark : appearance.colorScheme(system: colorScheme) }
    /// High-contrast progress bar tint: uses the album accent only when it genuinely
    /// contrasts with the card surface (dark accent on light glass, bright accent on dark glass),
    /// otherwise crisp `.primary` ink so white album covers never make light-glass bars disappear.
    private var barTint: Color {
        if onCover { return .white }
        if let color = model.artworkColor {
            if scheme == .light && !color.isLight { return color }
            if scheme == .dark && color.isLight { return color }
        }
        return .primary
    }

    /// "队列" beside the card (above it when the card sits low), on the
    /// same background. A card tall enough shows the queue inside instead.
    private func queuePanel(width: CGFloat) -> some View {
        let artwork = model.artworkColor
        return UpNextList(model: model, rowHeight: 22, fontSize: 11.5)
            .foregroundStyle(appearance.textStyle(artwork: artwork))
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: width, height: CardLayout.queueHeight - 6)
            .background(LyricsBackground(appearance: appearance, cornerRadius: 16, artworkTint: artwork, artwork: model.player.artwork))
            .background(OuterShadow(cornerRadius: 16, opacity: 0.28, radius: 4, y: 2))
            .environment(\.colorScheme, scheme)
            .transition(.opacity)
    }

    private func card(_ size: CGSize) -> some View {
        let artwork = model.artworkColor
        let form = CardGeometry.form(forContent: size)
        // A low strip is rounder at its ends than the corner radius allows.
        let radius = min(CardLayout.cornerRadius, size.height * 0.36)
        // One container whatever the form: the handles on top keep their
        // identity while a drag takes the card from one form to the next.
        return ZStack {
            switch form {
            case .strip: strip(size)
            case .compact: compact
            case .stacked: stacked(size)
            case .cover: cover(size)
            }
        }
        .foregroundStyle(appearance.textStyle(artwork: artwork))
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .background(LyricsBackground(appearance: appearance, cornerRadius: radius, artworkTint: artwork, artwork: model.player.artwork))
        .background(OuterShadow(cornerRadius: radius, opacity: 0.28, radius: 4, y: 2))
        .environment(\.colorScheme, scheme)
        .overlay(alignment: .bottomTrailing) {
            VolumeFlash(model: model)
                .padding(.trailing, 14)
                .padding(.bottom, 10)
        }
        .overlay(alignment: .bottom) {
            LikeNoticeFlash(model: model, compact: true)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
        .overlay(alignment: .bottomTrailing) {
            ResizeCornerMark()
                .foregroundStyle(appearance.textStyle(artwork: artwork))
                .opacity(hover.isHovering && hover.resizeEdges == nil ? 0.42 : 0)
                .padding(4)
                .allowsHitTesting(false)
        }
        .overlay {
            // The edge that a drag would move lights up: Lyris is rarely
            // the frontmost app, and only that one may change the cursor.
            if let edges = hover.resizeEdges {
                CardEdgeMark(edges: edges, radius: radius)
                    .stroke(style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(appearance.textStyle(artwork: artwork))
                    .opacity(0.9)
                    .shadow(color: .black.opacity(0.35), radius: 1.5)
                    .environment(\.colorScheme, scheme)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hover.resizeEdges)
        .overlay {
            // Real AppKit views: an image renderer cannot draw them.
            if !rendersStatically, let onResize = hover.onResize {
                CardResizeHandles(onEvent: onResize, onHover: { [hover] edges in
                    if hover.resizeEdges != edges { hover.resizeEdges = edges }
                })
                .padding(-CardGeometry.margin)
            }
        }
    }

    /// The outgoing row is gone before the incoming one shows, so the song
    /// name and the controls never sit on top of each other.
    static let swap = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.06)),
        removal: .opacity.animation(.easeIn(duration: 0.06))
    )

    private var songLine: String {
        guard let track = model.player.track else { return "Lyris" }
        return track.artist.isEmpty ? track.title : track.title + " · " + track.artist
    }

    private var caption: some View {
        let isLight = scheme == .light
        return HStack(spacing: 6) {
            Group {
                if let track = model.player.track {
                    let artistPart = track.artist.isEmpty ? "" : " · " + track.artist
                    Text(track.title)
                        .fontWeight(isLight ? .semibold : .medium)
                        .foregroundColor(.primary.opacity(isLight ? 0.88 : 0.84))
                    + Text(artistPart)
                        .fontWeight(.regular)
                        .foregroundColor(.primary.opacity(isLight ? 0.64 : 0.56))
                } else {
                    Text("Lyris")
                        .foregroundColor(.primary.opacity(isLight ? 0.72 : 0.64))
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
    /// dedicated macOS Settings gear button. A narrow card drops the ones
    /// that the right-click menu also has. The volume bar is in the row
    /// of times below.
    ///
    /// `like` is false where the song row with its own heart stays in
    /// view beside the controls; one heart is enough. Where the controls
    /// take that row's place, the heart is kept at every width.
    private func controls(like: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            controlRow(transport: AnyView(FullTransport(model: model, size: 10.5, spacing: 7)), extras: .all, like: like)
            controlRow(transport: AnyView(FullTransport(model: model, size: 10.5, spacing: 7)), extras: .few, like: like)
            controlRow(transport: AnyView(TransportControls(player: model.player, size: 10.5, spacing: 9).buttonStyle(.plain).labelStyle(.iconOnly)), extras: .few, like: like)
            controlRow(transport: AnyView(TransportControls(player: model.player, size: 10.5, spacing: 9).buttonStyle(.plain).labelStyle(.iconOnly)), extras: .none, like: like)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private enum Extras { case all, few, none }

    private func controlRow(transport: AnyView, extras: Extras, like: Bool) -> some View {
        HStack(spacing: 6) {
            transport
            Spacer(minLength: 4)
            if extras != .none {
                extraButtons(extras, like: like)
            } else if like {
                LikeButton(model: model, size: 11)
            }
        }
    }

    private func extraButtons(_ extras: Extras, like: Bool) -> some View {
        HStack(spacing: 7.5) {
            if like {
                LikeButton(model: model, size: 11)
            }
            if extras == .all {
                PlaylistMenu(model: model, size: 11)
            }
            QueueButton(isOn: Binding(get: { hover.showsQueue }, set: { hover.showsQueue = $0 }), size: 11)
            if extras == .all {
                DevicesMenu(model: model, size: 11)
            }
            StyleSwitchMenu(model: model, current: .card, size: 11)
            SettingsGearButton(model: model, surface: .card, size: 11.5)
        }
        .labelStyle(.iconOnly)
        .font(.system(size: 11, weight: .semibold))
        .opacity(0.88)
        .buttonStyle(.plain)
    }

    // MARK: Strip

    /// Lowest: the cover, the current line, play and next; the position
    /// as a thin bar along the bottom edge.
    private func strip(_ size: CGSize) -> some View {
        let pad: CGFloat = 8
        let side = max(24, min(64, size.height - pad * 2))
        return HStack(spacing: 10) {
            ArtworkView(artwork: model.player.artwork, size: side, cornerRadius: min(12, side * 0.22))
                .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
            VStack(alignment: .leading, spacing: 2) {
                if size.height >= 84 {
                    caption
                        .frame(height: 16)
                }
                CardLyricLines(
                    model: model,
                    primarySize: size.height < 64 ? 13 : 14.5,
                    primaryLines: 1,
                    showsSecondLine: size.height >= 60,
                    // With no translation the second line names the song,
                    // unless the row above already does.
                    fallbackSecondLine: size.height >= 84 ? nil : songLine
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                if size.height < 84 {
                    LikeButton(model: model, size: 12)
                }
                Button(action: model.player.togglePlayPause) {
                    Label(
                        model.player.isPlaying ? tr("暂停", "Pause") : tr("播放", "Play"),
                        systemImage: model.player.isPlaying ? "pause.fill" : "play.fill"
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 20, height: 22)
                    .contentTransition(.symbolEffect(.replace))
                }
                .noKeyboardFocus()
                Button(action: model.player.nextTrack) {
                    Label(tr("下一首", "Next"), systemImage: "forward.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
                .noKeyboardFocus()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .disabled(model.player.track == nil)
        }
        .padding(.leading, pad)
        .padding(.trailing, pad + 8)
        .padding(.vertical, pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            PlaybackProgress(player: model.player, interactive: false, showsTimes: false, tint: barTint)
                .padding(.horizontal, pad + 6)
                .padding(.bottom, 3)
        }
    }

    // MARK: Compact

    /// The cover on the left; song, the current line, its translation and
    /// a seek bar beside it. Controls replace the song name while the
    /// pointer is over the card.
    private var compact: some View {
        HStack(alignment: .center, spacing: 12) {
            ArtworkView(artwork: model.player.artwork, size: 64, cornerRadius: 12)
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            VStack(alignment: .leading, spacing: 3) {
                ZStack(alignment: .leading) {
                    if hover.isHovering {
                        controls(like: true)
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
                seekBar(volumeWidth: 82)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .padding(12)
    }

    /// The seek bar with the times; under the pointer the volume bar sits
    /// between them when the card is wide enough for it.
    private func seekBar(volumeWidth: CGFloat) -> some View {
        PlaybackProgress(
            player: model.player,
            interactive: true,
            showsTimes: true,
            tint: barTint,
            accessory: hover.isHovering
                ? AnyView(ViewThatFits(in: .horizontal) {
                    VolumeBar(model: model, width: volumeWidth, size: 10)
                    VolumeBar(model: model, width: 48, size: 10)
                    Color.clear.frame(width: 1, height: 1)
                })
                : nil
        )
    }

    // MARK: Stacked

    /// Two rows: the cover with the song and the lines, then the controls,
    /// always shown, over the seek bar.
    private func stacked(_ size: CGSize) -> some View {
        let side = max(56, min(96, size.height - 104))
        return VStack(spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                ArtworkView(artwork: model.player.artwork, size: side, cornerRadius: 12)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                VStack(alignment: .leading, spacing: 3) {
                    caption
                        .frame(height: 18)
                    CardLyricLines(model: model, primarySize: 15.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            controls(like: false)
                .frame(height: 18)
            seekBar(volumeWidth: 82)
        }
        .padding(12)
    }

    // MARK: Cover

    /// A large cover in a banner of its color, the song and the lines
    /// under it, then the queue when the card is tall enough or the queue
    /// was switched on. Under the pointer the controls and the seek bar
    /// float over the cover.
    private func cover(_ size: CGSize) -> some View {
        let layout = CardGeometry.coverLayout(forContent: size, queueRequested: hover.showsQueue)
        let innerWidth = size.width - CardGeometry.coverPadding * 2
        return VStack(spacing: CardGeometry.coverSpacing) {
            banner(width: innerWidth, height: layout.bannerHeight)
            VStack(alignment: .leading, spacing: 4) {
                caption
                    .frame(height: 18)
                CardLyricLines(
                    model: model,
                    primarySize: min(19, max(15, innerWidth / 21)),
                    translationSize: innerWidth > 420 ? 13 : 11.5
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 2)
            .frame(height: CardGeometry.coverTextHeight, alignment: .topLeading)
            if layout.showsQueue {
                UpNextList(model: model, rowHeight: 22, fontSize: 11.5)
                    .padding(.horizontal, 2)
                    .frame(height: layout.queueHeight, alignment: .top)
                    .transition(.opacity)
            }
        }
        .padding(CardGeometry.coverPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func banner(width: CGFloat, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let side = max(0, min(height - 16, width - 16))
        let artwork = model.player.artwork
        // Up to about 3:2 the cover fills the banner, cropped a little, like
        // a mini player's. Wider than that it would lose too much, so the
        // whole cover stands alone on the card: no box around it, which
        // read as an empty frame.
        let fills = artwork != nil && height > 0 && width / height <= 1.6
        return ZStack {
            if fills, let artwork {
                Image(nsImage: artwork.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: height)
                    .clipped()
                    .accessibilityHidden(true)
            }
            if !fills {
                ArtworkView(artwork: artwork, size: side, cornerRadius: min(12, side * 0.08))
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            } else if !hover.isHovering {
                // Keeps the thin progress line readable on a bright cover.
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(colors: [.clear, .black.opacity(0.4)], startPoint: .top, endPoint: .bottom)
                        .frame(height: min(40, height / 3))
                }
                .allowsHitTesting(false)
            }
            if hover.isHovering {
                bannerControls(width: width, height: height)
                    .transition(.opacity)
            } else {
                // The position stays readable without the pointer.
                VStack {
                    Spacer(minLength: 0)
                    PlaybackProgress(player: model.player, interactive: false, showsTimes: false, tint: .white)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                }
                .transition(.opacity)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
    }

    private func bannerControls(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Color.black.opacity(0.5)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        // The song row under the cover keeps the heart.
                        extraButtons(.all, like: false)
                        extraButtons(.few, like: false)
                    }
                }
                .frame(height: 18)
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    FullTransport(model: model, size: height > 190 ? 15 : 12.5, spacing: height > 190 ? 16 : 11)
                    TransportControls(player: model.player, size: 12.5, spacing: 12)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                PlaybackProgress(
                    player: model.player,
                    interactive: true,
                    showsTimes: true,
                    tint: .white,
                    accessory: AnyView(ViewThatFits(in: .horizontal) {
                        VolumeBar(model: model, width: 82, size: 10, tint: .white)
                        VolumeBar(model: model, width: 48, size: 10, tint: .white)
                        Color.clear.frame(width: 1, height: 1)
                    })
                )
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}

/// Two short strokes in the bottom-right corner: the card can be dragged
/// from its edges. Shown under the pointer only.
private struct ResizeCornerMark: View {
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 9, y: 2))
            path.addLine(to: CGPoint(x: 2, y: 9))
            path.move(to: CGPoint(x: 9, y: 6))
            path.addLine(to: CGPoint(x: 6, y: 9))
        }
        .stroke(style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        .frame(width: 10, height: 10)
        .accessibilityHidden(true)
    }
}

/// The edge or corner of the card that a drag would move, drawn just
/// inside the card's outline.
struct CardEdgeMark: Shape {
    let edges: CardResizeEdges
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: 1.25, dy: 1.25)
        let radius = max(0, min(radius, rect.width / 2, rect.height / 2))
        let left = edges.contains(.left), right = edges.contains(.right)
        let top = edges.contains(.top), bottom = edges.contains(.bottom)
        var path = Path()
        if (left || right) && (top || bottom) {
            // Around the corner, with a short run along both edges.
            let x = left ? rect.minX : rect.maxX
            let y = top ? rect.minY : rect.maxY
            let dx: CGFloat = left ? 1 : -1
            let dy: CGFloat = top ? 1 : -1
            let run = min(radius + 16, rect.width / 2, rect.height / 2)
            path.move(to: CGPoint(x: x + dx * run, y: y))
            path.addArc(
                tangent1End: CGPoint(x: x, y: y),
                tangent2End: CGPoint(x: x, y: y + dy * run),
                radius: min(radius, run)
            )
            path.addLine(to: CGPoint(x: x, y: y + dy * run))
        } else if top || bottom {
            let y = top ? rect.minY : rect.maxY
            path.move(to: CGPoint(x: rect.minX + radius + 4, y: y))
            path.addLine(to: CGPoint(x: rect.maxX - radius - 4, y: y))
        } else if left || right {
            let x = left ? rect.minX : rect.maxX
            path.move(to: CGPoint(x: x, y: rect.minY + radius + 4))
            path.addLine(to: CGPoint(x: x, y: rect.maxY - radius - 4))
        }
        return path
    }
}

private struct CardLyricLines: View {
    let model: AppModel
    var primarySize: CGFloat = 15
    var translationSize: CGFloat = 11.5
    var primaryLines = 2
    var showsSecondLine = true
    /// Shown as the second line when the current line has no translation.
    var fallbackSecondLine: String?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            let fontName = model.preferences.lyricFontName
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    SweepText.make(
                        primary(moment),
                        progress: model.sweep(moment),
                        dimmed: isLight ? 0.54 : SweepText.dimmed
                    )
                    .font(LyricFont.font(family: fontName, size: primarySize, weight: .semibold))
                    .lineLimit(primaryLines)
                    .minimumScaleFactor(0.82)
                    .fixedSize(horizontal: false, vertical: true)
                    let translation = moment.current == nil ? "" : model.secondLine(moment)
                    let secondary = translation.isEmpty ? (fallbackSecondLine ?? "") : translation
                    if showsSecondLine && moment.current == nil && model.lyrics.state == .notFound {
                        ManualSearchHint(model: model, size: translationSize)
                            .opacity(0.82)
                    } else if showsSecondLine && moment.current == nil && model.isUnsyncedLyrics {
                        UnsyncedLyricsActions(model: model, size: translationSize)
                            .opacity(0.82)
                    } else if showsSecondLine && !secondary.isEmpty {
                        // Clean system sans-serif for the translation; slightly firmer weight &
                        // opacity on light glass so thin CJK strokes stay crisp and airy.
                        Text(secondary)
                            .font(.system(size: translationSize, weight: isLight ? .medium : .regular))
                            .opacity(isLight ? 0.74 : 0.68)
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
