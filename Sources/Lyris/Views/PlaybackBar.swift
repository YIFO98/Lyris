import AppKit
import LyrisKit
import SwiftUI

// Round 8: the pieces of a Spotify-style control bar, shared by the card,
// the desktop lyrics, the island and the lyrics window.

/// Shuffle, previous, play, next, repeat, in Spotify's order. Shuffle and
/// repeat show once the player has reported them.
struct FullTransport: View {
    let model: AppModel
    var size: CGFloat = 13
    var spacing: CGFloat = 14

    var body: some View {
        HStack(spacing: spacing) {
            ShuffleButton(model: model, size: size * 0.9)
            TransportControls(player: model.player, size: size, spacing: spacing)
            RepeatButton(model: model, size: size * 0.9)
        }
    }
}

/// A speaker that mutes on click and a thin bar to drag, like the volume
/// in Spotify's player bar. Drawn by hand (not a system slider) so it
/// drags inside the floating panels without moving them, and shows in
/// preview images.
struct VolumeBar: View {
    let model: AppModel
    var width: CGFloat = 80
    var size: CGFloat = 12
    var tint: Color = .primary

    @State private var dragFraction: Double?
    @State private var hovering = false
    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        if let volume = model.player.volume {
            let fraction = dragFraction ?? Double(volume) / 100
            HStack(spacing: 6) {
                VolumeButton(model: model, size: size)
                Group {
                    if rendersStatically {
                        ScrubTrack(fraction: fraction, tint: tint, active: false)
                    } else {
                        ScrubTrack(fraction: fraction, tint: tint, active: hovering || dragFraction != nil)
                            .overlay(
                                ScrubHitArea(
                                    onHover: { hovering = $0 },
                                    onDrag: { value in
                                        dragFraction = value
                                        model.player.setVolume(Int((value * 100).rounded()))
                                    },
                                    onRelease: { value in
                                        model.player.setVolume(Int((value * 100).rounded()))
                                        dragFraction = nil
                                    }
                                )
                            )
                    }
                }
                .frame(width: width)
                .help(tr("音量 \(Int((fraction * 100).rounded()))%", "Volume \(Int((fraction * 100).rounded()))%"))
                .accessibilityElement()
                .accessibilityLabel(tr("音量", "Volume"))
                .accessibilityValue("\(volume)%")
                .accessibilityAdjustableAction { direction in
                    model.adjustVolume(by: direction == .increment ? 5 : -5)
                }
            }
        }
    }
}

/// Opens or closes the list of what plays next.
struct QueueButton: View {
    @Binding var isOn: Bool
    var size: CGFloat = 12

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Label(isOn ? tr("收起队列", "Close queue") : tr("队列", "Queue"), systemImage: "list.bullet")
                .labelStyle(.iconOnly)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(isOn ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.plain)
        .noKeyboardFocus()
        .help(isOn ? tr("收起队列", "Close queue") : tr("看接下来播放什么", "See what plays next"))
    }
}

/// Spotify Connect: the devices this account can play on. Shown only when
/// signed in to Spotify and Spotify is the app followed.
struct DevicesMenu: View {
    let model: AppModel
    var size: CGFloat = 12

    var body: some View {
        let spotify = model.spotify
        if model.showsSpotifyPlaybackExtras, spotify.playbackAccess != .needsSignIn {
            Menu {
                if spotify.devices.isEmpty {
                    Text(tr("没有找到设备", "No devices found"))
                }
                ForEach(spotify.devices) { device in
                    Button {
                        spotify.transfer(to: device)
                    } label: {
                        Label(device.isActive ? tr("\(device.name)（正在播放）", "\(device.name) (playing)") : device.name, systemImage: device.isActive ? "checkmark" : device.symbol)
                    }
                    .disabled(device.isActive || device.isRestricted)
                }
                Divider()
                Button(tr("刷新", "Refresh")) { spotify.refreshPlaybackExtras(force: true) }
                if let message = spotify.playerMessage {
                    Text(message)
                }
            } label: {
                Label(tr("连接到设备", "Connect to a device"), systemImage: "hifispeaker.2")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(tr("连接到设备（Spotify Connect）", "Connect to a device (Spotify Connect)"))
            .onAppear { spotify.refreshPlaybackExtras() }
        }
    }
}

/// "队列": what plays next, title · artist on the left, a heart for liked
/// songs and the length on the right, like Spotify's mini player. Songs can
/// be clicked to play. Above the next songs, out of sight until the list is
/// scrolled up, are the ones from before the playing song.
struct UpNextList: View {
    let model: AppModel
    var rowHeight: CGFloat = 24
    var fontSize: CGFloat = 12

