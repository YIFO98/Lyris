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
    let history: ListeningHistoryController
    let sharedTranslations: SharedTranslationController
    let spotify: SpotifyAccount
    let usage: UsageTracker
    let autoHide = AutoHideMonitor()
    let hotkeys = HotkeyCenter()
    let updater = UpdateController()

    /// Hidden from the menu bar, a shortcut or a `lyris://` link. Not kept
    /// across launches, so the lyrics never stay hidden by surprise.
    var lyricsHiddenManually = false
    /// Watched apps the user chose to ignore until they quit.
    private(set) var snoozedApps: Set<String> = []
    /// Display that shows full-screen lyrics; its overlay steps aside.
    private(set) var immersiveDisplayID: UInt32?
    /// Current lyric text shown in the macOS top menu bar when `showsMenuBarLyrics` is on.
    private(set) var currentMenuBarLyric: String?
    /// Horizontal follow-scroll fraction (`0...1`) when `currentMenuBarLyric` exceeds `menuBarLyricsWidth`.
    private(set) var menuBarScrollFraction: Double = 0
    @ObservationIgnored private var menuBarLyricTask: Task<Void, Never>?
    /// Bumped when the volume changes from the scroll wheel or a shortcut,
    /// so the surfaces flash the level.
    private(set) var volumeFeedback = 0
    /// Dismissed for the current sitting when the user keeps online cover lookup off.
    private(set) var dismissedOnlineArtworkHint = false

    @ObservationIgnored private var overlay: OverlayController?
    @ObservationIgnored private var lyricsWindow: LyricsWindowController?
    @ObservationIgnored private var immersiveWindow: ImmersiveWindowController?
    @ObservationIgnored private var settingsWindow: SettingsWindowController?
    @ObservationIgnored private var updatePromptWindow: UpdatePromptWindowController?
    @ObservationIgnored private var started = false
    /// The lookup switches as last seen, to tell "just turned on".
    @ObservationIgnored private var foundCoversOnline = false
    @ObservationIgnored private var foundLyricsByOtherName = false
    @ObservationIgnored private var foundLyricsFromSupplementalSources = false

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    static var dataDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Lyris", isDirectory: true)
    }

    private init() {
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
        let preferences = Preferences()
        self.preferences = preferences
        let usage = UsageTracker(directory: Self.dataDirectory, preferences: preferences)
        self.usage = usage
        let userAgent = "Lyris/\(Self.version) (https://github.com/YIFO98/Lyris)"
        let aliasAllowed: @Sendable () async -> Bool = {
            await MainActor.run { preferences.findsLyricsByOtherName }
        }
        let artworkAllowedSync: @MainActor @Sendable () -> Bool = {
            PublicBuildPolicy.allowsAppleCatalogueArtwork && preferences.findsMusicArtworkOnline
        }
        let artworkAllowed: @Sendable () async -> Bool = {
            await MainActor.run(body: artworkAllowedSync)
        }
        let iTunes = ITunesAliasResolver(
            userAgent: userAgent,
            isAliasAllowed: aliasAllowed,
            isArtworkAllowed: artworkAllowed
        )
        let lyricsController = LyricsController(
            directory: Self.dataDirectory.appendingPathComponent("Lyrics", isDirectory: true),
            userAgent: userAgent,
            preferences: preferences,
            usage: usage,
            aliasResolver: iTunes
        )
        lyrics = lyricsController
        history = ListeningHistoryController(
            directory: Self.dataDirectory.appendingPathComponent("History", isDirectory: true),
            isEnabled: preferences.recordsListeningHistory
        )
        sharedTranslations = SharedTranslationController(store: lyricsController.store) { [weak lyricsController] in
            lyricsController?.translationSettingsChanged()
        }
        spotify = SpotifyAccount(preferences: preferences)
        player.isOnlineArtworkAllowed = artworkAllowedSync
        player.artworkFallback = { track in
            guard await artworkAllowed() else { return nil }
            return try? await iTunes.artworkURL(for: track)
        }
        player.artworkVerification = { track in
            guard await artworkAllowed() else { return nil }
            return try? await iTunes.verifiedArtworkURL(for: track)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        trackChanges { [weak self] in
            guard let self else { return }
            self.player.sourcePreference = self.preferences.playerSource
        }
        history.start(isEnabled: preferences.recordsListeningHistory)
        player.onLiveSnapshot = { [weak self] snapshot, source, uptime in
            self?.history.observe(snapshot: snapshot, source: source, at: uptime)
        }
        trackChanges { [weak self] in
            guard let self else { return }
            self.history.setRecordingEnabled(self.preferences.recordsListeningHistory)
        }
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
        trackChanges { [weak self] in
            guard let self else { return }
            self.notePlaying(self.player.queueTrack, from: self.player.source)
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
        trackChanges { [weak self] in
            guard let self else { return }
            let groupByArtist = self.preferences.organizesArchiveByArtist
            Task {
                await self.lyrics.store.setGroupTranslationsByArtist(groupByArtist)
                if groupByArtist {
                    _ = await self.lyrics.store.organizeTranslationsByArtist(looseFilesOnly: true)
                }
            }
        }
        trackChanges { [weak self] in
            guard let self else { return }
            _ = self.preferences.menuBarLyricsContent
            _ = self.preferences.menuBarLyricsWidth
            self.updateMenuBarLyricMonitor()
        }
        // A lookup switched on applies to the playing song at once, not
        // from the next one: otherwise the switch looks broken. Turning a
        // switch off immediately cancels any in-flight work for that service.
        foundCoversOnline = PublicBuildPolicy.allowsAppleCatalogueArtwork && preferences.findsMusicArtworkOnline
        trackChanges { [weak self] in
            guard let self else { return }
            let on = PublicBuildPolicy.allowsAppleCatalogueArtwork && self.preferences.findsMusicArtworkOnline
            let turnedOn = on && !self.foundCoversOnline
            let turnedOff = !on && self.foundCoversOnline
            self.foundCoversOnline = on
            if turnedOn {
                self.player.artworkFallbackTurnedOn()
            } else if turnedOff {
                self.player.artworkFallbackTurnedOff()
            }
        }
        foundLyricsByOtherName = preferences.findsLyricsByOtherName
        trackChanges { [weak self] in
            guard let self else { return }
            let on = self.preferences.findsLyricsByOtherName
            let turnedOn = on && !self.foundLyricsByOtherName
            self.foundLyricsByOtherName = on
            if turnedOn { self.lyrics.retryIfNotFound() }
        }
        foundLyricsFromSupplementalSources = PublicBuildPolicy.allowsSupplementalKugouLyrics
            && preferences.findsLyricsFromSupplementalSources
        trackChanges { [weak self] in
            guard let self else { return }
            let on = PublicBuildPolicy.allowsSupplementalKugouLyrics
                && self.preferences.findsLyricsFromSupplementalSources
            let turnedOn = on && !self.foundLyricsFromSupplementalSources
            self.foundLyricsFromSupplementalSources = on
            if turnedOn { self.lyrics.retryIfNotFound() }
        }
        updater.onPromptableRelease = { [weak self] release in
            self?.presentUpdatePrompt(for: release)
        }
        updater.scheduleLaunchCheckIfNeeded()
        sharedTranslations.scheduleLaunchSyncIfNeeded()
    }

    private func updateMenuBarLyricMonitor() {
        let active = preferences.showsMenuBarLyrics && player.track != nil && hideReason == nil
        guard active else {
            menuBarLyricTask?.cancel()
            menuBarLyricTask = nil
            if currentMenuBarLyric != nil { currentMenuBarLyric = nil }
            if menuBarScrollFraction != 0 { menuBarScrollFraction = 0 }
            return
        }
        refreshMenuBarLyricNow()
        guard menuBarLyricTask == nil else { return }
        menuBarLyricTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let isPlaying = self?.player.isPlaying ?? false
                let scrolls = self.map {
                    if let text = $0.currentMenuBarLyric {
                        return MenuBarGlyph.needsScrolling(lyric: text, maxWidth: $0.preferences.menuBarLyricsWidth)
                    }
                    return false
                } ?? false
                try? await Task.sleep(for: .milliseconds(isPlaying && scrolls ? 75 : 300))
                guard !Task.isCancelled, let self else { break }
                self.refreshMenuBarLyricNow()
            }
        }
    }

    private func refreshMenuBarLyricNow() {
        guard preferences.showsMenuBarLyrics, let track = player.track, hideReason == nil else {
            if currentMenuBarLyric != nil { currentMenuBarLyric = nil }
            if menuBarScrollFraction != 0 { menuBarScrollFraction = 0 }
            return
        }
        let nextText: String
        let moment = self.moment()
        if let line = moment.current {
            if line.isInterlude {
                nextText = "♪ \(track.title)"
            } else {
                let hasTrans = preferences.showsTranslation && (line.translation?.isEmpty == false)
                let trans = line.translation ?? ""
                switch preferences.menuBarLyricsContent {
                case .bilingualScroll:
                    nextText = hasTrans ? "\(line.text)  ·  \(trans)" : line.text
                case .translationFirst:
                    nextText = hasTrans ? trans : line.text
                case .originalOnly:
                    nextText = line.text
                }
            }
        } else {
            nextText = track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
        }
        if currentMenuBarLyric != nextText {
            currentMenuBarLyric = nextText
        }

        let nextScroll: Double
        if moment.current != nil,
           MenuBarGlyph.needsScrolling(lyric: nextText, maxWidth: preferences.menuBarLyricsWidth) {
            // Hold briefly at start (0...0.12), glide smoothly across (0.12...0.78),
            // then hold the end/translation steady (0.78...1.0) so it is easy to read.
            let p = min(1, max(0, moment.progress))
            let raw: Double
            if p <= 0.12 {
                raw = 0
            } else if p >= 0.78 {
                raw = 1
            } else {
                let t = (p - 0.12) / (0.78 - 0.12)
                raw = (1 - cos(t * .pi)) / 2
            }
            nextScroll = (raw * 120).rounded() / 120
        } else {
            nextScroll = 0
        }
        if abs(menuBarScrollFraction - nextScroll) > 0.004 {
            menuBarScrollFraction = nextScroll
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
        case .like: toggleLike()
        }
    }

    func perform(_ action: HotkeyAction) {
        switch action {
        case .toggleLyrics: toggleLyricsHidden()
        case .toggleLike:
            if canLikeCurrentTrack {
                toggleLike()
            } else {
                NSSound.beep()
            }
        case .earlier: preferences.lyricOffset -= 0.5
        case .later: preferences.lyricOffset += 0.5
        case .immersive: toggleImmersive()
        case .volumeUp: adjustVolume(by: 5)
        case .volumeDown: adjustVolume(by: -5)
        }
    }

    // MARK: Playback

    /// The heart: Liked Songs on Spotify (signed in), favorite in Apple Music.
    var canLikeCurrentTrack: Bool {
        player.source == .appleMusic ? player.isFavorite != nil : spotify.canSaveCurrentTrack
    }

    var isCurrentTrackLiked: Bool? {
        player.source == .appleMusic ? player.isFavorite : spotify.isCurrentTrackSaved
    }

    var isUpdatingLike: Bool {
        player.source == .appleMusic ? player.isUpdatingFavorite : spotify.isUpdatingSaved
    }

    /// Why the last favorite / like attempt could not be saved, shown in tooltips and notices.
    var likeMessage: String? {
        player.source == .appleMusic ? player.musicLibraryMessage : spotify.libraryMessage
    }

    /// Incremented when Apple Music rejects favoriting an unadded streaming track.
    var likeNoticeTrigger: Int {
        player.musicLibraryNoticeCount
    }

    func toggleLike() {
        if player.source == .appleMusic {
            if let favorite = player.isFavorite { player.setFavorite(!favorite) }
        } else {
            spotify.toggleCurrentTrackSaved()
        }
    }

    /// From the scroll wheel or a shortcut: also flashes the level.
    func adjustVolume(by delta: Int) {
        guard player.volume != nil else { return }
        player.adjustVolume(by: delta)
        volumeFeedback += 1
    }

    /// Spotify's own AppleScript knows list repeat only; one song comes
    /// from the Web API, and is shown from there.
    var repeatMode: RepeatMode? {
        guard let local = player.repeatMode else { return nil }
        if player.source == .spotify, local != .off, spotify.canControlPlayback,
           spotify.playback?.repeatMode == .one {
            return .one
        }
        return local
    }

    var canRepeatOne: Bool {
        player.source == .appleMusic || spotify.canControlPlayback
    }

    func setRepeat(_ mode: RepeatMode) {
        guard player.source == .spotify, spotify.canControlPlayback else {
            player.setRepeat(mode == .one && player.source == .spotify ? .all : mode)
            return
        }
        // Signed in: Spotify takes all three from the Web API; the local
        // reading follows a moment later.
        player.setRepeat(mode, sendToApp: false)
        Task {
            if !(await spotify.setRepeat(mode)) {
                player.setRepeat(mode == .one ? .all : mode)
            }
        }
    }

    func cycleRepeat() {
        setRepeat((repeatMode ?? .off).next(allowsOne: canRepeatOne))
    }

    /// Spotify Connect and playlists need the Web API (Premium); the rest
    /// works for every account and for Apple Music.
    var showsSpotifyPlaybackExtras: Bool {
        player.source == .spotify && spotify.isSignedIn
    }

    // MARK: Up next

    /// The lyrics window shows the queue in place of the cover.
    var lyricsWindowShowsQueue = false

    /// Spotify's queue (signed in) or the songs after this one in the
    /// Music app's playlist.
    var upNext: [UpNextItem] {
        if let previewUpNext { return previewUpNext }
        if player.source == .appleMusic { return player.upNext }
        let liked = spotify.likedByURI
        return spotify.queue.map { queued in
            var item = queued.upNext
            item.isLiked = liked[queued.uri]
            return item
        }
    }

    /// The songs before the playing one, listed above the queue so it can
    /// be scrolled back: what played in this sitting (Spotify, or Apple Music
    /// online pages without a readable playlist) or the playlist's earlier
    /// songs (Music).
    var upEarlier: [UpNextItem] {
        if previewUpNext != nil { return previewUpEarlier }
        if player.source == .appleMusic {
            if player.upNextUnavailable {
                return playedEarlier
            }
            return player.upEarlier
        }
        let liked = spotify.likedByURI
        return playedEarlier.map { played in
            var item = played
            item.isLiked = played.uri.flatMap { liked[$0] }
            return item
        }
    }

    /// Sample songs for the CI previews, which have no player to ask.
    var previewUpNext: [UpNextItem]?
    var previewUpEarlier: [UpNextItem] = []

    /// What Lyris saw play before the current song in this sitting, oldest first.
    private(set) var playedEarlier: [UpNextItem] = []
    @ObservationIgnored private var playHistory = PlayHistory()
    @ObservationIgnored private var lastPlayed: (track: Track?, source: PlayerSource)?

    /// Keeps the list of earlier songs: the song that was playing joins it,
    /// the one playing now leaves it. Starts over with another player.
    private func notePlaying(_ track: Track?, from source: PlayerSource) {
        if let lastPlayed, lastPlayed.source == source,
           MusicLibraryMatcher.isSamePlayingSong(lastPlayed.track, as: track) {
            // Remember late metadata for replay without recording a second play.
            self.lastPlayed = (track, source)
            return
        }
        if let lastPlayed, lastPlayed.source != source {
            playHistory.removeAll()
        } else if let previous = lastPlayed?.track, track != nil {
            // Nothing playing (player closed, stopped) is not a song change.
            playHistory.record(previous)
        }
        if let track { playHistory.forget(track) }
        if track != nil || lastPlayed?.source != source {
            lastPlayed = (track, source)
        }
        let earlier = playHistory.items
        playedEarlier = earlier
        spotify.earlierURIs = source == .spotify ? earlier.compactMap(\.uri) : []
    }

    /// Why the list is empty, or a caveat about its order.
    var upNextNote: String? {
        if previewUpNext != nil { return nil }
        if player.source == .appleMusic {
            if player.upNextTimedOut {
                return tr(
                    "「音乐」App 暂时响应超时，请稍后刷新队列再试",
                    "Music did not respond in time. Try refreshing the queue in a moment"
                )
            }
            if player.upNextUnavailable {
                return tr(
                    "Apple Music 在线页面不开放待播队列，播放资料库里的歌单时才会显示",
                    "Apple Music shares no queue for songs from its online pages. Play a playlist from your library to see one"
                )
            }
            if player.isShuffling == true { return tr("随机播放中，实际顺序以「音乐」为准", "Shuffle is on; Music decides the real order") }
            return player.upNext.isEmpty ? tr("当前歌单后面没有歌了", "Nothing left in this playlist") : nil
        }
        if !spotify.isSignedIn { return tr("在「设置 › 通用」登录 Spotify 后能看队列", "Sign in to Spotify in Settings › General to see the queue") }
        if spotify.playbackAccess == .needsSignIn { return tr("要在设置里重新登录 Spotify 一次才能看队列", "Sign in to Spotify again in Settings to see the queue") }
        if spotify.queue.isEmpty { return spotify.playerMessage ?? tr("队列是空的", "The queue is empty") }
        return nil
    }

    func refreshUpNext() {
        guard previewUpNext == nil else { return }
        if player.source == .appleMusic {
            player.refreshUpNext()
        } else {
            spotify.refreshPlaybackExtras(force: true)
        }
    }

    func playUpNext(_ item: UpNextItem) {
        if player.source == .appleMusic {
            if item.playlistIndex != nil {
                guard player.upNext.contains(item) || player.upEarlier.contains(item) else { return }
                player.playPlaylistTrack(item)
                return
            }
            let revision = player.queueRevision
            Task { @MainActor [weak self] in
                guard let self, self.player.source == .appleMusic, self.player.queueRevision == revision,
                      item.isEarlier, item.uri == nil, self.upEarlier.contains(item) else { return }
                let ok = (try? await PlayerBridge(source: .appleMusic).playMusicLibraryTrack(
                    title: item.title,
                    artist: item.artist,
                    duration: item.duration ?? 0
                )) ?? false
                if ok, self.player.source == .appleMusic { self.player.refresh() }
            }
            return
        }
        if player.source == .spotify, let uri = item.uri {
            let context = spotify.playback?.contextURI
            let useWebAPI = spotify.isSignedIn && spotify.playbackAccess != .needsSignIn
            // What should come after it if Spotify cannot jump inside the
            // playlist: the rest of the queue, and for an earlier song the
            // one playing now first.
            let queued = spotify.queue.map(\.uri)
            let following: [String]
            if item.isEarlier {
                following = [player.track?.id].compactMap { $0 } + queued
            } else if let index = queued.firstIndex(of: uri) {
                following = Array(queued[(index + 1)...])
            } else {
                following = []
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if useWebAPI {
                    // Web API switches tracks silently in the background without popping up Spotify's desktop window.
                    let ok = await self.spotify.playTrack(uri, following: following)
                    if !ok {
                        self.player.playTrack(uri, inContext: context)
                    }
                } else {
                    self.player.playTrack(uri, inContext: context)
                }
                try? await Task.sleep(for: .milliseconds(900))
                self.spotify.refreshPlaybackExtras(force: true)
            }
        }
    }

    // MARK: Windows

    func openLyricsWindow(showingQueue: Bool = false) {
        if showingQueue { lyricsWindowShowsQueue = true }
        if lyricsWindow == nil {
            lyricsWindow = LyricsWindowController(model: self)
        }
        lyricsWindow?.show()
    }

    /// Opens the lyrics window with "手动搜索" already up, from wherever
    /// a surface says no lyrics were found.
    func searchLyricsByHand() {
        guard player.track != nil else { return }
        openLyricsWindow()
        lyrics.showsManualSearch = true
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

    func relayoutOverlays() {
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

    func openSettings(for surface: OverlayStyle? = nil) {
        if let surface {
            switch surface {
            case .card:
                UserDefaults.standard.set("desktopLyrics", forKey: "v2.settings.selectedTab")
                UserDefaults.standard.set("card", forKey: "v2.settings.appearanceTarget")
            case .desktopLyrics:
                UserDefaults.standard.set("desktopLyrics", forKey: "v2.settings.selectedTab")
                UserDefaults.standard.set("desktopLyrics", forKey: "v2.settings.appearanceTarget")
            case .island:
                UserDefaults.standard.set("display", forKey: "v2.settings.selectedTab")
            case .hidden:
                break
            }
        }
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(model: self)
        }
        settingsWindow?.show()
        updater.checkQuietlyIfDue()
    }

    func presentUpdatePrompt(for release: UpdateRelease) {
        guard PreviewRenderer.outputFolder == nil else { return }
        guard !updater.isSkipped(release) else { return }
        if updatePromptWindow == nil {
            updatePromptWindow = UpdatePromptWindowController(model: self)
        }
        updatePromptWindow?.show()
    }

    func openAboutSettings() {
        UserDefaults.standard.set("about", forKey: "v2.settings.selectedTab")
        openSettings()
    }

    func openHistorySettings() {
        UserDefaults.standard.set("history", forKey: "v2.settings.selectedTab")
        openSettings()
    }

    func openAppearanceSettings() {
        UserDefaults.standard.set("desktopLyrics", forKey: "v2.settings.selectedTab")
        openSettings()
    }

    func openTranslationSettings() {
        UserDefaults.standard.set("translation", forKey: "v2.settings.selectedTab")
        openSettings()
    }

    // MARK: Lyrics timing

    /// The player can update just before the observation that reloads the
    /// lyrics. Never apply an action to a sheet left over from the last song.
    func isPlayingTrack(_ target: Track, generation: UInt) -> Bool {
        guard lyrics.trackGeneration == generation, lyrics.track == target,
              let playing = player.track else { return false }
        return playing.id == target.id && playing.title == target.title
            && playing.artist == target.artist && playing.album == target.album
            && playing.duration.rounded() == target.duration.rounded()
    }

    /// Playback position on the lyric timeline (calibration applied).
    func lyricPosition() -> TimeInterval {
        lyrics.timing.lyricTime(at: player.position() - preferences.lyricOffset)
    }

    private var lyricEnd: TimeInterval {
        guard let duration = player.track?.duration, duration > 0 else { return 0 }
        return lyrics.timing.lyricTime(at: duration - preferences.lyricOffset)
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
            progress: document.lineProgress(at: position, trackDuration: lyricEnd),
            sung: document.sweepProgress(at: position, trackDuration: lyricEnd)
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
        return document.sweepProgress(at: lyricPosition(), trackDuration: lyricEnd)
    }

    /// Seconds the current line lasts, for scrolling long lines in time.
    func lineDuration(_ moment: LyricMoment) -> TimeInterval {
        guard let current = moment.current else { return 4 }
        let end = moment.next?.time ?? (lyricEnd > 0 ? lyricEnd : current.time + 4)
        return max(1, (end - current.time) * lyrics.timing.rate)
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

    var isUnsyncedLyrics: Bool {
        if case .loaded(let document) = lyrics.state, document.kind == .unsynced {
            return true
        }
        return false
    }

    /// Text for the main line when no synced line is playing.
    func statusLine() -> String {
        guard let track = player.track else { return "" }
        switch lyrics.state {
        case .loading: return tr("正在找歌词…", "Looking for lyrics…")
        case .notFound: return tr("\(track.title) · 没有找到歌词", "\(track.title) · no lyrics found")
        case .failed(let message): return message
        case .loaded(let document) where document.kind == .instrumental: return tr("纯音乐 · \(track.title)", "Instrumental · \(track.title)")
        case .loaded(let document) where document.kind == .unsynced: return tr("\(track.title) · 歌词没有时间轴", "\(track.title) · lyrics have no timing")
        default: return "\(track.title) · \(track.artist)"
        }
    }

    /// Cover tint, brightened to read on dark backgrounds.
    var artworkColor: Color? {
        player.artwork.map { Color(nsColor: $0.tint).lifted() }
    }

    /// True when Apple Music is playing an online track that handed over no
    /// cover while online cover lookup is still off, so a quiet one-click
    /// action can enable it in place without opening Settings.
    var showsOnlineArtworkHint: Bool {
        PublicBuildPolicy.allowsAppleCatalogueArtwork
            && !preferences.findsMusicArtworkOnline
            && !dismissedOnlineArtworkHint
            && player.source == .appleMusic
            && player.track != nil
            && player.artwork == nil
            && player.musicArtworkMissing
    }

    func enableOnlineArtworkLookup() {
        guard PublicBuildPolicy.allowsAppleCatalogueArtwork else { return }
        preferences.findsMusicArtworkOnline = true
        if !started {
            player.artworkFallbackTurnedOn()
        }
    }

    func dismissOnlineArtworkHint() {
        dismissedOnlineArtworkHint = true
    }

    /// Seeks so that `line` starts now.
    func seek(to line: LyricLine) {
        let time = lyrics.timing.playbackTime(for: line.time) + preferences.lyricOffset + 0.05
        let duration = player.track?.duration ?? 0
        player.seek(to: max(0, duration > 0 ? min(time, duration) : time))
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
