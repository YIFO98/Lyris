import Foundation

// MARK: - Global hotkeys

/// A key with modifiers, stored by macOS virtual key code so it does not
/// depend on the keyboard layout.
public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Since macOS 15, shortcuts made of Option and Shift alone are not
    /// delivered to other apps, so a global shortcut needs ⌘ or ⌃.
    public var isAllowed: Bool {
        (modifiers.contains(.command) || modifiers.contains(.control)) && Self.keyNames[keyCode] != nil
    }

    /// "⌃⌥⌘L", in the order macOS menus use.
    public var displayString: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + (Self.keyNames[keyCode] ?? "?")
    }

    /// Names of the keys a shortcut can use, by ANSI virtual key code.
    static let keyNames: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
        36: "↩", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
        45: "N", 46: "M", 47: ".", 48: "⇥", 49: tr("空格", "Space"), 50: "`",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11",
        109: "F10", 111: "F12", 118: "F4", 120: "F2", 122: "F1",
        115: "↖", 116: "⇞", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    static let hyper: Modifiers = [.control, .option, .command]
}

/// What a global shortcut can do.
public enum HotkeyAction: String, Codable, CaseIterable, Sendable, Identifiable {
    case toggleLyrics
    case toggleLike
    case earlier
    case later
    case immersive
    case volumeUp
    case volumeDown

    public var id: Self { self }

    /// The actions that existed before round 7. Saved shortcuts from then
    /// get the new actions' defaults added; a shortcut someone cleared on
    /// purpose stays cleared.
    public static let round6Actions: Set<HotkeyAction> = [.toggleLyrics, .toggleLike, .earlier, .later, .immersive]

    public var title: String {
        switch self {
        case .toggleLyrics: tr("显示 / 隐藏歌词", "Show / hide lyrics")
        case .toggleLike: tr("收藏 / 取消收藏当前歌", "Like / unlike this song")
        case .earlier: tr("歌词提前 0.5 秒", "Lyrics 0.5 s earlier")
        case .later: tr("歌词推后 0.5 秒", "Lyrics 0.5 s later")
        case .immersive: tr("沉浸全屏 开 / 关", "Immersive full screen on / off")
        case .volumeUp: tr("音量调高", "Volume up")
        case .volumeDown: tr("音量调低", "Volume down")
        }
    }

    /// ⌃⌥⌘ plus a key: rarely taken by other apps.
    public var defaultCombo: KeyCombo {
        switch self {
        case .toggleLyrics: KeyCombo(keyCode: 37, modifiers: KeyCombo.hyper) // L
        case .toggleLike: KeyCombo(keyCode: 1, modifiers: KeyCombo.hyper) // S
        case .earlier: KeyCombo(keyCode: 123, modifiers: KeyCombo.hyper) // ←
        case .later: KeyCombo(keyCode: 124, modifiers: KeyCombo.hyper) // →
        case .immersive: KeyCombo(keyCode: 3, modifiers: KeyCombo.hyper) // F
        case .volumeUp: KeyCombo(keyCode: 126, modifiers: KeyCombo.hyper) // ↑
        case .volumeDown: KeyCombo(keyCode: 125, modifiers: KeyCombo.hyper) // ↓
        }
    }

    /// Adds the default of every action not in `known`, unless its keys
    /// are already taken by another action.
    public static func addingNewDefaults(to bindings: [HotkeyAction: KeyCombo], known: Set<HotkeyAction>) -> [HotkeyAction: KeyCombo] {
        var result = bindings
        for action in allCases where !known.contains(action) && result[action] == nil {
            let combo = action.defaultCombo
            if conflict(for: combo, assigning: action, in: result) == nil {
                result[action] = combo
            }
        }
        return result
    }

    public static var defaults: [HotkeyAction: KeyCombo] {
        Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.defaultCombo) })
    }

    /// The action already using `combo`, other than `action`.
    public static func conflict(for combo: KeyCombo, assigning action: HotkeyAction, in bindings: [HotkeyAction: KeyCombo]) -> HotkeyAction? {
        bindings.first { $0.key != action && $0.value == combo }?.key
    }
}

