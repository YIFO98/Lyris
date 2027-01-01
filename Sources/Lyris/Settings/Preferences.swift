import Foundation
import LyrisKit
import Observation

/// The interface language the user picked. It applies when Lyris opens,
/// see `L10n`.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case chinese
    case english

    var id: Self { self }

    var title: String {
        switch self {
        case .system: tr("跟随系统", "Match system")
        case .chinese: "简体中文"
        case .english: "English"
        }
    }

    static let key = "v2.general.language"

    static var stored: AppLanguage {
        UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// The Mac's own language order, not the override `save` writes for
    /// this app.
    static var systemLanguages: [String] {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        return global?["AppleLanguages"] as? [String] ?? Locale.preferredLanguages
    }

    var resolved: L10n.Language {
        switch self {
        case .system: L10n.language(forPreferred: Self.systemLanguages)
        case .chinese: .chinese
        case .english: .english
        }
    }

    /// Call first thing at launch. `LYRIS_LANGUAGE=en` or `zh-Hans` wins,
    /// for previews.
    static func applyAtLaunch() {
        if let forced = ProcessInfo.processInfo.environment["LYRIS_LANGUAGE"],
           let language = L10n.Language(rawValue: forced) {
            L10n.language = language
        } else {
            L10n.language = stored.resolved
        }
    }

    /// Stores the choice. `AppleLanguages` makes the system's own panels
    /// and menus follow it from the next launch too.
    func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.key)
        switch self {
        case .system: defaults.removeObject(forKey: "AppleLanguages")
        case .chinese: defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        case .english: defaults.set(["en"], forKey: "AppleLanguages")
        }
    }
}

enum IslandTrigger: String, CaseIterable, Identifiable {
    case hover
    case click

    var id: Self { self }

    var title: String {
        switch self {
        case .hover: tr("鼠标悬停", "Hover")
        case .click: tr("点击", "Click")
        }
    }
}

enum TranslationEngine: String, CaseIterable, Identifiable {
    case system
    case claude
    case deepSeek
    case qwen
    case gemini
    case openAI
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .system: tr("系统翻译（免费）", "System translation (free)")
        case .claude: "Claude"
        case .deepSeek: "DeepSeek"
        case .qwen: tr("通义千问", "Qwen")
        case .gemini: "Gemini"
        case .openAI: "OpenAI"
        case .custom: tr("其他 OpenAI 兼容接口", "Other OpenAI-compatible API")
        }
    }

    /// Short name for status lines.
    var shortName: String {
        switch self {
        case .system: tr("系统翻译", "System translation")
        case .custom: tr("OpenAI 兼容接口", "OpenAI-compatible API")
        default: title
        }
    }

    /// Settings for engines that use the OpenAI Chat Completions format.
    var compatibleProvider: CompatibleProvider? {
        switch self {
        case .system, .claude: nil
        case .deepSeek: .deepSeek
        case .qwen: .qwen
        case .gemini: .gemini
        case .openAI: .openAI
        case .custom: .custom
        }
    }

    var defaultModel: String {
        switch self {
        case .system: ""
        case .claude: AnthropicTranslator.defaultModel
        default: compatibleProvider?.defaultModel ?? ""
        }
    }

    var keychainAccount: KeychainStore.Account? {
        switch self {
        case .system: nil
        case .claude: .claude
        case .deepSeek: .deepSeek
        case .qwen: .qwen
        case .gemini: .gemini
        case .openAI: .openAI
        case .custom: .custom
        }
    }
}

enum IslandSize: String, CaseIterable, Identifiable {
    case standard
    case large

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: tr("标准", "Standard")
        case .large: tr("大字", "Large")
        }
    }

    var metrics: IslandMetrics {
        switch self {
        case .standard: .standard
        case .large: .large
        }
    }
}

enum IslandBackdropStyle: String, CaseIterable, Identifiable, Codable {
    case prism
    case artwork
    case brand
    case black

    var id: Self { self }

    init?(stored: String) {
        if stored == "glass" {
            self = .prism
        } else {
            self.init(rawValue: stored)
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(stored: raw) ?? .prism
    }

    var title: String {
        switch self {
        case .prism: tr("光学玻璃", "Prism Glass")
        case .artwork: tr("封面渐变", "Cover gradient")
        case .brand: tr("刘海光", "Notch glow")
        case .black: tr("纯黑", "Black")
        }
    }
}

/// The top of the island. The stored names date from when this followed
/// the display: `automatic` is now a black top everywhere.
enum IslandNotchMode: String, CaseIterable, Identifiable, Codable {
    case automatic
    case notchless

    var id: Self { self }

    /// Reads a stored value. "notched" was a third choice, a black top
    /// forced on a display without a camera housing; that is the default now.
    init?(stored: String) {
        if stored == "notched" {
            self = .automatic
        } else {
            self.init(rawValue: stored)
        }
    }

