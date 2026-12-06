import AppKit
import LyrisKit
import SwiftUI

/// Movable lyrics bar for displays without a notch (or by choice).
/// Controls appear on hover; with click-through on it never takes clicks.
struct FloatingLyricsView: View {
    let model: AppModel
    let state: FloatingState

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(artwork: model.player.artwork, size: 54, cornerRadius: 12)
            FloatingLyricLines(model: model)
                .frame(maxWidth: .infinity, alignment: .leading)
            if state.isHovering {
                controls
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lyrisGlass(cornerRadius: 26)
        .padding(8)
        .animation(.easeOut(duration: 0.2), value: state.isHovering)
    }

    private var controls: some View {
        HStack(spacing: 14) {
            TransportControls(player: model.player, size: 13, spacing: 14)
            Divider().frame(height: 20)
            HStack(spacing: 10) {
                Button {
                    model.preferences.floatingClickThrough = true
                } label: {
                    Label("锁定（鼠标穿透，可在菜单栏解锁）", systemImage: "lock")
                }
                Button {
                    model.openLyricsWindow()
                } label: {
                    Label("打开歌词窗口", systemImage: "quote.bubble")
                }
                Button {
                    model.preferences.presentationStyle = .hidden
                } label: {
                    Label("隐藏悬浮歌词", systemImage: "xmark")
                }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        }
    }
}

private struct FloatingLyricLines: View {
    let model: AppModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            let moment = model.moment()
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(primary(moment))
                        .font(.system(size: 22, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(secondary(moment))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .id(moment.index ?? -1)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 8)),
                    removal: .opacity.combined(with: .offset(y: -8))
                ))
            }
            .animation(.easeOut(duration: 0.28), value: moment.index)
        }
    }

    private func primary(_ moment: LyricMoment) -> String {
        if let line = moment.current {
            return line.isInterlude ? "♪" : line.text
        }
        guard let track = model.player.track else { return "" }
        switch model.lyrics.state {
        case .loaded(let document) where document.kind == .instrumental:
            return "纯音乐 · \(track.title)"
        default:
            return track.title
        }
    }

    private func secondary(_ moment: LyricMoment) -> String {
        if model.preferences.showsTranslation,
           let translation = moment.current?.translation, !translation.isEmpty {
            return translation
        }
        if let next = moment.next, !next.isInterlude {
            return next.text
        }
        if moment.current == nil, let track = model.player.track {
            switch model.lyrics.state {
            case .loading: return "正在找歌词…"
            case .notFound: return "\(track.artist) · 没有找到歌词"
            case .failed(let message): return message
            default: return track.artist
            }
        }
        return ""
    }
}
