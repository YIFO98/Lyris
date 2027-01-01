import AppKit
import Foundation
import LyrisKit
import SwiftUI
import UniformTypeIdentifiers

/// Portable JSON snapshot of user preferences, with modular opt-in sections
/// so appearance, layout/shortcuts, translation settings, and API keys can
/// be exported or imported independently.
struct ConfigurationBackup: Codable {
    struct AppearanceSection: Codable {
        var appearance: LyricsAppearance
        var cardAppearance: CardAppearance
        var islandBackdrop: String
        var islandNotchMode: String
        var popupStyle: String
        var popupBackdrop: Double
        var settingsStyle: String
        var settingsBackdrop: Double
        var lyricFontName: String
        var desktopLyricsWidth: Double
        var desktopFitsLyrics: Bool
        var islandSize: String
        var islandFitsLyrics: Bool
        /// Width and height of the card's panel. Backups made by 2.0.0
        /// do not have it, so optional, like the two lookups below.
        var cardSize: [Double]?
        var islandCompactHeart: String?
        var prismLensMotion: Bool?
    }

    struct DisplayAndControlsSection: Codable {
        var defaultStyle: String
        var displayRules: [DisplayStyleRule]
        var placements: [OverlayPlacement]
        var showsOverFullScreenApps: Bool
        var styleSwitchEverywhere: Bool
        var islandTrigger: String
        var islandDodgesMenuBar: Bool?
        var snapsToEdges: Bool
        var desktopLyricsLocked: Bool
        var showsMenuBarLyrics: Bool
        var menuBarLyricsWidth: Double
        var menuBarLyricsContent: String?
        var hotkeysEnabled: Bool
        var hotkeys: [HotkeyAction: KeyCombo]
        var scrollAdjustsVolume: Bool
        var autoHideEnabled: Bool
        var watchedApps: [WatchedApp]
        var playerSource: String
        var showsTranslation: Bool
        var sweepLyrics: Bool
        var lyricOffset: Double
        /// Legacy fields read only from older backups when `onlineLookupAndHistory`
        /// is explicitly ticked on import; never written into new layout backups
        /// and never applied under `displayAndControls`.
        var findsLyricsByOtherName: Bool?
        var findsLyricsFromSupplementalSources: Bool?
        var findsMusicArtworkOnline: Bool?
        var recordsListeningHistory: Bool?
    }

    struct OnlineLookupAndHistorySection: Codable {
        var findsLyricsByOtherName: Bool?
        var findsLyricsFromSupplementalSources: Bool?
        var findsMusicArtworkOnline: Bool?
        var recordsListeningHistory: Bool?
    }

    struct TranslationSection: Codable {
        var translationEnabled: Bool
        var translationTarget: String
        var translationEngine: String
        var translationStyle: String
        var translationModels: [String: String]
        var translationBaseURLs: [String: String]
        var translationTwoStage: Bool
        var translationSkipsOtherChinese: Bool
        var translationNeverLanguages: [String]
        var organizesArchiveByArtist: Bool
        var modelPrices: [String: ModelPrice]
        var displayCurrency: String
        var exchangeRates: ExchangeRates
    }

    struct CredentialsSection: Codable {
        var spotifyClientID: String?
        var apiKeys: [String: String]
    }

    struct Selection: Equatable {
        var appearance = true
        var displayAndControls = true
        var translation = true
        /// Off by default on both export and import so restoring layout/skins
        /// never silently enables third-party lookups or local history recording.
        var onlineLookupAndHistory = false
        /// Off by default so secrets are never exported by accident.
        var credentials = false
        /// Custom translation endpoints in the backup. The import sheet turns
        /// this off when the backup would point a provider somewhere new,
        /// because the keychain API key is sent to that address.
        var endpoints = true

        var isEmpty: Bool {
            !appearance && !displayAndControls && !translation && !onlineLookupAndHistory && !credentials
        }
    }

    static let currentFormatVersion = 2

    private static let credentialAccounts: [KeychainStore.Account] = [
        .claude, .deepSeek, .qwen, .gemini, .openAI, .custom,
    ]