    var title: String {
        switch self {
        case .automatic: tr("黑顶渐变", "Black top")
        case .notchless: tr("整块通铺", "Skin all over")
        }
    }
}

extension IslandCompactHeartStyle {
    var title: String {
        switch self {
        case .besideBars: tr("音柱旁", "Beside bars")
        case .coverBadge: tr("封面角标", "Cover badge")
        case .titleDot: tr("歌名标点", "Title separator")
        case .off: tr("不显示", "Off")
        }
    }
}

extension Preferences {
    /// Whether the island's top is black, fading down into its skin, as
    /// if it grew out of a camera housing. The same on every display.
    var islandHasBlackTop: Bool {
        islandBackdrop != .black && islandNotchMode == .automatic
    }
}

enum MenuBarLyricsContent: String, CaseIterable, Identifiable, Codable {
    case bilingualScroll
    case translationFirst
    case originalOnly

    var id: Self { self }

    var title: String {
        switch self {
        case .bilingualScroll: tr("双语跟随滚动", "Bilingual, scrolling along")
        case .translationFirst: tr("优先显示译文", "Translation first")
        case .originalOnly: tr("仅显示原文", "Original only")
        }
    }

    var shortTitle: String {
        switch self {
        case .bilingualScroll: tr("双语滚动", "Bilingual scroll")
        case .translationFirst: tr("优先译文", "Translation first")
        case .originalOnly: tr("仅原文", "Original only")
        }
    }
}

extension OverlayStyle: Identifiable {
    public var id: Self { self }

    var title: String {
        switch self {
        case .island: tr("灵动岛", "Island")
        case .card: tr("小卡片", "Card")
        case .desktopLyrics: tr("桌面歌词", "Desktop lyrics")
        case .hidden: tr("不显示", "Off")
        }
    }

    /// Short enough for the four chips in the menu-bar window.
    var chipTitle: String {
        self == .desktopLyrics ? tr("桌面歌词", "Desktop") : title
    }

    var detail: String {
        switch self {
        case .island: tr("挂在屏幕顶部正中，悬停或点击展开；顶部纯黑，往下溶进皮肤的色彩", "Sits at the top center of the screen and expands on hover or click; black at the top, melting into the skin’s colors below")
        case .card: tr("角落里的小卡片，封面、歌词和翻译都在，可以拖动", "A small card in a corner with the cover, lyrics and translation; drag it anywhere")
        case .desktopLyrics: tr("大号歌词条，玻璃、透明度、字号都能调", "A large lyrics bar; glass, opacity and font size are all adjustable")
        case .hidden: tr("这块屏幕不显示", "Nothing on this display")
        }
    }

    var symbol: String {
        switch self {
        case .island: "capsule.tophalf.filled"
        case .card: "rectangle.inset.topright.filled"
        case .desktopLyrics: "text.bubble"
        case .hidden: "eye.slash"
        }
    }
}

/// User settings, stored in UserDefaults under the `v2.` prefix so values
/// left by the old app are never misread.
@MainActor
@Observable
final class Preferences {
    private let defaults: UserDefaults

    /// Style for displays the user has not set one for.
    var defaultStyle: OverlayStyle {
        didSet { defaults.set(defaultStyle.rawValue, forKey: Keys.defaultStyle) }
    }

    /// Styles the user picked for individual displays.
    var displayRules: [DisplayStyleRule] {
        didSet { save(displayRules, forKey: Keys.displayRules) }
    }

    var showsOverFullScreenApps: Bool {
        didSet { defaults.set(showsOverFullScreenApps, forKey: Keys.showsOverFullScreenApps) }
    }

    var islandTrigger: IslandTrigger {
        didSet { defaults.set(islandTrigger.rawValue, forKey: Keys.islandTrigger) }
    }

    /// Slides the island up and turns it click-through when the pointer sweeps
    /// along the menu bar toward it, so covered status icons remain reachable.
    var islandDodgesMenuBar: Bool {
        didSet { defaults.set(islandDodgesMenuBar, forKey: Keys.islandDodgesMenuBar) }
    }

    var islandSize: IslandSize {
        didSet { defaults.set(islandSize.rawValue, forKey: Keys.islandSize) }
    }

    /// Switching style from the island, card or desktop lyrics changes
    /// every display (hidden ones stay hidden), so nothing old stays behind.
    var styleSwitchEverywhere: Bool {
        didSet { defaults.set(styleSwitchEverywhere, forKey: Keys.styleSwitchEverywhere) }
    }

    /// The collapsed island narrows to fit short lines.
    var islandFitsLyrics: Bool {
        didSet { defaults.set(islandFitsLyrics, forKey: Keys.islandFitsLyrics) }
    }

    /// Skin of the Dynamic Island (cover gradient, brand light, glass, or pure black).
    var islandBackdrop: IslandBackdropStyle {
        didSet { defaults.set(islandBackdrop.rawValue, forKey: Keys.islandBackdrop) }
    }

