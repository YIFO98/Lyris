import AppKit
import LyrisKit
import Observation

/// Reads Spotify or Apple Music, keeps a smooth playback clock, and sends
/// commands to whichever app it follows.
@MainActor
@Observable
final class PlayerController {
    enum Status: Equatable {
        case starting
        case notInstalled
        case notRunning
        /// The user has not allowed Lyris to control the app.
        case needsPermission
        case ready
        case failed(String)
    }

    /// The app followed now. With "自动" it moves to whichever app plays,
    /// and prefers an installed app when neither is running.
    private(set) var source: PlayerSource = PlayerSourceChooser.initialSource(
        running: Set(PlayerSource.allCases.filter { PlayerBridge.isRunning($0) }),
        installed: Set(PlayerSource.allCases.filter { PlayerBridge.isInstalled($0) })
    )
    /// The last reading of each app, for settings.
    private(set) var sourceStatus: [PlayerSource: Status] = [:]
    var status: Status { sourceStatus[source] ?? .starting }

    private(set) var track: Track?
    private(set) var clock = PlaybackClock()
    private(set) var artwork: Artwork?
    /// True after Music.app handed over no cover for the playing track (and
    /// no online cover has replaced it), used for a quiet one-click hint.
    private(set) var musicArtworkMissing = false
    /// True while showing an Apple catalogue cover (fallback or explicit check)
    /// for the current track. Reset automatically on track change or toggle off.
    private(set) var usesOnlineArtwork = false
    /// True while an explicit per-track Apple catalogue cover check is in flight.
    private(set) var isCheckingOnlineArtwork = false
    /// Transient per-track result notice from an explicit catalogue cover check.
    private(set) var musicArtworkNotice: String?
    /// 0...100 as the app reports it; nil until read.
    private(set) var volume: Int?
    private(set) var isShuffling: Bool?
    private(set) var repeatMode: RepeatMode?
    /// Apple Music's favorite flag for the playing song.
    private(set) var isFavorite: Bool?
    private(set) var isUpdatingFavorite = false
    /// Shown when Music ignores favoriting an unadded online streaming track.
    private(set) var musicLibraryMessage: String?
    /// Bumped whenever Music rejects a favorite toggle on an unadded stream, so surfaces flash a notice.
    private(set) var musicLibraryNoticeCount = 0
    /// Apple Music: the songs after this one in the playing playlist, read
    /// when a queue list asks for them.
    private(set) var upNext: [UpNextItem] = []
    /// Refresh only on a new queue context, including a station changing
    /// songs without changing the ID it reports to Music.
    private(set) var queueRevision: UInt64 = 0
    /// Keep the best known metadata only for identifying the playing item
    /// and its session history. Apple event writes still use the raw track.
    private(set) var queueTrack: Track?
    /// Music only: the songs before the playing one in its playlist.
    private(set) var upEarlier: [UpNextItem] = []
    /// Music only: the playing song has no playlist to read (a song from
    /// Apple Music's online pages, a station, autoplay).
    private(set) var upNextUnavailable = false
    /// Music only: the Music app timed out while reading the current playlist.
    private(set) var upNextTimedOut = false
    /// Music only: user and subscribed playlists (`喜爱歌曲` pinned first).
    private(set) var musicPlaylists: [MusicPlaylist] = []
    private(set) var isLoadingMusicPlaylists = false
    private(set) var musicPlaylistMessage: String?
    private(set) var justAddedToMusicPlaylist = false
    private var addedMusicPlaylists: [Track: Set<String>] = [:]

    var editableMusicPlaylists: [MusicPlaylist] {
        musicPlaylists.filter(\.isEditable)
    }

    var isPlaying: Bool { clock.isPlaying }

    /// Set from settings; a change re-reads at once.
    var sourcePreference: PlayerSourcePreference = .automatic {
        didSet {
            guard sourcePreference != oldValue else { return }
            readAllNext = true
            wake()
        }
    }