    var formatVersion: Int = Self.currentFormatVersion
    var appVersion: String
    var exportedAt: String
    var appearance: AppearanceSection?
    var displayAndControls: DisplayAndControlsSection?
    var translation: TranslationSection?
    var onlineLookupAndHistory: OnlineLookupAndHistorySection?
    var credentials: CredentialsSection?

    var effectiveOnlineLookupAndHistory: OnlineLookupAndHistorySection? {
        if let onlineLookupAndHistory { return onlineLookupAndHistory }
        guard let legacy = displayAndControls,
              legacy.findsLyricsByOtherName != nil
                || legacy.findsLyricsFromSupplementalSources != nil
                || legacy.findsMusicArtworkOnline != nil
                || legacy.recordsListeningHistory != nil else {
            return nil
        }
        return OnlineLookupAndHistorySection(
            findsLyricsByOtherName: legacy.findsLyricsByOtherName,
            findsLyricsFromSupplementalSources: legacy.findsLyricsFromSupplementalSources,
            findsMusicArtworkOnline: legacy.findsMusicArtworkOnline,
            recordsListeningHistory: legacy.recordsListeningHistory
        )
    }

    @MainActor
    static func capture(from model: AppModel, selection: Selection) -> ConfigurationBackup {
        let prefs = model.preferences
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        var backup = ConfigurationBackup(
            appVersion: AppModel.version,
            exportedAt: formatter.string(from: Date())
        )

        if selection.appearance {
            backup.appearance = AppearanceSection(
                appearance: prefs.appearance,
                cardAppearance: prefs.cardAppearance,
                islandBackdrop: prefs.islandBackdrop.rawValue,
                islandNotchMode: prefs.islandNotchMode.rawValue,
                popupStyle: prefs.popupStyle.rawValue,
                popupBackdrop: prefs.popupBackdrop,
                settingsStyle: prefs.settingsStyle.rawValue,
                settingsBackdrop: prefs.settingsBackdrop,
                lyricFontName: prefs.lyricFontName,
                desktopLyricsWidth: prefs.desktopLyricsWidth,
                desktopFitsLyrics: prefs.desktopFitsLyrics,
                islandSize: prefs.islandSize.rawValue,
                islandFitsLyrics: prefs.islandFitsLyrics,
                cardSize: [Double(prefs.cardSize.width), Double(prefs.cardSize.height)],
                islandCompactHeart: prefs.islandCompactHeart.rawValue,
                prismLensMotion: prefs.prismLensMotion
            )
        }

        if selection.displayAndControls {
            backup.displayAndControls = DisplayAndControlsSection(
                defaultStyle: prefs.defaultStyle.rawValue,
                displayRules: prefs.displayRules,
                placements: prefs.placements,
                showsOverFullScreenApps: prefs.showsOverFullScreenApps,
                styleSwitchEverywhere: prefs.styleSwitchEverywhere,
                islandTrigger: prefs.islandTrigger.rawValue,
                islandDodgesMenuBar: prefs.islandDodgesMenuBar,
                snapsToEdges: prefs.snapsToEdges,
                desktopLyricsLocked: prefs.desktopLyricsLocked,
                showsMenuBarLyrics: prefs.showsMenuBarLyrics,
                menuBarLyricsWidth: prefs.menuBarLyricsWidth,
                menuBarLyricsContent: prefs.menuBarLyricsContent.rawValue,
                hotkeysEnabled: prefs.hotkeysEnabled,
                hotkeys: prefs.hotkeys,
                scrollAdjustsVolume: prefs.scrollAdjustsVolume,
                autoHideEnabled: prefs.autoHideEnabled,
                watchedApps: prefs.watchedApps,
                playerSource: prefs.playerSource.rawValue,
                showsTranslation: prefs.showsTranslation,
                sweepLyrics: prefs.sweepLyrics,
                lyricOffset: prefs.lyricOffset
            )
        }

        if selection.onlineLookupAndHistory {
            backup.onlineLookupAndHistory = OnlineLookupAndHistorySection(
                findsLyricsByOtherName: prefs.findsLyricsByOtherName,
                findsLyricsFromSupplementalSources: PublicBuildPolicy.allowsSupplementalKugouLyrics
                    ? prefs.findsLyricsFromSupplementalSources
                    : false,
                findsMusicArtworkOnline: PublicBuildPolicy.allowsAppleCatalogueArtwork
                    ? prefs.findsMusicArtworkOnline
                    : false,
                recordsListeningHistory: prefs.recordsListeningHistory
            )
        }

        if selection.translation {
            backup.translation = TranslationSection(
                translationEnabled: prefs.translationEnabled,
                translationTarget: prefs.translationTarget,
                translationEngine: prefs.translationEngine.rawValue,
                translationStyle: prefs.translationStyle.rawValue,
                translationModels: prefs.translationModels,
                translationBaseURLs: prefs.translationBaseURLs,
                translationTwoStage: prefs.translationTwoStage,
                translationSkipsOtherChinese: prefs.translationSkipsOtherChinese,
                translationNeverLanguages: prefs.translationNeverLanguages,
                organizesArchiveByArtist: prefs.organizesArchiveByArtist,
                modelPrices: prefs.modelPrices,
                displayCurrency: prefs.displayCurrency.rawValue,
                exchangeRates: prefs.exchangeRates
            )
        }

        if selection.credentials {
            var keys: [String: String] = [:]
            for account in credentialAccounts {
                if let value = KeychainStore.read(account), !value.isEmpty {
                    keys[account.rawValue] = value
                }
            }
            let clientID = prefs.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            backup.credentials = CredentialsSection(
                spotifyClientID: clientID.isEmpty ? nil : clientID,
                apiKeys: keys
            )
        }

        return backup
    }