    /// How the Dynamic Island blends with the top camera notch (auto-detect or manual override).
    var islandNotchMode: IslandNotchMode {
        didSet { defaults.set(islandNotchMode.rawValue, forKey: Keys.islandNotchMode) }
    }

    /// Where the favorite heart appears on the collapsed Dynamic Island.
    var islandCompactHeart: IslandCompactHeartStyle {
        didSet { defaults.set(islandCompactHeart.rawValue, forKey: Keys.islandCompactHeart) }
    }

    /// Show the current lyric line directly in the macOS top menu bar alongside the Lyris icon.
    var showsMenuBarLyrics: Bool {
        didSet { defaults.set(showsMenuBarLyrics, forKey: Keys.showsMenuBarLyrics) }
    }

    /// Maximum width in points for the live lyric text shown in the top menu bar.
    var menuBarLyricsWidth: Double {
        didSet { defaults.set(menuBarLyricsWidth, forKey: Keys.menuBarLyricsWidth) }
    }

    /// Whether the top menu bar shows bilingual follow-scrolling lyrics, translation first, or original only.
    var menuBarLyricsContent: MenuBarLyricsContent {
        didSet { defaults.set(menuBarLyricsContent.rawValue, forKey: Keys.menuBarLyricsContent) }
    }

    /// Interface language; takes effect when Lyris reopens.
    var appLanguage: AppLanguage {
        didSet { appLanguage.save(to: defaults) }
    }

    /// When LRCLIB has nothing under a Japanese, Korean or Chinese title,
    /// ask Apple's iTunes Search API for the song's US name and look again.
    /// Sends the title and artist to Apple, so it can be switched off.
    var findsLyricsByOtherName: Bool {
        didSet { defaults.set(findsLyricsByOtherName, forKey: Keys.findsLyricsByOtherName) }
    }

    /// When LRCLIB (and any alias) still has no time-synced lyrics, query the
    /// supplemental Chinese LRC catalogue (Kugou) over HTTPS using only title,
    /// artist and duration. Can be switched off at any time.
    var findsLyricsFromSupplementalSources: Bool {
        didSet { defaults.set(findsLyricsFromSupplementalSources, forKey: Keys.findsLyricsFromSupplementalSources) }
    }

    /// When the Music app hands over no cover for a song (songs from its
    /// online pages often have none), ask the iTunes Search API for it.
    /// Sends the title and artist to Apple, so it is off until the user
    /// turns it on.
    var findsMusicArtworkOnline: Bool {
        didSet { defaults.set(findsMusicArtworkOnline, forKey: Keys.findsMusicArtworkOnline) }
    }

    /// Records qualified local plays (`>= 30s` or `>= 50%` of song length) under
    /// `~/Library/Application Support/Lyris/History/` with zero network uploads.
    var recordsListeningHistory: Bool {
        didSet { defaults.set(recordsListeningHistory, forKey: Keys.recordsListeningHistory) }
    }

    /// Enables the magnifying liquid-glass sliding droplet & drag-to-scrub motion
    /// on the Settings top tab bar and History range bar.
    var prismLensMotion: Bool {
        didSet { defaults.set(prismLensMotion, forKey: Keys.prismLensMotion) }
    }

    /// Automatically stores new translations inside `<Artist>/` subfolders.
    var organizesArchiveByArtist: Bool {
        didSet { defaults.set(organizesArchiveByArtist, forKey: Keys.organizesArchiveByArtist) }
    }

    /// Desktop lyrics only as wide as the current line needs, up to
    /// `desktopLyricsWidth`.
    var desktopFitsLyrics: Bool {
        didSet { defaults.set(desktopFitsLyrics, forKey: Keys.desktopFitsLyrics) }
    }

    /// Desktop lyrics ignore the mouse so they never block clicks.
    var desktopLyricsLocked: Bool {
        didSet { defaults.set(desktopLyricsLocked, forKey: Keys.desktopLyricsLocked) }
    }

    var desktopLyricsWidth: Double {
        didSet { defaults.set(desktopLyricsWidth, forKey: Keys.desktopLyricsWidth) }
    }

    /// Look of the desktop lyrics.
    var appearance: LyricsAppearance {
        didSet { save(appearance, forKey: Keys.appearance) }
    }

    /// Background of the card, kept apart from the desktop lyrics so a
    /// transparent desktop look never leaves the card unreadable.
    var cardAppearance: CardAppearance {
        didSet { save(cardAppearance, forKey: Keys.cardAppearance) }
    }

    /// Size of the card's panel, as the user dragged it. The card lays
    /// itself out for the height (`CardForm`).
    var cardSize: CGSize {
        didSet { defaults.set([Double(cardSize.width), Double(cardSize.height)], forKey: Keys.cardSize) }
    }

