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
            LyricsSettings(model: model)
                .tabItem { Label("歌词", systemImage: "quote.bubble") }
            TranslationSettings(model: model)
                .tabItem { Label("翻译", systemImage: "character.bubble") }
            AboutSettings()
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(width: 540, height: 470)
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
                Text("Lyris 通过 macOS 的「自动化」权限读取本机 Spotify 正在播放的歌曲，不需要登录 Spotify 账号，也不联网读取你的账号数据。")
            }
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

// MARK: - Display

private struct DisplaySettings: View {
    let model: AppModel

    var body: some View {
        @Bindable var preferences = model.preferences
        let displays = model.displays.displays
        let current = DisplayResolver.display(for: preferences.displayPreference, among: displays)

        Form {
            Section {
                Picker("显示方式", selection: $preferences.presentationStyle) {
                    ForEach(PresentationStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                Text(preferences.presentationStyle.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("显示在", selection: displaySelection) {
                    Text("自动").tag(DisplayPreference.automatic)
                    Divider()
                    ForEach(displays, id: \.id) { display in
                        Text(Self.label(for: display))
                            .tag(DisplayPreference.specific(id: display.id, name: display.name))
                    }
                    if let name = disconnectedDisplayName {
                        Text("\(name)（未连接）").tag(preferences.displayPreference)
                    }
                }
                if let current {
                    LabeledContent("现在显示在") {
                        Text(Self.label(for: current))
                    }
                }
                Toggle("在全屏应用上方也显示", isOn: $preferences.showsOverFullScreenApps)
            } header: {
                Text("显示器")
            } footer: {
                Text("「自动」优先用带刘海的内建屏，其次是内建屏，再其次是有菜单栏的屏幕。指定的显示器断开后会暂时回到自动，重新接上后自动回来。")
            }

            Section("灵动岛") {
                Picker("展开方式", selection: $preferences.islandTrigger) {
                    ForEach(IslandTrigger.allCases) { trigger in
                        Text(trigger.title).tag(trigger)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("悬浮歌词") {
                Toggle("锁定位置，鼠标可以穿透", isOn: $preferences.floatingClickThrough)
                LabeledContent("宽度") {
                    Slider(
                        value: $preferences.floatingWidth,
                        in: Double(FloatingLayout.minimumWidth)...Double(FloatingLayout.maximumWidth),
                        step: 20
                    )
                    .frame(width: 220)
                }
                LabeledContent("位置") {
                    Button("放回默认位置") { model.resetFloatingPosition() }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The stored preference can carry an old display ID; select the
    /// connected display it resolves to instead.
    private var displaySelection: Binding<DisplayPreference> {
        Binding {
            let preference = model.preferences.displayPreference
            guard case .specific(let id, let name) = preference else { return preference }
            let displays = model.displays.displays
            if let match = displays.first(where: { $0.id == id }) ?? displays.first(where: { $0.name == name }) {
                return .specific(id: match.id, name: match.name)
            }
            return preference
        } set: { newValue in
            model.preferences.displayPreference = newValue
        }
    }

    /// Name of the chosen display while it is disconnected.
    private var disconnectedDisplayName: String? {
        guard case .specific(let id, let name) = model.preferences.displayPreference else { return nil }
        let connected = model.displays.displays.contains { $0.id == id || $0.name == name }
        return connected ? nil : name
    }

    private static func label(for display: DisplayDescriptor) -> String {
        var tags: [String] = []
        if display.notch != nil {
            tags.append("刘海屏")
        } else if display.isBuiltIn {
            tags.append("内建")
        }
        if display.hasMenuBar { tags.append("主屏") }
        let size = "\(Int(display.frame.width))×\(Int(display.frame.height))"
        tags.append(size)
        return "\(display.name)（\(tags.joined(separator: "，"))）"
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

    @State private var claudeKey = ""
    @State private var openAIKey = ""
    @State private var keyNote: String?
    @State private var storedBytes: Int?

    var body: some View {
        @Bindable var preferences = model.preferences

        Form {
            Section {
                Toggle("把外语歌词自动翻译成简体中文", isOn: $preferences.translationEnabled)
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

            switch preferences.translationEngine {
            case .system:
                systemSection
            case .claude:
                Section {
                    SecureField("API Key", text: $claudeKey, prompt: Text("sk-ant-…"))
                    TextField("模型", text: $preferences.claudeModel, prompt: Text(AnthropicTranslator.defaultModel))
                    HStack {
                        Button("保存 Key") { save(claudeKey, for: .claude) }
                        Link("打开 Claude Console", destination: URL(string: "https://platform.claude.com/")!)
                        Spacer()
                        if let keyNote { Text(keyNote).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("Claude")
                } footer: {
                    Text("Key 存在钥匙串里，按用量付费。默认模型 \(AnthropicTranslator.defaultModel) 译得最好；想省钱可以改成 claude-haiku-5-5。出错或没网时自动改用系统翻译。")
                }
            case .openAI:
                Section {
                    TextField("接口地址", text: $preferences.openAIBaseURL, prompt: Text(OpenAICompatibleTranslator.defaultBaseURL))
                    SecureField("API Key", text: $openAIKey)
                    TextField("模型", text: $preferences.openAIModel, prompt: Text("必填，填服务商给的模型名"))
                    HStack {
                        Button("保存 Key") { save(openAIKey, for: .openAI) }
                        Spacer()
                        if let keyNote { Text(keyNote).foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("OpenAI 兼容接口")
                } footer: {
                    Text("OpenAI 或兼容它的服务都可以，填对应的接口地址。Key 存在钥匙串里，按用量付费。出错或没网时自动改用系统翻译。")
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
        .onAppear {
            claudeKey = KeychainStore.read(.claude) ?? ""
            openAIKey = KeychainStore.read(.openAI) ?? ""
        }
        .task { storedBytes = await model.lyrics.store.translationsSize() }
        .onChange(of: preferences.translationEnabled) { _, _ in model.lyrics.translationSettingsChanged() }
        .onChange(of: preferences.translationEngine) { _, _ in
            keyNote = nil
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
                    TranslationDownloadButton(sourceLanguage: model.lyrics.lyricsLanguage ?? "en")
                }
                #endif
            } else {
                Text("系统翻译需要 macOS 26 或更新版本。当前系统可以改用 Claude 或 OpenAI 兼容 API。")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("系统翻译")
        } footer: {
            Text("用 macOS 自带的翻译，逐句直译，歌词味道一般。第一次用某种语言前要先下载语言包。")
        }
    }

    private func save(_ key: String, for account: KeychainStore.Account) {
        keyNote = KeychainStore.save(key, for: account)
            ? (key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "已删除" : "已保存")
            : "保存失败"
        model.lyrics.translationSettingsChanged()
    }
}

#if canImport(Translation)
/// Asks macOS to download the language pair for the current song.
@available(macOS 15.0, *)
private struct TranslationDownloadButton: View {
    let sourceLanguage: String
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        LabeledContent("语言包") {
            Button("下载\(LanguageDetector.displayName(for: sourceLanguage))→简体中文…") {
                if configuration == nil {
                    configuration = TranslationSession.Configuration(
                        source: Locale.Language(identifier: sourceLanguage),
                        target: Locale.Language(identifier: LyricsController.targetLanguage)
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
