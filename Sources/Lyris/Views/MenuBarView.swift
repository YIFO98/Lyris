import AppKit
import LyrisKit
import SwiftUI

/// The status-item icon (with optional live lyric strip in the top menu bar).
struct MenuBarLabel: View {
    let model: AppModel

    var body: some View {
        let lyric = model.preferences.showsMenuBarLyrics ? model.currentMenuBarLyric : nil
        Image(nsImage: MenuBarGlyph.statusImage(
            lyric: lyric,
            maxWidth: model.preferences.menuBarLyricsWidth,
            scrollFraction: model.menuBarScrollFraction
        ))
        .accessibilityLabel(lyric.map { "Lyris：\($0)" } ?? "Lyris")
    }
}

/// Window shown from the menu-bar icon.
struct MenuBarView: View {
    let model: AppModel
    private static let cornerRadius: CGFloat = 22
    /// Height the content needs right now; the window is kept at it.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            MenuBarUpdateBanner(updater: model.updater) {
                model.openAboutSettings()
            }
            PlayerStatusView(model: model)
            HairLine()
            PresentationControls(model: model)
            HideAndImmersiveRow(model: model)
            HairLine()
            footer
        }
        .padding(16)
        .frame(width: 368)
        // Its own height whatever the window offers, so the measurement
        // below is what the content needs, not what it was given.
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white)
        .tint(.white)
        .background {
            PopupBackdrop(style: model.preferences.popupStyle, artwork: model.player.artwork, strength: model.preferences.popupBackdrop)
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.24), .white.opacity(0.08)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.8
            )
        }
        .environment(\.colorScheme, .dark)
        .focusEffectDisabled()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            contentHeight = height
        }
        .background(PopoverFocusClearer(cornerRadius: Self.cornerRadius, contentHeight: contentHeight))
    }

    private var footer: some View {
        HStack(spacing: 11) {
            OpensWindowButton {
                model.openLyricsWindow()
            } label: {
                Label(tr("歌词窗口", "Lyrics"), systemImage: "quote.bubble")
            }
            OpensWindowButton {
                model.openHistorySettings()
            } label: {
                Label(tr("足迹", "History"), systemImage: "clock.arrow.circlepath")
            }
            Spacer(minLength: 4)
            PopupStyleMenu(model: model)
            OpensWindowButton {
                model.openSettings()
            } label: {
                Label(tr("设置", "Settings"), systemImage: "gear")
            }
            .keyboardShortcut(",", modifiers: .command)
            Button {
                NSApp.terminate(nil)
            } label: {
                Label(tr("退出", "Quit"), systemImage: "power")
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(QuietButtonStyle())
        .labelStyle(.titleAndIcon)
        .font(.callout)
        .lineLimit(1)
    }
}

/// Behind the menu-bar window: the cover gradient, the brand light, the
/// system's dark glass or plain black. Below full strength the glass shows
/// through the glow.
struct PopupBackdrop: View {
    let style: PopupStyle
    let artwork: Artwork?
    let strength: Double

    var body: some View {
        ZStack {
            switch style {
            case .artwork:
                Color.black.opacity(0.25)
                ArtworkBackdrop(artwork: artwork, shade: 0.1)
                    .opacity(strength)
            case .prism:
                Color.black.opacity(0.22)
                PrismGlassSurface(
                    mode: .refractiveBackdrop,
                    cornerRadius: 22,
                    level: max(0.12, 1.0 - min(1, max(0.15, strength)) * 0.72),
                    artwork: artwork
                )
                .opacity(max(0.35, strength))
            case .brand:
                Color.black.opacity(0.25)
                BrandBackdrop()
                    .opacity(strength)
            case .glass:
                Color.black.opacity(0.06 + 0.34 * min(1, max(0.15, strength)))
            case .solid:
                Color(red: 0.07, green: 0.065, blue: 0.08)
            }
        }
    }
}

/// The look of the menu-bar window, changed right where it shows.
private struct PopupStyleMenu: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        Menu {
            Picker(tr("背景", "Background"), selection: $preferences.popupStyle) {
                ForEach(PopupStyle.allCases) { style in
                    Label(style.title, systemImage: style.symbol).tag(style)
                }
            }
            .pickerStyle(.inline)
            if preferences.popupStyle != .solid {
                Picker(tr("透明度 / 浓淡", "Opacity / density"), selection: $preferences.popupBackdrop) {
                    Text(tr("浓 (100%)", "Dense (100%)")).tag(1.0)
                    Text(tr("中 (70%)", "Medium (70%)")).tag(0.7)
                    Text(tr("淡 (40%)", "Light (40%)")).tag(0.4)
                    Text(tr("极透 (20%)", "Sheer (20%)")).tag(0.2)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label(tr("外观", "Skin"), systemImage: "paintpalette")
        }
        .menuStyle(.button)
        .buttonStyle(QuietButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help(tr("换弹窗背景", "Change popup background"))
    }
}

private struct HairLine: View {
    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.12))
            .frame(height: 0.5)
    }
}

