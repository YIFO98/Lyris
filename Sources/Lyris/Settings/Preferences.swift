import Foundation
import LyrisKit
import Observation

enum IslandTrigger: String, CaseIterable, Identifiable {
    case hover
    case click

    var id: Self { self }

    var title: String {
        switch self {
        case .hover: "鼠标悬停"
        case .click: "点击"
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

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "系统翻译（免费）"
        case .claude: "Claude"
        case .deepSeek: "DeepSeek"
        case .qwen: "通义千问"
        case .gemini: "Gemini"
        case .openAI: "其他 OpenAI 兼容接口"
        }
    }

    /// Short name for status lines.
    var shortName: String {
        switch self {
        case .system: "系统翻译"
        case .openAI: "OpenAI 兼容接口"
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
        case .openAI: .custom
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
        }
    }
}

extension PresentationStyle: Identifiable {
    public var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "自动"
        case .island: "灵动岛"
        case .floating: "悬浮歌词"
        case .hidden: "不显示"
        }
    }

    var detail: String {
        switch self {
        case .automatic: "有刘海的屏幕用灵动岛，其他屏幕用悬浮歌词"
        case .island: "贴在屏幕顶部，悬停或点击展开"
        case .floating: "可拖动的歌词条，位置按显示器记住"
        case .hidden: "只保留菜单栏图标"
        }
    }

    var symbol: String {
        switch self {
        case .automatic: "sparkles"
        case .island: "capsule.tophalf.filled"
        case .floating: "text.bubble"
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

    var presentationStyle: PresentationStyle {
        didSet { defaults.set(presentationStyle.rawValue, forKey: Keys.presentationStyle) }
    }

    var displayPreference: DisplayPreference {
        didSet { save(displayPreference, forKey: Keys.displayPreference) }
    }

    var showsOverFullScreenApps: Bool {
        didSet { defaults.set(showsOverFullScreenApps, forKey: Keys.showsOverFullScreenApps) }
    }

    var islandTrigger: IslandTrigger {
        didSet { defaults.set(islandTrigger.rawValue, forKey: Keys.islandTrigger) }
    }

    /// Floating lyrics ignore the mouse so they never block clicks.
    var floatingClickThrough: Bool {
        didSet { defaults.set(floatingClickThrough, forKey: Keys.floatingClickThrough) }
    }

    var floatingWidth: Double {
        didSet { defaults.set(floatingWidth, forKey: Keys.floatingWidth) }
    }

    /// Show the translation line when the lyrics carry one.
    var showsTranslation: Bool {
        didSet { defaults.set(showsTranslation, forKey: Keys.showsTranslation) }
    }

    /// Seconds added to every lyric time. Positive shows lyrics later.
    var lyricOffset: Double {
        didSet { defaults.set(lyricOffset, forKey: Keys.lyricOffset) }
    }

    /// Translate lyrics that are not in Chinese as soon as they load.
    var translationEnabled: Bool {
        didSet { defaults.set(translationEnabled, forKey: Keys.translationEnabled) }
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

    func model(for engine: TranslationEngine) -> String {
        let value = translationModels[engine.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? engine.defaultModel : value
    }

    func baseURL(for engine: TranslationEngine) -> String {
        let value = translationBaseURLs[engine.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? (engine.compatibleProvider?.baseURL ?? "") : value
    }

    /// Written while the user drags the floating lyrics. Not observed, so a
    /// drag never feeds back into a re-layout.
    @ObservationIgnored
    var floatingPlacement: FloatingPlacement? {
        didSet {
            if let floatingPlacement {
                save(floatingPlacement, forKey: Keys.floatingPlacement)
            } else {
                defaults.removeObject(forKey: Keys.floatingPlacement)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        presentationStyle = defaults.string(forKey: Keys.presentationStyle)
            .flatMap(PresentationStyle.init(rawValue:)) ?? .automatic
        displayPreference = Self.load(DisplayPreference.self, from: defaults, key: Keys.displayPreference)
            ?? .automatic
        showsOverFullScreenApps = defaults.bool(forKey: Keys.showsOverFullScreenApps)
        islandTrigger = defaults.string(forKey: Keys.islandTrigger)
            .flatMap(IslandTrigger.init(rawValue:)) ?? .hover
        floatingClickThrough = defaults.bool(forKey: Keys.floatingClickThrough)
        floatingWidth = defaults.object(forKey: Keys.floatingWidth) as? Double
            ?? Double(FloatingLayout.defaultWidth)
        showsTranslation = defaults.object(forKey: Keys.showsTranslation) as? Bool ?? true
        lyricOffset = defaults.double(forKey: Keys.lyricOffset)
        floatingPlacement = Self.load(FloatingPlacement.self, from: defaults, key: Keys.floatingPlacement)
        translationEnabled = defaults.object(forKey: Keys.translationEnabled) as? Bool ?? true
        translationEngine = defaults.string(forKey: Keys.translationEngine)
            .flatMap(TranslationEngine.init(rawValue:)) ?? .system
        translationModels = defaults.dictionary(forKey: Keys.translationModels) as? [String: String] ?? [:]
        translationBaseURLs = defaults.dictionary(forKey: Keys.translationBaseURLs) as? [String: String] ?? [:]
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
        static let presentationStyle = "v2.presentationStyle"
        static let displayPreference = "v2.displayPreference"
        static let showsOverFullScreenApps = "v2.showsOverFullScreenApps"
        static let islandTrigger = "v2.islandTrigger"
        static let floatingClickThrough = "v2.floatingClickThrough"
        static let floatingWidth = "v2.floatingWidth"
        static let showsTranslation = "v2.showsTranslation"
        static let lyricOffset = "v2.lyricOffset"
        static let floatingPlacement = "v2.floatingPlacement"
        static let translationEnabled = "v2.translation.enabled"
        static let translationEngine = "v2.translation.engine"
        static let translationModels = "v2.translation.models"
        static let translationBaseURLs = "v2.translation.baseURLs"
    }
}
