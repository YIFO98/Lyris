import AppKit
import LyrisKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case display
    case desktopLyrics
    case lyrics
    case translation
    case controls
    case about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "通用"
        case .display: "显示"
        case .desktopLyrics: "桌面歌词"
        case .lyrics: "歌词"
        case .translation: "翻译"
        case .controls: "快捷键"
        case .about: "关于"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .display: "display.2"
        case .desktopLyrics: "text.bubble"
        case .lyrics: "quote.bubble"
        case .translation: "character.bubble"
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

                HStack(spacing: 6) {
                    ForEach(SettingsTab.allCases) { tab in
                        SettingsTabButton(
                            tab: tab,
                            selected: selectedTab == tab
                        ) {
                            selectedTab = tab
                        }
                    }
                }
                .padding(.horizontal, 18)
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
                case .controls: ControlsSettings(model: model)
                case .about: AboutSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 580, minHeight: 520)
        .ignoresSafeArea(.container, edges: .top)
        .settingsTheme(model: model)
    }

    /// Pages drawn for the CI previews, by file name.
    static func previewPages(model: AppModel) -> [(String, AnyView)] {
        [
            ("general", AnyView(GeneralSettings(model: model))),
            ("translation", AnyView(TranslationSettings(model: model))),
            ("about", AnyView(AboutSettings())),
        ]
    }
}

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 17, weight: selected ? .semibold : .regular))
                Text(tab.title)
                    .font(.system(size: 11, weight: selected ? .medium : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? BrandBackdrop.coral : .white.opacity(hovering ? 0.92 : 0.72))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        selected
                            ? BrandBackdrop.coral.opacity(0.18)
                            : hovering ? Color.white.opacity(0.08) : Color.clear
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
    }
}

/// Skin picker placed in the top-right corner of the Settings window header.
private struct SettingsStyleMenu: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        Menu {
            Picker("设置界面皮肤", selection: $preferences.settingsStyle) {
                ForEach(PopupStyle.allCases) { style in
                    Label(style.title, systemImage: style.symbol).tag(style)
                }
            }
            .pickerStyle(.inline)
            if preferences.settingsStyle.hasGlow {
                Picker("浓淡", selection: $preferences.settingsBackdrop) {
                    Text("浓").tag(1.0)
                    Text("中").tag(0.7)
                    Text("淡").tag(0.4)
                }
                .pickerStyle(.inline)
            }
        } label: {
            Label("皮肤", systemImage: "paintpalette")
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
        .help("切换设置界面皮肤")
    }
}

/// Shared lyric font family picker (curated presets + all installed system fonts).
private struct LyricFontPicker: View {
    @Binding var fontName: String