/// Text-and-icon button that brightens under the pointer.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietButton(configuration: configuration)
    }

    private struct QuietButton: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(.white.opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.6 : hovering ? 1 : 0.78))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Small capsule button in the lyrics look; `selected` fills it.
struct ChipButtonStyle: ButtonStyle {
    var selected = false
    var fills = false

    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration, selected: selected, fills: fills)
    }

    private struct Chip: View {
        let configuration: Configuration
        let selected: Bool
        let fills: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let fill = selected ? 0.26 : configuration.isPressed ? 0.18 : hovering ? 0.14 : 0.08
            configuration.label
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .frame(maxWidth: fills ? .infinity : nil)
                .background(Capsule().fill(.white.opacity(fill)))
                .overlay(Capsule().strokeBorder(.white.opacity(selected ? 0.32 : 0.1), lineWidth: 0.5))
                .foregroundStyle(.white.opacity(isEnabled ? (selected ? 1 : 0.82) : 0.35))
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: selected)
        }
    }
}

private struct PlayerStatusView: View {
    let model: AppModel

    var body: some View {
        let player = model.player
        let name = player.source.displayName
        let followsBoth = model.preferences.playerSource == .automatic
        switch player.status {
        case .starting:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(tr("正在连接 \(name)…", "Connecting to \(name)…")).foregroundStyle(.secondary)
            }
        case .notInstalled:
            Notice(
                symbol: "exclamationmark.triangle",
                title: tr("没有找到 \(name)", "\(name) not found"),
                detail: player.source == .spotify
                    ? tr("Lyris 读取 Spotify 桌面版或「音乐」App 的播放信息。请先安装 Spotify，或在设置里改成跟着 Apple Music。", "Lyris reads playback from the Spotify desktop app or the Music app. Install Spotify first, or switch to Apple Music in Settings.")
                    : tr("没有找到「音乐」App。可以在设置里改成跟着 Spotify。", "The Music app was not found. You can switch to Spotify in Settings.")
            ) {
                HStack {
                    if player.source == .spotify {
                        Link(tr("下载 Spotify", "Download Spotify"), destination: URL(string: "https://www.spotify.com/download/mac/")!)
                    }
                    OpensWindowButton {
                        model.openSettings()
                    } label: {
                        Text(tr("设置…", "Settings…"))
                    }
                }
            }
        case .notRunning:
            if followsBoth {
                Notice(symbol: "moon.zzz", title: tr("没有在运行的播放器", "No player is running"), detail: tr("打开 Spotify 或 Apple Music 播放音乐，歌词会自动出现。", "Open Spotify or Apple Music and play something; lyrics appear on their own.")) {
                    HStack {
                        ForEach(PlayerSource.allCases, id: \.self) { source in
                            if PlayerBridge.isInstalled(source) {
                                Button(tr("打开 \(source.displayName)", "Open \(source.displayName)")) { player.open(source) }
                            }
                        }
                    }
                }
            } else {
                Notice(symbol: "moon.zzz", title: tr("\(name) 没有在运行", "\(name) is not running"), detail: tr("打开 \(name) 播放音乐，歌词会自动出现。", "Open \(name) and play something; lyrics appear on their own.")) {
                    Button(tr("打开 \(name)", "Open \(name)")) { player.open(player.source) }
                }
            }
        case .needsPermission:
            Notice(
                symbol: "lock.shield",
                title: tr("需要允许 Lyris 控制 \(name)", "Allow Lyris to control \(name)"),
                detail: tr("在「系统设置 › 隐私与安全性 › 自动化」里，打开 Lyris 下面的 \(player.source == .spotify ? "Spotify" : "「音乐」") 开关。", "In System Settings › Privacy & Security › Automation, turn on the \(player.source == .spotify ? "Spotify" : "Music") switch under Lyris.")
            ) {
                HStack {
                    Button(tr("打开系统设置", "Open System Settings")) { SystemSettings.openAutomation() }
                    Button(tr("重新检查", "Check again")) { player.refresh() }
                }
            }
        case .failed(let message):
            Notice(symbol: "exclamationmark.triangle", title: tr("读取 \(name) 出错", "Error reading \(name)"), detail: message) {
                Button(tr("重试", "Retry")) { player.refresh() }
            }
        case .ready:
            if player.track != nil {
                NowPlayingSection(model: model)
            } else {
                Notice(symbol: "pause.circle", title: tr("\(name) 没有在播放", "\(name) is not playing"), detail: tr("开始播放后，这里会显示歌曲和歌词。", "Start playing and the song and lyrics show here.")) {
                    EmptyView()
                }
            }
        }
    }
}

