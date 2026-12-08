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
                Label("上一首", systemImage: "backward.fill")
            }
            .noKeyboardFocus()
            Button(action: player.togglePlayPause) {
                Label(
                    player.isPlaying ? "暂停" : "播放",
                    systemImage: player.isPlaying ? "pause.fill" : "play.fill"
                )
                .font(.system(size: size * 1.35, weight: .semibold))
                .frame(width: size * 1.6)
                .contentTransition(.symbolEffect(.replace))
            }
            .noKeyboardFocus()
            Button(action: player.nextTrack) {
                Label("下一首", systemImage: "forward.fill")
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
                ? (saved ? "取消喜爱" : "喜爱这首歌")
                : (saved ? "从喜欢的歌曲中移除" : "加入喜欢的歌曲")
            Button {
                model.toggleLike()
            } label: {
                Label(title, systemImage: saved ? "heart.fill" : "heart")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(saved ? AnyShapeStyle(Color.pink) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .disabled(model.isCurrentTrackLiked == nil || model.isUpdatingLike)
            .help((music ? nil : model.spotify.libraryMessage) ?? title)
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
                Label(volume == 0 ? "取消静音" : "静音", systemImage: VolumeSymbol.name(for: volume))
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .frame(width: size * 1.5, alignment: .leading)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help("音量 \(volume ?? 0)%：点一下静音，在歌词上滚动滚轮调大小")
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
                Label(on ? "关闭随机播放" : "随机播放", systemImage: "shuffle")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(on ? AnyShapeStyle(BrandBackdrop.coral) : AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .noKeyboardFocus()
            .help(on ? "随机播放：开" : "随机播放：关")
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
        case .off: "不循环"
        case .all: "列表循环"
        case .one: "单曲循环"
        }
    }

    static func help(_ mode: RepeatMode, canRepeatOne: Bool) -> String {
        let next = mode.next(allowsOne: canRepeatOne)
        let hint = canRepeatOne ? "" : "（Spotify 单曲循环要在设置里登录）"
        return "\(of(mode))，点一下换成\(of(next))\(hint)"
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
                Label("播放选项", systemImage: "music.note.list")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help("随机、循环、播放设备、接下来播放、播放歌单")
            .onAppear { model.spotify.refreshPlaybackExtras() }
        }
    }

    @ViewBuilder
    private var content: some View {
        let player = model.player
        if let shuffling = player.isShuffling {
            Button {
                player.setShuffle(!shuffling)
            } label: {
                if shuffling { Label("随机播放", systemImage: "checkmark") } else { Text("随机播放") }
            }
        }
        if let current = model.repeatMode {
            Menu("循环：\(RepeatTitle.of(current))") {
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
        if model.showsSpotifyPlaybackExtras {
            spotifyExtras
        } else if player.source == .spotify {
            Divider()
            Text("登录 Spotify 后还能换播放设备、看接下来播放、直接放歌单")
            Button("去设置里登录…") { model.openSettings() }
        }
    }

    @ViewBuilder
    private var spotifyExtras: some View {
        let spotify = model.spotify
        Divider()
        if spotify.playbackAccess == .needsSignIn {
            Text("播放控制要多一项权限")
            Button("去设置里重新登录 Spotify…") { model.openSettings() }
        } else {
            Menu("播放设备") {
                if spotify.devices.isEmpty {
                    Text("没有找到其他设备")
                }
                ForEach(spotify.devices) { device in
                    Button {
                        spotify.transfer(to: device)
                    } label: {
                        Label(device.isActive ? "\(device.name)（正在播放）" : device.name, systemImage: device.isActive ? "checkmark" : device.symbol)
                    }
                    .disabled(device.isActive || device.isRestricted)
                }
                Divider()
                Button("刷新") { spotify.refreshPlaybackExtras(force: true) }
            }
            Menu("接下来播放") {
                if spotify.queue.isEmpty {
                    Text("队列是空的")
                }
                ForEach(Array(spotify.queue.enumerated()), id: \.offset) { _, item in
                    Text(item.artist.isEmpty ? item.title : "\(item.title) · \(item.artist)")
                }
            }
            Menu("播放歌单") {
                Button("喜欢的歌曲") { spotify.playLikedSongs() }
                    .disabled(spotify.userID == nil)
                if !spotify.allPlaylists.isEmpty { Divider() }
                ForEach(spotify.allPlaylists) { playlist in
                    Button(playlist.name) { spotify.play(playlist) }
                }
                if spotify.allPlaylists.isEmpty {
                    Text(spotify.playlistState == .loading ? "正在读取歌单…" : "没有读到歌单")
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

/// Adds the playing song to one of the user's Spotify playlists. Shown next
/// to the heart once signed in; the heart itself stays one click for
/// Liked Songs.
struct PlaylistMenu: View {
    let model: AppModel
    var size: CGFloat = 13

    var body: some View {
        let spotify = model.spotify
        if spotify.canSaveCurrentTrack {
            Menu {
                content(spotify)
            } label: {
                Label("加到歌单", systemImage: spotify.justAddedToPlaylist ? "text.badge.checkmark" : "text.badge.plus")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help(spotify.playlistMessage ?? "加到歌单")
            .onAppear { spotify.loadPlaylistsIfStale() }
        }
    }

    @ViewBuilder
    private func content(_ spotify: SpotifyAccount) -> some View {
        switch spotify.playlistState {
        case .needsSignIn:
            Text("加到歌单要多一项权限")
            Button("去设置里重新登录 Spotify…") { model.openSettings() }
        case .loading where spotify.playlists.isEmpty, .idle where spotify.playlists.isEmpty:
            Text("正在读取歌单…")
        case .failed(let message) where spotify.playlists.isEmpty:
            Text(message)
            Button("再试一次") { spotify.loadPlaylists() }
        default:
            if spotify.playlists.isEmpty {
                Text("没有可以加歌的歌单")
            } else {
                Text("加到歌单")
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
                Menu("播放我的歌单") {
                    Button("喜欢的歌曲") { spotify.playLikedSongs() }
                        .disabled(spotify.userID == nil)
                    if !spotify.allPlaylists.isEmpty { Divider() }
                    ForEach(spotify.allPlaylists) { playlist in
                        Button(playlist.name) { spotify.play(playlist) }
                    }
                    if spotify.allPlaylists.isEmpty {
                        Text(spotify.playlistState == .loading ? "正在读取歌单…" : "没有读到歌单")
                    }
                }
            }
            Button("刷新歌单列表") { spotify.loadPlaylists() }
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
                    let sectionTitle = model.preferences.styleSwitchEverywhere ? "所有屏幕显示" : "当前屏幕显示"
                    Section(sectionTitle) {
                        ForEach([OverlayStyle.island, .card, .desktopLyrics], id: \.self) { style in
                            Button {
                                switchStyle(style)
                            } label: {
                                Label(style == current ? "\(style.title)（当前）" : "换成\(style.title)", systemImage: style.symbol)
                            }
                            .disabled(style == current)
                        }
                    }
                    if !model.preferences.styleSwitchEverywhere, model.displays.displays.count > 1 {
                        Menu("所有屏幕一起换成") {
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
                Section("窗口") {
                    Button {
                        model.openLyricsWindow()
                    } label: {
                        Label("歌词窗口（整页歌词）", systemImage: "quote.bubble")
                    }
                    if let immersive {
                        Button {
                            immersive()
                        } label: {
                            Label("沉浸全屏", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                }
                Divider()
                Button {
                    model.openSettings(for: current)
                } label: {
                    Label("设置…", systemImage: "gear")
                }
            } label: {
                Label("切换显示画面", systemImage: "rectangle.on.rectangle")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help("切换显示画面（灵动岛 / 小卡片 / 桌面歌词 / 整页歌词）")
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
        case .card: "小卡片外观与设置"
        case .desktopLyrics: "桌面歌词外观与设置"
        case .island: "灵动岛与屏幕设置"
        default: "打开设置"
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
                Section("屏幕上显示") {
                    ScreenStyleMenuItems(model: model)
                }
            } label: {
                Label("屏幕上显示", systemImage: "rectangle.on.rectangle")
                    .labelStyle(.iconOnly)
                    .font(.system(size: size))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .noKeyboardFocus()
            .help("屏幕上显示灵动岛、小卡片、桌面歌词，或不显示")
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
                        .accessibilityLabel("播放进度")
                        .accessibilityValue(TimeFormatter.string(fraction * duration))
                        .accessibilityAdjustableAction { direction in
                            let step = direction == .increment ? 5.0 : -5.0
                            player.seek(to: min(max(player.position() + step, 0), duration))
                        }
                } else {
                    ProgressBar(fraction: fraction, tint: tint)
                }
                if showsTimes {
                    HStack {
                        Text(TimeFormatter.string(fraction * duration))
                            .opacity(0.6)
                        Spacer()
                        if let accessory {
                            accessory
                            Spacer()
                        }
                        Text("-" + TimeFormatter.string(max(0, duration - fraction * duration)))
                            .opacity(0.6)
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

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let knob: CGFloat = 10
            // The knob is an overlay so its size never stretches the bar.
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.22))
                Capsule()
                    .fill(tint.opacity(0.9))
                    .frame(width: max(active ? 5 : 3, width * fraction))
            }
            .frame(height: active ? 5 : 3)
            .overlay(alignment: .leading) {
                Circle()
                    .fill(tint)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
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

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.2))
                Capsule()
                    .fill(tint.opacity(0.85))
                    .frame(width: max(3, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel("播放进度")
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

// MARK: Island shape

/// The island outline. With `earRadius > 0` the top corners curve outward
/// into the screen edge, the way the hardware notch meets the display.
struct IslandShape: Shape {
    var earRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(earRadius, bottomRadius) }
        set {
            earRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(earRadius, rect.width / 4)
        let bottom = min(bottomRadius, (rect.width - ear * 2) / 2, rect.height - ear)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + ear, y: rect.minY + ear),
            control: CGPoint(x: rect.minX + ear, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - bottom))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + ear + bottom, y: rect.maxY),
            control: CGPoint(x: rect.minX + ear, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - ear - bottom, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - ear, y: rect.maxY - bottom),
            control: CGPoint(x: rect.maxX - ear, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - ear, y: rect.minY)
        )
        path.closeSubpath()
        return path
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
