import AppKit
import LyrisKit
import SwiftUI

/// The island at the top of the screen. On a notched display it grows out
/// of the camera housing; elsewhere it hangs just below the menu bar.
struct IslandView: View {
    let model: AppModel
    let state: IslandState

    private var display: DisplayDescriptor? { state.display }
    private var notchHeight: CGFloat { display?.notch?.height ?? 0 }

    var body: some View {
        let compact = display.map { IslandLayout.compactSize(on: $0) } ?? .zero
        let expanded = display.map { IslandLayout.expandedSize(on: $0) } ?? .zero
        let size = state.isExpanded ? expanded : compact
        let ear: CGFloat = state.hasNotch ? (state.isExpanded ? 14 : 8) : 0

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                outline(compactHeight: compact.height)
                    .fill(Color.black)
                    .shadow(color: .black.opacity(state.isExpanded ? 0.4 : 0), radius: 20, y: 10)
                Group {
                    if state.isExpanded {
                        expandedContent
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    } else {
                        compactContent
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
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    private func outline(compactHeight: CGFloat) -> AnyShape {
        if state.hasNotch {
            return AnyShape(IslandShape(
                earRadius: state.isExpanded ? 14 : 8,
                bottomRadius: state.isExpanded ? 28 : 12
            ))
        }
        return AnyShape(RoundedRectangle(
            cornerRadius: state.isExpanded ? 26 : compactHeight / 2,
            style: .continuous
        ))
    }

    // MARK: Compact

    @ViewBuilder
    private var compactContent: some View {
        Group {
            if state.hasNotch {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ArtworkView(artwork: model.player.artwork, size: 20, cornerRadius: 5)
                            .frame(width: IslandLayout.wingWidth)
                        Spacer(minLength: 0)
                        EqualizerBars(isPlaying: model.player.isPlaying, color: tint)
                            .frame(width: IslandLayout.wingWidth)
                    }
                    .frame(height: notchHeight)
                    CompactLyricLine(model: model)
                        .padding(.horizontal, 14)
                        .frame(height: IslandLayout.lyricShelfHeight)
                        .padding(.bottom, 2)
                }
            } else {
                HStack(spacing: 10) {
                    ArtworkView(artwork: model.player.artwork, size: 22, cornerRadius: 6)
                    CompactLyricLine(model: model)
                    EqualizerBars(isPlaying: model.player.isPlaying, color: tint)
                }
                .padding(.horizontal, 7)
                .padding(.trailing, 6)
            }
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
                TransportControls(player: model.player, size: 14, spacing: 16)
                Divider().frame(height: 22).overlay(Color.white.opacity(0.15))
                HStack(spacing: 12) {
                    Button {
                        model.openLyricsWindow()
                    } label: {
                        Label("打开歌词窗口", systemImage: "quote.bubble")
                    }
                    Button {
                        model.openSettings()
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }
                .labelStyle(.iconOnly)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
            ExpandedLyricLines(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
            PlaybackProgress(player: model.player, interactive: true, showsTimes: true, tint: .white)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 14)
    }

    private var tint: Color {
        model.player.artwork.map { Color(nsColor: $0.tint).lifted() } ?? .white
    }
}

/// The current line in the compact island, or the song when there is none.
private struct CompactLyricLine: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let moment = model.moment()
            ZStack {
                if let line = moment.current, !line.isInterlude {
                    Text(line.text)
                        .font(.system(size: 12.5, weight: .semibold))
                        .id(line.id)
                        .transition(.opacity)
                } else {
                    Text(fallbackText(moment))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .id("fallback")
                        .transition(.opacity)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .animation(.easeOut(duration: 0.25), value: moment.index)
        }
    }

    private func fallbackText(_ moment: LyricMoment) -> String {
        if moment.current?.isInterlude == true { return "♪" }
        guard let track = model.player.track else { return "" }
        return "\(track.title) · \(track.artist)"
    }
}

/// Current line plus translation or the next line, for the expanded island.
private struct ExpandedLyricLines: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let moment = model.moment()
            let showsTranslation = model.preferences.showsTranslation
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(primaryText(moment))
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(secondaryText(moment, showsTranslation: showsTranslation))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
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
        switch model.lyrics.state {
        case .loading: return "正在找歌词…"
        case .notFound: return "没有找到歌词"
        case .failed(let message): return message
        case .loaded(let document) where document.kind == .instrumental: return "纯音乐，请欣赏"
        case .loaded(let document) where document.kind == .unsynced: return "这份歌词没有时间轴，打开歌词窗口查看"
        default: return model.player.track?.title ?? ""
        }
    }

    private func secondaryText(_ moment: LyricMoment, showsTranslation: Bool) -> String {
        if showsTranslation, let translation = moment.current?.translation, !translation.isEmpty {
            return translation
        }
        if let next = moment.next, !next.isInterlude {
            return next.text
        }
        return ""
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
