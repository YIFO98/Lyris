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
        VStack(alignment: .leading, spacing: 11) {
            MenuBarUpdateBanner(updater: model.updater) {
                model.openAboutSettings()
            }
            PlayerStatusView(model: model)
            HairLine()
            PresentationControls(model: model)
            QuickFeatureStrip(model: model)
            HideAndImmersiveRow(model: model)
            HairLine()
            footer
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 368)
        // Its own height whatever the window offers, so the measurement
        // below is what the content needs, not what it was given.
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white)
        .tint(.white)
        .background {
            PopupBackdrop(style: model.preferences.popupStyle, artwork: model.player.artwork, strength: model.preferences.popupBackdrop)
        }
        .overlay {
            if model.preferences.popupStyle != .prism {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
            }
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
        HStack(spacing: 14) {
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
            OpensWindowButton {
                model.openSettings()
            } label: {
                Label(tr("更多设置", "Settings"), systemImage: "gear")
            }
            .keyboardShortcut(",", modifiers: .command)
            .help(tr("皮肤微调、AI 翻译、灵动岛、快捷键与更新", "Skins, AI translation, Island, shortcuts & updates"))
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
    @Environment(\.rendersStatically) private var rendersStatically

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack {
            switch style {
            case .artwork:
                Color.black.opacity(0.25)
                ArtworkBackdrop(artwork: artwork, shade: 0.1)
                    .opacity(strength)
            case .prism:
                let clamped = min(1, max(0.15, strength))
                #if compiler(>=6.2)
                if #available(macOS 26.0, *), !rendersStatically {
                    Color.clear
                        .glassEffect(Glass.regular, in: shape)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
                #else
                shape.fill(.ultraThinMaterial)
                #endif
                // Subtle density veil controlled by the opacity slider; keep it
                // light enough that live behind-window refraction reads clearly.
                Color.black.opacity(0.08 + 0.24 * clamped)
                    .clipShape(shape)
                PrismGlassSurface(
                    mode: .overlayRim,
                    cornerRadius: 22,
                    level: max(0.18, 0.48 - clamped * 0.24),
                    artwork: artwork
                )
                .clipShape(shape)
            case .brand:
                Color.black.opacity(0.25)
                BrandBackdrop()
                    .opacity(strength)
            case .solid:
                Color(red: 0.07, green: 0.065, blue: 0.08)
            }
        }
        .clipShape(style == .prism ? AnyShape(Rectangle()) : AnyShape(shape))
    }
}

/// Two symmetrical quick-access control tiles for the highlights most new
/// users would otherwise miss inside Settings: active surface skins (including
/// Prism Glass) and bilingual lyric translation, each ending with a direct jump
/// to the corresponding Settings tab.
private struct QuickFeatureStrip: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            SkinQuickMenu(model: model)
            TranslationQuickMenu(model: model)
        }
    }
}

