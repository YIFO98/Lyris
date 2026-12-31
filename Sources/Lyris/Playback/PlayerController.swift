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
    private(set) var addedMusicPlaylists: [String: Set<String>] = [:]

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
    @ObservationIgnored private var artworkFallbackTask: Task<Bool, Never>?
    @ObservationIgnored private var artworkGeneration: UInt64 = 0
    @ObservationIgnored private var hasDecodedNativeArtwork = false
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var readAllNext = true
    /// Last state read from each app, for the ones not read this time.
    @ObservationIgnored private var lastStates: [PlayerSource: PlayerState] = [:]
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
    @ObservationIgnored private var exportedArtworkPath: String?
    /// Asked for a cover when Music hands none over; set by the app model.
    @ObservationIgnored var artworkFallback: (@Sendable (Track) async -> URL?)?
    /// Checked before any online cover lookup or remote CDN image fetch.
    @ObservationIgnored var isOnlineArtworkAllowed: (@MainActor () -> Bool)?
    /// Notified on every live reading (excluding static previews) for local listening history tracking.
    @ObservationIgnored var onLiveSnapshot: (@MainActor (PlayerSnapshot, PlayerSource, TimeInterval) -> Void)?
    /// What the fallback answered for each song this session, so playing
    /// a song again does not ask again.
    @ObservationIgnored private var fallbackCovers: [String: URL?] = [:]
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
        pollTask?.cancel()
        pollTask = nil
        sleeper?.cancel()
        cancelInFlightFavoriteMutation()
        cancelInFlightPlaylistAdd()
        cancelUpNextRefresh()
        cancelArtworkLoading(removeExportedFile: true)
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
                      self.favoriteMutationID == mutationID,
                      Self.isSamePlayingSong(self.track, as: targetTrack) else {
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
                        self.loadMusicArtwork(waits: [0, 1])
                    }
                case .interrupted:
                    self.holdFavoriteUntil = 0
                case .requiresLibrary:
                    self.holdFavoriteUntil = 0
                    self.isFavorite = previous
                    self.musicLibraryMessage = MusicFavoriteResult.libraryRequiredMessage
                    self.musicLibraryNoticeCount += 1
                }
            } catch PlayerBridgeError.notAuthorized {
                self.sourceStatus[bridge.source] = .needsPermission
                if self.favoriteMutationID == mutationID {
                    self.holdFavoriteUntil = 0
                    if Self.isSamePlayingSong(self.track, as: targetTrack) { self.isFavorite = previous }
                }
            } catch {
                if self.favoriteMutationID == mutationID {
                    self.holdFavoriteUntil = 0
                    if Self.isSamePlayingSong(self.track, as: targetTrack) { self.isFavorite = previous }
                }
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

    private static func isSamePlayingSong(_ lhs: Track?, as rhs: Track?) -> Bool {
        guard let lhs, let rhs else { return false }
        if lhs.id == rhs.id { return true }
        guard PlayerSource(trackID: lhs.id) == .appleMusic,
              PlayerSource(trackID: rhs.id) == .appleMusic else {
            return false
        }
        let left = MusicTrackTarget(track: lhs)
        let right = MusicTrackTarget(track: rhs)
        return MusicLibraryMatcher.isSameRecording(
            persistentID: left.persistentID,
            title: left.title,
            artist: left.artist,
            duration: left.duration,
            asPersistentID: right.persistentID,
            title: right.title,
            artist: right.artist,
            duration: right.duration
        )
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
        if playlist.isFavorites, isFavorite == true { return true }
        return track.map { addedMusicPlaylists[$0.id]?.contains(playlist.id) == true } ?? false
    }

    func playMusicPlaylist(_ playlist: MusicPlaylist) {
        guard source == .appleMusic else { return }
        let bridge = PlayerBridge(source: .appleMusic)
        Task {
            do {
                try await bridge.playMusicPlaylist(playlist)
                musicPlaylistMessage = tr("正在播放「\(playlist.name)」", "Playing “\(playlist.name)”")
            } catch PlayerBridgeError.notAuthorized {
                sourceStatus[.appleMusic] = .needsPermission
            } catch {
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
        let trackID = targetTrack.id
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
                guard !cancellation.isCancelled, self.playlistAddMutationID == mutationID else { return }
                switch outcome {
                case .added:
                    addedMusicPlaylists[trackID, default: []].insert(playlist.id)
                    musicPlaylistMessage = tr("已加入「\(playlist.name)」", "Added to “\(playlist.name)”")
                    musicPlaylistsLoadedAt = nil
                    loadMusicPlaylists()
                    justAddedToMusicPlaylist = true
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if self.playlistAddMutationID == mutationID {
                        justAddedToMusicPlaylist = false
                    }
                case .alreadyInPlaylist:
                    addedMusicPlaylists[trackID, default: []].insert(playlist.id)
                    musicPlaylistMessage = tr("「\(playlist.name)」里已经有这首歌了", "Already in “\(playlist.name)”")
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
            } catch PlayerBridgeError.notAuthorized {
                sourceStatus[.appleMusic] = .needsPermission
            } catch {
                guard !cancellation.isCancelled, self.playlistAddMutationID == mutationID else { return }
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
        if chosen != source {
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
        guard let reading = readings[source] else { return }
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
        guard PlayerBridge.isRunning(candidate) else {
            return Reading(status: .notRunning, snapshot: .stopped, time: now)
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let output = try await PlayerBridge(source: candidate).readState()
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
            return Reading(status: .ready, snapshot: snapshot, time: started + (finished - started) / 2)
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
        if trackChanged {
            let sameUnderlyingSong = isUpdatingFavorite
                && Self.isSamePlayingSong(snapshot.track, as: favoriteTargetTrack ?? track)
            if !sameUnderlyingSong {
                cancelInFlightFavoriteMutation()
                holdFavoriteUntil = 0
                musicLibraryMessage = nil
            }
            cancelInFlightPlaylistAdd()
            musicPlaylistMessage = nil
            if snapshot.track == nil {
                cancelUpNextRefresh()
                upNext = []
                upEarlier = []
                upNextUnavailable = false
                upNextTimedOut = false
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now >= holdVolumeUntil, volume != snapshot.volume { volume = snapshot.volume }
        if now >= holdModesUntil {
            if isShuffling != snapshot.isShuffling { isShuffling = snapshot.isShuffling }
            if repeatMode != snapshot.repeatMode { repeatMode = snapshot.repeatMode }
        }
        let holdingCurrentSongFavorite = (isUpdatingFavorite
            && Self.isSamePlayingSong(snapshot.track, as: favoriteTargetTrack ?? track))
            || now < holdFavoriteUntil
        if !holdingCurrentSongFavorite, isFavorite != snapshot.isFavorite {
            isFavorite = snapshot.isFavorite
        }
        if isFavorite == true, musicLibraryMessage != nil { musicLibraryMessage = nil }

        if snapshot.track != track {
            let previous = track
            track = snapshot.track
            if source == .appleMusic {
                if track?.id != previous?.id { loadMusicArtwork() }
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
        cancelArtworkLoading(removeExportedFile: false)
        self.volume = volume
        self.artwork = artwork
        self.musicArtworkMissing = false
        if let isFavorite {
            self.isFavorite = isFavorite
        }
    }

    private func cancelArtworkLoading(removeExportedFile: Bool) {
        artworkGeneration &+= 1
        artworkTask?.cancel()
        artworkTask = nil
        artworkFallbackTask?.cancel()
        artworkFallbackTask = nil
        hasDecodedNativeArtwork = false
        if removeExportedFile, let previous = exportedArtworkPath {
            try? FileManager.default.removeItem(atPath: previous)
            exportedArtworkPath = nil
        }
    }

    private func loadArtwork(_ url: URL?) {
        cancelArtworkLoading(removeExportedFile: true)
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

    /// Looking covers up in Apple's catalogue was just turned on. "No cover"
    /// answers from while it was off do not count, and a playing song
    /// without a cover gets one now without discarding pending native retries.
    func artworkFallbackTurnedOn() {
        fallbackCovers.removeAll()
        guard source == .appleMusic, let current = track, artwork == nil else { return }
        if artworkTask != nil {
            let generation = artworkGeneration
            startOnlineArtworkFallback(for: current, generation: generation)
        } else {
            loadMusicArtwork(waits: [0])
        }
    }

    /// Looking covers up in Apple's catalogue was turned off: cancel any
    /// in-flight online fallback immediately and drop cached remote URLs so
    /// replaying a song cannot bypass the switch.
    func artworkFallbackTurnedOff() {
        fallbackCovers.removeAll()
        artworkFallbackTask?.cancel()
        artworkFallbackTask = nil
    }

    @discardableResult
    private func startOnlineArtworkFallback(
        for targetTrack: Track,
        generation: UInt64
    ) -> Task<Bool, Never> {
        artworkFallbackTask?.cancel()
        let trackID = targetTrack.id
        final class TaskRef: @unchecked Sendable {
            var task: Task<Bool, Never>?
        }
        let ref = TaskRef()
        let task = Task { @MainActor () -> Bool in
            defer {
                if let current = ref.task, self.artworkFallbackTask == current {
                    self.artworkFallbackTask = nil
                    if !Task.isCancelled,
                       self.artworkGeneration == generation,
                       self.track?.id == trackID,
                       self.artworkTask == nil,
                       self.artwork == nil {
                        self.musicArtworkMissing = true
                    }
                }
            }
            guard !Task.isCancelled,
                  self.artworkGeneration == generation,
                  let current = self.track,
                  current.id == trackID else {
                return false
            }
            if let allowed = self.isOnlineArtworkAllowed, !allowed() {
                return false
            }
            let cover: URL?
            if let known = self.fallbackCovers[trackID] {
                cover = known
            } else {
                guard let artworkFallback = self.artworkFallback else { return false }
                cover = await artworkFallback(current)
                guard !Task.isCancelled,
                      self.artworkGeneration == generation,
                      self.track?.id == trackID else {
                    return false
                }
                if let allowed = self.isOnlineArtworkAllowed, !allowed() {
                    return false
                }
            }
            guard let cover else {
                if self.artworkGeneration == generation,
                   self.track?.id == trackID,
                   self.isOnlineArtworkAllowed?() != false {
                    if self.fallbackCovers.count > 200 { self.fallbackCovers.removeAll() }
                    self.fallbackCovers[trackID] = .some(nil)
                }
                return false
            }
            if let allowed = self.isOnlineArtworkAllowed, !allowed() {
                return false
            }
            guard let loaded = await self.artworkLoader.artwork(for: cover) else {
                return false
            }
            guard !Task.isCancelled,
                  self.artworkGeneration == generation,
                  self.track?.id == trackID else {
                return false
            }
            if let allowed = self.isOnlineArtworkAllowed, !allowed() {
                return false
            }
            if self.fallbackCovers.count > 200 { self.fallbackCovers.removeAll() }
            self.fallbackCovers[trackID] = .some(cover)
            if !self.hasDecodedNativeArtwork {
                self.artwork = loaded
                self.musicArtworkMissing = false
            }
            return true
        }
        ref.task = task
        artworkFallbackTask = task
        return task
    }

    /// Music hands over the cover as data: written to a file in Caches and
    /// read from there. Only the playing song's file is kept.
    ///
    /// When the initial (`t = 0`) native read hands over nothing (common on
    /// unadded Apple Music online `URL track` streams), the online catalogue
    /// fallback starts right away instead of stalling for three seconds of
    /// blank placeholder, while subsequent `1s` / `2s` checks still allow
    /// native `Music.app` data to upgrade the cover if it arrives later.
    private func loadMusicArtwork(waits: [Int] = [0, 1, 2]) {
        cancelArtworkLoading(removeExportedFile: true)
        let generation = artworkGeneration
        artwork = nil
        musicArtworkMissing = false
        guard let currentTrack = track else {
            return
        }
        let trackID = currentTrack.id
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lyris/MusicArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rawName = trackID.replacingOccurrences(of: MusicScriptOutput.idPrefix, with: "")
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "cover"
        let baseName: String
        if rawName.isEmpty || rawName.count > 64 {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in trackID.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            let suffix = String(hash, radix: 16)
            baseName = rawName.isEmpty ? suffix : "\(rawName.prefix(48))-\(suffix)"
        } else {
            baseName = rawName
        }
        let file = folder.appendingPathComponent("\(baseName)-\(generation).img")
        let bridge = PlayerBridge(source: .appleMusic)
        let initialWait = waits.first ?? 0
        let retryWaits = Array(waits.dropFirst())

        artworkTask = Task {
            defer {
                if self.artworkGeneration == generation {
                    self.artworkTask = nil
                }
            }
            if initialWait > 0 {
                try? await Task.sleep(for: .seconds(initialWait))
            }
            guard !Task.isCancelled, self.artworkGeneration == generation, track?.id == trackID else { return }

            let writtenAtStart = await bridge.exportArtwork(
                to: file.path,
                includeLibraryFallback: true,
                expectedTrackID: trackID
            )
            if Task.isCancelled || self.artworkGeneration != generation || track?.id != trackID {
                if writtenAtStart, self.exportedArtworkPath != file.path {
                    try? FileManager.default.removeItem(atPath: file.path)
                }
                return
            }

            if writtenAtStart {
                exportedArtworkPath = file.path
                if let loaded = await artworkLoader.artwork(for: file) {
                    if Task.isCancelled || self.artworkGeneration != generation || track?.id != trackID {
                        if self.exportedArtworkPath != file.path {
                            try? FileManager.default.removeItem(atPath: file.path)
                        }
                        return
                    }
                    hasDecodedNativeArtwork = true
                    musicArtworkMissing = false
                    artwork = loaded
                    return
                }
                if Task.isCancelled || self.artworkGeneration != generation || track?.id != trackID {
                    if self.exportedArtworkPath != file.path {
                        try? FileManager.default.removeItem(atPath: file.path)
                    }
                    return
                }
                // Exported bytes failed image decoding: drop the broken file
                // and do not block online fallback from taking over.
                try? FileManager.default.removeItem(atPath: file.path)
                exportedArtworkPath = nil
                hasDecodedNativeArtwork = false
            } else {
                exportedArtworkPath = nil
            }

            // Start the online catalogue lookup right away after the initial
            // Music.app miss, without waiting out the 1s + 2s retry delays.
            let initialFallback = startOnlineArtworkFallback(for: currentTrack, generation: generation)

            for (index, wait) in retryWaits.enumerated() {
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                }
                guard !Task.isCancelled, self.artworkGeneration == generation, track?.id == trackID else { return }
                let written = await bridge.exportArtwork(
                    to: file.path,
                    includeLibraryFallback: false,
                    expectedTrackID: trackID
                )
                if Task.isCancelled || self.artworkGeneration != generation || track?.id != trackID {
                    if written, self.exportedArtworkPath != file.path {
                        try? FileManager.default.removeItem(atPath: file.path)
                    }
                    return
                }
                if written {
                    if let loaded = await artworkLoader.artwork(for: file) {
                        if Task.isCancelled || self.artworkGeneration != generation || track?.id != trackID {
                            if self.exportedArtworkPath != file.path {
                                try? FileManager.default.removeItem(atPath: file.path)
                            }
                            return
                        }
                        artworkFallbackTask?.cancel()
                        artworkFallbackTask = nil
                        exportedArtworkPath = file.path
                        hasDecodedNativeArtwork = true
                        musicArtworkMissing = false
                        artwork = loaded
                        return
                    }
                    if Task.isCancelled || self.artworkGeneration != generation || track?.id != trackID {
                        if self.exportedArtworkPath != file.path {
                            try? FileManager.default.removeItem(atPath: file.path)
                        }
                        return
                    }
                    try? FileManager.default.removeItem(atPath: file.path)
                }
                guard !Task.isCancelled, self.artworkGeneration == generation, track?.id == trackID else { return }
                if index == 0, artwork == nil {
                    musicArtworkMissing = true
                }
            }

            // Wait only for the initial fallback we started (or none if it was
            // replaced by a newer ON→OFF→ON fallback that runs independently).
            if self.artworkFallbackTask == initialFallback {
                _ = await initialFallback.value
            } else {
                _ = await initialFallback.value
                // If a replacement fallback is still in flight for the same
                // generation, leave it running instead of cancelling it.
                if self.artworkFallbackTask != nil {
                    return
                }
            }
            if !Task.isCancelled,
               self.artworkGeneration == generation,
               track?.id == trackID,
               artwork == nil,
               self.artworkFallbackTask == nil {
                musicArtworkMissing = true
            }
        }
    }
}