    @ObservationIgnored private let artworkLoader = ArtworkLoader()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var wakePending = false
    @ObservationIgnored private var isPolling = false
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var artworkFallbackTask: Task<Void, Never>?
    @ObservationIgnored private var artworkGeneration: UInt64 = 0
    @ObservationIgnored private var previousNativeArtwork: Artwork?
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var readAllNext = true
    /// Last state read from each app, for the ones not read this time.
    @ObservationIgnored private var lastStates: [PlayerSource: PlayerState] = [:]
    /// A stale clock is useful for drawing lyrics through a timeout, but
    /// never authorizes capturing another player or a replacement process.
    @ObservationIgnored private var liveReading: (source: PlayerSource, pid: pid_t, time: TimeInterval)?
    /// Readings during this window do not undo a change just made here.
    @ObservationIgnored private var holdVolumeUntil: TimeInterval = 0
    @ObservationIgnored private var holdModesUntil: TimeInterval = 0
    @ObservationIgnored private var holdFavoriteUntil: TimeInterval = 0
    @ObservationIgnored private var favoriteTask: Task<Void, Never>?
    @ObservationIgnored private var favoriteCancellation: CancellationFlag?
    @ObservationIgnored private var favoriteTargetTrack: Track?
    @ObservationIgnored private var favoriteMutationID: UInt64 = 0
    @ObservationIgnored private var playlistAddTask: Task<Void, Never>?
    @ObservationIgnored private var playlistAddCancellation: CancellationFlag?
    @ObservationIgnored private var playlistAddMutationID: UInt64 = 0
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingVolume: Int?
    @ObservationIgnored private var volumeBeforeMute: Int?
    /// Asked for a cover when Music hands none over; set by the app model.
    @ObservationIgnored var artworkFallback: (@Sendable (Track) async -> URL?)?
    /// Strict per-track catalogue verification for explicit manual cover correction.
    @ObservationIgnored var artworkVerification: (@Sendable (Track) async -> URL?)?
    /// Checked before any online cover lookup or remote CDN image fetch.
    @ObservationIgnored var isOnlineArtworkAllowed: (@MainActor () -> Bool)?
    /// Notified on every live reading (excluding static previews) for local listening history tracking.
    @ObservationIgnored var onLiveSnapshot: (@MainActor (PlayerSnapshot, PlayerSource, TimeInterval) -> Void)?
    /// Only successful lookups are reusable. Neither a radio ID alone nor a
    /// failed request is a reliable answer for a later playback.
    @ObservationIgnored private var fallbackCovers: [MusicArtworkIdentity: URL] = [:]
    @ObservationIgnored private var upNextTask: Task<Void, Never>?
    @ObservationIgnored private var upNextGeneration: UInt64 = 0
    @ObservationIgnored private var musicPlaylistsLoadedAt: Date?
    @ObservationIgnored private var musicPlaylistsTask: Task<Void, Never>?
    @ObservationIgnored private var musicPlaylistsGeneration: UInt64 = 0
    /// When each app last quit. It is left alone for a moment afterwards:
    /// notifications it posted on the way out and a poll already due say
    /// nothing new.
    @ObservationIgnored private var quitAt: [PlayerSource: TimeInterval] = [:]
    private static let quitCooldown: TimeInterval = 2

    private var bridge: PlayerBridge { PlayerBridge(source: source) }

    /// Current position, extrapolated between readings.
    func position() -> TimeInterval {
        clock.position(at: ProcessInfo.processInfo.systemUptime)
    }

    func processForAlignment() -> pid_t? {
        guard let last = liveReading, last.source == source, status == .ready,
              sourcePreference.fixedSource.map({ $0 == source }) ?? true,
              isPlaying, track != nil, ProcessInfo.processInfo.systemUptime - last.time < 3,
              PlayerBridge.runningProcess(source) == last.pid else { return nil }
        return last.pid
    }

