import AppKit
import LyrisKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif

struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettings(model: model)
                .tabItem { Label("通用", systemImage: "gearshape") }
            DisplaySettings(model: model)
                .tabItem { Label("显示", systemImage: "display.2") }
            DesktopLyricsSettings(model: model)
                .tabItem { Label("桌面歌词", systemImage: "text.bubble") }
            LyricsSettings(model: model)
                .tabItem { Label("歌词", systemImage: "quote.bubble") }
            TranslationSettings(model: model)
                .tabItem { Label("翻译", systemImage: "character.bubble") }
            AboutSettings()
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(width: 580, height: 580)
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
                LabeledContent("状态") {
                    Label(statusText, systemImage: statusSymbol)
                        .foregroundStyle(model.player.status == .ready ? .green : .secondary)
                }
                HStack {
                    Button("打开自动化权限设置") { SystemSettings.openAutomation() }
                    Button("重新检查") { model.player.refresh() }
                    Spacer()
                }
            } header: {
                Text("Spotify")
            } footer: {
                Text("歌曲和播放进度通过 macOS 的「自动化」权限从本机 Spotify 读取，不经过网络，所以歌词同步不受下面的登录影响。")
            }

            SpotifyAccountSection(model: model)
        }
        .formStyle(.grouped)
        .onAppear {
            launchAtLogin = LaunchAtLogin.isEnabled
            needsApproval = LaunchAtLogin.needsApproval
        }
    }

    private var statusText: String {
        switch model.player.status {
        case .starting: "正在连接…"
        case .notInstalled: "没有安装 Spotify"
        case .notRunning: "Spotify 没有在运行"
        case .needsPermission: "还没有授权"
        case .ready: "已连接"
        case .failed(let message): message
        }
    }

    private var statusSymbol: String {
        switch model.player.status {
        case .ready: "checkmark.circle.fill"
        case .needsPermission: "lock"
        case .failed, .notInstalled: "exclamationmark.triangle"
        default: "circle.dotted"
        }
    }
}

/// Optional sign-in for saving songs to Liked Songs.
private struct SpotifyAccountSection: View {
    let model: AppModel
    @State private var showsSteps = false
    @State private var copied = false