    /// Show the translation line when the lyrics carry one.
    var showsTranslation: Bool {
        didSet { defaults.set(showsTranslation, forKey: Keys.showsTranslation) }
    }

    /// How strongly the cover gradient shows behind the menu-bar window;
    /// 0 leaves the plain dark system look.
    /// Background of the menu-bar window.
    var popupStyle: PopupStyle {
        didSet { defaults.set(popupStyle.rawValue, forKey: Keys.popupStyle) }
    }

    /// Strength of the cover or brand glow behind the menu-bar window.
    var popupBackdrop: Double {
        didSet { defaults.set(popupBackdrop, forKey: Keys.popupBackdrop) }
    }

    /// Background skin of the Settings window.
    var settingsStyle: PopupStyle {
        didSet { defaults.set(settingsStyle.rawValue, forKey: Keys.settingsStyle) }
    }

    /// Strength of the cover or brand glow behind the Settings window.
    var settingsBackdrop: Double {
        didSet { defaults.set(settingsBackdrop, forKey: Keys.settingsBackdrop) }
    }

    /// Custom font family name for lyrics across all views. Empty uses the system font.
    var lyricFontName: String {
        didSet { defaults.set(lyricFontName, forKey: Keys.lyricFontName) }
    }

    /// Light the playing line up as it is sung, everywhere lyrics show.
    var sweepLyrics: Bool {
        didSet { defaults.set(sweepLyrics, forKey: Keys.sweepLyrics) }
    }

    /// Seconds added to every lyric time. Positive shows lyrics later.
    var lyricOffset: Double {
        didSet { defaults.set(lyricOffset, forKey: Keys.lyricOffset) }
    }

    /// Monotonic edit counter per timing key so a queued adoption can detect
    /// that the user manually changed and returned to the starting timing.
    @ObservationIgnored private var songTimingRevisions: [String: UInt64] = [:]

    /// Corrections stay on this Mac. Store only a draft digest and numbers,
    /// never the lines, audio or speech recognition result.
    func lyricTiming(for key: String) -> LyricTiming {
        guard let pair = defaults.array(forKey: Keys.songTiming + key) as? [Double],
              pair.count == 2 else { return .original }
        return LyricTiming(offset: pair[0], rate: pair[1]) ?? .original
    }

    func lyricTimingRevision(for key: String) -> UInt64 {
        songTimingRevisions[key, default: 0]
    }

    func saveLyricTiming(_ timing: LyricTiming, for key: String, manualEdit: Bool = true) {
        if manualEdit {
            songTimingRevisions[key, default: 0] &+= 1
        }
        if timing == .original {
            defaults.removeObject(forKey: Keys.songTiming + key)
        } else {
            defaults.set([timing.offset, timing.rate], forKey: Keys.songTiming + key)
        }
    }

    /// Translate lyrics in other languages as soon as they load.
    var translationEnabled: Bool {
        didSet { defaults.set(translationEnabled, forKey: Keys.translationEnabled) }
    }

    /// Language code lyrics are translated into.
    var translationTarget: String {
        didSet { defaults.set(translationTarget, forKey: Keys.translationTarget) }
    }

    var translationEngine: TranslationEngine {
        didSet { defaults.set(translationEngine.rawValue, forKey: Keys.translationEngine) }
    }

    /// Model chosen per engine, keyed by `TranslationEngine.rawValue`.
    /// Missing entries use the engine's default.
    var translationModels: [String: String] {
        didSet { defaults.set(translationModels, forKey: Keys.translationModels) }
    }

    /// API address per engine, for regions and self-hosted gateways.
    var translationBaseURLs: [String: String] {
        didSet { defaults.set(translationBaseURLs, forKey: Keys.translationBaseURLs) }
    }

    /// Models found by the last connection test, per engine.
    var translationModelLists: [String: [String]] {
        didSet { defaults.set(translationModelLists, forKey: Keys.translationModelLists) }
    }

    /// With an API engine, show system translation at once and replace it
    /// when the API answers.
    /// For a simplified Chinese reader, leave traditional Chinese (often
    /// Cantonese) untranslated; the other way round for traditional.
    var translationSkipsOtherChinese: Bool {
        didSet { defaults.set(translationSkipsOtherChinese, forKey: Keys.translationSkipsOtherChinese) }
    }

    /// Base language codes never translated, such as "en".
    var translationNeverLanguages: [String] {
        didSet { defaults.set(translationNeverLanguages, forKey: Keys.translationNeverLanguages) }
    }

    /// Songs (lyrics keys) translated whatever the rules above say, from
    /// "翻译这首" in the lyrics window.
    var forcedTranslationSongs: [String] {
        didSet { defaults.set(forcedTranslationSongs, forKey: Keys.forcedTranslationSongs) }
    }

