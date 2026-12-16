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

    /// The app followed now. With "自动" it moves to whichever app plays.
    private(set) var source: PlayerSource = .spotify
    /// The last reading of each app, for settings.
    private(set) var sourceStatus: [PlayerSource: Status] = [:]
    var status: Status { sourceStatus[source] ?? .starting }

    private(set) var track: Track?
    private(set) var clock = PlaybackClock()
    private(set) var artwork: Artwork?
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
    @ObservationIgnored private var isPolling = false
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var readAllNext = true
    /// Last state read from each app, for the ones not read this time.
    @ObservationIgnored private var lastStates: [PlayerSource: PlayerState] = [:]
    /// Readings during this window do not undo a change just made here.
    @ObservationIgnored private var holdVolumeUntil: TimeInterval = 0
    @ObservationIgnored private var holdModesUntil: TimeInterval = 0
    @ObservationIgnored private var holdFavoriteUntil: TimeInterval = 0
    @ObservationIgnored private var volumeTask: Task<Void, Never>?
    @ObservationIgnored private var pendingVolume: Int?
    @ObservationIgnored private var volumeBeforeMute: Int?
    @ObservationIgnored private var exportedArtworkPath: String?
    /// Asked for a cover when Music hands none over; set by the app model.
    @ObservationIgnored var artworkFallback: (@Sendable (Track) async -> URL?)?
    /// Notified on every live reading (excluding static previews) for local listening history tracking.
    @ObservationIgnored var onLiveSnapshot: (@MainActor (PlayerSnapshot, PlayerSource, TimeInterval) -> Void)?
    /// What the fallback answered for each song this session, so playing
    /// a song again does not ask again.
    @ObservationIgnored private var fallbackCovers: [String: URL?] = [:]
    @ObservationIgnored private var upNextTask: Task<Void, Never>?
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
                await self.poll()
                await self.sleep(self.pollInterval)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        sleeper?.cancel()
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
        guard source == .appleMusic, let previous = isFavorite, !isUpdatingFavorite else { return }
        let targetTrackID = track?.id
        isUpdatingFavorite = true
        isFavorite = on
        holdFavoriteUntil = ProcessInfo.processInfo.systemUptime + 2
        let bridge = self.bridge
        Task {
            defer { isUpdatingFavorite = false }
            do {
                let outcome = try await bridge.setMusicFavorite(on)
                guard track?.id == targetTrackID else { return }
                switch outcome {
                case .updated(let confirmed):
                    isFavorite = confirmed
                    musicLibraryMessage = nil
                case .requiresLibrary:
                    holdFavoriteUntil = 0
                    isFavorite = previous
                    musicLibraryMessage = MusicFavoriteResult.libraryRequiredMessage
                    musicLibraryNoticeCount += 1
                }
            } catch PlayerBridgeError.notAuthorized {
                sourceStatus[bridge.source] = .needsPermission
                holdFavoriteUntil = 0
                if track?.id == targetTrackID { isFavorite = previous }
            } catch {
                holdFavoriteUntil = 0
                if track?.id == targetTrackID { isFavorite = previous }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            wake()
        }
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
            upNext = []
            upEarlier = []
            upNextUnavailable = false
            return
        }
        upNextTask?.cancel()
        let bridge = self.bridge
        upNextTask = Task {
            let output = await bridge.readUpNext(limit: 20, earlier: 20)
            guard !Task.isCancelled else { return }
            let queue = MusicUpNextOutput.queue(output)
            upNext = queue.next
            upEarlier = queue.earlier
            upNextUnavailable = !queue.isAvailable
        }
    }

    func playPlaylistTrack(at index: Int) {
        guard source == .appleMusic else { return }
        send(.playPlaylistTrack(index))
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
        let task = Task { _ = try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        sleeper = task
        await task.value
        sleeper = nil
    }

    private func wake() {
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

        var chosen = PlayerSourceChooser.choose(preference: sourcePreference, current: source, states: lastStates)
        if fixed == nil, readings[chosen] == nil {
            chosen = source
        }
        if chosen != source {
            source = chosen
            volumeBeforeMute = nil
            holdFavoriteUntil = 0
            musicLibraryMessage = nil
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
            holdFavoriteUntil = 0
            musicLibraryMessage = nil
            if snapshot.track == nil {
                upNext = []
                upEarlier = []
                upNextUnavailable = false
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now >= holdVolumeUntil, volume != snapshot.volume { volume = snapshot.volume }
        if now >= holdModesUntil {
            if isShuffling != snapshot.isShuffling { isShuffling = snapshot.isShuffling }
            if repeatMode != snapshot.repeatMode { repeatMode = snapshot.repeatMode }
        }
        if now >= holdFavoriteUntil, isFavorite != snapshot.isFavorite { isFavorite = snapshot.isFavorite }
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
        artworkTask?.cancel()
        self.volume = volume
        self.artwork = artwork
        if let isFavorite {
            self.isFavorite = isFavorite
        }
    }

    private func loadArtwork(_ url: URL?) {
        artworkTask?.cancel()
        guard let url else {
            artwork = nil
            return
        }
        artworkTask = Task {
            let loaded = await artworkLoader.artwork(for: url)
            guard !Task.isCancelled, track?.artworkURL == url else { return }
            artwork = loaded
        }
    }

    /// Looking covers up in Apple's catalogue was just turned on. "No cover"
    /// answers from while it was off do not count, and a playing song
    /// without a cover gets one now instead of at the next song.
    func artworkFallbackTurnedOn() {
        fallbackCovers.removeAll()
        guard source == .appleMusic, track != nil, artwork == nil else { return }
        loadMusicArtwork(waits: [0])
    }

    /// Music hands over the cover as data: written to a file in Caches and
    /// read from there. Only the playing song's file is kept.
    private func loadMusicArtwork(waits: [Int] = [0, 1, 2]) {
        artworkTask?.cancel()
        artwork = nil
        guard let trackID = track?.id else { return }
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
        let file = folder.appendingPathComponent(baseName + ".img")
        let previous = exportedArtworkPath
        let bridge = PlayerBridge(source: .appleMusic)
        artworkTask = Task {
            // A song from Music's online pages often has no cover yet when
            // it starts: asked again one and three seconds in.
            var written = false
            for wait in waits {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled, track?.id == trackID else { return }
                written = await bridge.exportArtwork(to: file.path)
                guard !Task.isCancelled, track?.id == trackID else { return }
                if written { break }
            }
            if let previous, previous != file.path {
                try? FileManager.default.removeItem(atPath: previous)
            }
            exportedArtworkPath = written ? file.path : nil
            if written, let loaded = await artworkLoader.artwork(for: file) {
                guard !Task.isCancelled, track?.id == trackID else { return }
                artwork = loaded
                return
            }
            // Still nothing: the cover from Apple's catalogue, if allowed.
            guard !Task.isCancelled, let current = track, current.id == trackID else { return }
            let cover: URL?
            if let known = fallbackCovers[trackID] {
                cover = known
            } else {
                guard let artworkFallback else { return }
                cover = await artworkFallback(current)
                guard !Task.isCancelled, track?.id == trackID else { return }
                if fallbackCovers.count > 200 { fallbackCovers.removeAll() }
                fallbackCovers[trackID] = .some(cover)
            }
            guard let cover, let loaded = await artworkLoader.artwork(for: cover) else { return }
            guard !Task.isCancelled, track?.id == trackID else { return }
            artwork = loaded
        }
    }
}
