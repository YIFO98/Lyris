import AppKit
import LyrisKit
import SwiftUI

/// The island at the top of the screen. It grows out of the camera
/// housing; on a display without one, a black bar of menu-bar height
/// stands in for it so the island looks the same on every screen.
struct IslandView: View {
    let model: AppModel
    let state: IslandState

    private var display: DisplayDescriptor? { state.display }
    private var metrics: IslandMetrics { model.preferences.islandSize.metrics }
    private var notchHeight: CGFloat { display.map { IslandLayout.notchSize(on: $0).height } ?? 0 }

    var body: some View {
        let metrics = metrics
        let lyricWidth = model.preferences.islandFitsLyrics ? state.lyricWidth : nil
        let compact = display.map { IslandLayout.compactSize(on: $0, metrics: metrics, lyricWidth: lyricWidth) } ?? .zero
        let expanded = display.map { IslandLayout.expandedSize(on: $0, metrics: metrics) } ?? .zero
        let size = state.isExpanded ? expanded : compact
        let ear: CGFloat = state.isExpanded ? 14 : 8

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandShape(earRadius: ear, bottomRadius: state.isExpanded ? 28 : 16)
                    .fill(Color.black)
                    .shadow(color: .black.opacity(state.isExpanded ? 0.4 : 0), radius: 20, y: 10)
                Group {
                    if state.isExpanded {
                        expandedContent
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    } else {
                        compactContent(metrics: metrics)
                            .transition(.opacity)
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
            }
            .frame(width: size.width + ear * 2, height: size.height)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: state.isExpanded)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: model.preferences.islandSize)
        .animation(.spring(response: 0.5, dampingFraction: 0.86), value: lyricWidth)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    // MARK: Compact

    private func compactContent(metrics: IslandMetrics) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ArtworkView(artwork: model.player.artwork, size: max(16, min(24, notchHeight - 8)), cornerRadius: 5)
                    .frame(width: metrics.wingWidth)
                Spacer(minLength: 0)
                EqualizerBars(isPlaying: model.player.isPlaying, color: model.artworkColor ?? .white)
                    .frame(width: metrics.wingWidth)
            }
            .frame(height: notchHeight)
            CompactLyricLines(model: model, metrics: metrics, state: state)
                .padding(.horizontal, 16)
                .frame(height: metrics.shelfHeight)
                .padding(.bottom, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture { state.isExpanded = true }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("展开播放控制")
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
                    Text(model.player.track?.artist ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                FullTransport(model: model, size: 14, spacing: 14)
                Divider().frame(height: 22).overlay(Color.white.opacity(0.15))
                HStack(spacing: 12) {
                    LikeButton(model: model, size: 13)
                    PlaylistMenu(model: model, size: 13)
                    // The island has no room for the list; the lyrics
                    // window shows it in place of the cover.
                    Button {
                        model.openLyricsWindow(showingQueue: true)
                    } label: {
                        Label("在歌词窗口看队列", systemImage: "list.bullet")
                    }
                    .noKeyboardFocus()
                    .help("在歌词窗口看队列")
                    DevicesMenu(model: model, size: 13)
                    // Devices, up next, playlists.
                    PlaybackMenu(model: model, size: 13)
                    // Lyrics window, full screen and settings are in here too.
                    StyleSwitchMenu(model: model, current: .island, size: 13)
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
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            VolumeFlash(model: model)
                .padding(.bottom, 4)
        }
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
                    MarqueeText(
                        text: model.secondLine(moment),
                        font: LyricFont.font(family: fontName, size: 13, weight: .medium),
                        duration: duration,
                        alignment: .leading
                    )
                    .foregroundStyle(.white.opacity(0.55))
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