    var translationSkipRules: TranslationSkipRules {
        TranslationSkipRules(
            skipsOtherChineseScript: translationSkipsOtherChinese,
            neverTranslate: Set(translationNeverLanguages)
        )
    }

    var translationTwoStage: Bool {
        didSet { defaults.set(translationTwoStage, forKey: Keys.translationTwoStage) }
    }

    /// Make no new API calls: stored translations and system translation
    /// only.
    var translationAPIPaused: Bool {
        didSet { defaults.set(translationAPIPaused, forKey: Keys.translationAPIPaused) }
    }

    /// Folder for stored translations; empty means the default inside
    /// Application Support.
    var translationFolder: String {
        didSet { defaults.set(translationFolder, forKey: Keys.translationFolder) }
    }

    /// Prices the user entered, keyed by model name. They win over the
    /// built-in list.
    var modelPrices: [String: ModelPrice] {
        didSet { save(modelPrices, forKey: Keys.modelPrices) }
    }

    /// Currency the usage stats are shown in.
    var displayCurrency: Currency {
        didSet { defaults.set(displayCurrency.rawValue, forKey: Keys.displayCurrency) }
    }

    /// Exchange rates for showing costs in another currency. Editable.
    var exchangeRates: ExchangeRates {
        didSet { save(exchangeRates, forKey: Keys.exchangeRates) }
    }

    /// `dollars` in the display currency, like "¥0.82".
    func money(_ dollars: Double) -> String {
        exchangeRates.format(dollars: dollars, in: displayCurrency)
    }

    func price(for model: String) -> ModelPrice? {
        resolvedPrice(for: model).price
    }

    func resolvedPrice(for model: String) -> (price: ModelPrice?, isCustom: Bool) {
        if let custom = modelPrices[ModelPricing.normalized(model)] {
            return (custom, true)
        }
        return (ModelPricing.builtIn(for: model), false)
    }

    /// How freely API engines translate.
    var translationStyle: TranslationStyle {
        didSet { defaults.set(translationStyle.rawValue, forKey: Keys.translationStyle) }
    }

    /// Global shortcuts. An action missing here has no shortcut.
    var hotkeys: [HotkeyAction: KeyCombo] {
        didSet { save(hotkeys, forKey: Keys.hotkeys) }
    }

    var hotkeysEnabled: Bool {
        didSet { defaults.set(hotkeysEnabled, forKey: Keys.hotkeysEnabled) }
    }

    /// Apps that hide the lyrics while they run.
    var watchedApps: [WatchedApp] {
        didSet { save(watchedApps, forKey: Keys.watchedApps) }
    }

    var autoHideEnabled: Bool {
        didSet { defaults.set(autoHideEnabled, forKey: Keys.autoHideEnabled) }
    }

    /// Which app the lyrics follow: whichever plays, Spotify, or Apple Music.
    var playerSource: PlayerSourcePreference {
        didSet { defaults.set(playerSource.rawValue, forKey: Keys.playerSource) }
    }

    /// Scrolling over the island, card or desktop lyrics changes the volume.
    var scrollAdjustsVolume: Bool {
        didSet { defaults.set(scrollAdjustsVolume, forKey: Keys.scrollAdjustsVolume) }
    }

    /// A dropped card or desktop lyrics bar settles against a nearby screen
    /// edge or the center line.
    var snapsToEdges: Bool {
        didSet { defaults.set(snapsToEdges, forKey: Keys.snapsToEdges) }
    }

    /// Client ID of the user's own Spotify app. Not a secret with PKCE.
    var spotifyClientID: String {
        didSet { defaults.set(spotifyClientID, forKey: Keys.spotifyClientID) }
    }