private struct NowPlayingSection: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ArtworkView(artwork: model.player.artwork, size: 60, cornerRadius: 13)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.player.track?.title ?? "")
                        .font(.headline)
                        .lineLimit(2)
                    Text(model.player.track?.artist ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(model.player.track?.album ?? "")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            MenuLyricPreview(model: model)
            PlaybackProgress(player: model.player, interactive: true, showsTimes: true, tint: .white)
            ZStack {
                TransportControls(player: model.player, size: 16, spacing: 30)
                HStack(spacing: 14) {
                    PlaylistMenu(model: model, size: 14)
                    Spacer()
                    LikeButton(model: model, size: 15)
                }
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 14) {
                ShuffleButton(model: model, size: 12)
                RepeatButton(model: model, size: 12)
                Spacer()
                VolumeBar(model: model, width: 110, size: 12, tint: .white)
                PlaybackMenu(model: model, size: 13)
            }
            .foregroundStyle(.white.opacity(0.85))
            LikeNoticeFlash(model: model, compact: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MenuLyricPreview: View {
    let model: AppModel

    var body: some View {
        TimelineView(model.lyricTimeline) { _ in
            let moment = model.moment()
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: 5) {
                    if moment.current != nil || moment.next != nil {
                        line(moment.current, style: .current)
                        if model.preferences.showsTranslation,
                           let translation = moment.current?.translation, !translation.isEmpty {
                            Text(translation)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.white.opacity(0.68))
                        }
                        line(moment.next, style: .upcoming)
                    } else {
                        Text(statusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if model.lyrics.state == .notFound {
                            MenuBarSearchHint(model: model)
                                .foregroundStyle(.white.opacity(0.9))
                        } else if model.isUnsyncedLyrics {
                            MenuBarUnsyncedActions(model: model)
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }
                }
                .id(moment.index ?? -1)
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.06)),
                    removal: .opacity.animation(.easeIn(duration: 0.06))
                ))
            }
            .lineLimit(2)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .padding(12)
            .clipped()
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                shape.fill(.white.opacity(0.08))
                shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .animation(.easeOut(duration: 0.22), value: moment.index)
        }
    }

    private enum LineStyle { case current, upcoming }

    @ViewBuilder
    private func line(_ line: LyricLine?, style: LineStyle) -> some View {
        if let line {
            let sweep = style == .current && !line.isInterlude && model.preferences.sweepLyrics
                ? model.sweep(model.moment())
                : nil
            SweepText.make(line.isInterlude ? "♪" : line.text, progress: sweep)
                .font(LyricFont.font(
                    family: model.preferences.lyricFontName,
                    size: style == .current ? 13 : 12,
                    weight: style == .current ? .semibold : .regular
                ))
                .foregroundStyle(style == .current ? .primary : .tertiary)
        }
    }

    private var statusText: String {
        switch model.lyrics.state {
        case .idle: return ""
        case .loading: return tr("正在找歌词…", "Looking for lyrics…")
        case .notFound: return tr("没有找到这首歌的歌词。可以手动搜索，或在歌词窗口里导入 LRC 文件。", "No lyrics found for this song. Search by hand, or import an LRC file in the lyrics window.")
        case .failed(let message): return message
        case .loaded(let document):
            switch document.kind {
            case .instrumental: return tr("纯音乐，请欣赏", "Instrumental. Enjoy")
            case .unsynced: return tr("这份歌词没有时间轴，可以在歌词窗口里阅读全文。", "These lyrics have no timing. Read them in full in the lyrics window.")
            case .synced: return tr("前奏中…", "Intro…")
            }
        }
    }
}