    var body: some View {
        LabeledContent("歌词字体") {
            Menu {
                ForEach(LyricFont.presets) { preset in
                    let installed = LyricFont.isInstalled(preset.name)
                    Button {
                        fontName = preset.name
                    } label: {
                        if fontName == preset.name {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text(installed ? preset.title : "\(preset.title) · 未安装")
                        }
                    }
                    // Picking a font that is not there would change nothing.
                    .disabled(!installed)
                }
                Divider()
                Menu("更多本机字体") {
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

    var body: some View {
        Form {
            Section("启动") {
                Toggle("登录时自动打开 Lyris", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        guard enabled != LaunchAtLogin.isEnabled else { return }
                        loginError = LaunchAtLogin.setEnabled(enabled)
                        launchAtLogin = LaunchAtLogin.isEnabled
                        needsApproval = LaunchAtLogin.needsApproval
                    }
                if needsApproval {
                    LabeledContent("需要在系统设置里允许") {
                        Button("打开登录项设置") { LaunchAtLogin.openLoginItemsSettings() }
                    }
                }
                if let loginError {
                    Text(loginError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Picker("跟着哪个 App", selection: Binding(
                    get: { model.preferences.playerSource },
                    set: { model.preferences.playerSource = $0 }
                )) {
                    Text("自动（哪个在放跟哪个）").tag(PlayerSourcePreference.automatic)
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
                    Button("打开自动化权限设置") { SystemSettings.openAutomation() }
                    Button("重新检查") { model.player.refresh() }
                    Spacer()
                }
            } header: {
                Text("播放来源")
            } footer: {
                SettingsNote(
                    "播放信息走本机「自动化」权限，不经过网络。",
                    details: "歌曲和播放进度通过 macOS 的「自动化」权限从本机 Spotify 或「音乐」App 读取，不经过网络，所以歌词同步不受下面的 Spotify 登录影响。第一次读「音乐」App 时系统会问能不能让 Lyris 控制「音乐」，点「好」。选「自动」时哪个 App 开始放歌就跟哪个，两个都在放时不来回跳。"
                )
            }

            SpotifyAccountSection(model: model)
        }
        .settingsPage()
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
            needsApproval = LaunchAtLogin.needsApproval
        }
    }

    private func statusText(_ source: PlayerSource) -> String {
        switch model.player.sourceStatus[source] ?? .starting {
        case .starting: "正在连接…"
        case .notInstalled: "没有安装"
        case .notRunning: "没有在运行"
        case .needsPermission: "还没有授权"
        case .ready: source == model.player.source ? "已连接 · 歌词跟着它" : "已连接"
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
            LabeledContent("状态") {
                Text(statusText(account.state))
                    .foregroundStyle(statusIsError(account.state) ? .red : .secondary)
                    .multilineTextAlignment(.trailing)
            }
            if let message = account.signInMessage {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
                        .help(revealsClientID ? "隐藏" : "显示完整的 Client ID")
                        if !account.isSignedIn, account.state != .signingIn {
                            Button {
                                editsClientID = true
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                            .help("修改 Client ID")
                        }
                    }
                }
            } else {
                TextField("Client ID", text: $preferences.spotifyClientID, prompt: Text("粘贴你自己的 Client ID"))
                    .onSubmit { editsClientID = false }
            }
            HStack {
                switch account.state {
                case .signedIn:
                    if account.playlistState == .needsSignIn || account.playbackAccess == .needsSignIn {
                        Button("重新登录，开通新功能") { account.signIn() }
                    }
                    Button("退出登录") { account.signOut() }
                case .signingIn:
                    Button("取消") { account.cancelSignIn() }
                    ProgressView().controlSize(.small)
                    Text("在浏览器里完成登录…").foregroundStyle(.secondary)
                default:
                    Button(account.state == .expired ? "重新登录 Spotify" : "登录 Spotify") {
                        editsClientID = false
                        account.signIn()
                    }
                    .disabled(!hasClientID)
                }
                Spacer()
            }
            if account.state == .signingIn {
                VStack(alignment: .leading, spacing: 6) {
                    Text("同意之后浏览器停在打不开的页面？把那一页地址栏里的地址（127.0.0.1 开头）整段复制，粘贴到这里：")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        TextField("回传地址", text: $pastedAddress, prompt: Text("http://127.0.0.1:43821/callback?code=…"))
                            .onSubmit { submitPasted(account) }
                        Button("完成登录") { submitPasted(account) }
                            .disabled(pastedAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if pasteRejected {
                        Text("这不是登录回传的地址，要 127.0.0.1:43821/callback 开头、带 code= 的那一段。")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    }
                }
            }
            LabeledContent("不登录") {
                Text("歌词、同步、翻译、播放控制都能用")
                    .foregroundStyle(.secondary)
            }
            LabeledContent("登录后多出") {
                Text("♡ 一键加进「喜欢的歌曲」，旁边的按钮能加到你的歌单")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Premium 再多出") {
                Text("单曲循环、换播放设备、看接下来播放、直接播你的歌单")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            if account.isSignedIn, account.playlistState == .needsSignIn || account.playbackAccess == .needsSignIn {
                Label("你是在这些功能之前登录的。重新登录一次、在浏览器里点同意，就能用加歌单和播放控制。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("第一次用：三步拿到 Client ID", isExpanded: $showsSteps) {
                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        Text("创建应用的 Spotify 账号要有 Premium。这是 Spotify 2026 年 2 月起对开发模式应用的规定，免费账号建的应用登录不了。")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                    }
                    .foregroundStyle(.orange)
                    SetupStep(number: 1) {
                        Text("打开开发者后台，用你的 Spotify 账号登录，点「Create app」。")
                        Link("打开开发者后台 ↗", destination: URL(string: "https://developer.spotify.com/dashboard")!).settingsLink()
                    }
                    SetupStep(number: 2) {
                        Text("App name 填 Lyris，App description 随便写。把下面这行粘进「Redirect URIs」，点「Add」：")
                        HStack(spacing: 8) {
                            Text(SpotifyAuth.redirectURI)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(SpotifyAuth.redirectURI, forType: .string)
                                copied = true
                            } label: {
                                Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            .controlSize(.small)
                        }
                        Text("问用哪些 API 时勾「Web API」，勾选同意开发者条款，点「Save」。")
                    }
                    SetupStep(number: 3) {
                        Text("打开刚建的应用 →「Settings」，复制「Client ID」粘到上面，再点「登录 Spotify」，浏览器里点同意。")
                    }
                    Text("后台按钮名以 Spotify 网页为准。开发模式的新应用最多 5 个账号能登录，只给自己用不受影响。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .padding(.top, 4)
            }
        } header: {
            Text("Spotify 账号（可选）")
        } footer: {
            SettingsNote(
                "只申请「喜欢的歌曲」、你的歌单和播放控制的权限，凭证存在钥匙串里。",
                details: "Lyris 用你自己的 Client ID 和 PKCE 方式登录，不经过任何第三方服务器，也不需要 Client Secret。歌单只列你自己建的和协作的，只会往里加歌，不删不改。Spotify 规定登录 6 个月后要重新登录一次。"
            )
        }
        .task { account.loadPlaylistsIfStale() }
    }

    private func submitPasted(_ account: SpotifyAccount) {
        pasteRejected = !account.completeSignIn(pastedAddress: pastedAddress)
        if !pasteRejected { pastedAddress = "" }
    }

    /// "5eba••••4d0": enough to recognize, not enough to copy.
    static func masked(_ clientID: String) -> String {
        let value = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > 8 else { return String(repeating: "•", count: max(value.count, 4)) }
        return String(value.prefix(4)) + "••••" + String(value.suffix(3))
    }

    private func statusText(_ state: SpotifyAccount.State) -> String {
        switch state {
        case .signedOut: "没有登录"
        case .signingIn: "正在登录…"
        case .signedIn: "已登录，可以收藏歌曲"
        case .expired: "登录已过期，请重新登录"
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

    @State private var showsMoreCard = false

    var body: some View {
        @Bindable var preferences = model.preferences
        let displays = model.displays.displays

        Form {
            Section {
                Picker("默认样式", selection: $preferences.defaultStyle) {
                    ForEach(OverlayStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                ForEach(displays, id: \.id) { display in
                    Picker(selection: choice(for: display)) {
                        Text("跟随默认（\(preferences.defaultStyle.title)）").tag(StyleChoice.followDefault)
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
                Toggle("在全屏应用上方也显示", isOn: $preferences.showsOverFullScreenApps)
                Toggle("在灵动岛、卡片、桌面歌词上换样式时，所有屏幕一起换", isOn: $preferences.styleSwitchEverywhere)
            } header: {
                Text("每块屏幕（共 \(displays.count) 块）")
            } footer: {
                SettingsNote(
                    "样式按显示器记住，拔掉再接上会自动恢复。",
                    details: "每块屏幕各显示一份。没单独选过的屏幕用默认样式。悬停栏和右键菜单里都能换样式；打开「所有屏幕一起换」时，换完不会有旧样式留在别的屏幕上，设成隐藏的屏幕保持隐藏。"
                )
            }

            Section {
                ForEach(OverlayStyle.allCases.filter { $0 != .hidden }) { style in
                    LabeledContent {
                        Text(style.detail)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label(style.title, systemImage: style.symbol)
                    }
                }
            } header: {
                Text("三种样式")
            }

            Section {
                Picker("展开方式", selection: $preferences.islandTrigger) {
                    ForEach(IslandTrigger.allCases) { trigger in
                        Text(trigger.title).tag(trigger)
                    }
                }
                .pickerStyle(.segmented)
                Picker("大小", selection: $preferences.islandSize) {
                    ForEach(IslandSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("短句时收窄", isOn: $preferences.islandFitsLyrics)
            } header: {
                Text("灵动岛")
            } footer: {
                SettingsNote(
                    "收起时两行：歌词和翻译，长句会慢慢滚过去。",
                    details: "没有翻译时第二行是下一句。打开「短句时收窄」后，句子短时灵动岛跟着变窄，长句恢复全宽。没有刘海的屏幕上，灵动岛挂在菜单栏正中。"
                )
            }

            Section {
                Picker("背景", selection: $preferences.cardAppearance.background) {
                    ForEach(CardAppearance.Background.allCases) { background in
                        Text(background.title).tag(background)
                    }
                }
                .pickerStyle(.segmented)
                let card = preferences.cardAppearance
                let cardUsesLevel = card.background == .glass || card.background == .frosted
                LabeledContent("浓淡") {
                    BackgroundLevelSlider(
                        value: cardUsesLevel ? $preferences.cardAppearance.frost : $preferences.cardAppearance.opacity,
                        range: cardUsesLevel ? 0...1 : CardAppearance.opacityRange
                    )
                }
                if card.background != .artwork && card.background != .brand {
                    DisclosureGroup("更多调节", isExpanded: $showsMoreCard) {
                        if cardUsesLevel {
                            Picker("玻璃深浅", selection: $preferences.cardAppearance.shade) {
                                ForEach(LyricsAppearance.Shade.allCases) { shade in
                                    Text(shade.title).tag(shade)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        Picker("色调", selection: $preferences.cardAppearance.tint) {
                            ForEach(LyricsAppearance.ColorChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        if card.tint == .custom {
                            ColorPicker("色调颜色", selection: cardTintBinding, supportsOpacity: false)
                        }
                    }
                }
                Toggle("拖动后松手，吸附到屏幕边缘或正中", isOn: $preferences.snapsToEdges)
                HStack {
                    Button("放回右上角") { model.resetPlacements(for: .card) }
                    Button("恢复默认外观") { preferences.cardAppearance = CardAppearance() }
                    Spacer()
                }
            } header: {
                Text("小卡片")
            } footer: {
                SettingsNote(
                    "一根滑块管浓淡：左边通透，右边实心。",
                    details: "液态玻璃往右玻璃越来越实，最后三成再加一层色调；磨砂往右材质变厚；封面渐变、刘海光和纯色管背景不透明度，最低 35%，卡片在任何窗口上都看得清。卡片可以拖到屏幕任意位置，每块屏幕各记各的；吸附距离约 18 点，贴边时留 12 点空隙。右键卡片可以在这块屏幕上隐藏它。"
                )
            }

            Section {
                Picker("背景", selection: $preferences.popupStyle) {
                    ForEach(PopupStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                if preferences.popupStyle.hasGlow {
                    LabeledContent("浓淡") {
                        PercentSlider(value: $preferences.popupBackdrop, range: 0.2...1)
                    }
                }
            } header: {
                Text("菜单栏弹窗")
            } footer: {
                SettingsNote(
                    "弹窗底部的调色盘按钮也能直接换。",
                    details: "封面渐变跟歌词窗同款；刘海光是 Lyris 图标的配色；系统玻璃是 macOS 原样的深色弹窗；纯黑最安静。字都是白色，所以背景都是深色。"
                )
            }

            Section {
                Picker("皮肤", selection: $preferences.settingsStyle) {
                    ForEach(PopupStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                if preferences.settingsStyle.hasGlow {
                    LabeledContent("浓淡") {
                        PercentSlider(value: $preferences.settingsBackdrop, range: 0.2...1)
                    }
                }
            } header: {
                Text("设置界面")
            } footer: {
                SettingsNote(
                    "设置窗口右上角的「皮肤」按钮也能随时切换，整窗与顶部栏保持同色。",
                    details: "封面渐变跟随当前播放的专辑封面，刘海光是 Lyris 品牌渐变，系统玻璃呈现通透深色玻璃，纯黑最安静。"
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
}

enum DisplayLabel {
    static func tags(for display: DisplayDescriptor) -> String {
        var tags: [String] = []
        if display.notch != nil {
            tags.append("刘海屏")
        } else if display.isBuiltIn {
            tags.append("内建")
        }
        if display.hasMenuBar { tags.append("主屏") }
        tags.append("\(Int(display.frame.width))×\(Int(display.frame.height))")
        return tags.joined(separator: " · ")
    }
}

// MARK: - Desktop lyrics

private struct DesktopLyricsSettings: View {
    let model: AppModel

    @State private var showsMore = false

    var body: some View {
        @Bindable var preferences = model.preferences
        let appearance = preferences.appearance

        Form {
            Section {
                DesktopLyricsPreview(model: model)
                    .listRowInsets(EdgeInsets())
            } footer: {
                SettingsNote("预览会跟着下面的设置实时变化。")
            }

            Section {
                Picker("样式", selection: $preferences.appearance.background) {
                    ForEach(LyricsAppearance.Background.allCases) { background in
                        Text(background.title).tag(background)
                    }
                }
                .pickerStyle(.segmented)
                if appearance.background == .glass && !Self.hasLiquidGlass {
                    Text("液态玻璃需要 macOS 26，当前系统会用磨砂代替。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if appearance.background != .none {
                    LabeledContent("浓淡") {
                        BackgroundLevelSlider(
                            value: appearance.usesLevelSlider ? $preferences.appearance.frost : $preferences.appearance.backgroundOpacity,
                            range: appearance.usesLevelSlider ? 0...1 : 0.1...1
                        )
                    }
                }
                DisclosureGroup("更多调节", isExpanded: $showsMore) {
                    LabeledContent("整体不透明度") {
                        PercentSlider(value: $preferences.appearance.overallOpacity, range: LyricsAppearance.overallOpacityRange)
                    }
                    if appearance.usesLevelSlider {
                        Picker("玻璃深浅", selection: $preferences.appearance.shade) {
                            ForEach(LyricsAppearance.Shade.allCases) { shade in
                                Text(shade.title).tag(shade)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if appearance.background == .glass || appearance.background == .frosted || appearance.background == .solid {
                        Picker("色调", selection: $preferences.appearance.tint) {
                            ForEach(LyricsAppearance.ColorChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        }
                        if appearance.tint == .custom {
                            ColorPicker("色调颜色", selection: colorBinding(\.tintColor), supportsOpacity: false)
                        }
                    }
                }
            } header: {
                Text("背景")
            } footer: {
                SettingsNote(
                    "一根滑块管浓淡：左边通透的玻璃，右边实心磨砂。",
                    details: "液态玻璃滑到最左几乎只剩一圈边光，往右玻璃越来越实，最后三成再加一层色调；用的是系统的常规玻璃，不用「透明」款，因为它在浅色页面上自带一层灰。系统是深色模式时玻璃也是深色的，盖在白色网页上会显得灰；「更多调节」里把「玻璃深浅」改成浅色就好。磨砂往右材质变厚；封面渐变、刘海光和纯色管背景不透明度。「更多调节」里的整体不透明度连字带背景一起变淡，鼠标移上去恢复清晰，锁定（鼠标穿透）时一直变淡。"
                )
            }

            Section {
                LabeledContent("字号") {
                    HStack {
                        Slider(value: $preferences.appearance.fontSize, in: LyricsAppearance.fontSizeRange, step: 1)
                            .frame(width: 200)
                        Text("\(Int(appearance.fontSize)) pt")
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }
                LyricFontPicker(fontName: $preferences.lyricFontName)
                Picker("颜色", selection: $preferences.appearance.textColor) {
                    ForEach(LyricsAppearance.ColorChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                if appearance.textColor == .custom {
                    ColorPicker("文字颜色", selection: colorBinding(\.customTextColor), supportsOpacity: false)
                }
                Picker("第二行", selection: $preferences.appearance.secondLine) {
                    ForEach(LyricsAppearance.SecondLine.allCases) { line in
                        Text(line.title).tag(line)
                    }
                }
                .pickerStyle(.segmented)
                Picker("字重", selection: $preferences.appearance.fontWeight) {
                    ForEach(LyricsAppearance.FontWeight.allCases) { weight in
                        Text(weight.title).tag(weight)
                    }
                }
                .pickerStyle(.segmented)
                Picker("对齐", selection: $preferences.appearance.alignment) {
                    ForEach(LyricsAppearance.Alignment.allCases) { alignment in
                        Text(alignment.title).tag(alignment)
                    }
                }
                .pickerStyle(.segmented)
                Picker("防看不清", selection: $preferences.appearance.legibility) {
                    ForEach(LyricsAppearance.Legibility.allCases) { legibility in
                        Text(legibility.title).tag(legibility)
                    }
                }
                Toggle("显示歌名和歌手", isOn: $preferences.appearance.showsTrackInfo)
                Toggle("显示封面（贴着歌词）", isOn: $preferences.appearance.showsArtwork)
            } header: {
                Text("文字")
            } footer: {
                SettingsNote(
                    "「防看不清」管歌词在浅色窗口上的可读性。",
                    details: "「描边」给每个字加一圈细边，「衬底」在歌词后面垫一块半透明底。选「自动」时，无背景用描边，有背景用柔和阴影。"
                )
            }

            Section {
                Toggle("宽度跟着歌词长短变", isOn: $preferences.desktopFitsLyrics)
                LabeledContent(preferences.desktopFitsLyrics ? "最宽" : "宽度") {
                    Slider(value: $preferences.desktopLyricsWidth, in: LyricsAppearance.widthRange, step: 20)
                        .frame(width: 220)
                }
                Toggle("锁定位置，鼠标可以穿透", isOn: $preferences.desktopLyricsLocked)
                Toggle("拖动后松手，吸附到屏幕边缘或正中", isOn: $preferences.snapsToEdges)
                HStack {
                    Button("放回默认位置") { model.resetPlacements(for: .desktopLyrics) }
                    Button("恢复默认外观") { preferences.appearance = LyricsAppearance() }
                    Spacer()
                }
            } header: {
                Text("位置")
            } footer: {
                SettingsNote(
                    "在「显示」里把某块屏幕设成「桌面歌词」才会出现。",
                    details: "锁定后鼠标点不到它，可以在菜单栏或这里解锁。"
                )
            }
        }
        .settingsPage()
    }

    private static var hasLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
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

    var body: some View {
        HStack(spacing: 8) {
            Button { value = range.lowerBound } label: {
                Image(systemName: "rectangle.on.rectangle")
            }
            .help("最通透")
            .accessibilityLabel("最通透")
            Slider(value: $value, in: range)
                .frame(width: 170)
            Button { value = range.upperBound } label: {
                Image(systemName: "rectangle.fill.on.rectangle.fill")
            }
            .help("最实心")
            .accessibilityLabel("最实心")
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .frame(width: 40, alignment: .trailing)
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
        .accessibilityLabel("桌面歌词预览")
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
                Toggle("显示翻译（歌词自带双语时）", isOn: $preferences.showsTranslation)
                Toggle("唱到哪亮到哪", isOn: $preferences.sweepLyrics)
            } header: {
                Text("显示")
            } footer: {
                SettingsNote(
                    "正在唱的这句从左到右慢慢亮起来。",
                    details: "歌词窗、沉浸全屏、小卡片、灵动岛和桌面歌词都会用。LRC 歌词没有逐字时间，所以按这句大概要唱多久来推进：字多唱得久，句子后面有长间奏也不会拖慢。"
                )
            }

            Section {
                LabeledContent("调整") {
                    HStack {
                        Slider(value: $preferences.lyricOffset, in: -5...5, step: 0.1)
                            .frame(width: 200)
                        Text(OffsetFormatter.string(preferences.lyricOffset))
                            .monospacedDigit()
                            .frame(width: 86, alignment: .trailing)
                    }
                }
                Button("归零") { preferences.lyricOffset = 0 }
                    .disabled(preferences.lyricOffset == 0)
            } header: {
                Text("时间校准")
            } footer: {
                SettingsNote("歌词早了往「推后」调，晚了往「提前」调。对所有歌曲生效。")
            }

            Section {
                LabeledContent("缓存大小") {
                    Text(cacheBytes.map(Self.byteString) ?? "计算中…")
                }
                HStack {
                    Button("清空缓存") {
                        Task {
                            await model.lyrics.store.clearCache()
                            await refreshCacheSize()
                        }
                    }
                    Button("在访达中显示") {
                        let url = AppModel.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true)
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    Spacer()
                }
            } header: {
                Text("歌词缓存")
            } footer: {
                SettingsNote(
                    "只清从 LRCLIB 下载的歌词，导入的歌词和翻译存档不动。",
                    details: "清空后再听会重新下载。文件名是「歌名 - 歌手 [短哈希].json」，在访达里能直接认出是哪首。"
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

private struct TranslationSettings: View {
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

    var body: some View {
        @Bindable var preferences = model.preferences
        let engine = preferences.translationEngine

        Form {
            Section {
                Toggle("自动翻译外语歌词", isOn: $preferences.translationEnabled)
                Picker("翻译成", selection: $preferences.translationTarget) {
                    ForEach(TranslationTarget.all) { target in
                        Text(target.nativeName).tag(target.code)
                    }
                }
                Picker("翻译引擎", selection: $preferences.translationEngine) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                if let status = LyricsToolbarStatus.text(model.lyrics.translation) {
                    LabeledContent("当前歌曲") { Text(status).multilineTextAlignment(.trailing) }
                }
            } footer: {
                SettingsNote(
                    "先读本地存档，翻过的歌不再花钱。",
                    details: "翻过的歌不管当时用的哪种引擎，都直接读存档。关掉自动翻译只是不再产生新翻译，存档里有的照样显示。"
                )
            }

            Section {
                if TranslationTarget.baseLanguage(preferences.translationTarget) == "zh" {
                    let traditionalReader = ChineseScript.of(target: preferences.translationTarget) == .traditional
                    Toggle(traditionalReader ? "跳过简体中文" : "跳过繁体中文（含粤语）", isOn: $preferences.translationSkipsOtherChinese)
                }
                LabeledContent("这些语言不翻") {
                    Menu(TranslationLanguageChoice.summary(preferences.translationNeverLanguages)) {
                        ForEach(TranslationLanguageChoice.all.filter { $0.code != TranslationTarget.baseLanguage(preferences.translationTarget) }) { choice in
                            Toggle(choice.name, isOn: neverBinding(choice.code))
                        }
                        if !preferences.translationNeverLanguages.isEmpty {
                            Divider()
                            Button("全部清除") { preferences.translationNeverLanguages = [] }
                        }
                    }
                    .fixedSize()
                }
            } header: {
                Text("哪些歌要翻")
            } footer: {
                SettingsNote(
                    "和目标语言相同的歌、自带翻译的歌词不翻。",
                    details: "中文歌里夹着英文的也算中文。跳过的歌在歌词窗「…」里点「翻译这首」就能单独翻，之后这首一直翻，直到你点「这首恢复按语言设置」。"
                )
            }

            if engine == .system {
                systemSection
            } else {
                apiSection(engine)
                styleSection
            }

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
        .confirmationDialog("把全部翻译存档移到废纸篓？", isPresented: $confirmsClear) {
            Button("移到废纸篓", role: .destructive) {
                Task {
                    let moved = await model.lyrics.store.clearTranslations()
                    folderNote = moved.map { url in
                        url.pathComponents.contains(".Trash")
                            ? "存档已移到废纸篓。清错了可以在废纸篓里找到「\(url.lastPathComponent)」，选「放回原处」。"
                            : "存档已改名为「\(url.lastPathComponent)」，放在原来的位置旁边。"
                    }
                    await refreshArchiveStats()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("移走后，用 API 翻过的歌要重新付费才能再翻。清错了可以从废纸篓放回原处。")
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
    private func apiSection(_ engine: TranslationEngine) -> some View {
        @Bindable var preferences = model.preferences
        Section {
            if engine.compatibleProvider != nil {
                TextField("接口地址", text: baseURLBinding(for: engine), prompt: Text(engine.compatibleProvider?.baseURL ?? ""))
            }
            SecureField("API Key", text: $apiKey)
            LabeledContent("模型") {
                HStack(spacing: 6) {
                    TextField("模型", text: modelBinding(for: engine), prompt: Text(engine.defaultModel.isEmpty ? "必填" : engine.defaultModel))
                        .labelsHidden()
                    let models = preferences.translationModelLists[engine.rawValue] ?? []
                    Menu {
                        ForEach(models, id: \.self) { name in
                            Button {
                                modelBinding(for: engine).wrappedValue = name
                            } label: {
                                if name == preferences.model(for: engine) {
                                    Label(name, systemImage: "checkmark")
                                } else {
                                    Text(name)
                                }
                            }
                        }
                    } label: {
                        Label("从列表选", systemImage: "list.bullet")
                    }
                    .menuStyle(.button)
                    .fixedSize()
                    .disabled(models.isEmpty)
                    .help(models.isEmpty ? "先点「保存并测试」拿到可用模型" : "这个 Key 能用的 \(models.count) 个模型")
                }
            }
            HStack {
                Button("保存并测试") { saveKey(for: engine, thenTest: true) }
                Button("只测试") { test(engine) }
                    .disabled(isTesting)
                if let link = Self.consoleLink(for: engine) {
                    Link("去哪拿 Key", destination: link).settingsLink()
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
            }
            if SystemTranslator.isSupported {
                Toggle("先显示系统翻译，\(engine.shortName) 译好后替换", isOn: $preferences.translationTwoStage)
            }
        } header: {
            Text(engine.title)
        } footer: {
            SettingsNote("Key 存在钥匙串里。地址和模型留空用默认值。", details: Self.footer(for: engine))
        }
    }

    private var styleSection: some View {
        @Bindable var preferences = model.preferences
        return Section {
            Picker("翻译风格", selection: $preferences.translationStyle) {
                ForEach(TranslationStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)
            Text(Self.styleNote(preferences.translationStyle))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("解释一句") {
                Text("歌词窗里右键某一句 →「解释这一句」")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("风格和解释")
        } footer: {
            SettingsNote(
                "每种风格分开存档，换风格不会丢旧译文。",
                details: "换风格后当前这首按新风格翻一次（存档里有就不花钱）；以前翻过的歌照旧先读存档，想换风格就在歌词窗点「重新翻译」。解释用同一个模型，每句只付一次费，之后读存档。"
            )
        }
    }

    private static func styleNote(_ style: TranslationStyle) -> String {
        switch style {
        case .literal: "贴着原文逐句译，字面准确，适合对照学语言。"
        case .natural: "保留意思和情绪，读起来像中文歌词。默认。"
        case .poetic: "像能唱的中文歌词：讲节奏、句长接近原句，合适处押韵，会稍微放开字面。"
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

    @ViewBuilder
    private var systemSection: some View {
        Section {
            if SystemTranslator.isSupported {
                LabeledContent("状态") { Text("可用，离线翻译，不花钱") }
                #if canImport(Translation)
                if #available(macOS 15.0, *) {
                    TranslationDownloadButton(
                        sourceLanguage: model.lyrics.lyricsLanguage ?? "en",
                        targetLanguage: model.preferences.translationTarget
                    )
                }
                #endif
            } else {
                Text("系统翻译需要 macOS 26 或更新版本。当前系统可以改用上面任意一种 API。")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("系统翻译")
        } footer: {
            SettingsNote("离线、不花钱，逐句直译。", details: "用 macOS 自带的翻译，歌词味道一般。第一次用某种语言前要先下载语言包。")
        }
    }

    // MARK: Archive

    @ViewBuilder
    private var archiveSection: some View {
        let folder = model.preferences.translationFolder
        Section {
            LabeledContent("位置") {
                Text(folder.isEmpty ? "默认（Lyris 数据文件夹）" : (folder as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(folder.isEmpty ? Self.defaultArchiveFolder.path : folder)
            }
            HStack {
                Button("更改位置…") { chooseFolder() }
                Button("在访达中显示") {
                    Task {
                        let url = await model.lyrics.store.currentTranslationDirectory
                        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                if !folder.isEmpty {
                    Button("改回默认位置") { moveArchive(to: nil) }
                }
                Spacer()
            }
            if let folderNote {
                Text(folderNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("已存") {
                if let storedCount, let storedBytes {
                    Text("\(storedCount) 份译文 · \(ByteCountFormatter.string(fromByteCount: Int64(storedBytes), countStyle: .file))")
                } else {
                    Text("计算中…")
                }
            }
            HStack {
                Button("重新翻译当前歌曲") { model.lyrics.retranslate() }
                    .disabled(model.lyrics.document == nil)
                Button("移到废纸篓…", role: .destructive) { confirmsClear = true }
                Spacer()
            }
        } header: {
            Text("翻译存档")
        } footer: {
            SettingsNote(
                "翻好就存一份，再听直接读。",
                details: "文件名是「歌名 - 歌手 [语言·引擎·短哈希].json」，旧版的纯哈希文件照样能读，读到时自动改成新名字。想换个引擎重翻某首歌，播放它时点「重新翻译当前歌曲」。位置可以改到 iCloud 云盘，几台 Mac 共用一份存档；换位置时会把已有存档复制过去，原文件夹里的不动。"
            )
        }
    }

    private static var defaultArchiveFolder: URL {
        LyricsStore.defaultTranslationDirectory(in: AppModel.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择翻译存档的位置"
        panel.prompt = "用这个文件夹"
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
                model.preferences.translationFolder = url?.path ?? ""
                folderNote = copied > 0
                    ? "已把 \(copied) 份译文复制到新位置，原来的文件夹没动。"
                    : "已换到新位置。"
                model.lyrics.translationFolderChanged()
            } catch {
                folderNote = "换位置失败：\(error.localizedDescription)"
            }
            await refreshArchiveStats()
        }
    }

    private func refreshArchiveStats() async {
        storedBytes = await model.lyrics.store.translationsSize()
        storedCount = await model.lyrics.store.translationCount()
    }

    // MARK: Usage

    @ViewBuilder
    private var usageSection: some View {
        @Bindable var preferences = model.preferences
        let ledger = model.usage.ledger
        Section {
            if ledger.entries.isEmpty {
                Text("还没有用 API 翻译过歌。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ledger.entries) { entry in
                    UsageRow(model: model, entry: entry)
                }
                LabeledContent("合计") {
                    Text("\(ledger.totalSongs) 首 · 约 \(preferences.money(ledger.totalCost))")
                }
            }
            LabeledContent("存档命中") {
                Text("\(ledger.archiveHits) 次（0 消耗）")
            }
            // A spending stop, not something to manage day to day: songs
            // already translated, Chinese songs and skipped languages never
            // cost anything anyway.
            Toggle(isOn: $preferences.translationAPIPaused) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("暂时不用付费翻译")
                    Text("平时不用开：翻过的歌读存档，中文歌和设成不翻的语言本来就不花钱。打开后新歌也只用系统翻译。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Picker("显示货币", selection: $preferences.displayCurrency) {
                ForEach(Currency.allCases) { currency in
                    Text("\(currency.title) \(currency.symbol)").tag(currency)
                }
            }
            RatesRow(model: model)
            HStack {
                Menu("核对官方价格") {
                    ForEach(ModelPricing.pricePages, id: \.service) { page in
                        Button(page.service + " 价目页") { NSWorkspace.shared.open(page.url) }
                    }
                }
                .menuStyle(.button)
                .fixedSize()
                Spacer()
                Button("清零统计") { model.usage.reset() }
                    .disabled(ledger.entries.isEmpty && ledger.archiveHits == 0)
            }
        } header: {
            Text("用量和花费")
        } footer: {
            SettingsNote(
                "按官方价目估算，以账单为准。点单价可以改。",
                details: "内置单价 \(ModelPricing.checkedOn) 核对。DeepSeek 按白天高峰价算，夜间时段半价；Gemini 3.8 Flash 到 2026 年底是优惠价。点某个模型的单价可以改成你账单上的价格，也可以用人民币等货币填，只影响之后的统计。\n\n各家没有公开的「查价格」接口，网页改版又快，所以 Lyris 不自动联网抓价格：点「核对官方价格」打开价目页，对一下就行。花费按美元记账，换显示货币只换算显示，改汇率不会改动已有记录。"
            )
        }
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
            keyNote = "保存失败"
            noteKind = .failure
            return
        }
        keyNote = isEmpty ? "已删除" : "已保存"
        noteKind = .info
        model.lyrics.translationSettingsChanged()
        if thenTest, !isEmpty { test(engine) }
    }

    private func test(_ engine: TranslationEngine) {
        isTesting = true
        keyNote = "正在测试…"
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
                    keyNote = "连通（\(milliseconds) ms），但列表里没有可用的文字模型，模型名请手动填写。"
                } else if models.contains(current) {
                    keyNote = "连通（\(milliseconds) ms），可选 \(models.count) 个模型，现在用的是 \(current)。"
                } else {
                    keyNote = "连通（\(milliseconds) ms），可选 \(models.count) 个模型。现在填的 \(current) 不在列表里，点「从列表选」换一个。"
                }
            case .translated(let sample, let milliseconds):
                noteKind = .success
                keyNote = "连通（\(milliseconds) ms），试译一句：\(sample)。这家服务不提供模型列表，模型名请手动填写。"
            case .failed(let message):
                noteKind = .failure
                keyNote = "没连通：\(message)"
            }
        }
    }

    private static func consoleLink(for engine: TranslationEngine) -> URL? {
        switch engine {
        case .claude: URL(string: "https://platform.claude.com/")
        case .deepSeek: URL(string: "https://platform.deepseek.com/api_keys")
        case .qwen: URL(string: "https://www.alibabacloud.com/help/en/model-studio/get-api-key")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .system, .openAI: nil
        }
    }

    private static func footer(for engine: TranslationEngine) -> String {
        let common = "Key 存在钥匙串里。接口地址和模型留空就用默认值。"
        switch engine {
        case .claude:
            return "默认 \(AnthropicTranslator.defaultModel)，译得最好。翻歌词用 claude-haiku-5-5 也够，单价便宜约 40 倍，可以从列表里换。" + common
        case .deepSeek:
            return "默认 deepseek-flash，是 DeepSeek 现在的主力型号（官方价目表里已经没有 deepseek-chat）。Lyris 发请求时会自动关掉深度思考，不用另外设置。" + common
        case .qwen:
            return "默认地址是国际站（新加坡）；中国站的 Key 请把地址改成 \(CompatibleProvider.qwenChinaBaseURL)。默认模型 qwen-plus，Lyris 会自动关掉思考。" + common
        case .gemini:
            return "用 Google AI Studio 的 Key。默认 gemini-3.8-flash，Lyris 会把思考强度调到低。" + common
        case .openAI:
            return "OpenAI 或任何兼容它的服务，填对应的接口地址和模型名。" + common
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
                Text("\(entry.songs) 首 · \(costText)")
                Text("输入 \(UsageFormat.tokens(entry.inputTokens)) · 输出 \(UsageFormat.tokens(entry.outputTokens)) token")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.service) · \(entry.model)")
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
        if entry.unpricedSongs == entry.songs { return "单价未知" }
        let cost = "约 " + model.preferences.money(entry.cost)
        return entry.unpricedSongs > 0 ? cost + "（\(entry.unpricedSongs) 首没算）" : cost
    }

    private var priceText: String {
        guard let price = model.preferences.price(for: entry.model) else { return "设置单价" }
        return "单价 \(price.currency.format(price.inputPerMillion)) / \(price.currency.format(price.outputPerMillion)) 每百万 token"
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
            Picker("货币", selection: $currency) {
                ForEach(Currency.allCases) { currency in
                    Text(currency.symbol).tag(currency)
                }
            }
            .pickerStyle(.segmented)
            Text("\(currency.title) / 每百万 token").font(.caption).foregroundStyle(.secondary)
            LabeledContent("输入") { TextField("", text: $input).frame(width: 90) }
            LabeledContent("输出") { TextField("", text: $output).frame(width: 90) }
            HStack {
                Button("用内置价格") {
                    model.preferences.modelPrices[ModelPricing.normalized(modelName)] = nil
                    dismiss()
                }
                Spacer()
                Button("保存") {
                    if let inputPrice = Double(input), let outputPrice = Double(output) {
                        model.preferences.modelPrices[ModelPricing.normalized(modelName)] =
                            ModelPrice(inputPerMillion: inputPrice, outputPerMillion: outputPrice, currency: currency)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Double(input) == nil || Double(output) == nil)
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
        LabeledContent("汇率") {
            HStack(spacing: 6) {
                if currency == .usd {
                    Text("按美元记账，不用换算").foregroundStyle(.secondary)
                } else {
                    Text("1 $ = \(currency.symbol)\(UsageFormat.plain(preferences.exchangeRates.rate(for: currency)))")
                        .monospacedDigit()
                    Text("（\(preferences.exchangeRates.checkedOn)）")
                        .foregroundStyle(.secondary)
                }
                Button("修改") { edits = true }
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
            Text("1 美元换多少").font(.headline)
            ForEach(Self.editable) { currency in
                LabeledContent("\(currency.title) \(currency.symbol)") {
                    TextField("", text: binding(for: currency)).frame(width: 100)
                }
            }
            Text("默认是 \(ExchangeRates.defaults.checkedOn) 的参考汇率。改了只影响显示。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("恢复默认") {
                    model.preferences.exchangeRates = .defaults
                    dismiss()
                }
                Spacer()
                Button("保存") {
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
        LabeledContent("语言包") {
            Button("下载\(LanguageDetector.displayName(for: sourceLanguage))→\(LanguageDetector.displayName(for: targetLanguage))…") {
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
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Lyris")
                .font(.title.weight(.semibold))
            Text("版本 \(AppModel.version)")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("常驻菜单栏的 Spotify 和 Apple Music 歌词")
                .font(.callout)
            VStack(spacing: 6) {
                Link("GitHub 项目主页", destination: URL(string: "https://github.com/YIFO98/Lyris")!).settingsLink()
                Link("歌词来自 LRCLIB", destination: URL(string: "https://lrclib.net")!).settingsLink()
            }
            .font(.callout)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }
}

/// Languages offered in "这些语言不翻".
struct TranslationLanguageChoice: Identifiable {
    let code: String
    let name: String
    var id: String { code }

    static let all: [TranslationLanguageChoice] = [
        .init(code: "en", name: "英语"),
        .init(code: "ja", name: "日语"),
        .init(code: "ko", name: "韩语"),
        .init(code: "fr", name: "法语"),
        .init(code: "de", name: "德语"),
        .init(code: "es", name: "西班牙语"),
        .init(code: "it", name: "意大利语"),
        .init(code: "pt", name: "葡萄牙语"),
        .init(code: "ru", name: "俄语"),
        .init(code: "th", name: "泰语"),
        .init(code: "vi", name: "越南语"),
        .init(code: "id", name: "印尼语"),
    ]

    static func name(for code: String) -> String {
        all.first { $0.code == code }?.name ?? code
    }

    static func summary(_ codes: [String]) -> String {
        guard !codes.isEmpty else { return "都翻" }
        let names = all.filter { codes.contains($0.code) }.map(\.name)
        return names.count <= 3 ? names.joined(separator: "、") : "\(names.prefix(2).joined(separator: "、")) 等 \(names.count) 种"
    }
}