    var body: some View {
        @Bindable var preferences = model.preferences
        let account = model.spotify
        let hasClientID = !preferences.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        Section {
            LabeledContent("状态") {
                Text(statusText(account.state))
                    .foregroundStyle(statusIsError(account.state) ? .red : .secondary)
                    .multilineTextAlignment(.trailing)
            }
            TextField("Client ID", text: $preferences.spotifyClientID, prompt: Text("粘贴你自己的 Client ID"))
                .disabled(account.isSignedIn || account.state == .signingIn)
            HStack {
                switch account.state {
                case .signedIn:
                    Button("退出登录") { account.signOut() }
                case .signingIn:
                    Button("取消") { account.cancelSignIn() }
                    ProgressView().controlSize(.small)
                    Text("在浏览器里完成登录…").foregroundStyle(.secondary)
                default:
                    Button(account.state == .expired ? "重新登录 Spotify" : "登录 Spotify") { account.signIn() }
                        .disabled(!hasClientID)
                }
                Spacer()
                Link("开发者后台", destination: URL(string: "https://developer.spotify.com/dashboard")!)
            }
            DisclosureGroup("第一次用：怎么拿 Client ID", isExpanded: $showsSteps) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 点右上方「开发者后台」，用你的 Spotify 账号登录。创建应用的账号需要 Premium。")
                    Text("2. 点 Create app（创建应用），名字随便填（比如 Lyris）。Redirect URIs 填下面这一行，一字不差；如果要选用到哪些 API，勾 Web API。同意条款后保存。")
                    HStack {
                        Text(SpotifyAuth.redirectURI)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                        Button(copied ? "已复制" : "复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(SpotifyAuth.redirectURI, forType: .string)
                            copied = true
                        }
                        .controlSize(.small)
                    }
                    Text("3. 在应用页面找到 Client ID，复制粘贴到上面，再点「登录 Spotify」，浏览器里点同意。")
                    Text("开发模式的应用最多给 5 个账号用，只给自己用不受影响。")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.top, 4)
            }
        } header: {
            Text("Spotify 账号（可选）")
        } footer: {
            Text("登录后，灵动岛、小卡片、桌面歌词会多一个 ♡，点一下就加进「喜欢的歌曲」。只申请读写歌曲收藏的权限，登录凭证存在钥匙串里。Spotify 规定登录 6 个月后要重新登录一次。")
        }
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
                Picker("默认样式", selection: $preferences.defaultStyle) {
                    ForEach(OverlayStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                Toggle("在全屏应用上方也显示", isOn: $preferences.showsOverFullScreenApps)
            } header: {
                Text("每块屏幕（共 \(displays.count) 块）")
            } footer: {
                Text("每块屏幕各显示一份，样式按显示器记住，拔掉再接上会自动恢复。没单独选过的屏幕用默认样式。")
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
            } header: {
                Text("灵动岛")
            } footer: {
                Text("收起时显示两行：歌词和翻译（没有翻译时是下一句），太长的句子会慢慢滚过去。没有刘海的屏幕上，灵动岛挂在菜单栏正中。")
            }

            Section {
                LabeledContent("位置") {
                    Button("放回右上角") { model.resetPlacements(for: .card) }
                }
            } header: {
                Text("小卡片")
            } footer: {
                Text("卡片可以拖到屏幕任意位置，每块屏幕各记各的。背景跟「桌面歌词」里的背景设置一致。")
            }
        }
        .formStyle(.grouped)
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

    var body: some View {
        @Bindable var preferences = model.preferences
        let appearance = preferences.appearance

        Form {
            Section {
                DesktopLyricsPreview(model: model)
                    .listRowInsets(EdgeInsets())
            } footer: {
                Text("预览会跟着下面的设置实时变化。")
            }

            Section("背景") {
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
                    LabeledContent("不透明度") {
                        PercentSlider(value: $preferences.appearance.backgroundOpacity, range: 0.1...1)
                    }
                    if appearance.background == .glass || appearance.background == .frosted {
                        LabeledContent(appearance.background == .glass ? "玻璃" : "磨砂程度") {
                            HStack(spacing: 8) {
                                Text("通透").font(.caption).foregroundStyle(.secondary)
                                Slider(value: $preferences.appearance.frost, in: 0...1)
                                    .frame(width: 160)
                                Text("磨砂").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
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

            Section("文字") {
                LabeledContent("字号") {
                    HStack {
                        Slider(value: $preferences.appearance.fontSize, in: LyricsAppearance.fontSizeRange, step: 1)
                            .frame(width: 200)
                        Text("\(Int(appearance.fontSize)) pt")
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }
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
                Picker("对齐", selection: $preferences.appearance.alignment) {
                    ForEach(LyricsAppearance.Alignment.allCases) { alignment in
                        Text(alignment.title).tag(alignment)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("文字阴影", isOn: $preferences.appearance.shadow)
                Toggle("唱到哪亮到哪（卡拉 OK 效果）", isOn: $preferences.appearance.karaoke)
                Toggle("显示封面", isOn: $preferences.appearance.showsArtwork)
            }

            Section {
                LabeledContent("宽度") {
                    Slider(value: $preferences.desktopLyricsWidth, in: LyricsAppearance.widthRange, step: 20)
                        .frame(width: 220)
                }
                Toggle("锁定位置，鼠标可以穿透", isOn: $preferences.desktopLyricsLocked)
                HStack {
                    Button("放回默认位置") { model.resetPlacements(for: .desktopLyrics) }
                    Button("恢复默认外观") { preferences.appearance = LyricsAppearance() }
                    Spacer()
                }
            } header: {
                Text("位置")
            } footer: {
                Text("在「显示」里把某块屏幕设成「桌面歌词」才会出现。锁定后鼠标点不到它，可以在菜单栏或这里解锁。卡拉 OK 效果按整句时长平均推进，不是逐字时间。")
            }
        }
        .formStyle(.grouped)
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
                progress: 0.45,
                lineID: 0
            )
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
            Section("显示") {
                Toggle("显示翻译（歌词自带双语时）", isOn: $preferences.showsTranslation)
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
                Text("歌词比歌声早就往「推后」调，比歌声晚就往「提前」调。对所有歌曲生效。")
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
                Text("缓存的是从 LRCLIB 下载的歌词，清空后会重新下载。你导入的 LRC 歌词和翻译结果单独保存，不会被清掉。")
            }
        }
        .formStyle(.grouped)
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

    @State private var apiKey = ""
    @State private var keyNote: String?
    @State private var testFailed = false
    @State private var isTesting = false
    @State private var storedBytes: Int?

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
                Picker("翻译方式", selection: $preferences.translationEngine) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                if let status = LyricsToolbarStatus.text(model.lyrics.translation) {
                    LabeledContent("当前歌曲") { Text(status).multilineTextAlignment(.trailing) }
                }
            } footer: {
                Text("一拿到歌词就整首一起翻，译文挂在原句的时间上，跟着歌词一起走。中文歌和自带翻译的歌词不再翻。翻过的歌存在本地，再听不重复翻。")
            }

            if engine == .system {
                systemSection
            } else {
                Section {
                    if engine.compatibleProvider != nil {
                        TextField("接口地址", text: baseURLBinding(for: engine), prompt: Text(engine.compatibleProvider?.baseURL ?? ""))
                    }
                    SecureField("API Key", text: $apiKey)
                    HStack {
                        Button("保存并测试") { saveKey(for: engine, thenTest: true) }
                        Button("只测试") { test(engine) }
                            .disabled(isTesting)
                        if let link = Self.consoleLink(for: engine) {
                            Link("去哪拿 Key", destination: link)
                        }
                        Spacer()
                        if isTesting { ProgressView().controlSize(.small) }
                    }
                    if let keyNote {
                        Text(keyNote)
                            .font(.callout)
                            .foregroundStyle(testFailed ? .red : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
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
                } header: {
                    Text(engine.title)
                } footer: {
                    Text(Self.footer(for: engine))
                }
            }

            Section("已存的翻译") {
                LabeledContent("占用") {
                    Text(storedBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "计算中…")
                }
                HStack {
                    Button("重新翻译当前歌曲") { model.lyrics.retranslate() }
                        .disabled(model.lyrics.document == nil)
                    Button("清空已存的翻译") {
                        Task {
                            await model.lyrics.store.clearTranslations()
                            storedBytes = await model.lyrics.store.translationsSize()
                        }
                    }
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { loadKey(for: engine) }
        .task { storedBytes = await model.lyrics.store.translationsSize() }
        .onChange(of: preferences.translationEnabled) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationTarget) { _, _ in model.lyrics.targetLanguageChanged() }
        .onChange(of: preferences.translationEngine) { _, newEngine in
            loadKey(for: newEngine)
            model.lyrics.translationSettingsChanged()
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
            Text("用 macOS 自带的翻译，逐句直译，歌词味道一般。第一次用某种语言前要先下载语言包。")
        }
    }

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
        testFailed = false
        apiKey = engine.keychainAccount.flatMap(KeychainStore.read) ?? ""
    }

    private func saveKey(for engine: TranslationEngine, thenTest: Bool) {
        guard let account = engine.keychainAccount else { return }
        let isEmpty = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard KeychainStore.save(apiKey, for: account) else {
            keyNote = "保存失败"
            testFailed = true
            return
        }
        testFailed = false
        keyNote = isEmpty ? "已删除" : "已保存"
        model.lyrics.translationSettingsChanged()
        if thenTest, !isEmpty { test(engine) }
    }

    private func test(_ engine: TranslationEngine) {
        isTesting = true
        keyNote = "正在测试…"
        testFailed = false
        let key = apiKey
        Task {
            let outcome = await ConnectionTest.run(engine: engine, apiKey: key, preferences: model.preferences)
            isTesting = false
            guard model.preferences.translationEngine == engine else { return }
            switch outcome {
            case .models(let models):
                model.preferences.translationModelLists[engine.rawValue] = models
                testFailed = false
                let current = model.preferences.model(for: engine)
                if models.isEmpty {
                    keyNote = "连通了，但列表里没有可用的文字模型，模型名请手动填写。"
                } else if models.contains(current) {
                    keyNote = "连通了，可选 \(models.count) 个模型。现在用的是 \(current)。"
                } else {
                    keyNote = "连通了，可选 \(models.count) 个模型。现在填的 \(current) 不在列表里，点「从列表选」换一个。"
                }
            case .translated(let sample):
                testFailed = false
                keyNote = "连通了，试译一句：\(sample)。这家服务不提供模型列表，模型名请手动填写。"
            case .failed(let message):
                testFailed = true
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
        let common = "Key 存在钥匙串里，按用量付费。出错或没网时自动改用系统翻译。接口地址和模型留空就用默认值。"
        switch engine {
        case .claude:
            return "默认 \(AnthropicTranslator.defaultModel) 译得最好；想省钱可以从列表里换成 Haiku。" + common
        case .deepSeek:
            return "默认 deepseek-flash，翻译时关掉深度思考，更快更省。" + common
        case .qwen:
            return "默认地址是国际站（新加坡）。中国站的 Key 请把地址改成 \(CompatibleProvider.qwenChinaBaseURL)。默认模型 qwen-plus，翻译时关掉思考。" + common
        case .gemini:
            return "用 Google AI Studio 的 Key。默认 gemini-3.8-flash，思考强度设为低。" + common
        case .openAI:
            return "OpenAI 或任何兼容它的服务，填对应的接口地址和模型名。" + common
        case .system:
            return ""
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
            Text("常驻菜单栏的 Spotify 歌词")
                .font(.callout)
            VStack(spacing: 6) {
                Link("GitHub 项目主页", destination: URL(string: "https://github.com/YIFO98/Lyris")!)
                Link("歌词来自 LRCLIB", destination: URL(string: "https://lrclib.net")!)
            }
            .font(.callout)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding()
    }
}
