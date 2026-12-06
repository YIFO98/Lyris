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
        lyrics = LyricsController(
            directory: Self.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true),
            userAgent: "Lyris/\(Self.version) (https://github.com/YIFO98/Lyris)",
            preferences: preferences
        )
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
    }

    // MARK: Windows

    func openLyricsWindow() {
        if lyricsWindow == nil {
            lyricsWindow = LyricsWindowController(model: self)
        }
        lyricsWindow?.show()
    }

    /// Puts the floating lyrics back to the default spot on the chosen display.
    func resetFloatingPosition() {
        preferences.floatingPlacement = nil
        overlay?.relayout()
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
