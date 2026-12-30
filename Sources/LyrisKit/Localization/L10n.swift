import Foundation

/// The interface language. Lyris carries its two languages in code: every
/// string shown to the user is written as `tr("中文", "English")`, so a
/// missing translation is a compile error, not a blank label, and nothing
/// has to be packaged beside the binary.
///
/// The language is chosen once at launch and stays for the life of the
/// process; changing it in settings takes effect when Lyris reopens.
public enum L10n {
    public enum Language: String, Sendable {
        case chinese = "zh-Hans"
        case english = "en"
    }

    /// Set at launch, before any view is built. Tests leave it at Chinese.
    public static var language: Language {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }

    private static let lock = NSLock()
    private static var stored: Language = .chinese

    public static var isEnglish: Bool { language == .english }

    /// The language to use when the user has not picked one: Chinese for a
    /// Mac set to any kind of Chinese, English for everyone else.
    public static func language(forPreferred identifiers: [String]) -> Language {
        guard let first = identifiers.first?.lowercased() else { return .chinese }
        return first.hasPrefix("zh") || first.hasPrefix("yue") ? .chinese : .english
    }

    /// Names that are also stored (in the usage ledger and in archive file
    /// names) stay as they are on disk; this turns them into what to show.
    public static func service(_ stored: String) -> String {
        guard isEnglish else { return stored }
        switch stored {
        case "通义千问": return "Qwen"
        case "系统翻译": return "System translation"
        case "共享词库": return "Shared Pack"
        case "本地导入": return "Imported"
        case "酷狗词库": return "Kugou"
        case "音乐 App": return "Music App"
        default: return stored
        }
    }
}

/// The string for the current interface language. Only the one in use is
/// evaluated.
public func tr(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    L10n.isEnglish ? english() : chinese()
}