    var body: some View {
        let items = model.upNext
        let earlier = model.upEarlier
        VStack(alignment: .leading, spacing: 4) {
            header
            if items.isEmpty && earlier.isEmpty {
                Text(model.upNextNote ?? tr("队列是空的", "The queue is empty"))
                    .font(.system(size: fontSize - 1))
                    .opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                Spacer(minLength: 0)
            } else {
                // Not lazy: with every row laid out, the jump to the first
                // next song lands exactly, and there are at most ~50 rows.
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(earlier) { item in
                                row(item)
                            }
                            ForEach(items) { item in
                                row(item)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .onChange(of: UpNextAnchor(first: items.first?.id, last: earlier.last?.id, earlier: earlier.count), initial: true) { _, anchor in
                        // The next song at the top; what played before is a
                        // scroll up away. With nothing next, the latest
                        // earlier song sits at the bottom.
                        if let first = anchor.first {
                            proxy.scrollTo(first, anchor: .top)
                        } else if let last = anchor.last {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
                if let note = model.upNextNote {
                    Text(note)
                        .font(.system(size: fontSize - 2))
                        .opacity(0.5)
                        .lineLimit(1)
                }
            }
        }
        .task(id: model.player.track?.id) { model.refreshUpNext() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Rectangle().frame(height: 0.5).opacity(0.25)
            Text(tr("队列", "Queue"))
                .font(.system(size: fontSize - 1, weight: .medium))
                .opacity(0.6)
                .fixedSize()
            Rectangle().frame(height: 0.5).opacity(0.25)
        }
    }

    @ViewBuilder
    private func row(_ item: UpNextItem) -> some View {
        UpNextRow(item: item, rowHeight: rowHeight, fontSize: fontSize) {
            model.playUpNext(item)
        }
        .id(item.id)
    }
}

/// Where the list rests: it moves back there when the song changes.
private struct UpNextAnchor: Equatable {
    var first: String?
    var last: String?
    var earlier: Int
}

private struct UpNextRow: View {
    let item: UpNextItem
    let rowHeight: CGFloat
    let fontSize: CGFloat
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        let content = HStack(spacing: 8) {
            if item.isPlayable && hovering {
                Image(systemName: "play.fill")
                    .font(.system(size: max(8, fontSize - 3)))
                    .foregroundStyle(BrandBackdrop.coral)
                    .frame(width: 10)
            }
            (Text(item.title).fontWeight(.medium)
                + Text(item.artist.isEmpty ? "" : " • " + item.artist).foregroundColor(.secondary))
                .lineLimit(1)
                .truncationMode(.tail)
                // Earlier songs are quieter than the ones still to come.
                .opacity(item.isEarlier && !hovering ? 0.55 : 1)
            Spacer(minLength: 0)
            if item.isLiked == true {
                Image(systemName: "heart.fill")
                    .font(.system(size: max(7, fontSize - 4)))
                    .foregroundStyle(BrandBackdrop.coral)
                    .opacity(item.isEarlier && !hovering ? 0.6 : 0.95)
                    .accessibilityLabel(tr("已点赞", "Liked"))
            }
            if let duration = item.duration {
                Text(TimeFormatter.string(duration))
                    .monospacedDigit()
                    .opacity(item.isEarlier && !hovering ? 0.4 : 0.6)
            }
        }
        .font(.system(size: fontSize))
        .padding(.horizontal, 6)
        .frame(height: rowHeight)
        .background {
            if item.isPlayable && hovering {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(0.1))
            }
        }
        .contentShape(Rectangle())

        if item.isPlayable {
            Button(action: onSelect) {
                content
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .onHover { hovering = $0 }
            .help(item.isEarlier
                ? tr("点击再播一次：\(item.title)", "Click to play again: \(item.title)")
                : tr("点击播放：\(item.title)", "Click to play: \(item.title)"))
        } else {
            content
        }
    }
}

/// A shadow only outside the shape. A plain shadow under see-through glass
/// shows through it and greys the glass; this one is cut out where the
/// shape is.
struct OuterShadow: View {
    var cornerRadius: CGFloat
    var opacity: Double = 0.25
    var radius: CGFloat = 5
    var y: CGFloat = 2

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity(opacity), radius: radius, y: y)
            .mask {
                ZStack {
                    Rectangle().padding(-(radius * 3 + abs(y)))
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}
