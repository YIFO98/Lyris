import AppKit
import LyrisKit
import SwiftUI

// MARK: Artwork

struct ArtworkView: View {
    let artwork: Artwork?
    let size: CGFloat
    var cornerRadius: CGFloat = 8

    var body: some View {
        ZStack {
            if let artwork {
                Image(nsImage: artwork.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Rectangle()
                    .fill(.quaternary)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.38, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: Transport

struct TransportControls: View {
    let player: PlayerController
    var size: CGFloat = 15
    var spacing: CGFloat = 18

    var body: some View {
        HStack(spacing: spacing) {
            Button(action: player.previousTrack) {
                Label(tr("上一首", "Previous"), systemImage: "backward.fill")
            }
            .noKeyboardFocus()
            Button(action: player.togglePlayPause) {
                Label(
                    player.isPlaying ? tr("暂停", "Pause") : tr("播放", "Play"),
                    systemImage: player.isPlaying ? "pause.fill" : "play.fill"
                )
                .font(.system(size: size * 1.35, weight: .semibold))
                .frame(width: size * 1.6)
                .contentTransition(.symbolEffect(.replace))
            }
            .noKeyboardFocus()
            Button(action: player.nextTrack) {
                Label(tr("下一首", "Next"), systemImage: "forward.fill")
            }
            .noKeyboardFocus()
        }
        .labelStyle(.iconOnly)
        .font(.system(size: size, weight: .semibold))
        .buttonStyle(.plain)
        .disabled(player.track == nil)
    }
}

extension View {
    /// Icon buttons that are clicked, never tabbed to: no blue focus ring,
    /// and Space in a window does not skip the song.
    func noKeyboardFocus() -> some View {
        focusable(false)
            .focusEffectDisabled()
    }
}

// MARK: Manual search

/// "手动搜索…": shown wherever a surface says no lyrics were found. Opens
/// the lyrics window with the LRCLIB search already up.
struct ManualSearchHint: View {
    let model: AppModel
    var size: CGFloat = 11.5
    /// Runs once the search is open; the menu-bar window closes itself here.
    var afterOpening: (() -> Void)?

    var body: some View {
        Button {
            model.searchLyricsByHand()
            afterOpening?()
        } label: {
            Label(tr("手动搜索…", "Search by hand…"), systemImage: "magnifyingglass")
                .labelStyle(.titleAndIcon)
                .font(.system(size: size, weight: .medium))
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noKeyboardFocus()
        .help(tr("手动搜索这首歌的歌词，挑一份用", "Search for this song’s lyrics by hand and pick one to use"))
    }
}

/// Quick actions shown when a song's lyrics have no timing (`歌词没有时间轴`):
/// one click to read the full translated text in the lyrics window, or search
/// LRCLIB by hand for a timed LRC version.
struct UnsyncedLyricsActions: View {
    let model: AppModel
    var size: CGFloat = 11.5
    var afterOpening: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.openLyricsWindow()
                afterOpening?()
            } label: {
                Label(tr("查看全文", "Read full lyrics"), systemImage: "doc.text")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: size, weight: .medium))
                    .lineLimit(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(tr("打开歌词窗口阅读完整歌词与双语译文", "Open the lyrics window to read the full lyrics and translation"))

            ManualSearchHint(model: model, size: size, afterOpening: afterOpening)
        }
    }
}

/// Quiet one-click pill shown when Apple Music plays an online song without
/// handing over a cover and online cover lookup is still off (default).
/// Clicking turns `findsMusicArtworkOnline` on and loads the cover at once;
/// `×` dismisses the hint for the current session while keeping it off.
struct OnlineArtworkHint: View {
    let model: AppModel
    var compact = false
    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        if !rendersStatically && model.showsOnlineArtworkHint {
            HStack(spacing: compact ? 4 : 6) {
                Button {
                    model.enableOnlineArtworkLookup()
                } label: {
                    Label(
                        compact ? tr("开启在线补图", "Enable online art") : tr("开启 Apple 在线补图", "Enable Apple cover lookup"),
                        systemImage: "photo.badge.plus"
                    )
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: compact ? 10.5 : 11, weight: .medium))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .noKeyboardFocus()
                .help(tr(
                    "开启后，缺图时会把歌名、歌手或目录 ID 发给 Apple。可在「设置 › 通用」关闭。",
                    "When enabled, sends the title, artist or catalogue ID to Apple for missing artwork. Turn off in Settings › General."
                ))

                Button {
                    model.dismissOnlineArtworkHint()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: compact ? 8.5 : 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: compact ? 14 : 16, height: compact ? 14 : 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .noKeyboardFocus()
                .help(tr("这次不再提示", "Dismiss for now"))
            }
            .foregroundStyle(.white.opacity(0.86))
            .padding(.leading, compact ? 7 : 9)
            .padding(.trailing, compact ? 4 : 6)
            .padding(.vertical, compact ? 2.5 : 4)
            .background {
                Capsule()
                    .fill(Color.black.opacity(0.45))
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                    }
            }
        }
    }
}

// MARK: Like

/// The heart: Liked Songs on Spotify (after signing in), favorite in
/// Apple Music.
struct LikeButton: View {
    let model: AppModel
    var size: CGFloat = 13

