import AppKit
import LyrisKit
import Observation
import SwiftUI

/// The lyric lines around the playback position.
struct LyricMoment: Equatable {
    var index: Int?
    var previous: LyricLine?
    var current: LyricLine?
    var next: LyricLine?
    /// 0...1 through the current line.
    var progress: Double = 0

    static let empty = LyricMoment()
}

/// Composition root: owns the player, lyrics, displays and windows.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let preferences: Preferences
    let player = PlayerController()
    let displays = DisplayMonitor()
    let lyrics: LyricsController
    let spotify: SpotifyAccount
    let usage: UsageTracker

    /// Captured from a SwiftUI scene so AppKit windows can open Settings.
    @ObservationIgnored var openSettingsAction: (() -> Void)?
    @ObservationIgnored private var overlay: OverlayController?
    @ObservationIgnored private var lyricsWindow: LyricsWindowController?
    @ObservationIgnored private var started = false

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    static var dataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lyris", isDirectory: true)
    }

    private init() {
        let preferences = Preferences()
        self.preferences = preferences
        let usage = UsageTracker(directory: Self.dataDirectory, preferences: preferences)
        self.usage = usage
        lyrics = LyricsController(
            directory: Self.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true),
            userAgent: "Lyris/\(Self.version) (https://github.com/YIFO98/Lyris)",
            preferences: preferences,
            usage: usage
        )
        spotify = SpotifyAccount(preferences: preferences)
    }

    func start() {
        guard !started else { return }
        started = true
        player.start()
        overlay = OverlayController(model: self)
        trackChanges { [weak self] in
            guard let self else { return }
            self.lyrics.trackDidChange(self.player.track)
        }
        trackChanges { [weak self] in
            guard let self else { return }
            self.spotify.trackDidChange(self.player.track)
        }
    }

    // MARK: Windows

    func openLyricsWindow() {
        if lyricsWindow == nil {
            lyricsWindow = LyricsWindowController(model: self)
        }
        lyricsWindow?.show()
    }

    /// Puts cards or desktop lyrics back to their default spot on every display.
    func resetPlacements(for style: OverlayStyle) {
        preferences.placements.removeAll { $0.style == style }
        overlay?.relayout()
    }

    // MARK: Displays

    func style(for display: DisplayDescriptor) -> OverlayStyle {
        DisplayStyleResolver.style(
            for: display,
            among: displays.displays,
            rules: preferences.displayRules,
            defaultStyle: preferences.defaultStyle
        )
    }

    /// `nil` makes the display follow the default style again.
    func setStyle(_ style: OverlayStyle?, for display: DisplayDescriptor) {
        preferences.displayRules = DisplayStyleResolver.setting(
            style,
            for: display,
            among: displays.displays,
            in: preferences.displayRules
        )
    }

    /// Same style on every display: sets the default and clears overrides.
    func setStyleEverywhere(_ style: OverlayStyle) {
        preferences.defaultStyle = style
        preferences.displayRules = []
    }

    func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if let openSettingsAction {
            openSettingsAction()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    // MARK: Lyrics timing

    /// Playback position on the lyric timeline (calibration applied).
    func lyricPosition() -> TimeInterval {
        player.position() - preferences.lyricOffset
    }

    func moment() -> LyricMoment {
        guard let document = lyrics.document, document.kind == .synced else { return .empty }
        let position = lyricPosition()
        guard let index = document.activeLineIndex(at: position) else {
            return LyricMoment(next: document.lines.first)
        }
        let lines = document.lines
        return LyricMoment(
            index: index,
            previous: index > 0 ? lines[index - 1] : nil,
            current: lines[index],
            next: index + 1 < lines.count ? lines[index + 1] : nil,
            progress: document.lineProgress(at: position, trackDuration: player.track?.duration ?? 0)
        )
    }

    /// Seconds the current line lasts, for scrolling long lines in time.
    func lineDuration(_ moment: LyricMoment) -> TimeInterval {
        guard let current = moment.current else { return 4 }
        if let next = moment.next { return max(1, next.time - current.time) }
        let end = player.track?.duration ?? current.time + 4
        return max(1, end - current.time)
    }

    /// What goes under the current line: its translation when there is one
    /// (and translations are shown), otherwise the next line.
    func secondLine(_ moment: LyricMoment, preferTranslation: Bool = true) -> String {
        if preferTranslation, preferences.showsTranslation,
           let translation = moment.current?.translation, !translation.isEmpty {
            return translation
        }
        if let next = moment.next, !next.isInterlude {
            return next.text
        }
        return ""
    }

    /// Text for the main line when no synced line is playing.
    func statusLine() -> String {
        guard let track = player.track else { return "" }
        switch lyrics.state {
        case .loading: return "正在找歌词…"
        case .notFound: return "\(track.title) · 没有找到歌词"
        case .failed(let message): return message
        case .loaded(let document) where document.kind == .instrumental: return "纯音乐 · \(track.title)"
        case .loaded(let document) where document.kind == .unsynced: return "\(track.title) · 歌词没有时间轴"
        default: return "\(track.title) · \(track.artist)"
        }
    }

    /// Cover tint, brightened to read on dark backgrounds.
    var artworkColor: Color? {
        player.artwork.map { Color(nsColor: $0.tint).lifted() }
    }

    /// Seeks so that `line` starts now.
    func seek(to line: LyricLine) {
        player.seek(to: max(0, line.time + preferences.lyricOffset + 0.05))
    }
}

/// Re-runs `body` whenever an observable value it read changes.
@MainActor
func trackChanges(_ body: @escaping @MainActor () -> Void) {
    withObservationTracking {
        body()
    } onChange: {
        Task { @MainActor in trackChanges(body) }
    }
}
