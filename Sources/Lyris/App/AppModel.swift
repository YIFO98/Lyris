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
    /// 0...1 of the current line already sung (estimated).
    var sung: Double = 0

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
    let autoHide = AutoHideMonitor()
    let hotkeys = HotkeyCenter()

    /// Hidden from the menu bar, a shortcut or a `lyris://` link. Not kept
    /// across launches, so the lyrics never stay hidden by surprise.
    var lyricsHiddenManually = false
    /// Watched apps the user chose to ignore until they quit.
    private(set) var snoozedApps: Set<String> = []
    /// Display that shows full-screen lyrics; its overlay steps aside.
    private(set) var immersiveDisplayID: UInt32?

    /// Captured from a SwiftUI scene so AppKit windows can open Settings.
    @ObservationIgnored var openSettingsAction: (() -> Void)?
    @ObservationIgnored private var overlay: OverlayController?
    @ObservationIgnored private var lyricsWindow: LyricsWindowController?
    @ObservationIgnored private var immersiveWindow: ImmersiveWindowController?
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
        autoHide.onQuit = { [weak self] bundleID in
            self?.snoozedApps.remove(bundleID)
        }
        trackChanges { [weak self] in
            guard let self else { return }
            self.autoHide.watched = self.preferences.autoHideEnabled
                ? Set(self.preferences.watchedApps.map(\.bundleID))
                : []
        }
        hotkeys.onAction = { [weak self] action in
            self?.perform(action)
        }
        trackChanges { [weak self] in
            guard let self else { return }
            self.hotkeys.register(self.preferences.hotkeysEnabled ? self.preferences.hotkeys : [:])
        }
    }

    // MARK: Hiding

    /// Why the on-screen lyrics are hidden now, or nil when they show.
    var hideReason: AutoHide.Reason? {
        AutoHide.reason(
            manual: lyricsHiddenManually,
            running: autoHide.running.subtracting(snoozedApps),
            watched: preferences.watchedApps
        )
    }

    /// Shows the lyrics again: clears a manual hide and ignores the apps
    /// that hide them until those apps quit.
    func showLyricsAnyway() {
        lyricsHiddenManually = false
        snoozedApps.formUnion(autoHide.running)
    }

    func toggleLyricsHidden() {
        if hideReason != nil {
            showLyricsAnyway()
        } else {
            lyricsHiddenManually = true
        }
    }

    // MARK: Commands

    func perform(_ command: LyrisCommand) {
        switch command {
        case .hide: lyricsHiddenManually = true
        case .show: showLyricsAnyway()
        case .toggle: toggleLyricsHidden()
        case .immersive: toggleImmersive()
        case .like: spotify.toggleCurrentTrackSaved()
        }
    }

    func perform(_ action: HotkeyAction) {
        switch action {
        case .toggleLyrics: toggleLyricsHidden()
        case .toggleLike:
            if spotify.canSaveCurrentTrack {
                spotify.toggleCurrentTrackSaved()
            } else {
                NSSound.beep()
            }
        case .earlier: preferences.lyricOffset -= 0.5
        case .later: preferences.lyricOffset += 0.5
        case .immersive: toggleImmersive()
        }
    }

    // MARK: Windows

    func openLyricsWindow() {
        if lyricsWindow == nil {
            lyricsWindow = LyricsWindowController(model: self)
        }
        lyricsWindow?.show()
    }

    /// Full-screen lyrics on `screen`; nil picks the display under the
    /// pointer. Asking again for the same display leaves full screen.
    func toggleImmersive(on screen: NSScreen? = nil) {
        if let immersiveWindow, immersiveWindow.isShowing,
           screen == nil || immersiveWindow.screen == screen {
            immersiveWindow.leave()
            return
        }
        showImmersive(on: screen)
    }

    func showImmersive(on screen: NSScreen? = nil) {
        let pointer = NSEvent.mouseLocation
        guard let target = screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(pointer) })
            ?? NSScreen.main else { return }
        if immersiveWindow == nil {
            immersiveWindow = ImmersiveWindowController(model: self) { [weak self] displayID in
                self?.immersiveDisplayID = displayID
            }
        }
        immersiveWindow?.show(on: target)
    }

    /// Display showing full-screen lyrics, if any.
    var immersiveScreen: NSScreen? { immersiveWindow?.screen }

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

    /// Switching from the island, card or desktop lyrics shown on
    /// `display`. Follows "所有屏幕一起换" in Settings.
    func switchStyle(_ style: OverlayStyle, from display: DisplayDescriptor) {
        let result = DisplayStyleResolver.switching(
            to: style,
            from: display,
            among: displays.displays,
            rules: preferences.displayRules,
            defaultStyle: preferences.defaultStyle,
            everywhere: preferences.styleSwitchEverywhere
        )
        preferences.defaultStyle = result.defaultStyle
        preferences.displayRules = result.rules
    }

    /// Same style on every connected display. The default style for new
    /// displays stays as set in settings.
    func setStyleEverywhere(_ style: OverlayStyle) {
        let result = DisplayStyleResolver.showing(
            style,
            on: displays.displays,
            rules: preferences.displayRules,
            defaultStyle: preferences.defaultStyle
        )
        preferences.displayRules = result.rules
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
            progress: document.lineProgress(at: position, trackDuration: player.track?.duration ?? 0),
            sung: document.sweepProgress(at: position, trackDuration: player.track?.duration ?? 0)
        )
    }

    /// Sweep progress for the playing line, or nil when the sweep is off
    /// or there is nothing to sing.
    func sweep(_ moment: LyricMoment) -> Double? {
        guard preferences.sweepLyrics, let current = moment.current, !current.isInterlude else { return nil }
        return moment.sung
    }

    /// Redraw pace for lyric views: smooth while the sweep runs, otherwise
    /// ten times a second. Nothing moves while playback is paused.
    var lyricTimeline: AnimationTimelineSchedule {
        .animation(minimumInterval: preferences.sweepLyrics ? 1.0 / 24 : 0.1, paused: !player.isPlaying)
    }

    /// Sweep progress for `line` when it is the playing line of `document`.
    func sweep(for line: LyricLine, in document: LyricsDocument) -> Double? {
        guard preferences.sweepLyrics, !line.isInterlude else { return nil }
        return document.sweepProgress(at: lyricPosition(), trackDuration: player.track?.duration ?? 0)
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