    var body: some View {
        if model.canLikeCurrentTrack {
            let saved = model.isCurrentTrackLiked == true
            let music = model.player.source == .appleMusic
            let title = music
                ? (saved ? tr("取消喜爱", "Remove from Favorites") : tr("喜爱这首歌", "Add to Favorites"))
                : (saved ? tr("从喜欢的歌曲中移除", "Remove from Liked Songs") : tr("加入喜欢的歌曲", "Add to Liked Songs"))
            Button {
                model.toggleLike()
            } label: {
                Label(title, systemImage: saved ? "heart.fill" : "heart")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(saved ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .disabled(model.isCurrentTrackLiked == nil || model.isUpdatingLike)
            .help(model.likeMessage ?? title)
        }
    }
}

// MARK: Volume, shuffle, repeat

enum VolumeSymbol {
    static func name(for volume: Int?) -> String {
        switch volume ?? 0 {
        case 0: "speaker.slash.fill"
        case ..<34: "speaker.wave.1.fill"
        case ..<67: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }
}

/// A speaker icon: click to mute and back, scroll over it (or over the
/// whole surface) to change the volume.
struct VolumeButton: View {
    let model: AppModel
    var size: CGFloat = 13

    var body: some View {
        let volume = model.player.volume
        if volume != nil {
            Button {
                model.player.toggleMute()
            } label: {
                Label(volume == 0 ? tr("取消静音", "Unmute") : tr("静音", "Mute"), systemImage: VolumeSymbol.name(for: volume))
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .frame(width: size * 1.5, alignment: .leading)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(tr("音量 \(volume ?? 0)%：点一下静音，在歌词上滚动滚轮调大小", "Volume \(volume ?? 0)%: click to mute, scroll over the lyrics to adjust"))
        }
    }
}

struct ShuffleButton: View {
    let model: AppModel
    var size: CGFloat = 12

    var body: some View {
        if let on = model.player.isShuffling {
            Button {
                model.player.setShuffle(!on)
            } label: {
                Label(on ? tr("关闭随机播放", "Turn shuffle off") : tr("随机播放", "Shuffle"), systemImage: "shuffle")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(on ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(on ? tr("随机播放：开", "Shuffle: on") : tr("随机播放：关", "Shuffle: off"))
        }
    }
}

struct RepeatButton: View {
    let model: AppModel
    var size: CGFloat = 12

    var body: some View {
        if let mode = model.repeatMode {
            Button {
                model.cycleRepeat()
            } label: {
                Label(RepeatTitle.of(mode), systemImage: mode == .one ? "repeat.1" : "repeat")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(mode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(BrandBackdrop.coral))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(RepeatTitle.help(mode, canRepeatOne: model.canRepeatOne))
        }
    }
}

enum RepeatTitle {
    static func of(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: tr("不循环", "Repeat off")
        case .all: tr("列表循环", "Repeat all")
        case .one: tr("单曲循环", "Repeat one")
        }
    }

    static func help(_ mode: RepeatMode, canRepeatOne: Bool) -> String {
        let next = mode.next(allowsOne: canRepeatOne)
        let hint = canRepeatOne ? "" : tr("（Spotify 单曲循环要在设置里登录）", " (sign in under Settings for Spotify repeat one)")
        return tr("\(of(mode))，点一下换成\(of(next))\(hint)", "\(of(mode)). Click for \(of(next))\(hint)")
    }
}

/// Shuffle and repeat, then for Spotify accounts: the device it plays on,
/// what comes next, and playlists to start. Shown next to the heart.
struct PlaybackMenu: View {
    let model: AppModel
    var size: CGFloat = 13

    var body: some View {
        if model.player.track != nil {
            Menu {
                content
            } label: {
                Label(tr("播放选项", "Playback options"), systemImage: "music.note.list")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(
                model.player.source == .appleMusic
                    ? tr("随机、循环、播放我的歌单", "Shuffle, repeat, play my playlists")
                    : tr("随机、循环、播放设备、接下来播放、播放歌单", "Shuffle, repeat, playback device, up next, play a playlist")
            )
            .onAppear {
                if model.player.source == .spotify {
                    model.spotify.refreshPlaybackExtras()
                } else if model.player.source == .appleMusic {
                    model.player.loadMusicPlaylistsIfStale()
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        let player = model.player
        if let shuffling = player.isShuffling {
            Button {
                player.setShuffle(!shuffling)
            } label: {
                if shuffling { Label(tr("随机播放", "Shuffle"), systemImage: "checkmark") } else { Text(tr("随机播放", "Shuffle")) }
            }
        }
        if let current = model.repeatMode {
            Menu(tr("循环：\(RepeatTitle.of(current))", "Repeat: \(RepeatTitle.of(current))")) {
                ForEach(RepeatMode.allCases, id: \.self) { mode in
                    Button {
                        model.setRepeat(mode)
                    } label: {
                        if mode == current { Label(RepeatTitle.of(mode), systemImage: "checkmark") } else { Text(RepeatTitle.of(mode)) }
                    }
                    .disabled(mode == .one && !model.canRepeatOne)
                }
            }
        }
        if player.source == .appleMusic {
            appleMusicExtras
        } else if model.showsSpotifyPlaybackExtras {
            spotifyExtras
        } else if player.source == .spotify {
            Divider()
            Text(tr("登录 Spotify 后还能换播放设备、看接下来播放、直接放歌单", "Sign in to Spotify to also switch devices, see what is up next and play playlists"))
            Button(tr("去设置里登录…", "Sign in under Settings…")) { model.openSettings() }
        }
    }

    @ViewBuilder
    private var appleMusicExtras: some View {
        let player = model.player
        Divider()
        Menu(tr("播放歌单", "Play a playlist")) {
            if player.musicPlaylists.isEmpty {
                Text(player.isLoadingMusicPlaylists ? tr("正在读取歌单…", "Loading playlists…") : tr("没有读到歌单", "No playlists found"))
            } else {
                ForEach(player.musicPlaylists) { playlist in
                    Button {
                        player.playMusicPlaylist(playlist)
                    } label: {
                        let label = playlist.trackCount > 0
                            ? tr("\(playlist.name)（\(playlist.trackCount)）", "\(playlist.name) (\(playlist.trackCount))")
                            : playlist.name
                        if playlist.isFavorites {
                            Label(label, systemImage: "star.fill")
                        } else {
                            Text(label)
                        }
                    }
                }
            }
            Divider()
            Button(tr("刷新歌单列表", "Refresh playlists")) { player.loadMusicPlaylists() }
        }
        if player.track != nil {
            Divider()
            Button(tr("重新获取当前封面", "Reload current artwork")) { player.retryMusicArtwork() }
            if PublicBuildPolicy.allowsAppleCatalogueArtwork
                && model.preferences.findsMusicArtworkOnline
                && player.artwork != nil
                && !player.usesOnlineArtwork {
                Button(
                    player.isCheckingOnlineArtwork
                        ? tr("正在核对 Apple 专辑图…", "Checking Apple catalogue cover…")
                        : tr("封面不对？核对 Apple 专辑图", "Wrong cover? Check Apple catalogue")
                ) {
                    player.verifyMusicArtworkFromCatalogue()
                }
                .disabled(player.isCheckingOnlineArtwork)
            }
        }
        if PublicBuildPolicy.allowsAppleCatalogueArtwork
            && !model.preferences.findsMusicArtworkOnline
            && player.artwork == nil
            && player.musicArtworkMissing {
            Divider()
            Button(tr("到 Apple 曲库自动找封面", "Look up missing covers in Apple’s catalogue")) {
                model.enableOnlineArtworkLookup()
            }
        }
        if let notice = player.musicArtworkNotice {
            Divider()
            Text(notice)
        }
        if let message = player.musicPlaylistMessage {
            Divider()
            Text(message)
        }
    }

    @ViewBuilder
    private var spotifyExtras: some View {
        let spotify = model.spotify
        Divider()
        if spotify.playbackAccess == .needsSignIn {
            Text(tr("播放控制要多一项权限", "Playback controls need one more permission"))
            Button(tr("去设置里重新登录 Spotify…", "Sign in to Spotify again under Settings…")) { model.openSettings() }
        } else {
            Menu(tr("播放设备", "Playback device")) {
                if spotify.devices.isEmpty {
                    Text(tr("没有找到其他设备", "No other devices found"))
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
            }
            Menu(tr("接下来播放", "Up next")) {
                if spotify.queue.isEmpty {
                    Text(tr("队列是空的", "The queue is empty"))
                }
                ForEach(Array(spotify.queue.enumerated()), id: \.offset) { _, item in
                    Text(item.artist.isEmpty ? item.title : "\(item.title) · \(item.artist)")
                }
            }
            Menu(tr("播放歌单", "Play a playlist")) {
                Button(tr("喜欢的歌曲", "Liked Songs")) { spotify.playLikedSongs() }
                    .disabled(spotify.userID == nil)
                if !spotify.allPlaylists.isEmpty { Divider() }
                ForEach(spotify.allPlaylists) { playlist in
                    Button(playlist.name) { spotify.play(playlist) }
                }
                if spotify.allPlaylists.isEmpty {
                    Text(spotify.playlistState == .loading ? tr("正在读取歌单…", "Loading playlists…") : tr("没有读到歌单", "No playlists found"))
                }
            }
            if let message = spotify.playerMessage {
                Divider()
                Text(message)
            }
        }
    }
}

/// The volume level for a moment after the scroll wheel or a shortcut
/// changed it.
struct VolumeFlash: View {
    let model: AppModel
    /// Always shown, for preview images.
    var pinned = false
    @State private var visible = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        Group {
            if visible || pinned, let volume = model.player.volume {
                HStack(spacing: 6) {
                    Image(systemName: VolumeSymbol.name(for: volume))
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 14)
                    Capsule()
                        .fill(.white.opacity(0.25))
                        .frame(width: 64, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(.white)
                                .frame(width: 64 * CGFloat(volume) / 100, height: 4)
                        }
                    Text("\(volume)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .frame(width: 22, alignment: .trailing)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.72)))
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.15), value: visible)
        .onChange(of: model.volumeFeedback) { _, _ in
            visible = true
            hideTask?.cancel()
            hideTask = Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                guard !Task.isCancelled else { return }
                visible = false
            }
        }
    }
}

/// Brief toast shown when a favorite / like toggle cannot be persisted (for
/// example, an Apple Music online streaming song not yet added to Library).
struct LikeNoticeFlash: View {
    let model: AppModel
    var compact = false
    @State private var visible = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        Group {
            if visible, let message = model.likeMessage {
                HStack(spacing: 6) {
                    Image(systemName: "heart.slash.fill")
                        .font(.system(size: compact ? 10 : 11, weight: .semibold))
                        .foregroundStyle(BrandBackdrop.coral)
                    Text(message)
                        .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, compact ? 9 : 11)
                .padding(.vertical, compact ? 5 : 6)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.black.opacity(0.84))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                        )
                )
                .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.18), value: visible)
        .onChange(of: model.likeNoticeTrigger) { _, _ in
            guard model.likeMessage != nil else { return }
            visible = true
            hideTask?.cancel()
            hideTask = Task {
                try? await Task.sleep(nanoseconds: 4_200_000_000)
                guard !Task.isCancelled else { return }
                visible = false
            }
        }
        .onChange(of: model.likeMessage) { _, next in
            if next == nil {
                hideTask?.cancel()
                visible = false
            }
        }
    }
}

/// Adds the playing song to one of the user's playlists or starts a
/// playlist directly: Apple Music via local Apple events (no login needed),
/// or Spotify once signed in.
struct PlaylistMenu: View {
    let model: AppModel
    var size: CGFloat = 13

    var body: some View {
        let player = model.player
        let spotify = model.spotify
        if player.source == .appleMusic, player.track != nil {
            Menu {
                appleMusicContent(player)
            } label: {
                Label(
                    tr("歌单与喜爱歌曲", "Playlists & Favorite Songs"),
                    systemImage: player.justAddedToMusicPlaylist ? "text.badge.checkmark" : "text.badge.plus"
                )
                .labelStyle(.iconOnly)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(player.musicPlaylistMessage ?? tr("播放「喜爱歌曲」与歌单，或把这首歌加入歌单", "Play Favorite Songs & playlists, or add this song to a playlist"))
            .onAppear { player.loadMusicPlaylistsIfStale() }
        } else if spotify.canSaveCurrentTrack {
            Menu {
                content(spotify)
            } label: {
                Label(tr("加到歌单", "Add to playlist"), systemImage: spotify.justAddedToPlaylist ? "text.badge.checkmark" : "text.badge.plus")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(spotify.playlistMessage ?? tr("加到歌单", "Add to playlist"))
            .onAppear { spotify.loadPlaylistsIfStale() }
        }
    }

    @ViewBuilder
    private func appleMusicContent(_ player: PlayerController) -> some View {
        let editable = player.editableMusicPlaylists
        if player.isLoadingMusicPlaylists && player.musicPlaylists.isEmpty {
            Text(tr("正在读取歌单…", "Loading playlists…"))
        } else {
            if !editable.isEmpty {
                Text(tr("加到歌单", "Add to playlist"))
                ForEach(editable) { playlist in
                    Button {
                        player.addCurrentTrack(to: playlist)
                    } label: {
                        if player.isCurrentTrack(in: playlist) {
                            Label(playlist.name, systemImage: "checkmark")
                        } else {
                            Text(playlist.name)
                        }
                    }
                }
                Divider()
            }
            if !player.musicPlaylists.isEmpty {
                Menu(tr("播放我的歌单", "Play my playlists")) {
                    ForEach(player.musicPlaylists) { playlist in
                        Button {
                            player.playMusicPlaylist(playlist)
                        } label: {
                            let title = playlist.trackCount > 0
                                ? tr("\(playlist.name)（\(playlist.trackCount)）", "\(playlist.name) (\(playlist.trackCount))")
                                : playlist.name
                            if playlist.isFavorites {
                                Label(title, systemImage: "star.fill")
                            } else {
                                Text(title)
                            }
                        }
                    }
                }
            } else {
                Text(tr("没有读到歌单", "No playlists found"))
            }
            if editable.isEmpty {
                Text(tr("点红心 ♥ 可加入「喜爱歌曲」；在「音乐」新建普通歌单后可在这里一键加歌", "Click ♥ for Favorite Songs; regular playlists created in Music can also be added to here"))
            }
        }
        Divider()
        Button(tr("刷新歌单列表", "Refresh playlists")) { player.loadMusicPlaylists() }
        if let message = player.musicPlaylistMessage {
            Divider()
            Text(message)
        }
    }

    @ViewBuilder
    private func content(_ spotify: SpotifyAccount) -> some View {
        switch spotify.playlistState {
        case .needsSignIn:
            Text(tr("加到歌单要多一项权限", "Adding to playlists needs one more permission"))
            Button(tr("去设置里重新登录 Spotify…", "Sign in to Spotify again under Settings…")) { model.openSettings() }
        case .loading where spotify.playlists.isEmpty, .idle where spotify.playlists.isEmpty:
            Text(tr("正在读取歌单…", "Loading playlists…"))
        case .failed(let message) where spotify.playlists.isEmpty:
            Text(message)
            Button(tr("再试一次", "Try again")) { spotify.loadPlaylists() }
        default:
            if spotify.playlists.isEmpty {
                Text(tr("没有可以加歌的歌单", "No playlists you can add songs to"))
            } else {
                Text(tr("加到歌单", "Add to playlist"))
                ForEach(spotify.playlists) { playlist in
                    Button {
                        spotify.addCurrentTrack(to: playlist)
                    } label: {
                        if spotify.isCurrentTrack(in: playlist) {
                            Label(playlist.name, systemImage: "checkmark")
                        } else {
                            Text(playlist.name)
                        }
                    }
                }
            }
            Divider()
            if model.showsSpotifyPlaybackExtras, spotify.playbackAccess != .needsSignIn {
                Menu(tr("播放我的歌单", "Play my playlists")) {
                    Button(tr("喜欢的歌曲", "Liked Songs")) { spotify.playLikedSongs() }
                        .disabled(spotify.userID == nil)
                    if !spotify.allPlaylists.isEmpty { Divider() }
                    ForEach(spotify.allPlaylists) { playlist in
                        Button(playlist.name) { spotify.play(playlist) }
                    }
                    if spotify.allPlaylists.isEmpty {
                        Text(spotify.playlistState == .loading ? tr("正在读取歌单…", "Loading playlists…") : tr("没有读到歌单", "No playlists found"))
                    }
                }
            }
            Button(tr("刷新歌单列表", "Refresh playlists")) { spotify.loadPlaylists() }
        }
        if let message = spotify.playlistMessage {
            Divider()
            Text(message)
        }
    }
}

// MARK: Switching style

private struct OverlaySwitchKey: EnvironmentKey {
    static let defaultValue: ((OverlayStyle) -> Void)? = nil
}

private struct OverlayImmersiveKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    /// Set by the overlay panel: switches the style shown on its display
    /// (and, by default, on the others).
    var switchOverlayStyle: ((OverlayStyle) -> Void)? {
        get { self[OverlaySwitchKey.self] }
        set { self[OverlaySwitchKey.self] = newValue }
    }

    /// Set by the overlay panel: full-screen lyrics on its display.
    var overlayImmersive: (() -> Void)? {
        get { self[OverlayImmersiveKey.self] }
        set { self[OverlayImmersiveKey.self] = newValue }
    }
}

/// One button on the island, card and desktop lyrics for every way to see
/// the lyrics: switch this surface to one of the other two, open the
/// lyrics window or full-screen lyrics, or open settings.
struct StyleSwitchMenu: View {
    let model: AppModel
    let current: OverlayStyle
    var size: CGFloat = 11

    @Environment(\.switchOverlayStyle) private var switchStyle
    @Environment(\.overlayImmersive) private var immersive
    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        if rendersStatically {
            // Preview images: a Menu is an AppKit control and cannot draw there.
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: size, weight: .semibold))
        } else {
            Menu {
                if let switchStyle {
                    let sectionTitle = model.preferences.styleSwitchEverywhere ? tr("所有屏幕显示", "Shown on all displays") : tr("当前屏幕显示", "Shown on this display")
                    Section(sectionTitle) {
                        ForEach([OverlayStyle.island, .card, .desktopLyrics], id: \.self) { style in
                            Button {
                                switchStyle(style)
                            } label: {
                                Label(style == current ? tr("\(style.title)（当前）", "\(style.title) (current)") : tr("换成\(style.title)", "Switch to \(style.title)"), systemImage: style.symbol)
                            }
                            .disabled(style == current)
                        }
                    }
                    if !model.preferences.styleSwitchEverywhere, model.displays.displays.count > 1 {
                        Menu(tr("所有屏幕一起换成", "Switch all displays to")) {
                            ForEach([OverlayStyle.island, .card, .desktopLyrics], id: \.self) { style in
                                Button {
                                    model.setStyleEverywhere(style)
                                } label: {
                                    Label(style.title, systemImage: style.symbol)
                                }
                            }
                        }
                    }
                }
                Section(tr("窗口", "Windows")) {
                    Button {
                        model.openLyricsWindow()
                    } label: {
                        Label(tr("歌词窗口（整页歌词）", "Lyrics window (full lyrics)"), systemImage: "quote.bubble")
                    }
                    if let immersive {
                        Button {
                            immersive()
                        } label: {
                            Label(tr("沉浸全屏", "Immersive full screen"), systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                }
                Divider()
                Button {
                    model.openSettings(for: current)
                } label: {
                    Label(tr("设置…", "Settings…"), systemImage: "gear")
                }
            } label: {
                Label(tr("切换显示画面", "Change view"), systemImage: "rectangle.on.rectangle")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(tr("切换显示画面（灵动岛 / 小卡片 / 桌面歌词 / 整页歌词）", "Change view (Island / Card / Desktop lyrics / full lyrics)"))
        }
    }
}

/// Dedicated Settings button using macOS System Settings' spoked gear icon.
struct SettingsGearButton: View {
    let model: AppModel
    var surface: OverlayStyle? = nil
    var size: CGFloat = 12

    private var tooltip: String {
        switch surface {
        case .card: tr("小卡片外观与设置", "Card appearance and settings")
        case .desktopLyrics: tr("桌面歌词外观与设置", "Desktop lyrics appearance and settings")
        case .island: tr("灵动岛与屏幕设置", "Island and display settings")
        default: tr("打开设置", "Open Settings")
        }
    }

    var body: some View {
        Button {
            model.openSettings(for: surface)
        } label: {
            Label(tooltip, systemImage: "gear")
                .labelStyle(.iconOnly)
                .font(.system(size: size, weight: .semibold))
        }
        .buttonStyle(.plain)
        .noKeyboardFocus()
        .help(tooltip)
    }
}

// MARK: Screen style

/// What the screens show (island, card, desktop lyrics or nothing), set
/// for every display at once. For windows that are not one of those
/// surfaces themselves, such as the lyrics window.
struct ScreenStyleMenuItems: View {
    let model: AppModel

    var body: some View {
        let styles = Set(model.displays.displays.map { model.style(for: $0) })
        let current = styles.count == 1 ? styles.first : nil
        ForEach(OverlayStyle.allCases) { style in
            Button {
                model.setStyleEverywhere(style)
            } label: {
                if style == current {
                    Label(style.title, systemImage: "checkmark")
                } else {
                    Text(style.title)
                }
            }
        }
    }
}

/// The same choice as a button with the switch icon.
struct ScreenStyleMenu: View {
    let model: AppModel
    var size: CGFloat = 15

    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        if rendersStatically {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: size))
        } else {
            Menu {
                Section(tr("屏幕上显示", "Show on screen")) {
                    ScreenStyleMenuItems(model: model)
                }
            } label: {
                Label(tr("屏幕上显示", "Show on screen"), systemImage: "rectangle.on.rectangle")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(tr("屏幕上显示灵动岛、小卡片、桌面歌词，或不显示", "Show the Island, Card or Desktop lyrics on screen, or nothing"))
        }
    }
}

// MARK: Progress

private struct RendersStaticallyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while drawing preview images, where AppKit views cannot draw.
    var rendersStatically: Bool {
        get { self[RendersStaticallyKey.self] }
        set { self[RendersStaticallyKey.self] = newValue }
    }
}

/// Elapsed / total time with a bar. When interactive it can be dragged or
/// clicked to seek; it grows and shows a knob under the pointer.
struct PlaybackProgress: View {
    let player: PlayerController
    var interactive = true
    var showsTimes = true
    var tint: Color = .primary
    /// Shown between the two times, such as the volume bar.
    var accessory: AnyView?

    @State private var dragFraction: Double?
    @State private var hovering = false
    @Environment(\.rendersStatically) private var rendersStatically
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.25 : 1)) { _ in
            let duration = max(player.track?.duration ?? 0, 1)
            let played = min(max(player.position() / duration, 0), 1)
            let fraction = dragFraction ?? played
            VStack(spacing: 4) {
                if interactive && rendersStatically {
                    ScrubTrack(fraction: fraction, tint: tint, active: false)
                } else if interactive {
                    ScrubTrack(fraction: fraction, tint: tint, active: hovering || dragFraction != nil)
                        .overlay(
                            ScrubHitArea(
                                onHover: { hovering = $0 },
                                onDrag: { dragFraction = $0 },
                                onRelease: { value in
                                    player.seek(to: value * duration)
                                    dragFraction = nil
                                }
                            )
                        )
                        .accessibilityElement()
                        .accessibilityLabel(tr("播放进度", "Playback position"))
                        .accessibilityValue(TimeFormatter.string(fraction * duration))
                        .accessibilityAdjustableAction { direction in
                            let step = direction == .increment ? 5.0 : -5.0
                            player.seek(to: min(max(player.position() + step, 0), duration))
                        }
                } else {
                    ProgressBar(fraction: fraction, tint: tint)
                }
                if showsTimes {
                    let timeOpacity = colorScheme == .light ? 0.74 : 0.64
                    HStack {
                        Text(TimeFormatter.string(fraction * duration))
                            .opacity(timeOpacity)
                        Spacer()
                        if let accessory {
                            accessory
                            Spacer()
                        }
                        Text("-" + TimeFormatter.string(max(0, duration - fraction * duration)))
                            .opacity(timeOpacity)
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                }
            }
            .disabled(player.track == nil)
        }
    }
}

/// The drawn part of the seek bar.
struct ScrubTrack: View {
    let fraction: Double
    let tint: Color
    let active: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        GeometryReader { proxy in
            let width = proxy.size.width
            let knob: CGFloat = 10
            let height: CGFloat = active ? 5.5 : 3.5
            // The knob is an overlay so its size never stretches the bar.
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(isLight ? 0.22 : 0.24))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isLight ? Color.black.opacity(0.09) : Color.white.opacity(0.10),
                                lineWidth: 0.5
                            )
                    )
                Capsule()
                    .fill(tint.opacity(isLight ? 0.92 : 0.94))
                    .frame(width: max(height, width * fraction))
            }
            .frame(height: height)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(tint)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(isLight ? 0.22 : 0.30), radius: 2, y: 1)
                    .offset(x: min(max(width * fraction - knob / 2, 0), width - knob))
                    .opacity(active ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.15), value: active)
    }
}