private struct QuickTileButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, active: active)
    }

    private struct Tile: View {
        let configuration: Configuration
        let active: Bool
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
            let fill = configuration.isPressed ? 0.17 : hovering ? 0.13 : (active ? 0.095 : 0.065)
            configuration.label
                .padding(.horizontal, 9)
                .padding(.vertical, 6.5)
                .frame(maxWidth: .infinity)
                .background(shape.fill(.white.opacity(fill)))
                .overlay(shape.strokeBorder(.white.opacity(hovering ? 0.2 : 0.11), lineWidth: 0.5))
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// Unified skin switcher for the menu-bar popover: switches the active floating
/// surface's skin directly (Island / Card / Desktop lyrics), keeps the popup's
/// own backdrop tucked cleanly in a submenu, and links straight into Appearance.
private struct SkinQuickMenu: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var activeSurfaces: [OverlayStyle] {
        let displays = model.displays.displays
        var seen: [OverlayStyle] = []
        for display in displays {
            let style = model.style(for: display)
            if style != .hidden, !seen.contains(style) {
                seen.append(style)
            }
        }
        if displays.isEmpty, model.preferences.defaultStyle != .hidden {
            seen.append(model.preferences.defaultStyle)
        }
        return seen
    }

    /// Explicit target label shown on the left side of the quick tile so the
    /// user always knows which surface's skin is being switched.
    private var tileTitle: String {
        let surfaces = activeSurfaces
        if surfaces.count == 1, let only = surfaces.first {
            switch only {
            case .island: return tr("灵动岛", "Island")
            case .card: return tr("小卡片", "Card")
            case .desktopLyrics: return tr("桌面词", "Desktop")
            case .hidden: return tr("弹窗", "Popup")
            }
        }
        if surfaces.isEmpty {
            return tr("弹窗", "Popup")
        }
        return tr("多屏皮肤", "Skins")
    }

    private var currentSkinLabel: String {
        let prefs = model.preferences
        let surfaces = activeSurfaces
        if surfaces.count > 1 {
            return tr("各屏", "Split")
        }
        switch surfaces.first {
        case .island:
            switch prefs.islandBackdrop {
            case .prism: return tr("光学玻璃", "Prism")
            case .artwork: return tr("封面渐变", "Cover")
            case .brand: return tr("刘海光", "Glow")
            case .black: return tr("纯黑", "Black")
            }
        case .card:
            switch prefs.cardAppearance.background {
            case .prism: return tr("光学玻璃", "Prism")
            case .artwork: return tr("封面渐变", "Cover")
            case .frosted: return tr("磨砂", "Frosted")
            case .brand: return tr("刘海光", "Glow")
            case .solid: return tr("纯色", "Solid")
            }
        case .desktopLyrics:
            switch prefs.appearance.background {
            case .prism: return tr("光学玻璃", "Prism")
            case .artwork: return tr("封面渐变", "Cover")
            case .frosted: return tr("磨砂", "Frosted")
            case .brand: return tr("刘海光", "Glow")
            case .solid: return tr("纯色", "Solid")
            case .none: return tr("无背景", "None")
            }
        case .hidden, nil:
            switch prefs.popupStyle {
            case .prism: return tr("光学玻璃", "Prism")
            case .artwork: return tr("封面渐变", "Cover")
            case .brand: return tr("刘海光", "Glow")
            case .solid: return tr("纯黑", "Black")
            }
        }
    }

    var body: some View {
        @Bindable var preferences = model.preferences
        let surfaces = activeSurfaces
        Menu {
            if surfaces.count == 1, let only = surfaces.first {
                surfaceSkinPicker(for: only, preferences: preferences)
                Divider()
                popupBackdropSubmenu(preferences: preferences)
            } else if surfaces.count > 1 {
                ForEach(surfaces) { surface in
                    Menu(tr("\(surface.title)皮肤", "\(surface.title) skin")) {
                        surfaceSkinPicker(for: surface, preferences: preferences)
                    }
                }
                popupBackdropSubmenu(preferences: preferences)
            } else {
                popupBackdropInline(preferences: preferences)
            }
            Divider()
            Button {
                if let only = surfaces.first, only == .card || only == .desktopLyrics {
                    model.openSettings(for: only)
                } else {
                    model.openAppearanceSettings()
                }
                dismiss()
            } label: {
                Label(tr("透明度、字体与全部外观…", "Opacity, fonts & Appearance…"), systemImage: "slider.horizontal.3")
            }
            if surfaces.contains(.island) {
                Button {
                    model.openSettings(for: .island)
                    dismiss()
                } label: {
                    Label(tr("灵动岛手感与尺寸…", "Island layout & behavior…"), systemImage: "capsule.tophalf.filled")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "paintpalette")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.84))
                Text(tileTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                Text(currentSkinLabel)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .menuStyle(.button)
        .buttonStyle(QuickTileButtonStyle(active: true))
        .menuIndicator(.hidden)
        .help(tr("快速切换当前皮肤，或进入外观页精调透明度与字体", "Switch the active skin, or open Appearance for opacity and fonts"))
    }

    @ViewBuilder
    private func surfaceSkinPicker(for surface: OverlayStyle, preferences: Preferences) -> some View {
        @Bindable var preferences = preferences
        switch surface {
        case .island:
            Picker(tr("灵动岛皮肤", "Island skin"), selection: $preferences.islandBackdrop) {
                ForEach(IslandBackdropStyle.allCases) { backdrop in
                    Text(backdrop.title).tag(backdrop)
                }
            }
            .pickerStyle(.inline)
        case .card:
            Picker(tr("小卡片皮肤", "Card skin"), selection: $preferences.cardAppearance.background) {
                ForEach(CardAppearance.Background.allCases) { bg in
                    Text(bg.title).tag(bg)
                }
            }
            .pickerStyle(.inline)
        case .desktopLyrics:
            Picker(tr("桌面歌词皮肤", "Desktop lyrics skin"), selection: $preferences.appearance.background) {
                ForEach(LyricsAppearance.Background.allCases) { bg in
                    Text(bg.title).tag(bg)
                }
            }
            .pickerStyle(.inline)
        case .hidden:
            EmptyView()
        }
    }

    @ViewBuilder
    private func popupBackdropSubmenu(preferences: Preferences) -> some View {
        Menu(tr("弹窗背景（\(preferences.popupStyle.title)）", "Popup background (\(preferences.popupStyle.title))")) {
            popupBackdropInline(preferences: preferences)
        }
    }

    @ViewBuilder
    private func popupBackdropInline(preferences: Preferences) -> some View {
        @Bindable var preferences = preferences
        Picker(tr("弹窗背景", "Popup background"), selection: $preferences.popupStyle) {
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
    }
}

/// Quick bilingual translation tile in the menu-bar popover: toggles lyric
/// translation display, switches translation engines, and jumps straight to
/// the Translation tab in Settings.
private struct TranslationQuickMenu: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    private var statusText: String {
        let prefs = model.preferences
        guard prefs.showsTranslation else { return tr("已关", "Off") }
        guard prefs.translationEnabled else { return tr("仅存档", "Saved") }
        switch prefs.translationEngine {
        case .system: return tr("系统", "System")
        case .claude: return "Claude"
        case .deepSeek: return "DeepSeek"
        case .qwen: return tr("通义", "Qwen")
        case .gemini: return "Gemini"
        case .openAI: return "OpenAI"
        case .custom: return tr("兼容", "Custom")
        }
    }

    var body: some View {
        @Bindable var preferences = model.preferences
        Menu {
            Toggle(tr("显示双语译文", "Show translations"), isOn: $preferences.showsTranslation)
            Toggle(
                tr("自动翻译新歌", "Auto-translate new songs"),
                isOn: Binding(
                    get: { preferences.translationEnabled },
                    set: {
                        preferences.translationEnabled = $0
                        model.lyrics.translationSettingsChanged()
                    }
                )
            )
            Divider()
            Picker(
                tr("翻译引擎", "Translation engine"),
                selection: Binding(
                    get: { preferences.translationEngine },
                    set: {
                        preferences.translationEngine = $0
                        model.lyrics.translationSettingsChanged()
                    }
                )
            ) {
                ForEach(TranslationEngine.allCases) { engine in
                    Text(engine.title).tag(engine)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button {
                model.openTranslationSettings()
                dismiss()
            } label: {
                Label(tr("目标语言、AI 密钥与翻译设置…", "Languages, API keys & Translation…"), systemImage: "character.bubble")
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "character.bubble")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(preferences.showsTranslation ? 0.84 : 0.48))
                Text(tr("翻译", "Translate"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(preferences.showsTranslation ? 0.92 : 0.65))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 2)
                Text(statusText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(preferences.showsTranslation ? 0.6 : 0.42))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .menuStyle(.button)
        .buttonStyle(QuickTileButtonStyle(active: preferences.showsTranslation))
        .menuIndicator(.hidden)
        .help(tr("开关双语歌词、切换免费系统翻译或 AI 引擎", "Toggle bilingual lyrics or switch between free system and AI translation"))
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
            let installedSources = PlayerSource.allCases.filter { PlayerBridge.isInstalled($0) }
            if followsBoth && installedSources.count > 1 {
                Notice(symbol: "moon.zzz", title: tr("没有在运行的播放器", "No player is running"), detail: tr("打开 Spotify 或 Apple Music 播放音乐，歌词会自动出现。", "Open Spotify or Apple Music and play something; lyrics appear on their own.")) {
                    HStack {
                        ForEach(installedSources, id: \.self) { source in
                            Button(tr("打开 \(source.displayName)", "Open \(source.displayName)")) { player.open(source) }
                        }
                    }
                }
            } else {
                let target = (followsBoth ? installedSources.first : nil) ?? player.source
                Notice(symbol: "moon.zzz", title: tr("\(target.displayName) 没有在运行", "\(target.displayName) is not running"), detail: tr("打开 \(target.displayName) 播放音乐，歌词会自动出现。", "Open \(target.displayName) and play something; lyrics appear on their own.")) {
                    Button(tr("打开 \(target.displayName)", "Open \(target.displayName)")) { player.open(target) }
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
                    if model.showsOnlineArtworkHint {
                        OnlineArtworkHint(model: model, compact: true)
                            .padding(.top, 3)
                    }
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