    @MainActor
    func apply(to model: AppModel, selection: Selection) -> [String] {
        let prefs = model.preferences
        var applied: [String] = []

        if selection.appearance, let section = appearance {
            prefs.appearance = section.appearance
            prefs.cardAppearance = section.cardAppearance
            if let value = IslandBackdropStyle(stored: section.islandBackdrop) {
                prefs.islandBackdrop = value
            }
            if let value = IslandNotchMode(stored: section.islandNotchMode) {
                prefs.islandNotchMode = value
            }
            if let value = PopupStyle(stored: section.popupStyle) {
                prefs.popupStyle = value
            }
            prefs.popupBackdrop = min(max(section.popupBackdrop, 0.15), 1)
            if let value = PopupStyle(stored: section.settingsStyle) {
                prefs.settingsStyle = value
            }
            prefs.settingsBackdrop = min(max(section.settingsBackdrop, 0.15), 1)
            prefs.lyricFontName = section.lyricFontName
            prefs.desktopLyricsWidth = min(max(section.desktopLyricsWidth, LyricsAppearance.widthRange.lowerBound), LyricsAppearance.widthRange.upperBound)
            prefs.desktopFitsLyrics = section.desktopFitsLyrics
            if let value = IslandSize(rawValue: section.islandSize) {
                prefs.islandSize = value
            }
            prefs.islandFitsLyrics = section.islandFitsLyrics
            if let size = section.cardSize, size.count == 2, size.allSatisfy(\.isFinite) {
                prefs.cardSize = CardGeometry.clampedPanelSize(CGSize(width: size[0], height: size[1]))
            }
            if let raw = section.islandCompactHeart, let value = IslandCompactHeartStyle(rawValue: raw) {
                prefs.islandCompactHeart = value
            }
            if let value = section.prismLensMotion {
                prefs.prismLensMotion = value
            }
            applied.append(tr("外观与皮肤", "Appearance and skins"))
        }

        if selection.displayAndControls, let section = displayAndControls {
            if let value = OverlayStyle(rawValue: section.defaultStyle) {
                prefs.defaultStyle = value
            }
            prefs.displayRules = section.displayRules
            prefs.placements = section.placements
            prefs.showsOverFullScreenApps = section.showsOverFullScreenApps
            prefs.styleSwitchEverywhere = section.styleSwitchEverywhere
            if let value = IslandTrigger(rawValue: section.islandTrigger) {
                prefs.islandTrigger = value
            }
            if let value = section.islandDodgesMenuBar {
                prefs.islandDodgesMenuBar = value
            }
            prefs.snapsToEdges = section.snapsToEdges
            prefs.desktopLyricsLocked = section.desktopLyricsLocked
            prefs.showsMenuBarLyrics = section.showsMenuBarLyrics
            prefs.menuBarLyricsWidth = min(max(section.menuBarLyricsWidth, 100), 340)
            if let raw = section.menuBarLyricsContent, let value = MenuBarLyricsContent(rawValue: raw) {
                prefs.menuBarLyricsContent = value
            }
            prefs.hotkeysEnabled = section.hotkeysEnabled
            prefs.hotkeys = section.hotkeys
            prefs.scrollAdjustsVolume = section.scrollAdjustsVolume
            prefs.autoHideEnabled = section.autoHideEnabled
            prefs.watchedApps = section.watchedApps
            if let value = PlayerSourcePreference(rawValue: section.playerSource) {
                prefs.playerSource = value
            }
            prefs.showsTranslation = section.showsTranslation
            prefs.sweepLyrics = section.sweepLyrics
            prefs.lyricOffset = min(max(section.lyricOffset, -5), 5)
            model.relayoutOverlays()
            applied.append(tr("屏幕布局与快捷键", "Display layout and shortcuts"))
        }

        if selection.onlineLookupAndHistory, let section = effectiveOnlineLookupAndHistory {
            if let value = section.findsLyricsByOtherName {
                prefs.findsLyricsByOtherName = value
            }
            if let value = section.findsLyricsFromSupplementalSources {
                prefs.findsLyricsFromSupplementalSources = PublicBuildPolicy.allowsSupplementalKugouLyrics ? value : false
            } else if !PublicBuildPolicy.allowsSupplementalKugouLyrics {
                prefs.findsLyricsFromSupplementalSources = false
            }
            // A backup may turn this private preview feature off, but
            // enabling a new destination requires a local opt-in.
            if !PublicBuildPolicy.allowsAppleCatalogueArtwork || section.findsMusicArtworkOnline == false {
                prefs.findsMusicArtworkOnline = false
            }
            if let value = section.recordsListeningHistory {
                prefs.recordsListeningHistory = value
            }
            applied.append(tr("联网查询与听歌历史开关", "Online lookup and listening history switches"))
        }

        if selection.translation, let section = translation {
            prefs.translationEnabled = section.translationEnabled
            prefs.translationTarget = section.translationTarget
            if let value = TranslationEngine(rawValue: section.translationEngine) {
                prefs.translationEngine = value
            }
            if let value = TranslationStyle(rawValue: section.translationStyle) {
                prefs.translationStyle = value
            }
            prefs.translationModels = section.translationModels
            if selection.endpoints {
                prefs.translationBaseURLs = section.translationBaseURLs
            }
            prefs.translationTwoStage = section.translationTwoStage
            prefs.translationSkipsOtherChinese = section.translationSkipsOtherChinese
            prefs.translationNeverLanguages = section.translationNeverLanguages
            prefs.organizesArchiveByArtist = section.organizesArchiveByArtist
            prefs.modelPrices = section.modelPrices
            if let value = Currency(rawValue: section.displayCurrency) {
                prefs.displayCurrency = value
            }
            prefs.exchangeRates = section.exchangeRates
            model.lyrics.translationSettingsChanged()
            applied.append(tr("翻译偏好与单价", "Translation preferences and prices"))
        }

        if selection.credentials, let section = credentials {
            if let clientID = section.spotifyClientID, !clientID.isEmpty {
                prefs.spotifyClientID = clientID
            }
            for account in Self.credentialAccounts {
                if let key = section.apiKeys[account.rawValue], !key.isEmpty {
                    KeychainStore.save(key, for: account)
                }
            }
            model.lyrics.translationSettingsChanged()
            applied.append(tr("API Key 与 Client ID", "API keys and Client ID"))
        }

        return applied
    }

