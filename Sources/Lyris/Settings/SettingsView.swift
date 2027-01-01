import AppKit
import LyrisKit
import SwiftUI
import UniformTypeIdentifiers
#if canImport(Translation)
import Translation
#endif

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case display
    case desktopLyrics
    case lyrics
    case translation
    case history
    case controls
    case about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: tr("通用", "General")
        case .display: tr("屏幕", "Displays")
        case .desktopLyrics: tr("外观", "Appearance")
        case .lyrics: tr("歌词", "Lyrics")
        case .translation: tr("翻译", "Translation")
        case .history: tr("足迹", "History")
        case .controls: tr("快捷键", "Shortcuts")
        case .about: tr("关于", "About")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gear"
        case .display: "display.2"
        case .desktopLyrics: "paintpalette"
        case .lyrics: "quote.bubble"
        case .translation: "character.bubble"
        case .history: "clock.arrow.circlepath"
        case .controls: "keyboard"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    let model: AppModel
    @AppStorage("v2.settings.selectedTab") private var selectedTab: SettingsTab = .general

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                ZStack {
                    Text(selectedTab.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    HStack {
                        Spacer()
                        SettingsStyleMenu(model: model)
                    }
                    .padding(.trailing, 14)
                }
                .frame(height: 32)
                .padding(.top, 2)

                PrismSlidingLensBar(
                    options: Array(SettingsTab.allCases),
                    selection: $selectedTab,
                    cornerRadius: 10,
                    spacing: 4,
                    accent: BrandBackdrop.coral,
                    commitsLiveWhileDragging: false
                ) { tab, isSelected, isHovering in
                    VStack(spacing: 4) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                            .overlay(alignment: .topTrailing) {
                                if tab == .about, model.updater.unskippedAvailableRelease != nil {
                                    Circle()
                                        .fill(BrandBackdrop.coral)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 4, y: -2)
                                }
                            }
                        Text(tab.title)
                            .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? Color.white : .white.opacity(isHovering ? 0.94 : 0.72))
                    .padding(.vertical, 6)
                }
                .frame(height: 50)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            Rectangle()
                .fill(.white.opacity(0.1))
                .frame(height: 0.5)

            Group {
                switch selectedTab {
                case .general: GeneralSettings(model: model)
                case .display: DisplaySettings(model: model)
                case .desktopLyrics: DesktopLyricsSettings(model: model)
                case .lyrics: LyricsSettings(model: model)
                case .translation: TranslationSettings(model: model)
                case .history: ListeningHistorySettingsView(model: model)
                case .controls: ControlsSettings(model: model)
                case .about: AboutSettings(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 620, minHeight: 520)
        .ignoresSafeArea(.container, edges: .top)
        .settingsTheme(model: model)
    }

    /// Pages drawn for the CI previews, by file name.
    static func previewPages(model: AppModel) -> [(String, AnyView)] {
        [
            ("general", AnyView(GeneralSettings(model: model))),
            ("translation", AnyView(TranslationSettings(model: model))),
            ("history", AnyView(ListeningHistorySettingsView(model: model))),
            ("about", AnyView(AboutSettings(model: model))),
        ]
    }
}

/// Skin picker placed in the top-right corner of the Settings window header.
private struct SettingsStyleMenu: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        Menu {
            Picker(tr("设置界面皮肤", "Settings window skin"), selection: $preferences.settingsStyle) {
                ForEach(PopupStyle.allCases) { style in
                    Label(style.title, systemImage: style.symbol).tag(style)
                }
            }
            .pickerStyle(.inline)
            if preferences.settingsStyle != .solid {
                Picker(tr("透明度 / 浓淡", "Opacity / density"), selection: $preferences.settingsBackdrop) {
                    Text(tr("浓 (100%)", "Dense (100%)")).tag(1.0)
                    Text(tr("中 (70%)", "Medium (70%)")).tag(0.7)
                    Text(tr("淡 (40%)", "Light (40%)")).tag(0.4)
                    Text(tr("极透 (20%)", "Sheer (20%)")).tag(0.2)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label(tr("皮肤", "Skin"), systemImage: "paintpalette")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(.white.opacity(0.1)))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focusEffectDisabled()
        .fixedSize()
        .help(tr("切换设置界面皮肤", "Change the settings window skin"))
    }
}

/// Shared lyric font family picker (curated presets + all installed system fonts).
private struct LyricFontPicker: View {
    @Binding var fontName: String