    func start() {
        guard pollTask == nil else { return }
        // Both apps announce track and state changes; read right away
        // instead of waiting for the next poll. One that starts playing
        // while the other is followed is checked at once.
        let distributed = DistributedNotificationCenter.default()
        for source in PlayerSource.allCases {
            let observer = distributed.addObserver(
                forName: Notification.Name(source.playbackNotification),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let started = PlayerSourceChooser.startedPlaying(userInfo: note.userInfo)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if started, source != self.source { self.readAllNext = true }
                    self.wake()
                }
            }
            observers.append((distributed, observer))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let bundleIDs = Set(PlayerSource.allCases.map(\.bundleIdentifier))
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let quit = name == NSWorkspace.didTerminateApplicationNotification
            let observer = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let id = app?.bundleIdentifier, bundleIDs.contains(id),
                      let source = PlayerSource.allCases.first(where: { $0.bundleIdentifier == id }) else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if quit {
                        self.playerDidQuit(source)
                    } else {
                        self.quitAt[source] = nil
                    }
                    self.readAllNext = true
                    self.wake()
                }
            }
            observers.append((workspace, observer))
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.wakePending = false
                await self.poll()
                if self.wakePending { continue }
                await self.sleep(self.pollInterval)
            }
        }
    }

    func stop() {
        liveReading = nil
        pollTask?.cancel()
        pollTask = nil
        sleeper?.cancel()
        cancelInFlightFavoriteMutation()
        cancelInFlightPlaylistAdd()
        cancelUpNextRefresh()
        cancelArtworkLoading()
        for (center, observer) in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    // MARK: Commands

    func togglePlayPause() {
        guard track != nil else { return }
        clock.setPlaying(!clock.isPlaying, at: ProcessInfo.processInfo.systemUptime)
        send(.playPause)
    }

    func nextTrack() { send(.nextTrack) }

    func previousTrack() { send(.previousTrack) }

    func seek(to position: TimeInterval) {
        guard track != nil else { return }
        clock.seek(to: position, at: ProcessInfo.processInfo.systemUptime)
        send(.seek(position))
    }

    /// Sets the app's own volume. Many quick changes (a scroll) send only
    /// the latest value once the previous one is done.
    func setVolume(_ value: Int) {
        let clamped = min(100, max(0, value))
        guard volume != nil else { return }
        volume = clamped
        if clamped > 0 { volumeBeforeMute = nil }
        holdVolumeUntil = ProcessInfo.processInfo.systemUptime + 1.5
        pendingVolume = clamped
        guard volumeTask == nil else { return }
        let bridge = self.bridge
        volumeTask = Task {
            while let next = pendingVolume {
                pendingVolume = nil
                try? await bridge.perform(.setVolume(next))
            }
            volumeTask = nil
            holdVolumeUntil = ProcessInfo.processInfo.systemUptime + 0.6
        }
    }

    func adjustVolume(by delta: Int) {
        guard let volume else { return }
        setVolume(VolumeStep.adjusted(volume, by: delta))
    }

    func toggleMute() {
        guard let volume else { return }
        let result = VolumeStep.toggledMute(volume: volume, remembered: volumeBeforeMute)
        setVolume(result.volume)
        volumeBeforeMute = result.remembered
    }

    func setShuffle(_ on: Bool) {
        guard track != nil else { return }
        isShuffling = on
        holdModesUntil = ProcessInfo.processInfo.systemUptime + 2
        send(.setShuffle(on))
    }

    /// Spotify's one-song repeat is set through the Web API by the caller;
    /// here it only shows.
    func setRepeat(_ mode: RepeatMode, sendToApp: Bool = true) {
        guard track != nil else { return }
        repeatMode = mode
        holdModesUntil = ProcessInfo.processInfo.systemUptime + 2
        if sendToApp { send(.setRepeat(mode)) }
    }

    func setFavorite(_ on: Bool) {
        guard source == .appleMusic, let targetTrack = track, let previous = isFavorite, !isUpdatingFavorite else { return }
        guard let clickedPID = PlayerBridge.runningProcess(.appleMusic) else { return }
        favoriteCancellation?.cancel()
        favoriteTask?.cancel()
        favoriteMutationID &+= 1
        let mutationID = favoriteMutationID
        let cancellation = CancellationFlag()
        favoriteCancellation = cancellation
        favoriteTargetTrack = targetTrack
        isUpdatingFavorite = true
        isFavorite = on
        holdFavoriteUntil = ProcessInfo.processInfo.systemUptime + 13
        let bridge = self.bridge
        let clickedTarget = MusicTrackTarget(track: targetTrack)
        favoriteTask = Task {
            defer {
                if self.favoriteMutationID == mutationID {
                    self.isUpdatingFavorite = false
                    self.favoriteTargetTrack = nil
                    self.favoriteCancellation = nil
                    self.favoriteTask = nil
                }
            }
            if cancellation.isCancelled || Task.isCancelled { return }
            do {
                let outcome = try await bridge.setMusicFavorite(
                    on,
                    target: clickedTarget,
                    expectedPID: clickedPID,
                    isCancelled: { cancellation.isCancelled }
                )
                guard !cancellation.isCancelled,
                      self.favoriteMutationID == mutationID, self.source == .appleMusic,
                      MusicLibraryMatcher.isSamePlayingSong(self.track, as: targetTrack) else {
                    self.wake()
                    return
                }
                switch outcome {
                case .updated(let confirmed):
                    self.isFavorite = confirmed
                    self.holdFavoriteUntil = ProcessInfo.processInfo.systemUptime + 2.5
                    self.musicLibraryMessage = nil
                    self.musicPlaylistsLoadedAt = nil
                    if !self.musicPlaylists.isEmpty {
                        self.loadMusicPlaylists()
                    }
                    if confirmed, self.artwork == nil {
                        self.loadMusicArtwork()
                    }
                case .interrupted:
                    self.holdFavoriteUntil = 0
                case .requiresLibrary:
                    self.holdFavoriteUntil = 0
                    self.isFavorite = previous
                    self.musicLibraryMessage = MusicFavoriteResult.libraryRequiredMessage
                    self.musicLibraryNoticeCount += 1
                }
            } catch {
                guard !cancellation.isCancelled, self.favoriteMutationID == mutationID,
                      self.source == .appleMusic,
                      MusicLibraryMatcher.isSamePlayingSong(self.track, as: targetTrack) else { return }
                if (error as? PlayerBridgeError) == .notAuthorized {
                    self.sourceStatus[bridge.source] = .needsPermission
                }
                self.holdFavoriteUntil = 0
                self.isFavorite = previous
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            self.wake()
        }
    }

    private func cancelInFlightFavoriteMutation() {
        guard favoriteTask != nil || favoriteCancellation != nil || isUpdatingFavorite else { return }
        favoriteCancellation?.cancel()
        favoriteCancellation = nil
        favoriteTask?.cancel()
        favoriteTask = nil
        favoriteTargetTrack = nil
        favoriteMutationID &+= 1
        isUpdatingFavorite = false
    }

    private func cancelInFlightPlaylistAdd() {
        justAddedToMusicPlaylist = false
        guard playlistAddTask != nil || playlistAddCancellation != nil else { return }
        playlistAddCancellation?.cancel()
        playlistAddCancellation = nil
        playlistAddTask?.cancel()
        playlistAddTask = nil
        playlistAddMutationID &+= 1
    }

    private func cancelUpNextRefresh() {
        upNextGeneration &+= 1
        upNextTask?.cancel()
        upNextTask = nil
    }

    /// Spotify only: plays a playlist or album in the local app.
    func playContext(_ uri: String) {
        guard source == .spotify else { return }
        send(.playContext(uri))
    }

    /// Spotify only: plays a track from the queue, keeping the current playlist/album context if possible.
    func playTrack(_ uri: String, inContext context: String? = nil) {
        guard source == .spotify else { return }
        send(.playTrack(uri: uri, context: context))
    }

    /// Reads the Music app's next songs; Spotify's queue comes from the
    /// Web API instead.
    func refreshUpNext() {
        guard source == .appleMusic else {
            cancelUpNextRefresh()
            upNext = []
            upEarlier = []
            upNextUnavailable = false
            upNextTimedOut = false
            return
        }
        upNextGeneration &+= 1
        let generation = upNextGeneration
        upNextTask?.cancel()
        let bridge = self.bridge
        upNextTask = Task {
            defer {
                if self.upNextGeneration == generation {
                    self.upNextTask = nil
                }
            }
            let output = await bridge.readUpNext(limit: 20, earlier: 20)
            guard !Task.isCancelled, self.upNextGeneration == generation, self.source == .appleMusic else { return }
            let queue = MusicUpNextOutput.queue(output)
            upNext = queue.next
            upEarlier = queue.earlier
            upNextUnavailable = !queue.isAvailable
            upNextTimedOut = queue.timedOut
        }
    }

    func playPlaylistTrack(at index: Int) {
        guard source == .appleMusic else { return }
        send(.playPlaylistTrack(index, expected: nil))
    }

    func playPlaylistTrack(_ item: UpNextItem) {
        guard source == .appleMusic, let index = item.playlistIndex else { return }
        send(.playPlaylistTrack(index, expected: item))
    }

    // MARK: Apple Music Playlists

    func loadMusicPlaylistsIfStale() {
        guard source == .appleMusic, musicPlaylistsTask == nil else { return }
        if let musicPlaylistsLoadedAt, Date().timeIntervalSince(musicPlaylistsLoadedAt) < 300 { return }
        loadMusicPlaylists()
    }

    func loadMusicPlaylists() {
        guard source == .appleMusic else { return }
        // Keep the previous rows visible, but only a completed refresh can
        // make them fresh again. A failed or cancelled pass must be retryable.
        musicPlaylistsLoadedAt = nil
        musicPlaylistsGeneration &+= 1
        let generation = musicPlaylistsGeneration
        musicPlaylistsTask?.cancel()
        if musicPlaylists.isEmpty { isLoadingMusicPlaylists = true }
        let bridge = PlayerBridge(source: .appleMusic)
        musicPlaylistsTask = Task {
            defer {
                if self.musicPlaylistsGeneration == generation {
                    self.isLoadingMusicPlaylists = false
                    self.musicPlaylistsTask = nil
                }
            }
            do {
                let list = try await bridge.readMusicPlaylists()
                guard !Task.isCancelled, self.musicPlaylistsGeneration == generation, self.source == .appleMusic else { return }
                musicPlaylists = list
                musicPlaylistsLoadedAt = Date()
            } catch PlayerBridgeError.notAuthorized {
                sourceStatus[.appleMusic] = .needsPermission
            } catch {
                // Keep whatever was read earlier.
            }
        }
    }

    func isCurrentTrack(in playlist: MusicPlaylist) -> Bool {
        guard source == .appleMusic, let track = queueTrack else { return false }
        if playlist.isFavorites { return isFavorite == true }
        return addedMusicPlaylists.contains { added, ids in
            ids.contains(playlist.id) && MusicLibraryMatcher.isSamePlayingSong(track, as: added)
        }
    }

    func playMusicPlaylist(_ playlist: MusicPlaylist) {
        guard source == .appleMusic else { return }
        let bridge = PlayerBridge(source: .appleMusic)
        let revision = queueRevision
        Task {
            guard source == .appleMusic, queueRevision == revision else { return }
            do {
                try await bridge.playMusicPlaylist(playlist)
                guard source == .appleMusic, queueRevision == revision else { return }
                musicPlaylistMessage = tr("正在播放「\(playlist.name)」", "Playing “\(playlist.name)”")
            } catch PlayerBridgeError.notAuthorized {
                guard source == .appleMusic, queueRevision == revision else { return }
                sourceStatus[.appleMusic] = .needsPermission
            } catch {
                guard source == .appleMusic, queueRevision == revision else { return }
                musicPlaylistMessage = tr("没能播放「\(playlist.name)」", "Could not play “\(playlist.name)”")
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            wake()
        }
    }

    func addCurrentTrack(to playlist: MusicPlaylist) {
        guard source == .appleMusic, playlist.isEditable, let targetTrack = track else { return }
        guard let clickedPID = PlayerBridge.runningProcess(.appleMusic) else { return }
        cancelInFlightPlaylistAdd()
        playlistAddMutationID &+= 1
        let mutationID = playlistAddMutationID
        let cancellation = CancellationFlag()
        playlistAddCancellation = cancellation
        let clickedTarget = MusicTrackTarget(track: targetTrack)
        let bridge = PlayerBridge(source: .appleMusic)
        playlistAddTask = Task {
            defer {
                if self.playlistAddMutationID == mutationID {
                    self.playlistAddCancellation = nil
                    self.playlistAddTask = nil
                }
            }
            if cancellation.isCancelled || Task.isCancelled { return }
            do {
                let outcome = try await bridge.addCurrentTrackToMusicPlaylist(
                    playlist,
                    target: clickedTarget,
                    expectedPID: clickedPID,
                    isCancelled: { cancellation.isCancelled }
                )
                guard !cancellation.isCancelled, self.playlistAddMutationID == mutationID,
                      self.source == .appleMusic, let current = self.queueTrack,
                      MusicLibraryMatcher.isSamePlayingSong(current, as: targetTrack) else { return }
                switch outcome {
                case .added, .alreadyInPlaylist:
                    addedMusicPlaylists[current, default: []].insert(playlist.id)
                    if outcome == .added {
                        musicPlaylistMessage = tr("已加入「\(playlist.name)」", "Added to “\(playlist.name)”")
                        musicPlaylistsLoadedAt = nil
                        loadMusicPlaylists()
                    } else {
                        musicPlaylistMessage = tr("「\(playlist.name)」里已经有这首歌了", "Already in “\(playlist.name)”")
                    }
                    justAddedToMusicPlaylist = true
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if self.playlistAddMutationID == mutationID {
                        justAddedToMusicPlaylist = false
                    }
                case .requiresLibrary:
                    let message = MusicPlaylistAddResult.libraryRequiredMessage
                    musicLibraryMessage = message
                    musicLibraryNoticeCount += 1
                    musicPlaylistMessage = message
                case .interrupted:
                    break
                }
            } catch {
                guard !cancellation.isCancelled, self.playlistAddMutationID == mutationID,
                      self.source == .appleMusic,
                      MusicLibraryMatcher.isSamePlayingSong(self.track, as: targetTrack) else { return }
                if (error as? PlayerBridgeError) == .notAuthorized {
                    sourceStatus[.appleMusic] = .needsPermission
                    return
                }
                musicPlaylistMessage = tr("没能加入「\(playlist.name)」", "Could not add to “\(playlist.name)”")
            }
        }
    }

    func open(_ source: PlayerSource) {
        PlayerBridge.launch(source)
    }

    func refresh() {
        readAllNext = true
        wake()
    }

    private func send(_ command: PlayerCommand) {
        let bridge = self.bridge
        Task {
            do {
                try await bridge.perform(command)
            } catch PlayerBridgeError.notAuthorized {
                sourceStatus[bridge.source] = .needsPermission
            } catch {
                // The next reading shows the real state.
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            wake()
        }
    }

    // MARK: Polling

    private var pollInterval: TimeInterval {
        switch status {
        case .ready: clock.isPlaying ? 1 : 2
        case .needsPermission, .notInstalled: 5
        default: 3
        }
    }

    private func sleep(_ seconds: TimeInterval) async {
        if wakePending {
            wakePending = false
            return
        }
        let task = Task { _ = try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        sleeper = task
        await task.value
        sleeper = nil
    }

    private func wake() {
        wakePending = true
        sleeper?.cancel()
    }

    private struct Reading {
        var status: Status
        var snapshot: PlayerSnapshot?
        var time: TimeInterval
        var pid: pid_t?
    }

    /// The app is gone: shown at once, without asking it anything.
    private func playerDidQuit(_ quitSource: PlayerSource) {
        // Another copy of the app may still run.
        guard !PlayerBridge.isRunning(quitSource) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        quitAt[quitSource] = now
        sourceStatus[quitSource] = .notRunning
        lastStates[quitSource] = nil
        if quitSource == .appleMusic {
            cancelInFlightFavoriteMutation()
            cancelInFlightPlaylistAdd()
            cancelUpNextRefresh()
            musicPlaylistsGeneration &+= 1
            musicPlaylistsLoadedAt = nil
            musicPlaylistsTask?.cancel()
            musicPlaylistsTask = nil
            isLoadingMusicPlaylists = false
        }
        if quitSource == source {
            liveReading = nil
            update(snapshot: .stopped, at: now)
            onLiveSnapshot?(.stopped, quitSource, now)
        }
    }

    private func poll() async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }
        tick += 1

        // The followed app every time. With "自动", the other one too when
        // nothing plays here, every third time while something does, and at
        // once when it says it started playing.
        let fixed = sourcePreference.fixedSource
        var toRead: [PlayerSource] = [fixed ?? source]
        if fixed == nil {
            let readOthers = readAllNext || !(clock.isPlaying && status == .ready) || tick % 3 == 0
            if readOthers { toRead += PlayerSource.allCases.filter { $0 != source } }
        }
        readAllNext = false

        var readings: [PlayerSource: Reading] = [:]
        for candidate in toRead {
            // No answer in time says nothing new about the app: what was
            // known stays.
            guard var reading = await read(candidate) else { continue }
            guard !Task.isCancelled else { return }
            // It quit while it was being read: the answer is from before.
            if quitAt[candidate] != nil, reading.status != .notInstalled {
                reading = Reading(status: .notRunning, snapshot: .stopped, time: ProcessInfo.processInfo.systemUptime)
            }
            readings[candidate] = reading
            sourceStatus[candidate] = reading.status
            switch reading.status {
            case .notInstalled, .notRunning:
                lastStates[candidate] = nil
            case .ready:
                lastStates[candidate] = reading.snapshot?.state ?? .stopped
            default:
                // Open but unreadable (no permission yet): it still counts
                // as open, so its status can show.
                lastStates[candidate] = .stopped
            }
        }

        guard !Task.isCancelled else { return }
        let installedSources = Set(PlayerSource.allCases.filter { candidate in
            if let known = sourceStatus[candidate] {
                return known != .notInstalled
            }
            return PlayerBridge.isInstalled(candidate)
        })
        var chosen = PlayerSourceChooser.choose(
            preference: sourcePreference,
            current: source,
            states: lastStates,
            installed: installedSources
        )
        if fixed == nil, readings[chosen] == nil {
            chosen = source
        }
        let switched = chosen != source
        if switched {
            cancelInFlightFavoriteMutation()
            cancelInFlightPlaylistAdd()
            cancelUpNextRefresh()
            source = chosen
            volumeBeforeMute = nil
            holdFavoriteUntil = 0
            musicLibraryMessage = nil
            musicPlaylistMessage = nil
            musicArtworkMissing = false
            upNext = []
            upEarlier = []
            upNextUnavailable = false
            upNextTimedOut = false
        }
        liveReading = nil
        guard let reading = readings[source], reading.snapshot != nil else {
            if switched { update(snapshot: .stopped, at: ProcessInfo.processInfo.systemUptime) }
            return
        }
        if let pid = reading.pid, reading.snapshot?.state == .playing {
            liveReading = (source, pid, reading.time)
        }
        update(snapshot: reading.snapshot, at: reading.time)
        if let snapshot = reading.snapshot {
            onLiveSnapshot?(snapshot, source, reading.time)
        }
    }

    private func read(_ candidate: PlayerSource) async -> Reading? {
        let now = ProcessInfo.processInfo.systemUptime
        guard PlayerBridge.isInstalled(candidate) else {
            return Reading(status: .notInstalled, snapshot: .stopped, time: now)
        }
        if let quit = quitAt[candidate] {
            if now - quit < Self.quitCooldown {
                return Reading(status: .notRunning, snapshot: .stopped, time: now)
            }
            quitAt[candidate] = nil
        }
        guard let pid = PlayerBridge.runningProcess(candidate) else {
            return Reading(status: .notRunning, snapshot: .stopped, time: now)
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let output = try await PlayerBridge(source: candidate).readState(expectedPID: pid)
            let finished = ProcessInfo.processInfo.systemUptime
            if output == "notrunning" {
                return Reading(status: .notRunning, snapshot: .stopped, time: finished)
            }
            let snapshot = candidate == .spotify ? SpotifyScriptOutput.parse(output) : MusicScriptOutput.parse(output)
            guard let snapshot else {
                return Reading(status: .failed(tr("读不懂 \(candidate.displayName) 返回的播放状态", "Could not read the playback state from \(candidate.displayName)")), snapshot: nil, time: finished)
            }
            // The reading was taken somewhere during the script; the middle
            // is the best estimate.
            return Reading(status: .ready, snapshot: snapshot, time: started + (finished - started) / 2, pid: pid)
        } catch PlayerBridgeError.notAuthorized {
            return Reading(status: .needsPermission, snapshot: .stopped, time: now)
        } catch PlayerBridgeError.notRunning {
            return Reading(status: .notRunning, snapshot: .stopped, time: now)
        } catch PlayerBridgeError.timedOut {
            return nil
        } catch PlayerBridgeError.scriptFailed(let message) {
            return Reading(status: .failed(message), snapshot: nil, time: now)
        } catch {
            return Reading(status: .failed(error.localizedDescription), snapshot: nil, time: now)
        }
    }

    private func update(snapshot: PlayerSnapshot?, at time: TimeInterval) {
        guard let snapshot else { return }

        var newClock = clock
        newClock.apply(snapshot, at: time)
        if newClock != clock { clock = newClock }

        let trackChanged = snapshot.track?.id != track?.id
        let songChanged = !MusicLibraryMatcher.isSamePlayingSong(snapshot.track, as: queueTrack)
        var observed = snapshot.track
        if source == .appleMusic, !songChanged, let known = queueTrack, var current = observed {
            // A → temporarily missing title/artist → B must still compare B
            // with A. Never replace the raw snapshot used for player writes.
            if current.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { current.title = known.title }
            if current.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { current.artist = known.artist }
            if current.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { current.album = known.album }
            if current.duration <= 0 { current.duration = known.duration }
            observed = current
        }
        if queueTrack != observed { queueTrack = observed }
        if songChanged {
            cancelInFlightFavoriteMutation()
            holdFavoriteUntil = 0
            musicLibraryMessage = nil
            cancelInFlightPlaylistAdd()
            musicPlaylistMessage = nil
        }
        if trackChanged || songChanged {
            queueRevision &+= 1
            cancelUpNextRefresh()
            upNext = []
            upEarlier = []
            upNextUnavailable = false
            upNextTimedOut = false
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now >= holdVolumeUntil, volume != snapshot.volume { volume = snapshot.volume }
        if now >= holdModesUntil {
            if isShuffling != snapshot.isShuffling { isShuffling = snapshot.isShuffling }
            if repeatMode != snapshot.repeatMode { repeatMode = snapshot.repeatMode }
        }
        let holdingCurrentSongFavorite = (isUpdatingFavorite
            && MusicLibraryMatcher.isSamePlayingSong(snapshot.track, as: favoriteTargetTrack ?? track))
            || now < holdFavoriteUntil
        if !holdingCurrentSongFavorite, isFavorite != snapshot.isFavorite {
            isFavorite = snapshot.isFavorite
        }
        if isFavorite == true, musicLibraryMessage != nil { musicLibraryMessage = nil }

        if snapshot.track != track {
            let previous = track
            track = snapshot.track
            if source == .appleMusic {
                if trackChanged || track.map(MusicArtworkIdentity.init) != previous.map(MusicArtworkIdentity.init) {
                    loadMusicArtwork()
                }
            } else if track?.artworkURL != previous?.artworkURL || previous.map({ PlayerSource(trackID: $0.id) }) == .appleMusic {
                loadArtwork(track?.artworkURL)
            }
        }
    }

    /// Fixed playing state for rendering previews without a player.
    func showPreview(
        track: Track,
        position: TimeInterval,
        artwork: Artwork?,
        volume: Int? = 64,
        isFavorite: Bool? = nil,
        source previewSource: PlayerSource? = nil
    ) {
        if let previewSource {
            source = previewSource
        }
        sourceStatus[source] = .ready
        update(
            snapshot: PlayerSnapshot(
                track: track,
                state: .playing,
                position: position,
                volume: volume,
                isShuffling: false,
                repeatMode: .off,
                isFavorite: isFavorite
            ),
            at: ProcessInfo.processInfo.systemUptime
        )
        cancelArtworkLoading()
        self.volume = volume
        self.artwork = artwork
        self.musicArtworkMissing = false
        if let isFavorite {
            self.isFavorite = isFavorite
        }
    }

    private func cancelArtworkLoading() {
        artworkGeneration &+= 1
        artworkTask?.cancel()
        artworkTask = nil
        artworkFallbackTask?.cancel()
        artworkFallbackTask = nil
        usesOnlineArtwork = false
        isCheckingOnlineArtwork = false
        previousNativeArtwork = nil
        musicArtworkNotice = nil
    }

    private func loadArtwork(_ url: URL?) {
        cancelArtworkLoading()
        let generation = artworkGeneration
        musicArtworkMissing = false
        artwork = nil
        guard let url else {
            return
        }
        artworkTask = Task {
            defer {
                if self.artworkGeneration == generation {
                    self.artworkTask = nil
                }
            }
            let loaded = await artworkLoader.artwork(for: url)
            guard !Task.isCancelled, self.artworkGeneration == generation, track?.artworkURL == url else { return }
            artwork = loaded
        }
    }

    /// A manual attempt always reads Music again. It cannot grant permission
    /// to contact the catalogue and does not change the online preference.
    func retryMusicArtwork() {
        guard source == .appleMusic, let track, PlayerSource(trackID: track.id) == .appleMusic else { return }
        fallbackCovers[MusicArtworkIdentity(track)] = nil
        loadMusicArtwork()
    }

    /// Explicit per-track catalogue verification for personal builds when
    /// Music.app hands over a wrong cover. Requires an existing native cover,
    /// performs strict same-recording/album/duration/mzstatic verification,
    /// keeps default native-first loading for every other track, and performs
    /// zero requests when online lookup is disabled or disallowed by build policy.
    func verifyMusicArtworkFromCatalogue() {
        guard source == .appleMusic, let target = track,
              PlayerSource(trackID: target.id) == .appleMusic,
              artwork != nil, !usesOnlineArtwork, !isCheckingOnlineArtwork,
              let verifier = artworkVerification, isOnlineArtworkAllowed?() == true else { return }
        guard MusicArtwork.hasArtist(target.artist),
              target.duration > 0,
              MusicArtwork.hasAlbum(target.album) else {
            musicArtworkNotice = tr(
                "当前曲目缺少歌手、专辑或时长信息，无法核对 Apple 专辑图，已保留当前封面",
                "Track artist, album or duration is missing; kept current cover."
            )
            return
        }
        let savedNative = artwork
        artworkGeneration &+= 1
        let generation = artworkGeneration
        let identity = MusicArtworkIdentity(target)
        artworkTask?.cancel()
        artworkTask = nil
        artworkFallbackTask?.cancel()
        artworkFallbackTask = nil
        fallbackCovers[identity] = nil
        isCheckingOnlineArtwork = true
        musicArtworkNotice = nil

        artworkFallbackTask = Task {
            defer {
                if self.isCurrentArtwork(identity, generation: generation) {
                    self.artworkFallbackTask = nil
                    self.isCheckingOnlineArtwork = false
                }
            }
            let cover = await verifier(target)
            guard isCurrentArtwork(identity, generation: generation),
                  isOnlineArtworkAllowed?() == true else { return }
            guard let cover, MusicArtwork.isStrictCatalogueImage(cover),
                  let loaded = await artworkLoader.artwork(for: cover, strictCatalogueHost: true, ignoreCache: true) else {
                if isCurrentArtwork(identity, generation: generation) {
                    musicArtworkNotice = tr(
                        "未在 Apple 曲库找到可核对的专辑图，已保留当前封面",
                        "No verified Apple catalogue cover found; kept current artwork."
                    )
                }
                return
            }
            guard isCurrentArtwork(identity, generation: generation),
                  isOnlineArtworkAllowed?() == true else { return }
            if fallbackCovers.count >= 200 { fallbackCovers.removeAll() }
            fallbackCovers[identity] = cover
            previousNativeArtwork = savedNative
            usesOnlineArtwork = true
            artwork = loaded
            musicArtworkMissing = false
            musicArtworkNotice = tr(
                "已核对并切换为 Apple 专辑图（仅当前曲目）",
                "Switched to verified Apple catalogue cover for this song."
            )
        }
    }

    func artworkFallbackTurnedOn() {
        guard artwork == nil, isOnlineArtworkAllowed?() == true else { return }
        retryMusicArtwork()
    }

    func artworkFallbackTurnedOff() {
        fallbackCovers.removeAll()
        artworkFallbackTask?.cancel()
        artworkFallbackTask = nil
        isCheckingOnlineArtwork = false
        musicArtworkNotice = nil
        if usesOnlineArtwork {
            usesOnlineArtwork = false
            if let restored = previousNativeArtwork {
                previousNativeArtwork = nil
                artwork = restored
                musicArtworkMissing = false
            } else {
                artwork = nil
                musicArtworkMissing = source == .appleMusic && track != nil
            }
        }
    }

    private func isCurrentArtwork(_ identity: MusicArtworkIdentity, generation: UInt64) -> Bool {
        !Task.isCancelled && source == .appleMusic && artworkGeneration == generation
            && track.map(MusicArtworkIdentity.init) == identity
    }

    private func startOnlineArtworkFallback(for target: Track, generation: UInt64) {
        guard let artworkFallback, isOnlineArtworkAllowed?() == true, artworkFallbackTask == nil,
              MusicArtwork.hasArtist(target.artist) else { return }
        let identity = MusicArtworkIdentity(target)
        artworkFallbackTask = Task {
            defer {
                // An OFF→ON cycle or a manual retry may have installed another task.
                if self.isCurrentArtwork(identity, generation: generation) {
                    self.artworkFallbackTask = nil
                    if self.artworkTask == nil, self.artwork == nil { self.musicArtworkMissing = true }
                }
            }
            // Rapid skips should not spend a catalogue request on every song.
            try? await Task.sleep(for: .milliseconds(250))
            guard isCurrentArtwork(identity, generation: generation),
                  isOnlineArtworkAllowed?() == true, artwork == nil else { return }
            let cover: URL?
            if let known = fallbackCovers[identity] {
                cover = known
            } else {
                cover = await artworkFallback(target)
            }
            guard isCurrentArtwork(identity, generation: generation),
                  isOnlineArtworkAllowed?() == true, artwork == nil,
                  let cover, MusicArtwork.isCatalogueImage(cover) else { return }
            let loaded = await artworkLoader.artwork(for: cover)
            guard isCurrentArtwork(identity, generation: generation),
                  isOnlineArtworkAllowed?() == true, artwork == nil else { return }
            guard let loaded else {
                fallbackCovers[identity] = nil
                return
            }
            if fallbackCovers.count >= 200 { fallbackCovers.removeAll() }
            fallbackCovers[identity] = cover
            usesOnlineArtwork = true
            artwork = loaded
            musicArtworkMissing = false
        }
    }

    /// Read the current song immediately, then at about 1, 3, 7 and 15
    /// seconds. A library copy or an online cover can fill the gap, but
    /// Music's own cover still takes precedence if it arrives later.
    private func loadMusicArtwork() {
        cancelArtworkLoading()
        let generation = artworkGeneration
        artwork = nil
        musicArtworkMissing = false
        guard let target = track, source == .appleMusic else { return }
        let identity = MusicArtworkIdentity(target)
        let bridge = PlayerBridge(source: .appleMusic)
        artworkTask = Task {
            defer {
                if self.isCurrentArtwork(identity, generation: generation) {
                    self.artworkTask = nil
                    if self.artwork == nil { self.musicArtworkMissing = true }
                }
            }
            for wait in [0, 1, 2, 4, 8] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard isCurrentArtwork(identity, generation: generation) else { return }
                let read = await bridge.readMusicArtwork(for: target, includeLibraryFallback: wait == 0)
                guard isCurrentArtwork(identity, generation: generation) else { return }
                if let read, let loaded = await artworkLoader.nativeArtwork(from: read.data) {
                    guard isCurrentArtwork(identity, generation: generation) else { return }
                    artworkFallbackTask?.cancel()
                    artworkFallbackTask = nil
                    usesOnlineArtwork = false
                    artwork = loaded
                    musicArtworkMissing = false
                    if !read.fromLibrary { return }
                } else if isCurrentArtwork(identity, generation: generation), artwork == nil {
                    if wait == 0 {
                        startOnlineArtworkFallback(for: target, generation: generation)
                    } else {
                        musicArtworkMissing = true
                    }
                }
            }
        }
    }
}