    /// Providers whose address this backup would change to a new, non-empty
    /// value, as "Name → host" lines. Resetting to the built-in address is
    /// not listed: only a new address can carry an API key somewhere else.
    @MainActor
    func changedEndpoints(comparedWith prefs: Preferences) -> [String] {
        guard let section = translation else { return [] }
        return TranslationEngine.allCases.compactMap { engine in
            let incoming = section.translationBaseURLs[engine.rawValue]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !incoming.isEmpty, incoming != prefs.baseURL(for: engine) else { return nil }
            let host = URL(string: incoming)?.host ?? incoming
            return "\(engine.shortName) → \(host)"
        }
    }

    func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(from data: Data) throws -> ConfigurationBackup {
        try JSONDecoder().decode(ConfigurationBackup.self, from: data)
    }

    static func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
        formatter.dateFormat = "yyyy-MM-dd"
        return tr("Lyris-配置-\(formatter.string(from: Date())).json", "Lyris-config-\(formatter.string(from: Date())).json")
    }
}

// MARK: - Export & Import Sheets

struct ConfigurationExportSheet: View {
    let model: AppModel
    let onFinish: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection = ConfigurationBackup.Selection()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("导出 Lyris 配置", "Export Lyris Configuration"))
                .font(.headline)
            Text(tr("选择要写入备份文件的模块，方便换电脑或调乱后随时恢复：", "Choose what goes into the backup file, so you can restore it on a new Mac or after things get messy:"))
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                Toggle(tr("外观与皮肤（桌面歌词、小卡片、灵动岛、弹窗与设置透明度、字体）", "Appearance and skins (Desktop lyrics, Card, Island, popup and settings opacity, fonts)"), isOn: $selection.appearance)
                Toggle(tr("屏幕布局与快捷键（各屏样式、位置吸附、菜单栏歌词、快捷键）", "Display layout and shortcuts (style per display, positions and snapping, menu bar lyrics, shortcuts)"), isOn: $selection.displayAndControls)
                Toggle(tr("翻译偏好与单价（目标语言、翻译风格、按歌手归档、自定义单价）", "Translation preferences and prices (target language, style, artist folders, custom prices)"), isOn: $selection.translation)
                Toggle(tr("联网查询与听歌历史开关（跨区别名、听歌历史记录；默认不勾选）", "Online lookup and listening history switches (off by default)"), isOn: $selection.onlineLookupAndHistory)
                Divider()
                Toggle(tr("包含 API Key 与 Spotify Client ID（默认不勾选）", "Include API keys and Spotify Client ID (off by default)"), isOn: $selection.credentials)
            }
            .font(.callout)

            if selection.credentials {
                SettingsAmberCallout(
                    icon: "exclamationmark.triangle.fill",
                    text: tr("导出的 JSON 会明文包含钥匙串里的翻译 API Key 与 Spotify Client ID，仅限你本人迁移设备使用，请勿发给他人或上传公开仓库（Spotify 登录令牌不会导出）。", "The exported JSON will contain your translation API keys from the Keychain and your Spotify Client ID in plain text. Use it only to move to another Mac of your own; do not send it to others or upload it to a public repository. (The Spotify sign-in token is never exported.)")
                )
            }

            HStack {
                Button(tr("取消", "Cancel"), role: .cancel) { dismiss() }
                Spacer()
                Button(tr("导出文件…", "Export File…")) { saveToFile() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 440)
    }

    private func saveToFile() {
        let backup = ConfigurationBackup.capture(from: model, selection: selection)
        let panel = NSSavePanel()
        panel.title = tr("导出 Lyris 配置文件", "Export Lyris Configuration File")
        panel.prompt = tr("导出", "Export")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = ConfigurationBackup.defaultFilename()
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try backup.encodedData()
            try data.write(to: url, options: .atomic)
            if backup.credentials != nil {
                // Owner-only, like ~/.ssh: the file holds API keys in plain text.
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            onFinish(tr("已导出配置到「\(url.lastPathComponent)」。", "Configuration exported to “\(url.lastPathComponent)”."))
            dismiss()
        } catch {
            onFinish(tr("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)"))
            dismiss()
        }
    }
}