// MARK: - Links

/// `lyris://…` links, for Shortcuts automations (a Focus turning on, an
/// app opening) and for scripts.
public enum LyrisCommand: Equatable, Sendable {
    case hide
    case show
    case toggle
    case immersive
    case like

    /// Accepts `lyris://hide` and `lyris:hide`, in any letter case.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == "lyris" else { return nil }
        var name = (url.host ?? "").lowercased()
        if name.isEmpty {
            name = url.absoluteString.dropFirst("lyris:".count)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()
        }
        switch name {
        case "hide": self = .hide
        case "show": self = .show
        case "toggle": self = .toggle
        case "immersive", "fullscreen": self = .immersive
        case "like": self = .like
        default: return nil
        }
    }

    public var url: URL {
        switch self {
        case .hide: URL(string: "lyris://hide")!
        case .show: URL(string: "lyris://show")!
        case .toggle: URL(string: "lyris://toggle")!
        case .immersive: URL(string: "lyris://immersive")!
        case .like: URL(string: "lyris://like")!
        }
    }
}

// MARK: - Auto hide

/// An app that hides the lyrics while it runs, such as a screen recorder.
public struct WatchedApp: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var bundleID: String
    public var name: String

    public var id: String { bundleID }

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }

    /// On by default: OBS only runs when someone records or streams.
    public static let defaults = [WatchedApp(bundleID: "com.obsproject.obs-studio", name: "OBS Studio")]

    /// Offered in Settings. Some of these stay open all day, so they are
    /// not on by default.
    public static let suggestions = [
        WatchedApp(bundleID: "com.obsproject.obs-studio", name: "OBS Studio"),
        WatchedApp(bundleID: "com.apple.screencaptureui", name: tr("截屏与录屏（⌘⇧5）", "Screenshot and recording (⌘⇧5)")),
        WatchedApp(bundleID: "com.apple.QuickTimePlayerX", name: "QuickTime Player"),
        WatchedApp(bundleID: "com.loom.desktop", name: "Loom"),
        WatchedApp(bundleID: "us.zoom.xos", name: "Zoom"),
        WatchedApp(bundleID: "com.tencent.meeting", name: tr("腾讯会议", "Tencent Meeting")),
        WatchedApp(bundleID: "com.microsoft.teams2", name: "Microsoft Teams"),
    ]
}

/// Decides whether the lyrics should be hidden right now.
public enum AutoHide {
    public enum Reason: Equatable, Sendable {
        /// The user hid them (menu, shortcut or link).
        case manual
        /// A watched app is running.
        case app(String)
    }

    public static func reason(manual: Bool, running bundleIDs: Set<String>, watched: [WatchedApp]) -> Reason? {
        if manual { return .manual }
        if let app = watched.first(where: { bundleIDs.contains($0.bundleID) }) {
            return .app(app.name)
        }
        return nil
    }
}

// MARK: - Immersive lyrics

/// Type sizes for full-screen lyrics, from the display's size.
public struct ImmersiveMetrics: Equatable, Sendable {
    /// Every lyric line. Lines keep one size so nothing jumps; the playing
    /// line is lit and the rest are dimmed.
    public var line: Double
    public var translation: Double
    /// Between lines.
    public var spacing: Double
    /// Song title beside the lyrics.
    public var title: Double

    public init(screenWidth: Double, screenHeight: Double) {
        // About seven lines fit on the screen's height; wide screens are
        // capped so a typical line of about 30 letters fits in the column.
        let byHeight = screenHeight / 18
        let byWidth = screenWidth / 30
        line = min(max(min(byHeight, byWidth), 28), 80).rounded()
        translation = (line * 0.55).rounded()
        spacing = (line * 0.6).rounded()
        title = (line * 0.6).rounded()
    }
}