    func model(for engine: TranslationEngine) -> String {
        let value = translationModels[engine.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? engine.defaultModel : value
    }

    func baseURL(for engine: TranslationEngine) -> String {
        let value = translationBaseURLs[engine.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? (engine.compatibleProvider?.baseURL ?? "") : value
    }

    /// Written while the user drags a card or the desktop lyrics. Not
    /// observed, so a drag never feeds back into a re-layout.
    @ObservationIgnored
    var placements: [OverlayPlacement] {
        didSet { save(placements, forKey: Keys.placements) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedDefaultStyle = defaults.string(forKey: Keys.defaultStyle)
        if storedDefaultStyle == "wallpaper" {
            defaultStyle = .card
        } else {
            defaultStyle = storedDefaultStyle.flatMap(OverlayStyle.init(rawValue:)) ?? Self.migratedDefaultStyle(defaults)
        }
        displayRules = Self.load([DisplayStyleRule].self, from: defaults, key: Keys.displayRules) ?? []
        showsOverFullScreenApps = defaults.bool(forKey: Keys.showsOverFullScreenApps)
        islandTrigger = defaults.string(forKey: Keys.islandTrigger)
            .flatMap(IslandTrigger.init(rawValue:)) ?? .hover
        islandDodgesMenuBar = defaults.object(forKey: Keys.islandDodgesMenuBar) as? Bool ?? true
        islandSize = defaults.string(forKey: Keys.islandSize)
            .flatMap(IslandSize.init(rawValue:)) ?? .standard
        islandFitsLyrics = defaults.object(forKey: Keys.islandFitsLyrics) as? Bool ?? true
        desktopFitsLyrics = defaults.object(forKey: Keys.desktopFitsLyrics) as? Bool ?? true
        styleSwitchEverywhere = defaults.object(forKey: Keys.styleSwitchEverywhere) as? Bool ?? false
        desktopLyricsLocked = defaults.object(forKey: Keys.desktopLyricsLocked) as? Bool
            ?? defaults.bool(forKey: Keys.legacyClickThrough)
        desktopLyricsWidth = defaults.object(forKey: Keys.desktopLyricsWidth) as? Double
            ?? defaults.object(forKey: Keys.legacyFloatingWidth) as? Double
            ?? LyricsAppearance.defaultWidth
        appearance = Self.load(LyricsAppearance.self, from: defaults, key: Keys.appearance) ?? LyricsAppearance()
        cardAppearance = Self.load(CardAppearance.self, from: defaults, key: Keys.cardAppearance) ?? CardAppearance()
        if let stored = defaults.array(forKey: Keys.cardSize) as? [Double], stored.count == 2 {
            cardSize = CardGeometry.clampedPanelSize(CGSize(width: stored[0], height: stored[1]))
        } else {
            cardSize = CardGeometry.defaultPanelSize
        }
        showsTranslation = defaults.object(forKey: Keys.showsTranslation) as? Bool ?? true
        sweepLyrics = defaults.object(forKey: Keys.sweepLyrics) as? Bool ?? true
        // Round 5 had only the strength; 0% meant the plain translucent window.
        let storedBackdrop = defaults.object(forKey: Keys.popupBackdrop) as? Double ?? 1
        popupStyle = defaults.string(forKey: Keys.popupStyle).flatMap(PopupStyle.init(stored:))
            ?? (storedBackdrop == 0 ? .prism : .artwork)
        popupBackdrop = storedBackdrop == 0 ? 1 : storedBackdrop
        settingsStyle = defaults.string(forKey: Keys.settingsStyle).flatMap(PopupStyle.init(stored:)) ?? .artwork
        settingsBackdrop = defaults.object(forKey: Keys.settingsBackdrop) as? Double ?? 1
        lyricFontName = defaults.string(forKey: Keys.lyricFontName) ?? ""
        lyricOffset = defaults.double(forKey: Keys.lyricOffset)
        placements = Self.load([OverlayPlacement].self, from: defaults, key: Keys.placements) ?? []
        translationEnabled = defaults.object(forKey: Keys.translationEnabled) as? Bool ?? true
        // Someone reading Lyris in English most likely wants lyrics in English.
        translationTarget = defaults.string(forKey: Keys.translationTarget)
            ?? (L10n.isEnglish ? "en" : TranslationTarget.defaultCode)
        translationEngine = defaults.string(forKey: Keys.translationEngine)
            .flatMap(TranslationEngine.init(rawValue:)) ?? .system
        translationModels = defaults.dictionary(forKey: Keys.translationModels) as? [String: String] ?? [:]
        translationBaseURLs = defaults.dictionary(forKey: Keys.translationBaseURLs) as? [String: String] ?? [:]
        translationModelLists = defaults.dictionary(forKey: Keys.translationModelLists) as? [String: [String]] ?? [:]
        spotifyClientID = defaults.string(forKey: Keys.spotifyClientID) ?? ""
        translationTwoStage = defaults.object(forKey: Keys.translationTwoStage) as? Bool ?? true
        translationSkipsOtherChinese = defaults.object(forKey: Keys.translationSkipsOtherChinese) as? Bool ?? true
        translationNeverLanguages = defaults.stringArray(forKey: Keys.translationNeverLanguages) ?? []
        forcedTranslationSongs = defaults.stringArray(forKey: Keys.forcedTranslationSongs) ?? []
        translationAPIPaused = defaults.bool(forKey: Keys.translationAPIPaused)
        translationFolder = defaults.string(forKey: Keys.translationFolder) ?? ""
        modelPrices = Self.load([String: ModelPrice].self, from: defaults, key: Keys.modelPrices) ?? [:]
        displayCurrency = defaults.string(forKey: Keys.displayCurrency)
            .flatMap(Currency.init(rawValue:)) ?? Currency.preferred()
        exchangeRates = Self.load(ExchangeRates.self, from: defaults, key: Keys.exchangeRates) ?? .defaults
        translationStyle = defaults.string(forKey: Keys.translationStyle)
            .flatMap(TranslationStyle.init(rawValue:)) ?? .natural
        let storedHotkeys = Self.load([HotkeyAction: KeyCombo].self, from: defaults, key: Keys.hotkeys)
        let knownActions = defaults.stringArray(forKey: Keys.knownHotkeyActions)
            .map { Set($0.compactMap(HotkeyAction.init(rawValue:))) } ?? HotkeyAction.round6Actions
        hotkeys = storedHotkeys.map { HotkeyAction.addingNewDefaults(to: $0, known: knownActions) } ?? HotkeyAction.defaults
        hotkeysEnabled = defaults.object(forKey: Keys.hotkeysEnabled) as? Bool ?? true
        watchedApps = Self.load([WatchedApp].self, from: defaults, key: Keys.watchedApps) ?? WatchedApp.defaults
        autoHideEnabled = defaults.object(forKey: Keys.autoHideEnabled) as? Bool ?? true
        playerSource = defaults.string(forKey: Keys.playerSource)
            .flatMap(PlayerSourcePreference.init(rawValue:)) ?? .automatic
        scrollAdjustsVolume = defaults.object(forKey: Keys.scrollAdjustsVolume) as? Bool ?? true
        snapsToEdges = defaults.object(forKey: Keys.snapsToEdges) as? Bool ?? true
        islandBackdrop = defaults.string(forKey: Keys.islandBackdrop)
            .flatMap(IslandBackdropStyle.init(stored:)) ?? .artwork
        islandNotchMode = defaults.string(forKey: Keys.islandNotchMode)
            .flatMap(IslandNotchMode.init(stored:)) ?? .automatic
        islandCompactHeart = defaults.string(forKey: Keys.islandCompactHeart)
            .flatMap(IslandCompactHeartStyle.init(rawValue:)) ?? .besideBars
        showsMenuBarLyrics = defaults.object(forKey: Keys.showsMenuBarLyrics) as? Bool ?? false
        let storedMenuWidth = defaults.double(forKey: Keys.menuBarLyricsWidth)
        menuBarLyricsWidth = storedMenuWidth > 0 ? min(max(storedMenuWidth, 100), 340) : 190
        menuBarLyricsContent = defaults.string(forKey: Keys.menuBarLyricsContent)
            .flatMap(MenuBarLyricsContent.init(rawValue:)) ?? .bilingualScroll
        organizesArchiveByArtist = defaults.object(forKey: Keys.organizesArchiveByArtist) as? Bool ?? true
        findsLyricsByOtherName = defaults.object(forKey: Keys.findsLyricsByOtherName) as? Bool ?? true
        findsLyricsFromSupplementalSources = defaults.object(forKey: Keys.findsLyricsFromSupplementalSources) as? Bool ?? false
        findsMusicArtworkOnline = PublicBuildPolicy.allowsAppleCatalogueArtwork && defaults.bool(forKey: Keys.findsMusicArtworkOnline)
        recordsListeningHistory = defaults.object(forKey: Keys.recordsListeningHistory) as? Bool ?? true
        prismLensMotion = defaults.object(forKey: Keys.prismLensMotion) as? Bool ?? true
        appLanguage = AppLanguage.stored
        // New shortcuts join saved ones once; later clears are respected.
        if let storedHotkeys, storedHotkeys != hotkeys {
            save(hotkeys, forKey: Keys.hotkeys)
        }
        defaults.set(HotkeyAction.allCases.map(\.rawValue), forKey: Keys.knownHotkeyActions)
    }

    /// Carries over the single style from the first 2.0 builds.
    private static func migratedDefaultStyle(_ defaults: UserDefaults) -> OverlayStyle {
        switch defaults.string(forKey: Keys.legacyPresentationStyle) {
        case "hidden": .hidden
        case "floating": .desktopLyrics
        default: .island
        }
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private enum Keys {
        static let defaultStyle = "v2.display.defaultStyle"
        static let displayRules = "v2.display.rules"
        static let placements = "v2.display.placements"
        static let showsOverFullScreenApps = "v2.showsOverFullScreenApps"
        static let islandTrigger = "v2.islandTrigger"
        static let islandDodgesMenuBar = "v2.island.dodgesMenuBar"
        static let islandSize = "v2.island.size"
        static let islandFitsLyrics = "v2.island.fitsLyrics"
        static let desktopFitsLyrics = "v2.desktop.fitsLyrics"
        static let styleSwitchEverywhere = "v2.style.switchEverywhere.perDisplay"
        static let desktopLyricsLocked = "v2.desktopLyrics.locked"
        static let desktopLyricsWidth = "v2.desktopLyrics.width"
        static let appearance = "v2.desktopLyrics.appearance"
        static let cardAppearance = "v2.card.appearance"
        static let cardSize = "v2.card.size"
        static let showsTranslation = "v2.showsTranslation"
        static let lyricOffset = "v2.lyricOffset"
        static let songTiming = "v2.lyricTiming."
        static let sweepLyrics = "v2.sweepLyrics"
        static let popupBackdrop = "v2.popup.backdrop"
        static let popupStyle = "v2.popup.style"
        static let settingsStyle = "v2.settings.style"
        static let settingsBackdrop = "v2.settings.backdrop"
        static let lyricFontName = "v2.lyric.fontName"
        static let translationEnabled = "v2.translation.enabled"
        static let translationTarget = "v2.translation.target"
        static let translationEngine = "v2.translation.engine"
        static let translationModels = "v2.translation.models"
        static let translationBaseURLs = "v2.translation.baseURLs"
        static let translationModelLists = "v2.translation.modelLists"
        static let translationTwoStage = "v2.translation.twoStage"
        static let translationSkipsOtherChinese = "v2.translation.skipsOtherChinese"
        static let translationNeverLanguages = "v2.translation.neverLanguages"
        static let forcedTranslationSongs = "v2.translation.forcedSongs"
        static let translationAPIPaused = "v2.translation.apiPaused"
        static let translationFolder = "v2.translation.folder"
        static let modelPrices = "v2.translation.prices"
        static let displayCurrency = "v2.usage.currency"
        static let exchangeRates = "v2.usage.exchangeRates"
        static let spotifyClientID = "v2.spotify.clientID"
        static let translationStyle = "v2.translation.style"
        static let hotkeys = "v2.hotkeys"
        static let hotkeysEnabled = "v2.hotkeys.enabled"
        static let watchedApps = "v2.autoHide.apps"
        static let autoHideEnabled = "v2.autoHide.enabled"
        static let knownHotkeyActions = "v2.hotkeys.known"
        static let playerSource = "v2.player.source"
        static let scrollAdjustsVolume = "v2.volume.scroll"
        static let snapsToEdges = "v2.overlay.snap"
        static let islandBackdrop = "v2.island.backdrop"
        static let islandNotchMode = "v2.island.notchMode"
        static let islandCompactHeart = "v2.island.compactHeart"
        static let showsMenuBarLyrics = "v2.menubar.showsLyrics"
        static let menuBarLyricsWidth = "v2.menubar.lyricsWidth"
        static let menuBarLyricsContent = "v2.menubar.lyricsContent"
        static let organizesArchiveByArtist = "v2.translation.groupByArtist"
        static let findsLyricsByOtherName = "v2.lyrics.otherNameLookup"
        static let findsLyricsFromSupplementalSources = "v2.lyrics.supplementalLookup"
        // Never inherit an old experimental setting as personal-build consent.
        static let findsMusicArtworkOnline = "v2.music.personalArtworkLookup"
        static let recordsListeningHistory = "v2.history.enabled"
        static let prismLensMotion = "v2.prismLensMotion"
        // Read once for migration from the first 2.0 builds.
        static let legacyPresentationStyle = "v2.presentationStyle"
        static let legacyClickThrough = "v2.floatingClickThrough"
        static let legacyFloatingWidth = "v2.floatingWidth"
    }
}

/// Conservative public-release gates for third-party online services whose
/// redistribution / display licensing has not yet been cleared for public
/// builds. Local macOS native capabilities (`Music.app` covers, library
/// fallback, embedded lyrics, playlists) remain fully enabled.
enum PublicBuildPolicy {
    /// Kugou's public LRC endpoints are kept disabled in public builds until
    /// licensing and redistribution terms are explicitly cleared by the owner.
    static let allowsSupplementalKugouLyrics = false

    /// Apple's iTunes Search API cover-image display is kept disabled in
    /// public builds until partnership/display terms are explicitly cleared.
    #if LYRIS_PERSONAL_ARTWORK
    static let allowsAppleCatalogueArtwork = true
    #else
    static let allowsAppleCatalogueArtwork = false
    #endif
}

/// Backgrounds for the menu-bar window. All are dark, so its white text
/// reads on every one.
enum PopupStyle: String, CaseIterable, Identifiable {
    /// Native Metal curved-bezel refracting optical glass lens over the cover.
    case prism
    /// Colors of the cover, like the lyrics window.
    case artwork
    /// The app icon's coral, magenta and teal light.
    case brand
    case solid

    var id: Self { self }

    init?(stored: String) {
        if stored == "glass" {
            self = .prism
        } else {
            self.init(rawValue: stored)
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(stored: raw) ?? .prism
    }

    var title: String {
        switch self {
        case .prism: tr("光学玻璃", "Prism Glass")
        case .artwork: tr("封面渐变", "Cover gradient")
        case .brand: tr("刘海光", "Notch glow")
        case .solid: tr("纯黑", "Black")
        }
    }

    var symbol: String {
        switch self {
        case .prism: "circle.hexagongrid"
        case .artwork: "photo"
        case .brand: "sparkles"
        case .solid: "square.fill"
        }
    }

    /// Whether the strength slider applies.
    var hasGlow: Bool { self == .artwork || self == .prism || self == .brand }
}