struct ConfigurationImportSheet: View, Identifiable {
    let id = UUID()
    let model: AppModel
    let backup: ConfigurationBackup
    let fileName: String
    let onFinish: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: ConfigurationBackup.Selection
    private let changedEndpoints: [String]

    @MainActor
    init(model: AppModel, backup: ConfigurationBackup, fileName: String, onFinish: @escaping (String) -> Void) {
        self.model = model
        self.backup = backup
        self.fileName = fileName
        self.onFinish = onFinish
        let changed = backup.changedEndpoints(comparedWith: model.preferences)
        changedEndpoints = changed
        _selection = State(initialValue: ConfigurationBackup.Selection(
            appearance: backup.appearance != nil,
            displayAndControls: backup.displayAndControls != nil,
            translation: backup.translation != nil,
            onlineLookupAndHistory: false,
            credentials: backup.credentials != nil,
            endpoints: changed.isEmpty
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("导入配置：\(fileName)", "Import configuration: \(fileName)"))
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(tr("备份版本：Lyris \(backup.appVersion) · 勾选要覆盖到当前电脑的模块：", "Backup from Lyris \(backup.appVersion) · tick what should replace the settings on this Mac:"))
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 10) {
                Toggle(tr("外观与皮肤", "Appearance and skins"), isOn: $selection.appearance)
                    .disabled(backup.appearance == nil)
                Toggle(tr("屏幕布局与快捷键", "Display layout and shortcuts"), isOn: $selection.displayAndControls)
                    .disabled(backup.displayAndControls == nil)
                Toggle(tr("翻译偏好与单价", "Translation preferences and prices"), isOn: $selection.translation)
                    .disabled(backup.translation == nil)
                Toggle(tr("联网查询与听歌历史开关\(backup.effectiveOnlineLookupAndHistory == nil ? "（此备份未包含）" : "（默认保留本机设置）")", "Online lookup and listening history switches\(backup.effectiveOnlineLookupAndHistory == nil ? " (not in this backup)" : " (off by default)")"), isOn: $selection.onlineLookupAndHistory)
                    .disabled(backup.effectiveOnlineLookupAndHistory == nil)
                if !changedEndpoints.isEmpty, selection.translation {
                    Toggle(tr("同时改用备份里的翻译接口地址", "Also switch to the translation API addresses in the backup"), isOn: $selection.endpoints)
                        .padding(.leading, 18)
                    SettingsAmberCallout(
                        icon: "exclamationmark.triangle.fill",
                        text: tr("备份会把接口改到：\(changedEndpoints.joined(separator: "，"))。之后这些服务的 API Key 会发到新地址，只在确认备份是你自己的时勾选。", "The backup would change these addresses: \(changedEndpoints.joined(separator: ", ")). The API keys for those services would then be sent to the new addresses. Tick this only if the backup is your own.")
                    )
                    .padding(.leading, 18)
                }
                Divider()
                Toggle(tr("API Key 与 Spotify Client ID\(backup.credentials == nil ? "（此备份未包含）" : "")", "API keys and Spotify Client ID\(backup.credentials == nil ? " (not in this backup)" : "")"), isOn: $selection.credentials)
                    .disabled(backup.credentials == nil)
            }
            .font(.callout)

            if selection.credentials, backup.credentials != nil {
                SettingsAmberCallout(
                    icon: "key.fill",
                    text: tr("将用备份中的非空 API Key 与 Client ID 更新本机钥匙串与设置。", "Non-empty API keys and the Client ID from the backup will replace those in this Mac’s Keychain and settings.")
                )
            }

            HStack {
                Button(tr("取消", "Cancel"), role: .cancel) { dismiss() }
                Spacer()
                Button(tr("立即应用", "Apply Now")) {
                    let applied = backup.apply(to: model, selection: selection)
                    let summary = applied.isEmpty ? tr("没有勾选要导入的模块。", "Nothing was ticked to import.") : tr("已导入：\(applied.joined(separator: "、"))。", "Imported: \(applied.joined(separator: ", ")).")
                    onFinish(summary)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 420)
    }
}