private struct PresentationControls: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        let displays = model.displays.displays
        VStack(alignment: .leading, spacing: 8) {
            Text(displays.count > 1 ? tr("每块屏幕上显示", "Show on each display") : tr("屏幕上显示", "Show on screen"))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
            if displays.count > 1 {
                let shared = Set(displays.map { model.style(for: $0) })
                HStack(spacing: 4) {
                    Text(tr("全部", "All"))
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer(minLength: 2)
                    ForEach(OverlayStyle.allCases) { style in
                        let selected = shared == [style]
                        Button(style.chipTitle) { model.setStyleEverywhere(style) }
                            .buttonStyle(ChipButtonStyle(selected: selected))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                ForEach(displays, id: \.id) { display in
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(display.name)
                                .lineLimit(1)
                            Text(DisplayLabel.tags(for: display))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        Spacer(minLength: 8)
                        StyleMenu(selection: model.style(for: display)) { style in
                            model.setStyle(style, for: display)
                        }
                    }
                    .font(.callout)
                }
            } else {
                let current = displays.first.map { model.style(for: $0) } ?? preferences.defaultStyle
                HStack(spacing: 4) {
                    ForEach(OverlayStyle.allCases) { style in
                        Button(style.chipTitle) { model.setStyleEverywhere(style) }
                            .buttonStyle(ChipButtonStyle(selected: style == current, fills: true))
                            .accessibilityAddTraits(style == current ? .isSelected : [])
                    }
                }
            }
            HStack(spacing: 8) {
                Label(tr("顶部菜单栏实时歌词", "Live lyrics in the menu bar"), systemImage: "menubar.rectangle")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.88))
                Spacer(minLength: 4)
                if preferences.showsMenuBarLyrics {
                    Menu {
                        ForEach(MenuBarLyricsContent.allCases) { mode in
                            Button {
                                preferences.menuBarLyricsContent = mode
                            } label: {
                                if mode == preferences.menuBarLyricsContent {
                                    Label(mode.title, systemImage: "checkmark")
                                } else {
                                    Text(mode.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(preferences.menuBarLyricsContent.shortTitle)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8, weight: .bold))
                                .opacity(0.7)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(ChipButtonStyle())
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                Toggle("", isOn: $preferences.showsMenuBarLyrics)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(BrandBackdrop.coral)
            }
            .padding(.top, 2)
            if preferences.desktopLyricsLocked {
                Button {
                    preferences.desktopLyricsLocked = false
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                        Text(tr("桌面歌词已锁定，鼠标会穿透", "Desktop lyrics are locked"))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(tr("点这里解锁", "Unlock"))
                            .fontWeight(.semibold)
                    }
                    .font(.callout)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(BrandBackdrop.coral.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr("解锁后可以拖动桌面歌词、点它上面的按钮", "Unlock to drag the desktop lyrics and click their buttons"))
            }
        }
    }
}

/// A display's style as a capsule that opens a menu.
private struct StyleMenu: View {
    let selection: OverlayStyle
    let onSelect: (OverlayStyle) -> Void

    var body: some View {
        Menu {
            ForEach(OverlayStyle.allCases) { style in
                Button {
                    onSelect(style)
                } label: {
                    if style == selection {
                        Label(style.title, systemImage: "checkmark")
                    } else {
                        Text(style.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selection.title)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.7)
            }
        }
        .menuStyle(.button)
        .buttonStyle(ChipButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Hidden state with a way back, and full-screen lyrics.
private struct HideAndImmersiveRow: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if let reason = model.hideReason {
                Label(Self.text(for: reason), systemImage: "eye.slash")
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button(tr("仍然显示", "Show anyway")) { model.showLyricsAnyway() }
                    .buttonStyle(ChipButtonStyle())
            } else {
                Button {
                    model.lyricsHiddenManually = true
                } label: {
                    Label(tr("暂时隐藏", "Hide for now"), systemImage: "eye.slash")
                }
                .help(hint(for: .toggleLyrics, fallback: tr("隐藏屏幕上的歌词，歌词窗口不受影响", "Hide the lyrics on screen; the lyrics window is not affected")))
                Spacer(minLength: 8)
                immersiveButton
            }
        }
        .buttonStyle(QuietButtonStyle())
        .font(.callout)
    }

    @ViewBuilder
    private var immersiveButton: some View {
        let displays = model.displays.displays
        if displays.count > 1 {
            Menu {
                ForEach(displays, id: \.id) { display in
                    Button(display.name) {
                        model.toggleImmersive(on: model.displays.screen(for: display))
                    }
                }
            } label: {
                Label(tr("沉浸全屏", "Immersive full screen"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .menuStyle(.button)
            .buttonStyle(QuietButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(hint(for: .immersive, fallback: tr("选一块屏幕铺满大字歌词", "Pick a display to fill with large lyrics")))
        } else {
            Button {
                model.toggleImmersive()
            } label: {
                Label(tr("沉浸全屏", "Immersive full screen"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help(hint(for: .immersive, fallback: tr("铺满屏幕的大字歌词", "Large lyrics that fill the screen")))
        }
    }

    private func hint(for action: HotkeyAction, fallback: String) -> String {
        guard model.preferences.hotkeysEnabled, let combo = model.preferences.hotkeys[action] else { return fallback }
        return "\(fallback)（\(combo.displayString)）"
    }

    static func text(for reason: AutoHide.Reason) -> String {
        switch reason {
        case .manual: tr("歌词已隐藏", "Lyrics hidden")
        case .app(let name): tr("\(name) 正在运行，歌词已隐藏", "\(name) is running, lyrics hidden")
        }
    }
}

private struct Notice<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(.white.opacity(0.65))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
                actions
                    .buttonStyle(ChipButtonStyle())
            }
        }
    }
}

enum SystemSettings {
    static func openAutomation() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Prevents AppKit from auto-focusing the first menu button inside the
/// menu-bar popover (which draws a blue focus ring on the playlist icon).
/// Only when the popover opens: clearing on every update would also take
/// focus away from anything the user clicked into.
private struct PopoverFocusClearer: NSViewRepresentable {
    var cornerRadius: CGFloat = 22
    /// Height of the content, or 0 while it is not known.
    var contentHeight: CGFloat = 0

    func makeNSView(context: Context) -> NSView {
        let view = FocusClearingView()
        view.cornerRadius = cornerRadius
        view.contentHeight = contentHeight
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? FocusClearingView)?.contentHeight = contentHeight
    }

    private final class FocusClearingView: NSView {
        var cornerRadius: CGFloat = 22
        var contentHeight: CGFloat = 0 {
            didSet { if contentHeight != oldValue { fitWindow() } }
        }
        private var observer: NSObjectProtocol?

        /// The menu-bar window grows with its content but does not shrink
        /// again: after playback stopped, the shorter "nothing is playing"
        /// card floated in the middle of a window still as tall as the
        /// player, with the empty window showing above and below it. Keep
        /// the window at the content's height, hanging from its top edge.
        private func fitWindow() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.contentHeight > 0,
                      let window = self.window, let content = window.contentView else { return }
                let chrome = window.frame.height - content.frame.height
                let height = (self.contentHeight + max(0, chrome)).rounded(.up)
                guard abs(window.frame.height - height) > 0.5 else { return }
                var frame = window.frame
                frame.origin.y = frame.maxY - height
                frame.size.height = height
                window.setFrame(frame, display: true)
                window.invalidateShadow()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            stylePopoverWindow(window)
            clearFocus()
            fitWindow()
            // The popover window can be reused, so also on every reopen.
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let win = self.window else { return }
                    self.stylePopoverWindow(win)
                    self.clearFocus()
                    self.fitWindow()
                }
            }
        }

        private func stylePopoverWindow(_ window: NSWindow) {
            window.isOpaque = false
            window.backgroundColor = .clear
            if let contentView = window.contentView {
                contentView.wantsLayer = true
                contentView.layer?.cornerRadius = cornerRadius
                contentView.layer?.cornerCurve = .continuous
                contentView.layer?.masksToBounds = true
                if let frameView = contentView.superview {
                    frameView.wantsLayer = true
                    frameView.layer?.cornerRadius = cornerRadius
                    frameView.layer?.cornerCurve = .continuous
                    frameView.layer?.masksToBounds = true
                }
            }
            window.invalidateShadow()
        }

        private func clearFocus() {
            DispatchQueue.main.async { [weak self] in
                self?.window?.makeFirstResponder(nil)
            }
        }
    }
}

/// A button in the menu-bar window that opens another window. The menu-bar
/// window closes behind it, the same way as under `MenuBarSearchHint`;
/// left alone it stayed up over the window it had just opened.
private struct OpensWindowButton<ButtonLabel: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> ButtonLabel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            action()
            dismiss()
        } label: {
            label()
        }
    }
}

/// "手动搜索…" in the menu-bar window: opens the search, then closes the
/// window through SwiftUI's own dismiss action. Closing the NSWindow
/// directly hid it but left MenuBarExtra counting it as open, and the
/// next click on the icon did nothing (macOS 27.3).
private struct MenuBarSearchHint: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ManualSearchHint(model: model, size: 12) { dismiss() }
    }
}

private struct MenuBarUnsyncedActions: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        UnsyncedLyricsActions(model: model, size: 12) { dismiss() }
    }
}