    var body: some View {
        LabeledContent(tr("歌词字体", "Lyrics font")) {
            Menu {
                ForEach(LyricFont.presets) { preset in
                    let installed = LyricFont.isInstalled(preset.name)
                    Button {
                        fontName = preset.name
                    } label: {
                        if fontName == preset.name {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text(installed ? preset.title : tr("\(preset.title) · 未安装", "\(preset.title) · not installed"))
                        }
                    }
                    // Picking a font that is not there would change nothing.
                    .disabled(!installed)
                }
                Divider()
                Menu(tr("更多本机字体", "More Fonts on This Mac")) {
                    ForEach(LyricFont.installedFamilies, id: \.self) { family in
                        Button {
                            fontName = family
                        } label: {
                            if fontName == family {
                                Label(family, systemImage: "checkmark")
                            } else {
                                Text(family)
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(LyricFont.displayName(for: fontName))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(0.1)))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .focusEffectDisabled()
            .fixedSize()
        }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    let model: AppModel

    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var needsApproval = LaunchAtLogin.needsApproval
    @State private var loginError: String?
    @State private var showsExportSheet = false
    @State private var pendingImport: ConfigurationImportSheet?
    @State private var backupNote: String?

    var body: some View {
        Form {
            Section {
                // Named in both languages so it can be found from either.
                Picker("界面语言 / Language", selection: Binding(
                    get: { model.preferences.appLanguage },
                    set: { model.preferences.appLanguage = $0 }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                if model.preferences.appLanguage.resolved != L10n.language {
                    LabeledContent("重新打开 Lyris 后生效 / Takes effect when Lyris reopens") {
                        Button("现在重新打开 / Reopen Now") { AppRelauncher.relaunch() }
                    }
                }
            }

            Section(tr("启动", "Startup")) {
                Toggle(tr("登录时自动打开 Lyris", "Open Lyris at login"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        guard enabled != LaunchAtLogin.isEnabled else { return }
                        loginError = LaunchAtLogin.setEnabled(enabled)
                        launchAtLogin = LaunchAtLogin.isEnabled
                        needsApproval = LaunchAtLogin.needsApproval
                    }
                if needsApproval {
                    LabeledContent(tr("需要在系统设置里允许", "Needs to be allowed in System Settings")) {
                        Button(tr("打开登录项设置", "Open Login Items Settings")) { LaunchAtLogin.openLoginItemsSettings() }
                    }
                }
                if let loginError {
                    Text(loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle(tr("光学透镜滑动动效", "Sliding optical lens motion"), isOn: Binding(
                    get: { model.preferences.prismLensMotion },
                    set: { model.preferences.prismLensMotion = $0 }
                ))
            } header: {
                Text(tr("界面动效", "Interface motion"))
            } footer: {
                SettingsNote(
                    tr("切换设置顶部标签与足迹时间范围时，开启透明光学水滴放大滑移和按住横拖；关闭则即时静态切换。", "Animates tab and history range switches with a magnifying liquid-glass droplet and drag-to-scrub; turn off for instant static switching.")
                )
            }

            Section {
                Picker(tr("跟着哪个 App", "Follow which app"), selection: Binding(
                    get: { model.preferences.playerSource },
                    set: { model.preferences.playerSource = $0 }
                )) {
                    Text(tr("自动（哪个在放跟哪个）", "Automatic (whichever is playing)")).tag(PlayerSourcePreference.automatic)
                    Text("Spotify").tag(PlayerSourcePreference.spotify)
                    Text("Apple Music").tag(PlayerSourcePreference.appleMusic)
                }
                ForEach(PlayerSource.allCases, id: \.self) { source in
                    LabeledContent(source.displayName) {
                        Label(statusText(source), systemImage: statusSymbol(source))
                            .foregroundStyle(model.player.sourceStatus[source] == .ready ? .green : .secondary)
                    }
                }
                HStack {
                    Button(tr("打开自动化权限设置", "Open Automation Settings")) { SystemSettings.openAutomation() }
                    Button(tr("重新检查", "Check again")) { model.player.refresh() }
                    Spacer()
                }
            } header: {
                Text(tr("播放来源", "Playback source"))
            } footer: {
                SettingsNote(
                    tr("播放信息走本机「自动化」权限，不经过网络。", "Playback info comes through the Automation permission on this Mac, not over the network."),
                    details: tr("歌曲和播放进度通过 macOS 的「自动化」权限从本机 Spotify 或「音乐」App 读取，不经过网络，所以歌词同步不受下面的 Spotify 登录影响。第一次读「音乐」App 时系统会问能不能让 Lyris 控制「音乐」，点「好」。选「自动」时哪个 App 开始放歌就跟哪个，两个都在放时不来回跳。", "The song and playback position are read from the Spotify or Music app on this Mac through macOS Automation, not over the network, so lyric sync does not depend on the Spotify sign-in below. The first time Lyris reads the Music app, macOS asks whether Lyris may control Music; click OK. With Automatic, Lyris follows whichever app starts playing, and does not jump back and forth when both are playing.")
                )
            }

            if PublicBuildPolicy.allowsAppleCatalogueArtwork {
                Section {
                    Toggle(tr("找封面 · 缺图时向 Apple 查询", "Look up missing covers with Apple"), isOn: Binding(
                        get: { model.preferences.findsMusicArtworkOnline },
                        set: { model.preferences.findsMusicArtworkOnline = $0 }
                    ))
                } footer: {
                    SettingsNote(
                        tr("个人试用版，默认关闭。打开后，电台等歌曲缺图时会把歌名、歌手或目录 ID 发给 Apple。", "Personal preview, off by default. For missing covers, sends the title, artist or catalogue ID to Apple."),
                        details: tr("优先使用「音乐」App 的原生封面，稍后会再试。开启后，缺图时也会查询 Apple 曲库，不带账号或 Cookie。若原生封面稍后出现，会自动替换补图。关闭后不再为封面发起查询。", "Lyris checks the local Music app first and retries later. When enabled, it also checks Apple’s catalogue for missing artwork without an account or cookies. A native image that arrives later replaces the fallback. Turning this off stops new cover requests.")
                    )
                }
            } else {
                Section {
                    LabeledContent(tr("「音乐」App 封面来源", "Music app cover source")) {
                        Text(tr("仅本机「音乐」App 与资料库", "Local Music app & Library only"))
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    SettingsNote(
                        tr("Lyris 仅从本机「音乐」App（含资料库与本地歌单里的同曲）读取原生封面；公开版不会为封面联网请求 Apple 在线图片。", "Lyris reads native covers from the local Music app (including matching songs in your Library or local playlists); public builds do not fetch online Apple catalogue covers.")
                    )
                }
            }

            Section {
                Toggle(tr("记录本机听歌历史（100% 离线，不联网不上传）", "Record local listening history (100% offline, zero uploads)"), isOn: Binding(
                    get: { model.preferences.recordsListeningHistory },
                    set: { model.preferences.recordsListeningHistory = $0 }
                ))
                HStack {
                    Button(tr("打开听歌足迹与统计…", "Open Listening History & Stats…")) {
                        selectedTabFromGeneral()
                    }
                    Button(tr("在访达中查看原件", "Show Originals in Finder")) {
                        model.history.revealInFinder()
                    }
                    Spacer()
                }
            } header: {
                Text(tr("本机听歌历史", "Local listening history"))
            } footer: {
                SettingsNote(
                    tr("一首歌实际播放满 30 秒（或短曲半首）才记 1 次，保存在本机 History 文件夹。", "Counts 1 play after 30s (or 50% of a short track), stored in your local History folder."),
                    details: tr("Apple Music 与 Spotify 通用，每首歌一份人类可读的缩进 JSON 原件，绝不混入共享译文投稿包。在队列面板顶部切到「最近听过」还能当临时播放列表查看刚播过的歌。", "Works for both Apple Music and Spotify: one readable JSON file per song, never included in shared translation packs. Switch the Queue panel to “Recent” to see what just played.")
                )
            }

            SpotifyAccountSection(model: model)

            Section {
                HStack {
                    Button(tr("导出配置…", "Export Configuration…")) { showsExportSheet = true }
                    Button(tr("导入配置…", "Import Configuration…")) { chooseImportFile() }
                    Spacer()
                }
                if let backupNote {
                    Text(backupNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text(tr("配置备份与迁移", "Configuration backup"))
            } footer: {
                SettingsNote(
                    tr("导出 JSON 配置文件，换电脑或调乱外观时可一键恢复；API Key 默认不勾选。", "Export a JSON configuration file to restore everything on a new Mac or after the look gets messy. API keys are left out by default."),
                    details: tr("导出和导入时都能按模块勾选（外观与皮肤、屏幕布局与快捷键、翻译偏好与单价、API Key 与 Spotify Client ID）。只有你主动勾选时才会包含钥匙串里的翻译 API Key。", "Both export and import let you tick sections (appearance and skins, display layout and shortcuts, translation preferences and prices, API keys and Spotify Client ID). The translation API keys in the Keychain are included only when you tick them yourself.")
                )
            }
        }
        .settingsPage()
        .sheet(isPresented: $showsExportSheet) {
            ConfigurationExportSheet(model: model) { note in
                backupNote = note
            }
        }
        .sheet(item: $pendingImport) { sheet in
            sheet
        }
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
            needsApproval = LaunchAtLogin.needsApproval
        }
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.title = tr("选择要导入的 Lyris 配置文件", "Choose a Lyris configuration file to import")
        panel.prompt = tr("读取配置", "Read Configuration")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let backup = try ConfigurationBackup.decode(from: data)
            pendingImport = ConfigurationImportSheet(
                model: model,
                backup: backup,
                fileName: url.lastPathComponent
            ) { note in
                backupNote = note
            }
        } catch {
            backupNote = tr("读取配置文件失败：\(error.localizedDescription)", "Could not read the configuration file: \(error.localizedDescription)")
        }
    }

    private func statusText(_ source: PlayerSource) -> String {
        switch model.player.sourceStatus[source] ?? .starting {
        case .starting: tr("正在连接…", "Connecting…")
        case .notInstalled: tr("没有安装", "Not installed")
        case .notRunning: tr("没有在运行", "Not running")
        case .needsPermission: tr("还没有授权", "Not allowed yet")
        case .ready: source == model.player.source ? tr("已连接 · 歌词跟着它", "Connected · lyrics follow it") : tr("已连接", "Connected")
        case .failed(let message): message
        }
    }

    private func statusSymbol(_ source: PlayerSource) -> String {
        switch model.player.sourceStatus[source] ?? .starting {
        case .ready: "checkmark.circle.fill"
        case .needsPermission: "lock"
        case .failed, .notInstalled: "exclamationmark.triangle"
        default: "circle.dotted"
        }
    }

    private func selectedTabFromGeneral() {
        model.openHistorySettings()
    }
}

/// Optional sign-in: Liked Songs, playlists, and Premium playback control.
private struct SpotifyAccountSection: View {
    let model: AppModel
    @State private var showsSteps = false
    @State private var copied = false
    @State private var revealsClientID = false
    @State private var editsClientID = false
    @State private var pastedAddress = ""
    @State private var pasteRejected = false

    var body: some View {
        @Bindable var preferences = model.preferences
        let account = model.spotify
        let hasClientID = !preferences.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Masked whenever one is filled in, signed in or not, so a
        // screenshot of Settings never shows it; the pencil opens it.
        let masksClientID = hasClientID && !editsClientID

        Section {
            LabeledContent(tr("状态", "Status")) {
                Text(statusText(account.state))
                    .foregroundStyle(statusIsError(account.state) ? .red : .secondary)
                    .multilineTextAlignment(.trailing)
            }
            if let message = account.signInMessage {
                SettingsAmberCallout(icon: "exclamationmark.triangle.fill", text: message)
            }
            if masksClientID {
                LabeledContent("Client ID") {
                    HStack(spacing: 6) {
                        Text(revealsClientID ? preferences.spotifyClientID : Self.masked(preferences.spotifyClientID))
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            revealsClientID.toggle()
                        } label: {
                            Image(systemName: revealsClientID ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .help(revealsClientID ? tr("隐藏", "Hide") : tr("显示完整的 Client ID", "Show the whole Client ID"))
                        if !account.isSignedIn, account.state != .signingIn {
                            Button {
                                editsClientID = true
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help(tr("修改 Client ID", "Edit Client ID"))
                        }
                    }
                }
            } else {
                TextField("Client ID", text: $preferences.spotifyClientID, prompt: Text(tr("粘贴你自己的 Client ID", "Paste your own Client ID")))
                    .onSubmit {
                        editsClientID = false
                        if !hasClientID, !account.isSignedIn, account.state != .signingIn {
                            clearClientID(account, preferences: preferences)
                        }
                    }
            }
            HStack {
                switch account.state {
                case .signedIn:
                    if account.playlistState == .needsSignIn || account.playbackAccess == .needsSignIn {
                        Button(tr("重新登录，开通新功能", "Sign in again for the new features")) { account.signIn() }
                    }
                    Button(tr("退出登录", "Sign Out")) { account.signOut() }
                case .signingIn:
                    Button(tr("取消", "Cancel")) { account.cancelSignIn() }
                    ProgressView().controlSize(.small)
                    Text(tr("在浏览器里完成登录…", "Finish signing in in your browser…")).foregroundStyle(.secondary)
                default:
                    Button(account.state == .expired ? tr("重新登录 Spotify", "Sign in to Spotify again") : tr("登录 Spotify", "Sign in to Spotify")) {
                        editsClientID = false
                        account.signIn()
                    }
                    .disabled(!hasClientID)
                    if hasClientID {
                        Button(tr("清除 Client ID", "Clear Client ID"), role: .destructive) {
                            clearClientID(account, preferences: preferences)
                        }
                    }
                }
                Spacer()
            }
            if account.state == .signingIn {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("同意之后浏览器停在打不开的页面？把那一页地址栏里的地址（127.0.0.1 开头）整段复制，粘贴到这里：", "Did the browser stop on a page that will not load after you agreed? Copy the whole address from that page’s address bar (it starts with 127.0.0.1) and paste it here:"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField(tr("回传地址", "Callback address"), text: $pastedAddress, prompt: Text("http://127.0.0.1:43821/callback?code=…"))
                            .onSubmit { submitPasted(account) }
                        Button(tr("完成登录", "Finish Signing In")) { submitPasted(account) }
                            .disabled(pastedAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if pasteRejected {
                        SettingsAmberCallout(
                            icon: "exclamationmark.triangle.fill",
                            text: tr("这不是登录回传的地址，要 127.0.0.1:43821/callback 开头、带 code= 的那一段。", "That is not the sign-in callback address. It should start with 127.0.0.1:43821/callback and contain code=.")
                        )
                    }
                }
            }
            SettingsAmberCallout(
                icon: "info.circle.fill",
                text: tr(
                    "Spotify 账号与会员权益划分：\n• 不登录：歌词同步、双语翻译与基础播放/音量控制开箱即用。\n• Spotify 免费账号（登录后）：解锁 ♥ 红心收藏、加入歌单、查看待播队列。\n• Spotify Premium 会员（额外解锁）：单曲循环、切换播放设备、队列点选切歌与直接点播歌单。",
                    "Spotify sign-in & membership tiers:\n• Without signing in: Lyric sync, bilingual translation, and basic transport/volume work out of the box.\n• Spotify Free (signed in): Unlocks ♥ Liked Songs heart, adding to playlists, and viewing the Up Next queue.\n• Spotify Premium (also unlocks): Repeat One, switching Connect devices, clicking tracks in the queue to play, and playing playlists directly."
                )
            )
            if account.isSignedIn, account.playlistState == .needsSignIn || account.playbackAccess == .needsSignIn {
                Label(tr("你是在这些功能之前登录的。重新登录一次、在浏览器里点同意，就能用加歌单和播放控制。", "You signed in before these features existed. Sign in once more and agree in the browser to use playlists and playback controls."), systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup(tr("第一次用：三步拿到 Client ID", "First time: get a Client ID in three steps"), isExpanded: $showsSteps) {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsAmberCallout(
                        icon: "exclamationmark.circle.fill",
                        text: tr("创建应用的 Spotify 账号要有 Premium。这是 Spotify 2026 年 2 月起对开发模式应用的规定，免费账号建的应用登录不了。", "The Spotify account that creates the app needs Premium. Spotify has required this for development-mode apps since February 2026; an app created by a free account cannot sign in.")
                    )
                    SetupStep(number: 1) {
                        Text(tr("打开开发者后台，用你的 Spotify 账号登录，点「Create app」。", "Open the developer dashboard, log in with your Spotify account and click “Create app”."))
                        Link(tr("打开开发者后台 ↗", "Open Developer Dashboard ↗"), destination: URL(string: "https://developer.spotify.com/dashboard")!).settingsLink()
                    }
                    SetupStep(number: 2) {
                        Text(tr("App name 填 Lyris，App description 随便写。把下面这行粘进「Redirect URIs」，点「Add」：", "Enter Lyris as the App name and anything as the App description. Paste the line below into “Redirect URIs” and click “Add”:"))
                        HStack(spacing: 8) {
                            Text(SpotifyAuth.redirectURI)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(SpotifyAuth.redirectURI, forType: .string)
                                copied = true
                            } label: {
                                Label(copied ? tr("已复制", "Copied") : tr("复制", "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .controlSize(.small)
                        }
                        Text(tr("问用哪些 API 时勾「Web API」，勾选同意开发者条款，点「Save」。", "When asked which APIs you plan to use, tick “Web API”, agree to the developer terms and click “Save”."))
                    }
                    SetupStep(number: 3) {
                        Text(tr("打开刚建的应用 →「Settings」，复制「Client ID」粘到上面，再点「登录 Spotify」，浏览器里点同意。", "Open the new app → “Settings”, copy the “Client ID” and paste it above, then click “Sign in to Spotify” and agree in the browser."))
                    }
                    Text(tr("后台按钮名以 Spotify 网页为准。开发模式的新应用最多 5 个账号能登录，只给自己用不受影响。", "Button names follow Spotify’s website. A new development-mode app allows up to 5 accounts to sign in, which does not matter if it is just for you."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .padding(.top, 4)
            }
        } header: {
            Text(tr("Spotify 账号（可选）", "Spotify account (optional)"))
        } footer: {
            SettingsNote(
                tr("只申请「喜欢的歌曲」、你的歌单和播放控制的权限，凭证存在钥匙串里。", "Lyris asks only for Liked Songs, your playlists and playback control; credentials stay in the Keychain."),
                details: tr("Lyris 用你自己的 Client ID 和 PKCE 方式登录，不经过任何第三方服务器，也不需要 Client Secret。歌单只列你自己建的和协作的，只会往里加歌，不删不改。Spotify 规定登录 6 个月后要重新登录一次。", "Lyris signs in with your own Client ID using PKCE, with no third-party server and no Client Secret. Only playlists you created or collaborate on are listed, and Lyris only adds songs to them; it never removes or edits. Spotify requires signing in again every 6 months.")
            )
        }
        .task { account.loadPlaylistsIfStale() }
    }

    private func submitPasted(_ account: SpotifyAccount) {
        pasteRejected = !account.completeSignIn(pastedAddress: pastedAddress)
        if !pasteRejected { pastedAddress = "" }
    }

    private func clearClientID(_ account: SpotifyAccount, preferences: Preferences) {
        editsClientID = false
        revealsClientID = false
        pastedAddress = ""
        pasteRejected = false
        preferences.spotifyClientID = ""
        account.signOut()
    }

    /// "5eba••••4d0": enough to recognize, not enough to copy.
    static func masked(_ clientID: String) -> String {
        let value = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > 8 else { return String(repeating: "•", count: max(value.count, 4)) }
        return String(value.prefix(4)) + "••••" + String(value.suffix(3))
    }

    private func statusText(_ state: SpotifyAccount.State) -> String {
        switch state {
        case .signedOut: tr("没有登录", "Not signed in")
        case .signingIn: tr("正在登录…", "Signing in…")
        case .signedIn: tr("已登录，可以收藏歌曲", "Signed in; you can like songs")
        case .expired: tr("登录已过期，请重新登录", "Sign-in expired. Please sign in again")
        case .failed(let message): message
        }
    }

    private func statusIsError(_ state: SpotifyAccount.State) -> Bool {
        switch state {
        case .expired, .failed: true
        default: false
        }
    }
}

/// A numbered step in a setup guide.
private struct SetupStep<Content: View>: View {
    let number: Int
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 18, height: 18)
                .background(Circle().fill(.quaternary))
            VStack(alignment: .leading, spacing: 6) {
                content
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Display

/// A display's own style, or the default.
private enum StyleChoice: Hashable {
    case followDefault
    case style(OverlayStyle)
}

private struct DisplaySettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        let displays = model.displays.displays

        Form {
            Section {
                Picker(tr("默认样式", "Default style"), selection: $preferences.defaultStyle) {
                    ForEach(OverlayStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                ForEach(displays, id: \.id) { display in
                    Picker(selection: choice(for: display)) {
                        Text(tr("跟随默认（\(preferences.defaultStyle.title)）", "Use default (\(preferences.defaultStyle.title))")).tag(StyleChoice.followDefault)
                        Divider()
                        ForEach(OverlayStyle.allCases) { style in
                            Label(style.title, systemImage: style.symbol).tag(StyleChoice.style(style))
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(display.name)
                            Text(DisplayLabel.tags(for: display))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle(tr("在全屏应用上方也显示", "Also show above full-screen apps"), isOn: $preferences.showsOverFullScreenApps)
                Toggle(tr("在灵动岛、小卡片、桌面歌词上切换样式时，所有屏幕一起换（默认关闭，各显示器独立）", "When the style is changed on the Island, Card or Desktop lyrics, change all displays together (off by default; each display is independent)"), isOn: $preferences.styleSwitchEverywhere)
            } header: {
                Text(tr("每块屏幕（共 \(displays.count) 块）", "Each display (\(displays.count) in total)"))
            } footer: {
                SettingsNote(
                    tr("每块显示器默认独立切换样式，拔掉再接上会自动恢复；皮肤和透明度请到「外观」页调节。", "Each display switches style on its own by default and is restored when unplugged and reconnected. Skins and opacity are under Appearance."),
                    details: tr("支持三种桌面悬浮样式：顶部「灵动岛」、角落「小卡片」、大号悬浮「桌面歌词」，另外还可同时开启下方的「顶部菜单栏实时歌词」。\n\n「在全屏应用上方也显示」关着时，哪块屏幕上有应用全屏，那块屏幕的歌词就让开，退出全屏后自己回来，其他屏幕照常显示。只在浏览器窗口里铺满的「网页全屏」不算全屏。", "There are three floating styles: the Island at the top, the Card in a corner and the large Desktop lyrics. “Live lyrics in the menu bar” below can be on at the same time.\n\nWith “Also show above full-screen apps” off, the lyrics step aside on a display while an app is full screen there and come back when it leaves; other displays keep theirs. A video that only fills its browser window is not full screen.")
                )
            }

            Section {
                Toggle(tr("在顶部菜单栏图标旁显示实时歌词", "Show live lyrics beside the menu bar icon"), isOn: $preferences.showsMenuBarLyrics)
                if preferences.showsMenuBarLyrics {
                    Picker(tr("显示内容", "Show"), selection: $preferences.menuBarLyricsContent) {
                        ForEach(MenuBarLyricsContent.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent(tr("最大宽度", "Maximum width")) {
                        HStack {
                            Slider(value: $preferences.menuBarLyricsWidth, in: 100...320, step: 10)
                                .frame(width: 180)
                            Text("\(Int(preferences.menuBarLyricsWidth)) pt")
                                .monospacedDigit()
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                }
            } header: {
                Text(tr("顶部菜单栏歌词", "Menu bar lyrics"))
            } footer: {
                SettingsNote(
                    tr("「双语跟随滚动」会在固定宽度内随着演唱进度平滑滚出后面的译文；也可切为「优先显示译文」。", "“Bilingual, scrolling along” scrolls smoothly on to the translation within a fixed width as the line is sung. You can also switch to “Translation first”."),
                    details: tr("歌词超过最大宽度时，菜单栏占位宽度保持固定不跳动，随着当前这句的演唱进度从原文平滑滑向译文，既看得到完整译文又不会撞到屏幕中央刘海。菜单栏弹窗里也能一键切换。", "When a line is wider than the maximum, the space taken in the menu bar stays fixed and does not jump; the text slides from the original to the translation as the line is sung, so you see the whole translation without running into the notch. The menu bar popup has the same switch.")
                )
            }

            Section {
                Picker(tr("皮肤", "Skin"), selection: $preferences.islandBackdrop) {
                    ForEach(IslandBackdropStyle.allCases) { backdrop in
                        Text(backdrop.title).tag(backdrop)
                    }
                }
                .pickerStyle(.segmented)
                if preferences.islandBackdrop != .black {
                    Picker(tr("顶部", "Top"), selection: $preferences.islandNotchMode) {
                        ForEach(IslandNotchMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Picker(tr("展开方式", "Expand on"), selection: $preferences.islandTrigger) {
                    ForEach(IslandTrigger.allCases) { trigger in
                        Text(trigger.title).tag(trigger)
                    }
                }
                .pickerStyle(.segmented)
                .help(tr("鼠标悬停：移上去展开，移开收起。点击：点一下展开，再点一下空白处收起，移开也会收起。", "Hover: opens under the pointer and closes when it leaves. Click: one click opens it; a click on an empty part, or moving away, closes it."))
                Toggle(tr("靠近菜单栏时自动让道", "Auto-dodge for menu bar icons"), isOn: $preferences.islandDodgesMenuBar)
                    .help(tr(
                        "鼠标沿顶部菜单栏左右靠近灵动岛时，灵动岛会自动向上滑隐并鼠标穿透，方便点到被挡住的图标；从下方移入歌词区照常展开。关闭后仍可随时按住 ⌥ 靠近顶栏临时让道。",
                        "Slides the island out of the way and lets clicks pass through when you sweep along the menu bar toward it, so covered icons stay reachable. Moving up from below onto the lyrics opens it as usual. Even when off, holding ⌥ near the top bar dodges on demand."
                    ))
                Picker(tr("大小", "Size"), selection: $preferences.islandSize) {
                    ForEach(IslandSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                Picker(tr("收起时的宽度", "Width when collapsed"), selection: $preferences.islandFitsLyrics) {
                    Text(tr("固定（封面常在）", "Fixed (cover stays)")).tag(false)
                    Text(tr("跟着歌词变", "Follows the lyric")).tag(true)
                }
                .pickerStyle(.segmented)
                .help(tr("固定：宽度不动，两侧一直是封面和音柱。跟着歌词变：短句收窄，长句加宽到接近展开宽度，再长就滚动。", "Fixed: the width never moves, with the cover and the level bars on either side. Follows the lyric: narrower for a short line, wider for a long one up to just under the expanded width, then the line scrolls."))
                Picker(tr("收起时的红心", "Heart when collapsed"), selection: $preferences.islandCompactHeart) {
                    ForEach(IslandCompactHeartStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .help(tr(
                    "音柱旁：在右侧音柱左边显示红心。封面角标：已喜爱时在左上封面右下角叠一颗小红心。歌名标点：在无刘海屏幕上把顶栏「歌名 · 歌手」中间的圆点换成红心（有刘海的 MacBook 屏幕会自动显示在音柱旁）。当「展开方式」设为「点击」时，音柱旁和歌名标点可以直接点红心收藏或取消，不会展开灵动岛。",
                    "Beside bars: shows the heart to the left of the level bars on the right. Cover badge: badges the bottom-right corner of the cover when liked. Title separator: replaces the dot in “Title · Artist” on displays without a notch (shows beside the bars on notched MacBook displays). When “Expand on” is set to “Click”, Beside bars and Title separator let you click the heart directly without expanding the island."
                ))
                SettingsAmberCallout(
                    icon: "info.circle.fill",
                    text: Self.compactHeartCallout(preferences.islandCompactHeart)
                )
            } header: {
                Text(tr("灵动岛", "Island"))
            } footer: {
                SettingsNote(
                    tr("贴紧屏幕上沿，顶部纯黑，向下溶入皮肤的色彩。", "Flat against the top of the screen: black at the top, fading down into the skin’s colors."),
                    details: tr("「黑顶渐变」在每块屏幕上都一样：有刘海的 MacBook 内建屏上与摄像头黑块融为一体；没有刘海的外接显示器上，黑顶中间显示「歌名 · 歌手」。选「整块通铺」则从上到下都是皮肤的色彩。", "Black top looks the same on every display: on a MacBook’s built-in display it merges with the camera housing; on an external display without one, the song and the artist are named in the middle of the black top. Skin all over fills the island with the skin’s colors from top to bottom.")
                )
            }

            Section {
                Toggle(tr("拖动后松手，吸附到屏幕边缘或正中", "Snap to the screen edges or center when a drag ends"), isOn: $preferences.snapsToEdges)
                Toggle(tr("锁定桌面歌词（鼠标穿透）", "Lock Desktop lyrics (click-through)"), isOn: $preferences.desktopLyricsLocked)
                HStack {
                    Button(tr("小卡片放回右上角", "Move Card back to the top right")) { model.resetPlacements(for: .card) }
                    Button(tr("桌面歌词放回默认位置", "Move Desktop lyrics back to the default position")) { model.resetPlacements(for: .desktopLyrics) }
                    Spacer()
                }
            } header: {
                Text(tr("位置与吸附", "Position and snapping"))
            } footer: {
                SettingsNote(
                    tr("同时管小卡片和桌面歌词的贴边吸附与位置重置。", "Edge snapping and position reset for both the Card and the Desktop lyrics."),
                    details: tr("松手时离屏幕上下左右边缘或水平正中约 18 点以内会自动贴齐并留 12 点空隙。桌面歌词锁定后鼠标会穿透，按住 ⌥ 移上去或点菜单栏弹窗可随时解锁。", "Released within about 18 points of a screen edge or the horizontal center, it snaps into place with a 12-point gap. Locked Desktop lyrics let clicks pass through; hold ⌥ and move the pointer over them, or use the menu bar popup, to unlock at any time.")
                )
            }
        }
        .settingsPage()
    }

    private func choice(for display: DisplayDescriptor) -> Binding<StyleChoice> {
        Binding {
            let rule = DisplayStyleResolver.rule(
                for: display,
                among: model.displays.displays,
                rules: model.preferences.displayRules
            )
            return rule.map { StyleChoice.style($0.style) } ?? .followDefault
        } set: { choice in
            switch choice {
            case .followDefault: model.setStyle(nil, for: display)
            case .style(let style): model.setStyle(style, for: display)
            }
        }
    }

    private static func compactHeartNote(_ style: IslandCompactHeartStyle) -> String {
        switch style {
        case .besideBars:
            tr(
                "在所有屏幕的右侧音柱旁显示红心；展开方式设为「点击」时可直接单点收藏。",
                "Shows the heart beside the right level bars on every display; clickable directly when Expand on is set to Click."
            )
        case .coverBadge:
            tr(
                "已收藏时在左上角小封面右下叠一颗微角标，不额外占宽度（仅作状态指示）。",
                "Badges the bottom-right corner of the cover when liked, adding zero width (status indicator only)."
            )
        case .titleDot:
            tr(
                "无刘海屏把顶栏圆点换成「歌名 ♥ 歌手」；MacBook 刘海屏顶部中央为摄像头、不显示歌名，会自动保持在「音柱旁」显示。",
                "Replaces the dot in “Title ♥ Artist” on notchless displays; on a notched MacBook display (where the camera occupies the center and no title is shown), the heart stays beside the right bars."
            )
        case .off:
            tr(
                "收起时不显示红心，展开灵动岛后仍可在控制栏点红心收藏。",
                "Hides the heart while collapsed; you can still like songs from the expanded control bar."
            )
        }
    }

    private static func compactHeartCallout(_ style: IslandCompactHeartStyle) -> String {
        let placement = compactHeartNote(style)
        let membership = tr(
            "• Spotify：需先在「通用 › Spotify 账号」登录才能显示和点亮红心收藏（Spotify 免费版与 Premium 会员均可收藏；单曲循环、切换设备、队列点歌与直接播放歌单需开通 Spotify Premium 会员）。\n• Apple Music：无需在 Lyris 登录即可直接显示和点亮红心「喜爱」（Apple Music 订阅在线歌曲需先在「音乐」App 点 + 加入资料库后才能标红心；本地导入曲目免费可用）。",
            "• Spotify: Sign in under General › Spotify account to show and toggle the heart (works for both Spotify Free and Premium; Repeat One, switching devices, clicking queue tracks, and playing playlists directly require Spotify Premium).\n• Apple Music: Shows and toggles Favorites right away with no Lyris sign-in (streaming Apple Music catalog tracks must first be added to your Library with + in the Music app; local tracks work for free)."
        )
        return "\(placement)\n\n\(membership)"
    }
}

enum DisplayLabel {
    static func tags(for display: DisplayDescriptor) -> String {
        var tags: [String] = []
        if display.notch != nil {
            tags.append(tr("刘海屏", "Notch"))
        } else if display.isBuiltIn {
            tags.append(tr("内建", "Built-in"))
        }
        if display.hasMenuBar { tags.append(tr("主屏", "Main")) }
        tags.append("\(Int(display.frame.width))×\(Int(display.frame.height))")
        return tags.joined(separator: " · ")
    }
}

// MARK: - Appearance (unified skins & glass)

private enum AppearanceTarget: String, CaseIterable, Identifiable {
    case desktopLyrics
    case card
    case windows

    var id: Self { self }

    var title: String {
        switch self {
        case .desktopLyrics: tr("桌面歌词", "Desktop lyrics")
        case .card: tr("小卡片", "Card")
        case .windows: tr("弹窗与设置", "Popup and Settings")
        }
    }
}

private struct DesktopLyricsSettings: View {
    let model: AppModel

    @AppStorage("v2.settings.appearanceTarget") private var target: AppearanceTarget = .desktopLyrics
    @State private var showsMoreDesktop = false
    @State private var showsMoreCard = false

    var body: some View {
        @Bindable var preferences = model.preferences

        VStack(spacing: 0) {
            Picker(tr("外观对象", "Apply to"), selection: $target) {
                ForEach(AppearanceTarget.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)

            switch target {
            case .desktopLyrics:
                desktopLyricsForm(preferences: preferences)
            case .card:
                cardForm(preferences: preferences)
            case .windows:
                windowsForm(preferences: preferences)
            }
        }
    }

    private func desktopLyricsForm(preferences: Preferences) -> some View {
        @Bindable var preferences = preferences
        let appearance = preferences.appearance
        return Form {
            Section {
                DesktopLyricsPreview(model: model)
                    .listRowInsets(EdgeInsets())
            } footer: {
                SettingsNote(tr("预览会跟着下面的设置实时变化。", "The preview follows the settings below as you change them."))
            }

            Section {
                Picker(tr("样式", "Style"), selection: $preferences.appearance.background) {
                    ForEach(LyricsAppearance.Background.allCases) { background in
                        Text(background.title).tag(background)
                    }
                }
                .pickerStyle(.segmented)
                if appearance.background != .none {
                    LabeledContent(tr("通透 / 浓淡", "Clear / dense")) {
                        BackgroundLevelSlider(
                            value: appearance.usesLevelSlider ? $preferences.appearance.frost : $preferences.appearance.backgroundOpacity,
                            range: appearance.usesLevelSlider ? 0...1 : 0.1...1,
                            defaultValue: appearance.usesLevelSlider ? 0.25 : 0.9
                        )
                    }
                }
                DisclosureGroup(tr("更多调节", "More Adjustments"), isExpanded: $showsMoreDesktop) {
                    LabeledContent(tr("整体不透明度", "Overall opacity")) {
                        PercentSlider(value: $preferences.appearance.overallOpacity, range: LyricsAppearance.overallOpacityRange)
                    }
                    if appearance.usesLevelSlider {
                        Picker(tr("玻璃深浅", "Glass shade"), selection: $preferences.appearance.shade) {
                            ForEach(LyricsAppearance.Shade.allCases) { shade in
                                Text(shade.title).tag(shade)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if appearance.background == .prism || appearance.background == .frosted || appearance.background == .solid {
                        Picker(tr("色调", "Tint"), selection: $preferences.appearance.tint) {
                            ForEach(LyricsAppearance.ColorChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        if appearance.tint == .custom {
                            ColorPicker(tr("色调颜色", "Tint color"), selection: colorBinding(\.tintColor), supportsOpacity: false)
                        }
                    }
                }
            } header: {
                Text(tr("背景", "Background"))
            } footer: {
                SettingsNote(
                    tr("一根滑块管通透与浓淡：左边最通透，右边最实心。", "One slider for clear to dense: clearest on the left, most solid on the right."),
                    details: tr("「光学玻璃」滑到最左通透轻盈、只留曲面棱镜边光，往右玻璃质感渐浓；在「更多调节」里可切换「玻璃深浅」或把「色调」设为「跟随封面」折射当前专辑。", "At the far left, Prism Glass stays crystal clear with a sculpted prismatic rim, growing richer to the right. Open More Adjustments to pick Glass shade or set Tint to Match cover for live album-art refraction.")
                )
            }

            Section {
                LabeledContent(tr("字号", "Font size")) {
                    HStack {
                        Slider(value: $preferences.appearance.fontSize, in: LyricsAppearance.fontSizeRange, step: 1)
                            .frame(width: 200)
                        Text("\(Int(appearance.fontSize)) pt")
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }
                LyricFontPicker(fontName: $preferences.lyricFontName)
                Picker(tr("颜色", "Color"), selection: $preferences.appearance.textColor) {
                    ForEach(LyricsAppearance.ColorChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                if appearance.textColor == .custom {
                    ColorPicker(tr("文字颜色", "Text color"), selection: colorBinding(\.customTextColor), supportsOpacity: false)
                }
                Picker(tr("第二行", "Second line"), selection: $preferences.appearance.secondLine) {
                    ForEach(LyricsAppearance.SecondLine.allCases) { line in
                        Text(line.title).tag(line)
                    }
                }
                .pickerStyle(.segmented)
                Picker(tr("字重", "Weight"), selection: $preferences.appearance.fontWeight) {
                    ForEach(LyricsAppearance.FontWeight.allCases) { weight in
                        Text(weight.title).tag(weight)
                    }
                }
                .pickerStyle(.segmented)
                Picker(tr("对齐", "Alignment"), selection: $preferences.appearance.alignment) {
                    ForEach(LyricsAppearance.Alignment.allCases) { alignment in
                        Text(alignment.title).tag(alignment)
                    }
                }
                .pickerStyle(.segmented)
                Picker(tr("防看不清", "Legibility"), selection: $preferences.appearance.legibility) {
                    ForEach(LyricsAppearance.Legibility.allCases) { legibility in
                        Text(legibility.title).tag(legibility)
                    }
                }
                Toggle(tr("显示歌名和歌手", "Show title and artist"), isOn: $preferences.appearance.showsTrackInfo)
                Toggle(tr("显示封面（贴着歌词）", "Show cover (next to the lyrics)"), isOn: $preferences.appearance.showsArtwork)
            } header: {
                Text(tr("文字与排版", "Text and layout"))
            } footer: {
                SettingsNote(
                    tr("「防看不清」管歌词在浅色窗口上的可读性。", "Legibility keeps the lyrics readable over light windows."),
                    details: tr("「描边」给每个字加一圈细边，「衬底」在歌词后面垫一块半透明底。选「自动」时，无背景用描边，有背景用柔和阴影。", "Outline draws a thin edge around each character; Backing puts a translucent panel behind the lyrics. With Automatic, lyrics without a background get an outline and lyrics with one get a soft shadow.")
                )
            }

            Section {
                Toggle(tr("宽度跟着歌词长短变", "Fit width to the lyrics"), isOn: $preferences.desktopFitsLyrics)
                LabeledContent(preferences.desktopFitsLyrics ? tr("最宽", "Maximum width") : tr("宽度", "Width")) {
                    Slider(value: $preferences.desktopLyricsWidth, in: LyricsAppearance.widthRange, step: 20)
                        .frame(width: 220)
                }
                HStack {
                    Button(tr("恢复桌面歌词默认外观", "Restore Desktop Lyrics Defaults")) { preferences.appearance = LyricsAppearance() }
                    Spacer()
                }
            } header: {
                Text(tr("尺寸", "Size"))
            }
        }
        .settingsPage()
    }

    private func cardForm(preferences: Preferences) -> some View {
        @Bindable var preferences = preferences
        let card = preferences.cardAppearance
        let cardUsesLevel = card.background == .prism || card.background == .frosted
        return Form {
            Section {
                Picker(tr("样式", "Style"), selection: $preferences.cardAppearance.background) {
                    ForEach(CardAppearance.Background.allCases) { background in
                        Text(background.title).tag(background)
                    }
                }
                .pickerStyle(.segmented)
                LabeledContent(tr("通透 / 浓淡", "Clear / dense")) {
                    BackgroundLevelSlider(
                        value: cardUsesLevel ? $preferences.cardAppearance.frost : $preferences.cardAppearance.opacity,
                        range: cardUsesLevel ? 0...1 : CardAppearance.opacityRange,
                        defaultValue: cardUsesLevel ? 0.25 : 0.92
                    )
                }
                if card.background != .artwork && card.background != .brand {
                    DisclosureGroup(tr("更多调节", "More Adjustments"), isExpanded: $showsMoreCard) {
                        if cardUsesLevel {
                            Picker(tr("玻璃深浅", "Glass shade"), selection: $preferences.cardAppearance.shade) {
                                ForEach(LyricsAppearance.Shade.allCases) { shade in
                                    Text(shade.title).tag(shade)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        Picker(tr("色调", "Tint"), selection: $preferences.cardAppearance.tint) {
                            ForEach(LyricsAppearance.ColorChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        if card.tint == .custom {
                            ColorPicker(tr("色调颜色", "Tint color"), selection: cardTintBinding, supportsOpacity: false)
                        }
                    }
                }
                HStack {
                    Button(tr("恢复小卡片默认外观", "Restore Card Defaults")) { preferences.cardAppearance = CardAppearance() }
                    Spacer()
                }
            } header: {
                Text(tr("小卡片背景", "Card background"))
            } footer: {
                SettingsNote(
                    tr("一根滑块管通透与浓淡（右侧 ↺ 可一键回到默认浓度），跟桌面歌词互不影响。", "One slider for clear to dense (↺ on the right goes back to the default). It is separate from the Desktop lyrics."),
                    details: tr("为了在任何窗口上都看得清，小卡片不设「无背景」；悬停在小卡片右上角点齿轮（⚙）即可直达本页。位置复位与边缘吸附统一在「屏幕 › 位置与吸附」里。", "To stay readable over any window, the Card has no “No background” option. Hover over the Card and click the gear (⚙) at its top right to come straight to this page. Position reset and edge snapping are under Displays › Position and snapping.")
                )
            }
        }
        .settingsPage()
    }

    private func windowsForm(preferences: Preferences) -> some View {
        @Bindable var preferences = preferences
        return Form {
            Section {
                Picker(tr("皮肤", "Skin"), selection: $preferences.settingsStyle) {
                    ForEach(PopupStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                if preferences.settingsStyle != .solid {
                    LabeledContent(tr("通透 / 浓淡", "Clear / dense")) {
                        BackgroundLevelSlider(value: $preferences.settingsBackdrop, range: 0.15...1, defaultValue: 1.0)
                    }
                }
            } header: {
                Text(tr("设置界面", "Settings window"))
            } footer: {
                SettingsNote(
                    tr("选择「光学玻璃」「封面渐变」或「刘海光」都可直接调节通透度；窗口右上角「皮肤」按钮也能随时切。", "Prism Glass, Cover gradient and Notch glow can all be made more or less clear. The Skin button at the top right of the window switches at any time."),
                    details: tr("向左拖动更通透，可透出背后桌面与窗口；向右更厚实、文字对比更强。「纯黑」为固定深色底。", "Drag left for clearer, showing the desktop and windows behind; drag right for more solid, with stronger text contrast. Black is a fixed dark background.")
                )
            }

            Section {
                Picker(tr("皮肤", "Skin"), selection: $preferences.popupStyle) {
                    ForEach(PopupStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                if preferences.popupStyle != .solid {
                    LabeledContent(tr("通透 / 浓淡", "Clear / dense")) {
                        BackgroundLevelSlider(value: $preferences.popupBackdrop, range: 0.15...1, defaultValue: 1.0)
                    }
                }
            } header: {
                Text(tr("菜单栏弹窗", "Menu bar popup"))
            } footer: {
                SettingsNote(
                    tr("弹窗底部的调色盘按钮也能随时换皮肤和透明度。", "The palette button at the bottom of the popup also changes the skin and opacity at any time."),
                    details: tr("光学玻璃自带曲面折射与熏色水晶柔焦；封面渐变跟歌词窗同款；刘海光是 Lyris 图标配色；纯黑最安静。", "Prism Glass adds curved-bezel optics and smoked-crystal bokeh; Cover gradient matches the lyrics window; Notch glow uses the colors of the Lyris icon; Black is the quietest.")
                )
            }
        }
        .settingsPage()
    }

    private var cardTintBinding: Binding<Color> {
        Binding {
            model.preferences.cardAppearance.tintColor.color
        } set: { color in
            model.preferences.cardAppearance.tintColor = RGBAColor(color)
        }
    }

    private func colorBinding(_ keyPath: WritableKeyPath<LyricsAppearance, RGBAColor>) -> Binding<Color> {
        Binding {
            model.preferences.appearance[keyPath: keyPath].color
        } set: { color in
            model.preferences.appearance[keyPath: keyPath] = RGBAColor(color)
        }
    }
}

private struct PercentSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack {
            Slider(value: $value, in: range)
                .frame(width: 200)
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 48, alignment: .trailing)
        }
    }
}

/// The one main slider for a background, after the transparency slider in
/// System Settings: clear glass on the left, a solid plate on the right.
/// The end icons jump to either end.
private struct BackgroundLevelSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultValue: Double? = nil

    private var canReset: Bool {
        guard let defaultValue else { return false }
        return abs(value - defaultValue) > 0.005
    }

    var body: some View {
        HStack(spacing: 8) {
            Button { value = range.lowerBound } label: {
                Image(systemName: "rectangle.on.rectangle")
            }
            .help(tr("最通透", "Clearest"))
            .accessibilityLabel(tr("最通透", "Clearest"))
            Slider(value: $value, in: range)
                .frame(width: 156)
            Button { value = range.upperBound } label: {
                Image(systemName: "rectangle.fill.on.rectangle.fill")
            }
            .help(tr("最实心", "Most solid"))
            .accessibilityLabel(tr("最实心", "Most solid"))
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
            if let defaultValue {
                Button {
                    value = defaultValue
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .semibold))
                }
                .disabled(!canReset)
                .opacity(canReset ? 0.92 : 0.25)
                .help(tr("恢复初始默认值（\(Int((defaultValue * 100).rounded()))%）", "Restore the default (\(Int((defaultValue * 100).rounded()))%)"))
                .accessibilityLabel(tr("恢复初始默认值", "Restore the default"))
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }
}

/// The desktop lyrics over a colorful backdrop, so glass and opacity
/// changes are visible right away.
private struct DesktopLyricsPreview: View {
    let model: AppModel

    var body: some View {
        let appearance = model.preferences.appearance
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.96, green: 0.58, blue: 0.36),
                    Color(red: 0.42, green: 0.36, blue: 0.86),
                    Color(red: 0.12, green: 0.64, blue: 0.62),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color.yellow.opacity(0.75))
                .frame(width: 110, height: 110)
                .offset(x: -150, y: -24)
            RoundedRectangle(cornerRadius: 18)
                .fill(Color.white.opacity(0.85))
                .frame(width: 140, height: 60)
                .rotationEffect(.degrees(-12))
                .offset(x: 170, y: 30)
            DesktopLyricsContent(
                appearance: appearance,
                artwork: model.player.artwork,
                artworkColor: model.artworkColor,
                primary: "Every line arrives right on time",
                secondary: appearance.secondLine == .next ? "Even when the chorus comes around" : "每一句都准时出现",
                sweep: model.preferences.sweepLyrics ? 0.45 : nil,
                lineID: 0,
                trackInfo: "Morning Light · Lyris",
                fontName: model.preferences.lyricFontName
            )
            .opacity(appearance.overallOpacity)
            .frame(height: appearance.desktopHeight)
            .padding(.horizontal, 14)
        }
        .frame(height: max(150, appearance.desktopHeight + 44))
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("桌面歌词预览", "Desktop lyrics preview"))
    }
}

// MARK: - Lyrics

private struct LyricsSettings: View {
    let model: AppModel

    @State private var cacheBytes: Int?

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section {
                LyricFontPicker(fontName: $preferences.lyricFontName)
                Toggle(tr("显示译文（双语歌词与翻译结果）", "Show translations"), isOn: $preferences.showsTranslation)
                Toggle(tr("唱到哪亮到哪", "Highlight as it is sung"), isOn: $preferences.sweepLyrics)
            } header: {
                Text(tr("显示", "Display"))
            } footer: {
                SettingsNote(
                    tr("正在唱的这句从左到右慢慢亮起来。", "The line being sung lights up gradually from left to right."),
                    details: tr("歌词窗、沉浸全屏、小卡片、灵动岛和桌面歌词都会用。LRC 歌词没有逐字时间，所以按这句大概要唱多久来推进：字多唱得久，句子后面有长间奏也不会拖慢。", "Used in the lyrics window, immersive full screen, Card, Island and Desktop lyrics. LRC lyrics have no per-word timing, so the highlight advances by roughly how long the line takes to sing: longer lines take longer, and a long instrumental break after a line does not slow it down.")
                )
            }

            Section {
                LabeledContent(tr("调整", "Adjust")) {
                    HStack {
                        Slider(value: $preferences.lyricOffset, in: -5...5, step: 0.1)
                            .frame(width: 200)
                        Text(OffsetFormatter.string(preferences.lyricOffset))
                            .monospacedDigit()
                            .frame(width: 86, alignment: .trailing)
                    }
                }
                Button(tr("归零", "Reset")) { preferences.lyricOffset = 0 }
                    .disabled(preferences.lyricOffset == 0)
            } header: {
                Text(tr("时间校准", "Timing offset"))
            } footer: {
                SettingsNote(tr("歌词早了往「推后」调，晚了往「提前」调。对所有歌曲生效。", "If lyrics come early, adjust toward Later; if late, toward Earlier. Applies to all songs."))
            }

            Section {
                Toggle(tr("LRCLIB 找不到时，换跨区歌名与歌手名再找一次", "When LRCLIB has nothing, try cross-region title and artist names"), isOn: $preferences.findsLyricsByOtherName)
                if PublicBuildPolicy.allowsSupplementalKugouLyrics {
                    Toggle(tr("仍无时间轴歌词时，补充检索华语词库（酷狗）", "When timed lyrics are still missing, also check the Kugou LRC catalogue"), isOn: $preferences.findsLyricsFromSupplementalSources)
                }
            } header: {
                Text(tr("找歌词", "Finding lyrics"))
            } footer: {
                if PublicBuildPolicy.allowsSupplementalKugouLyrics {
                    SettingsNote(
                        tr("先用你导入或「音乐」App 内嵌的歌词，再查开源词库 LRCLIB 与 Apple 跨区曲库别名；仍没有带时间轴的歌词时，再去酷狗公开词库补查（默认关）。", "Uses imported or Music-app embedded lyrics first, then LRCLIB and Apple cross-region aliases; optional supplemental LRC lookup is off by default."),
                        details: tr("• 跨区别名：当 LRCLIB 没找到带时间轴的歌词时（含纯英文标题，以识别美区英文上架的亚洲歌曲），向 Apple 的 iTunes 搜索接口查美区与台港/日韩区名称（比如「Rhythm of the Rain」对应「聽見下雨的聲音」、「孙燕姿」对应「Yanzi Sun」），再去 LRCLIB 找一次。\n• 补充词库（默认关）：开启后仅在前面仍未找到带时间轴的歌词时，经 HTTPS 向第三方公开歌词接口只发歌名、歌手和时长补查 LRC。\n• 两项都不用登录、不带 Cookie 与账号信息，找不到的结果缓存 3 天，随时可关。", "• Cross-region aliases: When LRCLIB has no timed lyrics (including for English-titled songs, to detect US-localized Asian releases), queries Apple’s public iTunes Search API across US and TW/HK/JP/KR storefronts, then checks LRCLIB again.\n• Supplemental LRC (off by default): Only when timed lyrics are still missing, checks the optional supplemental catalogue over HTTPS with title, artist, and duration only.\n• Neither uses an account, cookie, or identifier; misses are cached for 3 days, and either switch can be turned off anytime.")
                    )
                } else {
                    SettingsNote(
                        tr("先用你导入或「音乐」App 内嵌的歌词，再查开源词库 LRCLIB 与 Apple 跨区曲库别名；未核清公开授权的第三方词库在公开版中默认停用。", "Uses imported or Music-app embedded lyrics first, then LRCLIB and Apple cross-region aliases; unverified third-party catalogues stay disabled in public builds."),
                        details: tr("• 跨区别名：当 LRCLIB 没找到带时间轴的歌词时（含纯英文标题，以识别美区英文上架的亚洲歌曲），向 Apple 的 iTunes 搜索接口查美区及台港/日韩区曲库名称与曲目编号，再去 LRCLIB 找一次。\n• 查询使用隔离无 Cookie 会话，不带任何账号信息，每分钟限流 15 次，找不到的结果缓存 3 天，随时可关。", "• Cross-region aliases: When LRCLIB has no timed lyrics (including for English-titled songs, to detect US-localized Asian releases), queries Apple’s public iTunes Search API across US and TW/HK/JP/KR storefronts to resolve localized titles, artists, and catalogue IDs, then checks LRCLIB again.\n• Requests run in an isolated cookie-free session with no account data, paced to 15 requests/minute; misses are cached for 3 days and can be turned off anytime.")
                    )
                }
            }

            Section {
                LabeledContent(tr("缓存大小", "Cache size")) {
                    Text(cacheBytes.map(Self.byteString) ?? tr("计算中…", "Calculating…"))
                }
                HStack {
                    Button(tr("清空缓存", "Clear Cache")) {
                        Task {
                            await model.lyrics.store.clearCache()
                            await refreshCacheSize()
                        }
                    }
                    Button(tr("在访达中显示", "Show in Finder")) {
                        let url = AppModel.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true)
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    Spacer()
                }
            } header: {
                Text(tr("歌词缓存", "Lyrics cache"))
            } footer: {
                SettingsNote(
                    tr("只清从在线词库下载的歌词，导入的歌词和翻译存档不动。", "Clears only lyrics downloaded from online catalogues. Imported lyrics and the translation archive stay."),
                    details: tr("清空后再听会重新下载。文件名是「歌名 - 歌手 [短哈希].json」，在访达里能直接认出是哪首。", "Cleared lyrics download again the next time you listen. Files are named “Title - Artist [short hash].json”, so you can tell songs apart in Finder.")
                )
            }
        }
        .settingsPage()
        .task { await refreshCacheSize() }
    }

    private func refreshCacheSize() async {
        cacheBytes = await model.lyrics.store.cacheSize()
    }

    private static func byteString(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

// MARK: - Translation

struct TranslationSettings: View {
    let model: AppModel

    private enum NoteKind {
        case progress, success, failure, info
    }

    @State private var apiKey = ""
    @State private var keyNote: String?
    @State private var noteKind = NoteKind.info
    @State private var isTesting = false
    @State private var storedBytes: Int?
    @State private var storedCount: Int?
    @State private var folderNote: String?
    @State private var confirmsClear = false
    @State private var showsArchiveClear = false
    @State private var showsUsageDetails: Bool
    @State private var isOrganizingArchive = false

    init(model: AppModel, initialUsageExpanded: Bool = false) {
        self.model = model
        _showsUsageDetails = State(initialValue: initialUsageExpanded)
    }

    var body: some View {
        @Bindable var preferences = model.preferences
        let engine = preferences.translationEngine

        Form {
            Section {
                Toggle(tr("自动翻译外语歌词", "Translate foreign-language lyrics automatically"), isOn: $preferences.translationEnabled)
                Picker(tr("翻译成", "Translate into"), selection: $preferences.translationTarget) {
                    ForEach(TranslationTarget.all) { target in
                        Text(target.nativeName).tag(target.code)
                    }
                }
                Picker(tr("翻译引擎", "Translation engine"), selection: $preferences.translationEngine) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                if let status = LyricsToolbarStatus.text(model.lyrics.translation) {
                    LabeledContent(tr("当前歌曲", "Current song")) { Text(status).multilineTextAlignment(.trailing) }
                }
            } footer: {
                SettingsNote(
                    tr("先读本地存档，翻过的歌不再花钱。", "The local archive is read first, so a translated song never costs money again."),
                    details: tr("翻过的歌不管当时用的哪种引擎，都直接读存档。关掉自动翻译只是不再产生新翻译，存档里有的照样显示。", "Whichever engine translated a song, its archive is read directly. Turning off auto-translate only stops new translations; anything in the archive still shows.")
                )
            }

            if engine == .system {
                systemSection
            } else {
                apiSection(engine)
                styleSection
            }

            Section {
                if TranslationTarget.baseLanguage(preferences.translationTarget) == "zh" {
                    let traditionalReader = ChineseScript.of(target: preferences.translationTarget) == .traditional
                    Toggle(traditionalReader ? tr("跳过简体中文", "Skip Simplified Chinese") : tr("跳过繁体中文（含粤语）", "Skip Traditional Chinese (including Cantonese)"), isOn: $preferences.translationSkipsOtherChinese)
                }
                LabeledContent(tr("这些语言不翻", "Do not translate these languages")) {
                    Menu(TranslationLanguageChoice.summary(preferences.translationNeverLanguages)) {
                        ForEach(TranslationLanguageChoice.all.filter { $0.code != TranslationTarget.baseLanguage(preferences.translationTarget) }) { choice in
                            Toggle(choice.name, isOn: neverBinding(choice.code))
                        }
                        if !preferences.translationNeverLanguages.isEmpty {
                            Divider()
                            Button(tr("全部清除", "Clear All")) { preferences.translationNeverLanguages = [] }
                        }
                    }
                    .fixedSize()
                }
            } header: {
                Text(tr("哪些歌要翻", "Which songs to translate"))
            } footer: {
                SettingsNote(
                    tr("和目标语言相同的歌、自带翻译的歌词不翻。", "Songs already in the target language, and lyrics that come with a translation, are not translated."),
                    details: tr("中文歌里夹着英文的也算中文。跳过的歌在歌词窗「…」里点「翻译这首」就能单独翻，之后这首一直翻，直到你点「这首恢复按语言设置」。", "Chinese songs with some English mixed in count as Chinese. For a skipped song, choose “Translate this song” in the lyrics window’s “…” menu to translate just that one; it keeps being translated until you choose “Follow language rules for this song again”.")
                )
            }

            sharedLibrarySection
            archiveSection
            usageSection
        }
        .settingsPage()
        .onAppear { loadKey(for: engine) }
        .task { await refreshArchiveStats() }
        .onChange(of: preferences.translationEnabled) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationTwoStage) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationSkipsOtherChinese) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationNeverLanguages) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationAPIPaused) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationTarget) { _, _ in model.lyrics.targetLanguageChanged() }
        .onChange(of: preferences.translationStyle) { _, _ in model.lyrics.translationStyleChanged() }
        .onChange(of: preferences.translationEngine) { _, newEngine in
            loadKey(for: newEngine)
            model.lyrics.translationSettingsChanged()
        }
        .confirmationDialog(tr("把全部翻译存档移到废纸篓？", "Move the whole translation archive to the Trash?"), isPresented: $confirmsClear) {
            Button(tr("移到废纸篓", "Move to Trash"), role: .destructive) {
                Task {
                    let moved = await model.lyrics.store.clearTranslations()
                    folderNote = moved.map { url in
                        url.pathComponents.contains(".Trash")
                            ? tr("存档已移到废纸篓。清错了可以在废纸篓里找到「\(url.lastPathComponent)」，选「放回原处」。", "The archive is in the Trash. If that was a mistake, find “\(url.lastPathComponent)” in the Trash and choose Put Back.")
                            : tr("存档已改名为「\(url.lastPathComponent)」，放在原来的位置旁边。", "The archive was renamed “\(url.lastPathComponent)” and left next to its original location.")
                    }
                    await refreshArchiveStats()
                }
            }
            Button(tr("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(tr("移走后，用 API 翻过的歌要重新付费才能再翻。清错了可以从废纸篓放回原处。", "After this, songs translated with an API must be paid for again to be translated. If it was a mistake, use Put Back in the Trash."))
        }
    }

    private func neverBinding(_ code: String) -> Binding<Bool> {
        Binding(
            get: { model.preferences.translationNeverLanguages.contains(code) },
            set: { on in
                var codes = model.preferences.translationNeverLanguages.filter { $0 != code }
                if on { codes.append(code) }
                model.preferences.translationNeverLanguages = codes
            }
        )
    }

    // MARK: Engine

    @ViewBuilder
    private func baseURLField(for engine: TranslationEngine) -> some View {
        let defaultURL = engine.compatibleProvider?.baseURL ?? ""
        TextField(
            tr("接口地址", "API address"),
            text: baseURLBinding(for: engine),
            prompt: Text(defaultURL.isEmpty ? tr("必填，如 https://example.com/v1", "Required, e.g. https://example.com/v1") : defaultURL)
        )
        // A song whose translation failed gets another go once
        // the address or the model is corrected.
        .onSubmit { model.lyrics.retryTranslationIfFailed() }
    }

    @ViewBuilder
    private func apiSection(_ engine: TranslationEngine) -> some View {
        @Bindable var preferences = model.preferences
        let models = preferences.translationModelLists[engine.rawValue] ?? []
        Section {
            if engine == .custom {
                baseURLField(for: engine)
            }
            SecureField("API Key", text: $apiKey)
            LabeledContent(tr("模型", "Model")) {
                HStack(spacing: 6) {
                    TextField(tr("模型", "Model"), text: modelBinding(for: engine), prompt: Text(engine.defaultModel.isEmpty ? tr("必填", "Required") : engine.defaultModel))
                        .labelsHidden()
                        .onSubmit { model.lyrics.retryTranslationIfFailed() }
                    Menu {
                        ForEach(models, id: \.self) { name in
                            Button {
                                modelBinding(for: engine).wrappedValue = name
                                model.lyrics.retryTranslationIfFailed()
                            } label: {
                                if name == preferences.model(for: engine) {
                                    Label(name, systemImage: "checkmark")
                                } else {
                                    Text(name)
                                }
                            }
                        }
                    } label: {
                        Label(tr("从列表选", "Choose from List"), systemImage: "list.bullet")
                    }
                    .menuStyle(.button)
                    .fixedSize()
                    .disabled(models.isEmpty)
                    .help(models.isEmpty ? tr("先点「保存并测试」拿到可用模型", "Click “Save and Test” first to get the available models") : tr("这个 Key 能用的 \(models.count) 个模型", "\(models.count) models this key can use"))
                }
            }
            if engine.compatibleProvider != nil && engine != .custom {
                baseURLField(for: engine)
            }
            HStack {
                Button(tr("保存并测试", "Save and Test")) { saveKey(for: engine, thenTest: true) }
                Button(tr("只测试", "Test Only")) { test(engine) }
                    .disabled(isTesting)
                if let link = Self.consoleLink(for: engine) {
                    Link(tr("去哪拿 Key", "Where to get a key"), destination: link).settingsLink()
                }
                Spacer()
            }
            if let keyNote {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    noteIcon
                    Text(keyNote)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.callout)
            } else if models.isEmpty {
                Text(tr("填完 Key 点「保存并测试」，即可从「从列表选」切换可用模型。", "Enter your key and click “Save and Test” to load available models into “Choose from List”."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if SystemTranslator.isSupported {
                Toggle(tr("先显示系统翻译，\(engine.shortName) 译好后替换", "Show system translation first, then replace it when \(engine.shortName) finishes"), isOn: $preferences.translationTwoStage)
            }
        } header: {
            Text(engine.title)
        } footer: {
            SettingsNote(
                engine == .custom
                    ? tr("Key 存在钥匙串里。需要填写接口地址和模型名。", "The key is stored in the Keychain. Enter the API address and model name.")
                    : tr("Key 存在钥匙串里。地址和模型留空用默认值。", "The key is stored in the Keychain. Leave the address and model empty for the defaults."),
                details: Self.footer(for: engine)
            )
        }
    }

    private var styleSection: some View {
        @Bindable var preferences = model.preferences
        return Section {
            Picker(tr("翻译风格", "Translation style"), selection: $preferences.translationStyle) {
                ForEach(TranslationStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)
            Text(Self.styleNote(preferences.translationStyle))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent(tr("解释一句", "Explain a line")) {
                Text(tr("歌词窗里右键某一句 →「解释这一句」", "Right-click a line in the lyrics window → “Explain this line”"))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(tr("风格和解释", "Style and explanations"))
        } footer: {
            SettingsNote(
                tr("每种风格分开存档，换风格不会丢旧译文。", "Each style is archived separately, so changing style never loses earlier translations."),
                details: tr("换风格后当前这首按新风格翻一次（存档里有就不花钱）；以前翻过的歌照旧先读存档，想换风格就在歌词窗点「重新翻译」。解释用同一个模型，每句只付一次费，之后读存档。", "After a style change, the current song is translated once in the new style (free if it is in the archive). Songs translated before still read their archive first; to change their style, click “Translate again” in the lyrics window. Explanations use the same model; each line is paid for once and read from the archive afterwards.")
            )
        }
    }

    private static func styleNote(_ style: TranslationStyle) -> String {
        switch style {
        case .literal: tr("贴着原文逐句译，字面准确，适合对照学语言。", "Stays close to the original, line by line and literal. Good for studying a language.")
        case .natural: tr("保留意思和情绪，读起来像中文歌词。默认。", "Keeps the meaning and mood and reads like song lyrics. The default.")
        case .poetic: tr("像能唱的中文歌词：讲节奏、句长接近原句，合适处押韵，会稍微放开字面。", "Like lyrics you could sing: minds the rhythm, keeps line lengths close to the original, rhymes where it fits and loosens the literal meaning a little.")
        }
    }

    @ViewBuilder
    private var noteIcon: some View {
        switch noteKind {
        case .progress:
            ProgressView().controlSize(.small)
        case .success:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failure:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .info:
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
    }

    /// The language the download button offers a pack for: the current
    /// song's, or English when nothing is playing. Nil when that is already
    /// the target language, so nobody is offered "English → English".
    private var languagePackSource: String? {
        let target = model.preferences.translationTarget
        let source = model.lyrics.lyricsLanguage ?? "en"
        func base(_ code: String) -> String {
            String(code.split(separator: "-").first ?? Substring(code)).lowercased()
        }
        if source.lowercased() == target.lowercased() { return nil }
        if base(source) == base(target), base(source) != "zh" { return nil }
        return source
    }

    @ViewBuilder
    private var systemSection: some View {
        Section {
            if SystemTranslator.isSupported {
                LabeledContent(tr("状态", "Status")) { Text(tr("可用，离线翻译，不花钱", "Available; translates offline at no cost")) }
                #if canImport(Translation)
                if #available(macOS 15.0, *), let source = languagePackSource {
                    TranslationDownloadButton(
                        sourceLanguage: source,
                        targetLanguage: model.preferences.translationTarget
                    )
                }
                #endif
            } else {
                Text(tr("系统翻译需要 macOS 26 或更新版本。当前系统可以改用上面任意一种 API。", "System translation needs macOS 26 or later. On this system you can use any of the APIs above."))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(tr("系统翻译", "System translation"))
        } footer: {
            SettingsNote(tr("离线、不花钱，逐句直译。", "Offline and free; literal, line by line."), details: tr("用 macOS 自带的翻译，歌词味道一般。第一次用某种语言前要先下载语言包。", "Uses the translation built into macOS; lyrics come out a bit plain. Each language needs its language pack downloaded before first use."))
        }
    }

    // MARK: Archive

    @ViewBuilder
    private var archiveSection: some View {
        @Bindable var preferences = model.preferences
        let folder = preferences.translationFolder
        Section {
            LabeledContent(tr("已存与位置", "Stored and location")) {
                VStack(alignment: .trailing, spacing: 2) {
                    if let storedCount, let storedBytes {
                        Text(tr("\(storedCount) 份译文 · \(ByteCountFormatter.string(fromByteCount: Int64(storedBytes), countStyle: .file))", "\(storedCount) translations · \(ByteCountFormatter.string(fromByteCount: Int64(storedBytes), countStyle: .file))"))
                    } else {
                        Text(tr("计算中…", "Calculating…"))
                    }
                    Text(folder.isEmpty ? tr("默认（Lyris 数据文件夹 / Translations）", "Default (Lyris data folder / Translations)") : (folder as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .help(folder.isEmpty ? Self.defaultArchiveFolder.path : folder)
                }
            }
            HStack {
                Button(tr("在访达中显示", "Show in Finder")) {
                    Task {
                        let url = await model.lyrics.store.currentTranslationDirectory
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                Button(tr("更改位置…", "Change Location…")) { chooseFolder() }
                if !folder.isEmpty {
                    Button(tr("改回默认位置", "Use Default Location")) { moveArchive(to: nil) }
                }
                Spacer()
                Button(tr("重新翻译当前歌曲", "Translate Current Song Again")) { model.lyrics.retranslate() }
                    .disabled(model.lyrics.document == nil)
            }
            Toggle(tr("按歌手自动分文件夹存放（启动时自动把旧译文归类到 Translations/歌手名/）", "Store in a folder per artist (older translations are filed into Translations/Artist/ at launch)"), isOn: $preferences.organizesArchiveByArtist)
            HStack {
                Button(isOrganizingArchive ? tr("正在整理…", "Organizing…") : tr("立即按歌手整理现有存档", "Organize the Archive by Artist Now")) {
                    organizeArchiveByArtist()
                }
                .disabled(isOrganizingArchive || (storedCount ?? 0) == 0)
                Spacer()
            }
            if let folderNote {
                Text(folderNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup(tr("清空存档（危险操作）", "Empty the archive (dangerous)"), isExpanded: $showsArchiveClear) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tr("注意：免费下载的原文歌词缓存在「歌词 › 歌词缓存」页清理（清完可免费重下）；这里的翻译存档包含已消耗 API 额度译好的译文，移走后需要重新付费翻译。", "Note: the cache of original lyrics, downloaded for free, is cleared under Lyrics › Lyrics cache (and downloads again for free). The translation archive here holds translations that used paid API quota; once moved away, they must be paid for again."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(tr("把全部翻译存档移到废纸篓…", "Move the Whole Translation Archive to the Trash…"), role: .destructive) {
                        confirmsClear = true
                    }
                }
                .padding(.top, 4)
            }
        } header: {
            Text(tr("翻译存档（付费资产）", "Translation archive (paid for)"))
        } footer: {
            SettingsNote(
                tr("按歌手分文件夹后照样自动识别并命中（0 消耗），跨播放器 1 秒时长差也不重复扣费。", "Still found automatically after sorting into artist folders (no cost), and a 1-second length difference between players is not charged twice."),
                details: tr("存档递归扫描所有子文件夹，并同时按歌曲标识与歌词指纹双重索引：不管整理进「歌手名/」子目录，还是同一首歌在 Spotify 与 Apple Music 之间差 1 秒时长，只要歌词正文一致就直接读已有译文，绝不让 AI 重新付费翻译。位置可改到 iCloud 云盘多台 Mac 共用。", "The archive is scanned through all subfolders and indexed both by song and by a fingerprint of the lyrics. Whether a file was sorted into an “Artist/” folder, or the same song differs by 1 second between Spotify and Apple Music, the existing translation is read as long as the lyrics text matches, and the AI is never paid to translate it again. The location can be moved to iCloud Drive to share between Macs.")
            )
        }
    }

    private func organizeArchiveByArtist() {
        isOrganizingArchive = true
        Task {
            let moved = await model.lyrics.store.organizeTranslationsByArtist()
            isOrganizingArchive = false
            folderNote = moved > 0
                ? tr("已将 \(moved) 份散落的译文按歌手归入对应文件夹，后续播放照常直接命中。", "Filed \(moved) loose translations into their artist folders. They are still found directly when you play.")
                : tr("所有译文都已经按歌手文件夹整理好了。", "All translations are already sorted into artist folders.")
            await refreshArchiveStats()
        }
    }

    private static var defaultArchiveFolder: URL {
        LyricsStore.defaultTranslationDirectory(in: AppModel.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = tr("选择翻译存档的位置", "Choose where to keep the translation archive")
        panel.prompt = tr("用这个文件夹", "Use This Folder")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let iCloud = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if FileManager.default.fileExists(atPath: iCloud.path) {
            panel.directoryURL = iCloud
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        moveArchive(to: url)
    }

    /// nil moves the archive back to the default folder.
    private func moveArchive(to url: URL?) {
        let destination = url ?? Self.defaultArchiveFolder
        Task {
            do {
                let copied = try await model.lyrics.store.useTranslationDirectory(destination)
                if model.preferences.organizesArchiveByArtist {
                    _ = await model.lyrics.store.organizeTranslationsByArtist()
                }
                model.preferences.translationFolder = url?.path ?? ""
                folderNote = copied > 0
                    ? tr("已把 \(copied) 份译文复制到新位置，原来的文件夹没动。", "Copied \(copied) translations to the new location. The old folder was left as it was.")
                    : tr("已换到新位置。", "Now using the new location.")
                model.lyrics.translationFolderChanged()
            } catch {
                folderNote = tr("换位置失败：\(error.localizedDescription)", "Could not change location: \(error.localizedDescription)")
            }
            await refreshArchiveStats()
        }
    }

    private func refreshArchiveStats() async {
        storedBytes = await model.lyrics.store.translationsSize()
        storedCount = await model.lyrics.store.translationCount()
    }

    // MARK: Shared translation library

    @ViewBuilder
    private var sharedLibrarySection: some View {
        @Bindable var shared = model.sharedTranslations
        let privacyPledge = tr(
            "默认单向只读拉取、0 后台上传：一次性下载整包静态译文并在本机离线按歌词指纹匹配，绝不收集你的听歌记录、账号与本地文件；仅在你主动点击「一键投稿脱敏译文」并在预览弹窗确认时，才会寄出不含歌词原句的 h1: 哈希脱敏增量译文。",
            "One-way read-only pull by default with zero background uploads: downloads the static pack once and matches offline by lyric fingerprint, never collecting your listening history, accounts, or files. Only when you click “Contribute Sanitized Translations” and confirm the preview does Lyris send h1:-hashed sanitized delta translations with zero lyric lines."
        )

        Section {
            HStack(spacing: 10) {
                Button(tr("同步最新共享译文库", "Sync Latest Shared Translations")) {
                    shared.syncNow {
                        await refreshArchiveStats()
                    }
                }
                .disabled(shared.isSyncing)

                if shared.isSyncing {
                    ProgressView()
                        .controlSize(.small)
                    Text(tr("正在下载并合并词包…", "Downloading and merging pack…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if !shared.lastSharedSyncSummary.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(shared.lastSharedSyncSummary)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let syncedAt = shared.lastSharedSyncAt {
                        Text(tr("上次同步：\(Self.formatSyncDate(syncedAt))", "Last synced: \(Self.formatSyncDate(syncedAt))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let syncError = shared.syncError {
                SettingsAmberCallout(icon: "exclamationmark.triangle.fill", text: syncError)
            }

            Toggle(
                tr("每周自动同步共享译文库（默认关闭）", "Sync shared translation pack weekly (off by default)"),
                isOn: $shared.autoPullSharedPack
            )

            HStack(spacing: 10) {
                Button(tr("一键投稿脱敏译文", "Contribute Sanitized Translations")) {
                    shared.contributeNewTranslations()
                }
                .disabled(shared.isContributing || shared.isExporting)

                if shared.isContributing {
                    ProgressView()
                        .controlSize(.small)
                    Text(tr("正在筛查并脱敏打包…", "Checking and sanitizing new translations…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Link(
                    tr("前往开源词库 ↗", "Open-Source Pack ↗"),
                    destination: SharedTranslationSourceResolver.repositoryWebURL
                )
                .settingsLink()

                Spacer()
            }

            if let contributeNote = shared.contributeNote {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "paperplane.circle.fill")
                        .foregroundStyle(.green)
                    Text(contributeNote)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if let prURL = shared.contributePRURL {
                        Link(tr("查看待审 PR ↗", "View PR ↗"), destination: prURL)
                            .settingsLink()
                    }
                }
            }

            if let stagedNotice = shared.stagedContributionNotice {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsAmberCallout(icon: "exclamationmark.triangle.fill", text: stagedNotice)
                    if shared.stagedContributionURL != nil {
                        Button(tr("在访达中显示该脱敏文件", "Reveal Sanitized File in Finder")) {
                            shared.revealStagedContribution()
                        }
                    }
                }
            }

            if let contributeError = shared.contributeError {
                SettingsAmberCallout(icon: "exclamationmark.triangle.fill", text: contributeError)
            }

            if let exportNote = shared.exportNote {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(exportNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if shared.stagedContributionURL != nil {
                        Button(tr("在访达中显示", "Reveal in Finder")) {
                            shared.revealStagedContribution()
                        }
                    }
                }
            }

            SettingsAmberCallout(icon: "lock.shield.fill", text: privacyPledge)
        } header: {
            Text(tr("共享译文库", "Shared translation library"))
        } footer: {
            SettingsNote(
                privacyPledge,
                details: tr(
                    "本地已有的非系统译文永远保持优先，绝不会被共享词库覆盖；命中共享词库后直接按 0 消耗显示双语歌词，无需填写任何 API Key。投稿全程自动脱敏（仅包含非系统译文，歌词原句全部转为 h1: 单向哈希、不带原文，并剔除翻译时间、播放器来源与接口地址；歌名与歌手保留用于匹配），纯内存直传不留本地文件；此前因兜底暂存的脱敏文件也会在投稿成功后自动移入废纸篓。",
                    "Your own non-system local translations always take priority and are never overwritten. Songs matched from the shared pack display bilingual lyrics at zero API cost without needing an API key. All contributions are automatically sanitized (non-system translations only, original lyric lines replaced by one-way h1: hashes with zero lyric text, and all timestamps, player sources, and API endpoints stripped; song titles and artists stay for matching) and sent directly from memory without leaving local files; any previously staged fallback file is automatically moved to Trash once submitted."
                )
            )
        }
    }

    private static func formatSyncDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    // MARK: Usage

    @ViewBuilder
    private var usageSection: some View {
        @Bindable var preferences = model.preferences
        let ledger = model.usage.ledger
        let totalEstimate = ledger.estimatedTotalCost(
            priceFor: { preferences.resolvedPrice(for: $0) },
            rates: preferences.exchangeRates
        )
        Section {
            DisclosureGroup(isExpanded: $showsUsageDetails) {
                Divider()
                    .padding(.vertical, 2)
                if ledger.entries.isEmpty {
                    Text(tr("还没有用 API 翻译过歌。", "No songs translated with an API yet."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(ledger.entries) { entry in
                        UsageRow(model: model, entry: entry)
                    }
                    LabeledContent(tr("合计", "Total")) {
                        Text(totalCostText(ledger: ledger, total: totalEstimate, preferences: preferences))
                            .monospacedDigit()
                    }
                }
                LabeledContent(tr("存档命中", "Archive hits")) {
                    Text(tr("\(ledger.archiveHits) 次（0 消耗）", "\(ledger.archiveHits) (no cost)"))
                        .monospacedDigit()
                }
                // A spending stop, not something to manage day to day: songs
                // already translated, Chinese songs and skipped languages never
                // cost anything anyway.
                Toggle(isOn: $preferences.translationAPIPaused) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("暂时不用付费翻译", "Pause paid translation"))
                        Text(tr("平时不用开：翻过的歌读存档，中文歌和设成不翻的语言本来就不花钱。打开后新歌也只用系统翻译。", "Usually not needed: translated songs read the archive, and Chinese songs and languages set to skip cost nothing anyway. When on, new songs use only system translation."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Picker(tr("显示货币", "Display currency"), selection: $preferences.displayCurrency) {
                    ForEach(Currency.allCases) { currency in
                        Text("\(currency.title) \(currency.symbol)").tag(currency)
                    }
                }
                RatesRow(model: model)
                HStack {
                    Menu(tr("核对官方价格", "Check Official Prices")) {
                        ForEach(ModelPricing.pricePages, id: \.service) { page in
                            Button(page.service + tr(" 价目页", " pricing page")) { NSWorkspace.shared.open(page.url) }
                        }
                    }
                    .menuStyle(.button)
                    .fixedSize()
                    Spacer()
                    Button(tr("清零统计", "Reset Statistics")) { model.usage.reset() }
                        .disabled(ledger.entries.isEmpty && ledger.archiveHits == 0)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(tr("用量明细与单价", "Usage & price details"))
                    Spacer()
                    if !showsUsageDetails {
                        Text(usageSummaryText(ledger: ledger, total: totalEstimate, preferences: preferences))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
        } header: {
            Text(tr("用量和花费", "Usage and cost"))
        } footer: {
            SettingsNote(
                tr("按官方价目估算，以账单为准；修改或补全单价会自动按已有 token 回算。", "Estimated from official prices; your bill is the final word. Built-in or custom prices recalculate recorded tokens automatically."),
                details: tr("内置单价 \(ModelPricing.checkedOn) 核对，覆盖主流 OpenAI（含 GPT-6 系列）、Gemini（含 Gemini 4 系列）、Claude、DeepSeek 与通义千问模型。DeepSeek 按白天高峰价算，夜间时段半价；Gemini 3.8 Flash 到 2026 年底是优惠价。点某个模型的单价可以改成你账单上的价格，也可以用人民币等货币填，会自动按该模型已记录的 token 重新估算花费。\n\n各家没有公开的「查价格」接口，网页改版又快，所以 Lyris 不自动联网抓价格：点「核对官方价格」打开价目页，对一下就行。花费按美元记账，换显示货币只换算显示，改汇率不会改动历史已记账目。", "Built-in prices were checked on \(ModelPricing.checkedOn), covering mainstream OpenAI (including GPT-6), Gemini (including Gemini 4), Claude, DeepSeek and Qwen models. DeepSeek is counted at the daytime peak price (nights are half price); Gemini 3.8 Flash has a promotional price until the end of 2026. Click a model’s price to enter what your bill shows, in yuan or another currency; Lyris automatically recalculates the estimate from that model’s recorded tokens.\n\nThe services have no public price-lookup API and their pages change often, so Lyris does not fetch prices online: click “Check Official Prices” to open the pricing pages and compare. Costs are recorded in US dollars; changing the display currency only converts what is shown, and changing exchange rates does not alter already-priced records.")
            )
        }
    }

    private func totalCostText(ledger: UsageLedger, total: UsageCostEstimate, preferences: Preferences) -> String {
        let countLabel: String
        if ledger.totalSongs > 0 {
            countLabel = tr("\(ledger.totalSongs) 首", "\(ledger.totalSongs) songs")
        } else {
            countLabel = tr("\(ledger.totalExplanations) 次解释", "\(ledger.totalExplanations) explanations")
        }
        let calls = max(1, ledger.totalCalls)
        if total.unpricedCalls >= calls && total.dollars == 0 {
            return countLabel + tr(" · 单价未知", " · price unknown")
        }
        let money = tr("约 ", "about ") + preferences.money(total.dollars)
        if total.unpricedCalls > 0 {
            return countLabel + " · " + money + tr("（\(total.unpricedCalls) 次没算）", " (\(total.unpricedCalls) unpriced)")
        }
        return countLabel + " · " + money
    }

    private func usageSummaryText(ledger: UsageLedger, total: UsageCostEstimate, preferences: Preferences) -> String {
        var parts: [String] = []
        if !ledger.entries.isEmpty {
            parts.append(totalCostText(ledger: ledger, total: total, preferences: preferences))
        }
        if ledger.archiveHits > 0 {
            parts.append(tr("命中 \(ledger.archiveHits) 次", "\(ledger.archiveHits) hits"))
        }
        if preferences.translationAPIPaused {
            parts.append(tr("已暂停付费", "Paid paused"))
        }
        if parts.isEmpty {
            return tr("暂无 API 消费记录", "No API usage yet")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Key and test

    private func modelBinding(for engine: TranslationEngine) -> Binding<String> {
        Binding {
            model.preferences.translationModels[engine.rawValue] ?? ""
        } set: { value in
            model.preferences.translationModels[engine.rawValue] = value
        }
    }

    private func baseURLBinding(for engine: TranslationEngine) -> Binding<String> {
        Binding {
            model.preferences.translationBaseURLs[engine.rawValue] ?? ""
        } set: { value in
            model.preferences.translationBaseURLs[engine.rawValue] = value
        }
    }

    private func loadKey(for engine: TranslationEngine) {
        keyNote = nil
        noteKind = .info
        apiKey = engine.keychainAccount.flatMap(KeychainStore.read) ?? ""
    }

    private func saveKey(for engine: TranslationEngine, thenTest: Bool) {
        guard let account = engine.keychainAccount else { return }
        let isEmpty = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard KeychainStore.save(apiKey, for: account) else {
            keyNote = tr("保存失败", "Could not save")
            noteKind = .failure
            return
        }
        keyNote = isEmpty ? tr("已删除", "Deleted") : tr("已保存", "Saved")
        noteKind = .info
        model.lyrics.translationSettingsChanged()
        if thenTest, !isEmpty { test(engine) }
    }

    private func test(_ engine: TranslationEngine) {
        isTesting = true
        keyNote = tr("正在测试…", "Testing…")
        noteKind = .progress
        let key = apiKey
        Task {
            let outcome = await ConnectionTest.run(engine: engine, apiKey: key, preferences: model.preferences)
            isTesting = false
            guard model.preferences.translationEngine == engine else { return }
            switch outcome {
            case .models(let models, let milliseconds):
                model.preferences.translationModelLists[engine.rawValue] = models
                noteKind = .success
                let current = model.preferences.model(for: engine)
                if models.isEmpty {
                    keyNote = tr("连通（\(milliseconds) ms），但列表里没有可用的文字模型，模型名请手动填写。", "Connected (\(milliseconds) ms), but the list has no usable text model. Enter the model name by hand.")
                } else if models.contains(current) {
                    keyNote = tr("连通（\(milliseconds) ms），可选 \(models.count) 个模型，现在用的是 \(current)。", "Connected (\(milliseconds) ms). \(models.count) models available; currently using \(current).")
                } else {
                    keyNote = tr("连通（\(milliseconds) ms），可选 \(models.count) 个模型。现在填的 \(current) 不在列表里，点「从列表选」换一个。", "Connected (\(milliseconds) ms). \(models.count) models available. The one entered, \(current), is not in the list; click “Choose from List” to pick another.")
                }
            case .translated(let sample, let milliseconds):
                noteKind = .success
                keyNote = tr("连通（\(milliseconds) ms），试译一句：\(sample)。这家服务不提供模型列表，模型名请手动填写。", "Connected (\(milliseconds) ms). Test translation: \(sample). This service has no model list, so enter the model name by hand.")
            case .failed(let message):
                noteKind = .failure
                keyNote = tr("没连通：\(message)", "Could not connect: \(message)")
            }
        }
    }

    private static func consoleLink(for engine: TranslationEngine) -> URL? {
        switch engine {
        case .claude: URL(string: "https://platform.claude.com/")
        case .deepSeek: URL(string: "https://platform.deepseek.com/api_keys")
        case .qwen: URL(string: "https://www.alibabacloud.com/help/en/model-studio/get-api-key")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .openAI: URL(string: "https://platform.openai.com/api-keys")
        case .system, .custom: nil
        }
    }

    private static func footer(for engine: TranslationEngine) -> String {
        let common = tr("Key 存在钥匙串里。接口地址和模型留空就用默认值。", "The key is stored in the Keychain. Leave the API address and model empty for the defaults.")
        switch engine {
        case .claude:
            return tr("默认 \(AnthropicTranslator.defaultModel)，译得最好。翻歌词用 claude-haiku-5-5 也够，单价便宜约 40 倍，可以从列表里换。", "Default \(AnthropicTranslator.defaultModel), the best translations. claude-haiku-5-5 is enough for lyrics at about 1/40 of the price; pick it from the list. ") + common
        case .deepSeek:
            return tr("默认 deepseek-flash，是 DeepSeek 现在的主力型号（官方价目表里已经没有 deepseek-chat）。Lyris 发请求时会自动关掉深度思考，不用另外设置。", "Default deepseek-flash, DeepSeek’s current main model (deepseek-chat is no longer on the official price list). Lyris turns off deep thinking in its requests, so nothing else to set. ") + common
        case .qwen:
            return tr("默认地址是国际站（新加坡）；中国站的 Key 请把地址改成 \(CompatibleProvider.qwenChinaBaseURL)。默认模型 qwen-plus，Lyris 会自动关掉思考。", "The default address is the international site (Singapore). For a key from the China site, change the address to \(CompatibleProvider.qwenChinaBaseURL). Default model qwen-plus; Lyris turns thinking off. ") + common
        case .gemini:
            return tr("用 Google AI Studio 的 Key。默认 gemini-3.8-flash，Lyris 会把思考强度调到低。", "Use a key from Google AI Studio. Default gemini-3.8-flash; Lyris sets thinking to low. ") + common
        case .openAI:
            return tr("默认 gpt-5.4-mini（输入 $0.75 / 输出 $4.50 每百万 token），Lyris 会把思考强度调到低；填完 Key 点「保存并测试」即可从列表换模型。", "Default gpt-5.4-mini ($0.75 input / $4.50 output per 1M tokens); Lyris sets reasoning effort to low. Save and test your key to pick another model from the list. ") + common
        case .custom:
            return tr("任何兼容 OpenAI Chat Completions 的服务，填写对应的接口地址和模型名。", "Any service compatible with OpenAI Chat Completions. Enter its API address and model name. ") + tr("Key 存在钥匙串里。", "The key is stored in the Keychain.")
        case .system:
            return ""
        }
    }
}

/// One service and model in the usage list. The price opens an editor.
private struct UsageRow: View {
    let model: AppModel
    let entry: UsageEntry

    @State private var editsPrice = false

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 2) {
                Text(tr("\(entry.songs) 首 · \(costText)", "\(entry.songs) songs · \(costText)"))
                Text(tr("输入 \(UsageFormat.tokens(entry.inputTokens)) · 输出 \(UsageFormat.tokens(entry.outputTokens)) token", "Input \(UsageFormat.tokens(entry.inputTokens)) · output \(UsageFormat.tokens(entry.outputTokens)) tokens"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(L10n.service(entry.service)) · \(entry.model)")
                Button(priceText) { editsPrice = true }
                    .buttonStyle(.link)
                    .font(.caption)
                    .popover(isPresented: $editsPrice, arrowEdge: .bottom) {
                        PriceEditor(model: model, modelName: entry.model)
                    }
            }
        }
    }

    private var costText: String {
        let resolved = model.preferences.resolvedPrice(for: entry.model)
        let estimate = entry.estimatedCost(
            price: resolved.price,
            isCustomPrice: resolved.isCustom,
            rates: model.preferences.exchangeRates
        )
        let calls = max(1, entry.totalCalls)
        if estimate.unpricedCalls >= calls && estimate.dollars == 0 {
            return tr("单价未知", "Price unknown")
        }
        let cost = tr("约 ", "about ") + model.preferences.money(estimate.dollars)
        return estimate.unpricedCalls > 0
            ? cost + tr("（\(estimate.unpricedCalls) 首没算）", " (\(estimate.unpricedCalls) songs not counted)")
            : cost
    }

    private var priceText: String {
        guard let price = model.preferences.price(for: entry.model) else { return tr("设置单价", "Set Price") }
        return tr("单价 \(price.currency.format(price.inputPerMillion)) / \(price.currency.format(price.outputPerMillion)) 每百万 token", "Price \(price.currency.format(price.inputPerMillion)) / \(price.currency.format(price.outputPerMillion)) per million tokens")
    }
}

private struct PriceEditor: View {
    let model: AppModel
    let modelName: String

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var output = ""
    @State private var currency = Currency.usd

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(modelName).font(.headline)
            Picker(tr("货币", "Currency"), selection: $currency) {
                ForEach(Currency.allCases) { currency in
                    Text(currency.symbol).tag(currency)
                }
            }
            .pickerStyle(.segmented)
            Text(tr("\(currency.title) / 每百万 token", "\(currency.title) / per million tokens")).font(.caption).foregroundStyle(.secondary)
            LabeledContent(tr("输入", "Input")) { TextField("", text: $input).frame(width: 90) }
            LabeledContent(tr("输出", "Output")) { TextField("", text: $output).frame(width: 90) }
            HStack {
                Button(tr("用内置价格", "Use Built-in Price")) {
                    model.preferences.modelPrices[ModelPricing.normalized(modelName)] = nil
                    dismiss()
                }
                .disabled(model.preferences.modelPrices[ModelPricing.normalized(modelName)] == nil)
                Spacer()
                Button(tr("保存", "Save")) {
                    if let inputPrice = Double(input), let outputPrice = Double(output),
                       inputPrice >= 0, outputPrice >= 0 {
                        model.preferences.modelPrices[ModelPricing.normalized(modelName)] =
                            ModelPrice(inputPerMillion: inputPrice, outputPerMillion: outputPrice, currency: currency)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((Double(input) ?? -1) < 0 || (Double(output) ?? -1) < 0)
            }
        }
        .padding(16)
        .frame(width: 280)
        .onAppear {
            let price = model.preferences.price(for: modelName)
            input = price.map { UsageFormat.plain($0.inputPerMillion) } ?? ""
            output = price.map { UsageFormat.plain($0.outputPerMillion) } ?? ""
            currency = price?.currency ?? .usd
        }
    }
}

/// The exchange rate in use, with an editor.
private struct RatesRow: View {
    let model: AppModel
    @State private var edits = false

    var body: some View {
        let preferences = model.preferences
        let currency = preferences.displayCurrency
        LabeledContent(tr("汇率", "Exchange rates")) {
            HStack(spacing: 6) {
                if currency == .usd {
                    Text(tr("按美元记账，不用换算", "Recorded in US dollars; no conversion needed")).foregroundStyle(.secondary)
                } else {
                    Text("1 $ = \(currency.symbol)\(UsageFormat.plain(preferences.exchangeRates.rate(for: currency)))")
                        .monospacedDigit()
                    Text("（\(preferences.exchangeRates.checkedOn)）")
                        .foregroundStyle(.secondary)
                }
                Button(tr("修改", "Edit")) { edits = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $edits, arrowEdge: .bottom) {
                        RatesEditor(model: model)
                    }
            }
        }
    }
}

private struct RatesEditor: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var values: [Currency: String] = [:]

    private static let editable: [Currency] = [.cny, .eur, .jpy]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("1 美元换多少", "1 US dollar equals")).font(.headline)
            ForEach(Self.editable) { currency in
                LabeledContent("\(currency.title) \(currency.symbol)") {
                    TextField("", text: binding(for: currency)).frame(width: 100)
                }
            }
            Text(tr("默认是 \(ExchangeRates.defaults.checkedOn) 的参考汇率。改了只影响显示。", "Defaults are reference rates from \(ExchangeRates.defaults.checkedOn). Changes only affect what is shown."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(tr("恢复默认", "Restore Defaults")) {
                    model.preferences.exchangeRates = .defaults
                    dismiss()
                }
                Spacer()
                Button(tr("保存", "Save")) {
                    var rates = model.preferences.exchangeRates
                    for currency in Self.editable {
                        if let value = Double(values[currency] ?? ""), value > 0 {
                            rates.perDollar[currency.rawValue] = value
                        }
                    }
                    rates.checkedOn = Self.today()
                    model.preferences.exchangeRates = rates
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Self.editable.contains { Double(values[$0] ?? "").map { $0 <= 0 } ?? true })
            }
        }
        .padding(16)
        .frame(width: 280)
        .onAppear {
            for currency in Self.editable {
                values[currency] = UsageFormat.plain(model.preferences.exchangeRates.rate(for: currency))
            }
        }
    }

    private func binding(for currency: Currency) -> Binding<String> {
        Binding { values[currency] ?? "" } set: { values[currency] = $0 }
    }

    private static func today() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}

enum UsageFormat {
    static func plain(_ value: Double) -> String {
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func tokens(_ count: Int) -> String {
        switch count {
        case ..<1_000: return "\(count)"
        case ..<1_000_000: return String(format: "%.1fK", Double(count) / 1_000)
        default: return String(format: "%.2fM", Double(count) / 1_000_000)
        }
    }
}

#if canImport(Translation)
/// Asks macOS to download the language pair for the current song.
@available(macOS 15.0, *)
private struct TranslationDownloadButton: View {
    let sourceLanguage: String
    let targetLanguage: String
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        LabeledContent(tr("语言包", "Language pack")) {
            Button(tr("下载\(LanguageDetector.displayName(for: sourceLanguage))→\(LanguageDetector.displayName(for: targetLanguage))…", "Download \(LanguageDetector.displayName(for: sourceLanguage)) → \(LanguageDetector.displayName(for: targetLanguage))…")) {
                if configuration == nil {
                    configuration = TranslationSession.Configuration(
                        source: Locale.Language(identifier: sourceLanguage),
                        target: Locale.Language(identifier: targetLanguage)
                    )
                } else {
                    configuration?.invalidate()
                }
            }
        }
        .translationTask(configuration) { session in
            try? await session.prepareTranslation()
        }
    }
}
#endif

// MARK: - About

private struct AboutSettings: View {
    let model: AppModel

    var body: some View {
        // Centered while there is room; in a window dragged lower than
        // the page it scrolls instead of pushing into the title bar.
        GeometryReader { proxy in
            ScrollView(.vertical) {
                page
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear {
            model.updater.checkQuietlyIfDue()
        }
    }

    private var page: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Lyris")
                .font(.title.weight(.semibold))
            Text(tr("版本 \(AppModel.version)", "Version \(AppModel.version)"))
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(tr("常驻菜单栏的 Apple Music 和 Spotify 歌词", "Apple Music and Spotify lyrics that live in your menu bar"))
                .font(.callout)
            AboutUpdateCard(updater: model.updater)
                .padding(.top, 4)
            AuthorNote()
            VStack(spacing: 6) {
                Link(tr("GitHub 项目主页（欢迎点个 Star）", "GitHub Project Page (stars welcome)"), destination: URL(string: "https://github.com/YIFO98/Lyris")!).settingsLink()
                Link(tr("歌词来自 LRCLIB", "Lyrics from LRCLIB"), destination: URL(string: "https://lrclib.net")!).settingsLink()
            }
            .font(.callout)
        }
        .padding()
    }
}

/// A few words from the person who made Lyris.
struct AuthorNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("作者的话", "A note from the author"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(tr(
                "我最初是冲着 Spotify 做的 Lyris，结果 Spotify 接连封号掉订阅，身边的朋友和我都遭了殃，只好彻底回归 Apple Music。我原本不太会写代码，借助 AI 工具一步步把这款自己顺手的桌面歌词打磨了出来。",
                "I originally built Lyris for Spotify, but after Spotify’s wave of account suspensions and dropped subscriptions hit both me and many others, I moved back to Apple Music for good. I was not much of a programmer, so I built this desktop lyrics tool step by step with AI."
            ))
            Text(tr(
                "项目完全开源，代码都在 GitHub 上。用着顺手的话，欢迎去点个 Star；也欢迎把源码拿回去，按自己的喜好加功能、改样式。今后主要围绕 Apple Music 全力打磨，Spotify 的既有功能也会继续保留兼容。",
                "Lyris is fully open source, and all the code is on GitHub. If it works well for you, a star there means a lot. You are also welcome to take the source and add features or restyle it to your own taste. Going forward I am focusing primarily on Apple Music, while keeping existing Spotify support working."
            ))
        }
        .font(.callout)
        .lineSpacing(3)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: 460, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(Color.primary.opacity(0.05))
            shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }
}

/// Languages offered in "这些语言不翻".
struct TranslationLanguageChoice: Identifiable {
    let code: String
    let name: String
    var id: String { code }

    static let all: [TranslationLanguageChoice] = [
        .init(code: "en", name: tr("英语", "English")),
        .init(code: "ja", name: tr("日语", "Japanese")),
        .init(code: "ko", name: tr("韩语", "Korean")),
        .init(code: "fr", name: tr("法语", "French")),
        .init(code: "de", name: tr("德语", "German")),
        .init(code: "es", name: tr("西班牙语", "Spanish")),
        .init(code: "it", name: tr("意大利语", "Italian")),
        .init(code: "pt", name: tr("葡萄牙语", "Portuguese")),
        .init(code: "ru", name: tr("俄语", "Russian")),
        .init(code: "th", name: tr("泰语", "Thai")),
        .init(code: "vi", name: tr("越南语", "Vietnamese")),
        .init(code: "id", name: tr("印尼语", "Indonesian")),
    ]

    static func name(for code: String) -> String {
        all.first { $0.code == code }?.name ?? code
    }

    static func summary(_ codes: [String]) -> String {
        guard !codes.isEmpty else { return tr("都翻", "Translate all") }
        let names = all.filter { codes.contains($0.code) }.map(\.name)
        return names.count <= 3 ? names.joined(separator: tr("、", ", ")) : tr("\(names.prefix(2).joined(separator: "、")) 等 \(names.count) 种", "\(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) more")
    }
}
