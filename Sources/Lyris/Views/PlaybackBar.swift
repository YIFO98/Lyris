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
        .help(isOn ? tr("收起队列", "Close queue") : tr("待播队列与最近听过", "Up Next & Recently Played"))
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

/// "队列": lightweight `待播 ｜ 最近听过` switcher shared across the island,
/// card, desktop lyrics, and lyrics window.
struct UpNextList: View {
    private enum QueueMode: String, CaseIterable {
        case upNext
        case recent
    }

    let model: AppModel
    var rowHeight: CGFloat = 24
    var fontSize: CGFloat = 12

    @State private var mode: QueueMode = .upNext
    @State private var copiedKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            switch mode {
            case .upNext:
                upNextBody
            case .recent:
                recentBody
            }
        }
        .task(id: model.player.queueRevision) { model.refreshUpNext() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                modeTab(.upNext, title: tr("待播", "Up Next"))
                Text("｜")
                    .font(.system(size: max(9, fontSize - 2.5)))
                    .opacity(0.28)
                modeTab(.recent, title: tr("最近听过", "Recent"))
            }
            Spacer(minLength: 4)
            if mode == .recent {
                HStack(spacing: 6) {
                    Button {
                        model.history.refreshFromDisk(quiet: false)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: max(9.5, fontSize - 2), weight: .semibold))
                            .rotationEffect(.degrees(Double(model.history.refreshRevision) * 360))
                            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: model.history.refreshRevision)
                            .opacity(0.75)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .noKeyboardFocus()
                    .help(tr("按硬盘原件刷新最近听过与统计", "Refresh from disk originals"))

                    Button {
                        model.openHistorySettings()
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.system(size: max(9.5, fontSize - 2), weight: .semibold))
                            .opacity(0.75)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .noKeyboardFocus()
                    .help(tr("打开听歌足迹与统计", "Open Listening History & Stats"))
                }
            }
        }
        .padding(.bottom, 1)
    }

    private func modeTab(_ target: QueueMode, title: String) -> some View {
        let selected = mode == target
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                mode = target
            }
            if target == .recent {
                model.history.refreshFromDisk(quiet: true)
            }
        } label: {
            Text(title)
                .font(.system(size: max(10, fontSize - 1), weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.primary.opacity(0.62)))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background {
                    if selected {
                        Capsule()
                            .fill(BrandBackdrop.coral.opacity(0.16))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .noKeyboardFocus()
    }

    @ViewBuilder
    private var upNextBody: some View {
        let items = model.upNext
        let earlier = model.upEarlier
        if items.isEmpty && earlier.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.upNextNote ?? tr("队列是空的", "The queue is empty"))
                    .font(.system(size: fontSize - 1))
                    .opacity(0.62)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.player.source == .appleMusic && model.player.upNextUnavailable {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            mode = .recent
                        }
                        model.history.refreshFromDisk(quiet: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                            Text(tr("切换到「最近听过」查看刚播过的歌", "Switch to Recent for songs that just played"))
                        }
                        .font(.system(size: max(10, fontSize - 1.5), weight: .medium))
                        .foregroundStyle(BrandBackdrop.coral)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule()
                                .fill(BrandBackdrop.coral.opacity(0.15))
                                .overlay(Capsule().strokeBorder(BrandBackdrop.coral.opacity(0.32), lineWidth: 0.5))
                        )
                    }
                    .buttonStyle(.plain)
                    .noKeyboardFocus()
                }
            }
            .padding(.top, 3)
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

    @ViewBuilder
    private var recentBody: some View {
        let recent = model.history.recentItems
        if recent.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(
                    model.preferences.recordsListeningHistory
                        ? tr("还没有最近听过的记录（一首歌实际播满 30 秒或半首后自动记入本机）", "No recent tracks yet (recorded locally once played for 30s or half the song)")
                        : tr("「记录本机听歌历史」目前已关闭，可在「设置 › 足迹」开启", "Local listening history is turned off; enable it in Settings › History")
                )
                .font(.system(size: fontSize - 1))
                .opacity(0.62)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    model.openHistorySettings()
                } label: {
                    Text(tr("打开听歌足迹与统计…", "Open Listening History & Stats…"))
                        .font(.system(size: max(10, fontSize - 1.5), weight: .medium))
                        .foregroundStyle(BrandBackdrop.coral)
                }
                .buttonStyle(.plain)
                .noKeyboardFocus()
            }
            .padding(.top, 3)
            Spacer(minLength: 0)
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(recent) { item in
                        RecentQueueRow(
                            model: model,
                            item: item,
                            rowHeight: rowHeight,
                            fontSize: fontSize,
                            isCopied: copiedKey == item.id,
                            onCopied: {
                                copiedKey = item.id
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.3))
                                    if copiedKey == item.id { copiedKey = nil }
                                }
                            }
                        )
                    }
                }
            }
            .scrollIndicators(.never)

            if let notice = model.history.queueNotice {
                Text(notice)
                    .font(.system(size: max(9.5, fontSize - 2), weight: .medium))
                    .foregroundStyle(BrandBackdrop.teal)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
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

private struct RecentQueueRow: View {
    let model: AppModel
    let item: ListeningTrackSummary
    let rowHeight: CGFloat
    let fontSize: CGFloat
    let isCopied: Bool
    let onCopied: () -> Void

    @State private var hovering = false

    var body: some View {
        let record = item.record
        HStack(spacing: 6) {
            Button {
                model.history.replay(item, using: model)
            } label: {
                HStack(spacing: 6) {
                    if hovering {
                        Image(systemName: "play.fill")
                            .font(.system(size: max(8, fontSize - 3)))
                            .foregroundStyle(BrandBackdrop.coral)
                            .frame(width: 10)
                    }
                    (Text(item.title).fontWeight(.medium)
                        + Text(item.artist.isEmpty ? "" : " • " + item.artist).foregroundColor(.secondary))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(
                item.source == .appleMusic
                    ? tr("重播资料库曲目「\(item.title)」（在线流媒体则打开「音乐」搜索）", "Replay “\(item.title)” from Library (or search in Music)")
                    : tr("在 Spotify 重播「\(item.title)」", "Replay “\(item.title)” in Spotify")
            )

            if hovering {
                HStack(spacing: 4) {
                    Button {
                        model.history.copyTitleArtist(record)
                        onCopied()
                    } label: {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: max(9, fontSize - 2.5), weight: .semibold))
                            .foregroundStyle(isCopied ? AnyShapeStyle(BrandBackdrop.teal) : AnyShapeStyle(.primary.opacity(0.78)))
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .noKeyboardFocus()
                    .help(tr("复制「\(record.copyTitleArtist)」", "Copy “\(record.copyTitleArtist)”"))

                    Button {
                        if item.source == .appleMusic {
                            model.history.searchInMusicApp(record)
                        } else {
                            model.history.searchInSpotifyApp(record)
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: max(9, fontSize - 2.5), weight: .semibold))
                            .opacity(0.78)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .noKeyboardFocus()
                    .help(
                        item.source == .appleMusic
                            ? tr("在「音乐」App 搜索「\(item.title)」", "Search Music for “\(item.title)”")
                            : tr("在 Spotify 搜索「\(item.title)」", "Search Spotify for “\(item.title)”")
                    )
                }
            } else {
                HStack(spacing: 4) {
                    if item.totalPlays > 1 {
                        Text("×\(item.totalPlays)")
                            .font(.system(size: max(9, fontSize - 2.5), weight: .medium).monospacedDigit())
                            .opacity(0.55)
                    }
                    SourceBadge(source: item.source, compact: true)
                    Text(HistoryTimestampFormatter.shortQueueString(item.lastPlayedAt))
                        .font(.system(size: max(9, fontSize - 2.5)).monospacedDigit())
                        .opacity(0.5)
                }
                .fixedSize()
            }
        }
        .font(.system(size: fontSize))
        .padding(.horizontal, 6)
        .frame(height: rowHeight)
        .background {
            if hovering {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.primary.opacity(0.1))
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button {
                model.history.replay(item, using: model)
            } label: {
                Label(
                    item.source == .appleMusic
                        ? tr("重播资料库曲目", "Replay Library Track")
                        : tr("在 Spotify 重播", "Replay in Spotify"),
                    systemImage: "play.fill"
                )
            }
            Button {
                model.history.copyTitleArtist(record)
                onCopied()
            } label: {
                Label(tr("复制「\(record.copyTitleArtist)」", "Copy “\(record.copyTitleArtist)”"), systemImage: "doc.on.doc")
            }
            if item.source == .appleMusic {
                Button {
                    model.history.searchInMusicApp(record)
                } label: {
                    Label(tr("在「音乐」App 搜索", "Search in Music App"), systemImage: "magnifyingglass")
                }
            } else {
                Button {
                    model.history.searchInSpotifyApp(record)
                } label: {
                    Label(tr("在 Spotify 搜索", "Search in Spotify"), systemImage: "magnifyingglass")
                }
            }
            Divider()
            Button {
                model.history.revealInFinder(selecting: item.fileURL)
            } label: {
                Label(tr("在访达中查看原件", "Show Original in Finder"), systemImage: "folder")
            }
            Button {
                model.openHistorySettings()
            } label: {
                Label(tr("打开完整听歌足迹与统计…", "Open Full Listening History & Stats…"), systemImage: "chart.bar.xaxis")
            }
        }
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