/// Mouse handling for the seek bar. It is a real AppKit view so a drag here
/// seeks instead of moving a floating window that can be dragged around.
struct ScrubHitArea: NSViewRepresentable {
    var onHover: (Bool) -> Void
    var onDrag: (Double) -> Void
    var onRelease: (Double) -> Void

    func makeNSView(context: Context) -> ScrubNSView {
        let view = ScrubNSView()
        update(view)
        return view
    }

    func updateNSView(_ view: ScrubNSView, context: Context) {
        update(view)
    }

    private func update(_ view: ScrubNSView) {
        view.onHover = onHover
        view.onDrag = onDrag
        view.onRelease = onRelease
    }
}

final class ScrubNSView: NSView {
    var onHover: ((Bool) -> Void)?
    var onDrag: ((Double) -> Void)?
    var onRelease: ((Double) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) { onDrag?(fraction(of: event)) }
    override func mouseDragged(with event: NSEvent) { onDrag?(fraction(of: event)) }
    override func mouseUp(with event: NSEvent) { onRelease?(fraction(of: event)) }

    private func fraction(of event: NSEvent) -> Double {
        guard bounds.width > 0 else { return 0 }
        let x = convert(event.locationInWindow, from: nil).x
        return min(max(Double(x / bounds.width), 0), 1)
    }
}

