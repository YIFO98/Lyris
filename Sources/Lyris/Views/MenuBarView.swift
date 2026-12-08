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

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            PlayerStatusView(model: model)
            HairLine()
            PresentationControls(model: model)
            HideAndImmersiveRow(model: model)
            HairLine()
            footer
        }
        .padding(16)
        .frame(width: 368)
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
        .background(PopoverFocusClearer(cornerRadius: Self.cornerRadius))
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button {
                model.openLyricsWindow()
            } label: {
                Label("歌词窗口", systemImage: "quote.bubble")
            }
            Spacer()
            PopupStyleMenu(model: model)
            Button {
                model.openSettings()
            } label: {
                Label("设置", systemImage: "gear")
            }
            .keyboardShortcut(",", modifiers: .command)
            Button {
                NSApp.terminate(nil)
            } label: {
                Label("退出", systemImage: "power")
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(QuietButtonStyle())
        .labelStyle(.titleAndIcon)
        .font(.callout)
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
            Picker("背景", selection: $preferences.popupStyle) {
                ForEach(PopupStyle.allCases) { style in
                    Label(style.title, systemImage: style.symbol).tag(style)
                }
            }
            .pickerStyle(.inline)
            if preferences.popupStyle != .solid {
                Picker("透明度 / 浓淡", selection: $preferences.popupBackdrop) {
                    Text("浓 (100%)").tag(1.0)
                    Text("中 (70%)").tag(0.7)
                    Text("淡 (40%)").tag(0.4)
                    Text("极透 (20%)").tag(0.2)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("外观", systemImage: "paintpalette")
        }
        .menuStyle(.button)
        .buttonStyle(QuietButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("换弹窗背景")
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
                Text("正在连接 \(name)…").foregroundStyle(.secondary)
            }
        case .notInstalled:
            Notice(
                symbol: "exclamationmark.triangle",
                title: "没有找到 \(name)",
                detail: player.source == .spotify
                    ? "Lyris 读取 Spotify 桌面版或「音乐」App 的播放信息。请先安装 Spotify，或在设置里改成跟着 Apple Music。"
                    : "没有找到「音乐」App。可以在设置里改成跟着 Spotify。"
            ) {
                HStack {
                    if player.source == .spotify {
                        Link("下载 Spotify", destination: URL(string: "https://www.spotify.com/download/mac/")!)
                    }
                    Button("设置…") { model.openSettings() }
                }
            }
        case .notRunning:
            if followsBoth {
                Notice(symbol: "moon.zzz", title: "没有在运行的播放器", detail: "打开 Spotify 或 Apple Music 播放音乐，歌词会自动出现。") {
                    HStack {
                        ForEach(PlayerSource.allCases, id: \.self) { source in
                            if PlayerBridge.isInstalled(source) {
                                Button("打开 \(source.displayName)") { player.open(source) }
                            }
                        }
                    }
                }
            } else {
                Notice(symbol: "moon.zzz", title: "\(name) 没有在运行", detail: "打开 \(name) 播放音乐，歌词会自动出现。") {
                    Button("打开 \(name)") { player.open(player.source) }
                }
            }
        case .needsPermission:
            Notice(
                symbol: "lock.shield",
                title: "需要允许 Lyris 控制 \(name)",
                detail: "在「系统设置 › 隐私与安全性 › 自动化」里，打开 Lyris 下面的 \(player.source == .spotify ? "Spotify" : "「音乐」") 开关。"
            ) {
                HStack {
                    Button("打开系统设置") { SystemSettings.openAutomation() }
                    Button("重新检查") { player.refresh() }
                }
            }
        case .failed(let message):
            Notice(symbol: "exclamationmark.triangle", title: "读取 \(name) 出错", detail: message) {
                Button("重试") { player.refresh() }
            }
        case .ready:
            if player.track != nil {
                NowPlayingSection(model: model)
            } else {
                Notice(symbol: "pause.circle", title: "\(name) 没有在播放", detail: "开始播放后，这里会显示歌曲和歌词。") {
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
        case .loading: return "正在找歌词…"
        case .notFound: return "没有找到这首歌的歌词。可以在歌词窗口里导入 LRC 文件。"
        case .failed(let message): return message
        case .loaded(let document):
            switch document.kind {
            case .instrumental: return "纯音乐，请欣赏"
            case .unsynced: return "这份歌词没有时间轴，可以在歌词窗口里阅读全文。"
            case .synced: return "前奏中…"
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
            Text(displays.count > 1 ? "每块屏幕上显示" : "屏幕上显示")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
            if displays.count > 1 {
                let shared = Set(displays.map { model.style(for: $0) })
                HStack(spacing: 4) {
                    Text("全部")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer(minLength: 2)
                    ForEach(OverlayStyle.allCases) { style in
                        let selected = shared == [style]
                        Button(style.title) { model.setStyleEverywhere(style) }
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
                        Button(style.title) { model.setStyleEverywhere(style) }
                            .buttonStyle(ChipButtonStyle(selected: style == current, fills: true))
                            .accessibilityAddTraits(style == current ? .isSelected : [])
                    }
                }
            }
            HStack(spacing: 8) {
                Label("顶部菜单栏实时歌词", systemImage: "menubar.rectangle")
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
                        Text("桌面歌词已锁定，鼠标会穿透")
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("点这里解锁")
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
                .help("解锁后可以拖动桌面歌词、点它上面的按钮")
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
                Button("仍然显示") { model.showLyricsAnyway() }
                    .buttonStyle(ChipButtonStyle())
            } else {
                Button {
                    model.lyricsHiddenManually = true
                } label: {
                    Label("暂时隐藏", systemImage: "eye.slash")
                }
                .help(hint(for: .toggleLyrics, fallback: "隐藏屏幕上的歌词，歌词窗口不受影响"))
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
                Label("沉浸全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .menuStyle(.button)
            .buttonStyle(QuietButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
            .help(hint(for: .immersive, fallback: "选一块屏幕铺满大字歌词"))
        } else {
            Button {
                model.toggleImmersive()
            } label: {
                Label("沉浸全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help(hint(for: .immersive, fallback: "铺满屏幕的大字歌词"))
        }
    }

    private func hint(for action: HotkeyAction, fallback: String) -> String {
        guard model.preferences.hotkeysEnabled, let combo = model.preferences.hotkeys[action] else { return fallback }
        return "\(fallback)（\(combo.displayString)）"
    }

    static func text(for reason: AutoHide.Reason) -> String {
        switch reason {
        case .manual: "歌词已隐藏"
        case .app(let name): "\(name) 正在运行，歌词已隐藏"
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

    func makeNSView(context: Context) -> NSView {
        let view = FocusClearingView()
        view.cornerRadius = cornerRadius
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class FocusClearingView: NSView {
        var cornerRadius: CGFloat = 22
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            stylePopoverWindow(window)
            clearFocus()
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