struct ProgressBar: View {
    let fraction: Double
    var tint: Color = .primary

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isLight = colorScheme == .light
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(isLight ? 0.22 : 0.24))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isLight ? Color.black.opacity(0.08) : Color.white.opacity(0.08),
                                lineWidth: 0.5
                            )
                    )
                Capsule()
                    .fill(tint.opacity(0.92))
                    .frame(width: max(3.5, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 3.5)
        .accessibilityElement()
        .accessibilityLabel(tr("播放进度", "Playback position"))
        .accessibilityValue("\(Int(min(max(fraction, 0), 1) * 100))%")
    }
}

enum TimeFormatter {
    static func string(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: Equalizer

/// A small "now playing" mark. Animates only while playing.
struct EqualizerBars: View {
    let isPlaying: Bool
    var color: Color = .white
    var barCount = 4

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !isPlaying)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<barCount, id: \.self) { index in
                    let phase = time * (5.2 + Double(index) * 1.3) + Double(index) * 1.7
                    let level = isPlaying ? 0.35 + 0.65 * abs(sin(phase)) : 0.3
                    Capsule()
                        .fill(color)
                        .frame(width: 2.5, height: 4 + 10 * level)
                }
            }
            .frame(height: 14)
        }
        .accessibilityHidden(true)
    }
}

// MARK: Lyric text

/// One lyric line with an optional translation underneath.
struct LyricText: View {
    let line: LyricLine?
    let showsTranslation: Bool
    var font: Font = .system(size: 15, weight: .semibold)
    var translationFont: Font = .system(size: 12, weight: .medium)
    var alignment: HorizontalAlignment = .center
    var placeholder: String = ""

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(displayText)
                .font(font)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if showsTranslation, let translation = line?.translation, !translation.isEmpty {
                Text(translation)
                    .font(translationFont)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .id(line?.id ?? -1)
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)),
            removal: .opacity.combined(with: .offset(y: -6))
        ))
    }

    private var displayText: String {
        guard let line else { return placeholder }
        return line.isInterlude ? "♪" : line.text
    }
}
