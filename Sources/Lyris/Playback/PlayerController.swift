import AppKit
import LyrisKit
import Observation

/// Reads Spotify, keeps a smooth playback clock, and sends commands.
@MainActor
@Observable
final class PlayerController {
    enum Status: Equatable {
        case starting
        case notInstalled
        case notRunning
        /// The user has not allowed Lyris to control Spotify.
        case needsPermission
        case ready
        case failed(String)
    }

    private(set) var status: Status = .starting
    private(set) var track: Track?
    private(set) var clock = PlaybackClock()
    private(set) var artwork: Artwork?

    var isPlaying: Bool { clock.isPlaying }

    @ObservationIgnored private let bridge = SpotifyBridge()
    @ObservationIgnored private let artworkLoader = ArtworkLoader()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var isPolling = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?

    /// Current position, extrapolated between readings.
    func position() -> TimeInterval {
        clock.position(at: ProcessInfo.processInfo.systemUptime)
    }

    func start() {
        guard pollTask == nil else { return }
        // Spotify announces track and state changes; read right away
        // instead of waiting for the next poll.
        observers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.wake() }
            }
        )
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(
                workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard app?.bundleIdentifier == SpotifyBridge.bundleIdentifier else { return }
                    MainActor.assumeIsolated { self?.wake() }
                }
            )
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
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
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

    func openSpotify() {
        SpotifyBridge.launch()
    }

    func refresh() {
        wake()
    }

    private func send(_ command: SpotifyCommand) {
        Task {
            do {
                try await bridge.perform(command)
            } catch SpotifyBridgeError.notAuthorized {
                status = .needsPermission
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

    private func poll() async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }

        guard SpotifyBridge.isInstalled else {
            update(status: .notInstalled, snapshot: .stopped)
            return
        }
        guard SpotifyBridge.isRunning else {
            update(status: .notRunning, snapshot: .stopped)
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let output = try await bridge.readState()
            let finished = ProcessInfo.processInfo.systemUptime
            if output == "notrunning" {
                update(status: .notRunning, snapshot: .stopped)
                return
            }
            guard let snapshot = SpotifyScriptOutput.parse(output) else {
                update(status: .failed("读不懂 Spotify 返回的播放状态"), snapshot: nil)
                return
            }
            // The reading was taken somewhere during the script; the middle
            // is the best estimate.
            update(status: .ready, snapshot: snapshot, at: started + (finished - started) / 2)
        } catch SpotifyBridgeError.notAuthorized {
            update(status: .needsPermission, snapshot: .stopped)
        } catch SpotifyBridgeError.notRunning {
            update(status: .notRunning, snapshot: .stopped)
        } catch SpotifyBridgeError.scriptFailed(let message) {
            update(status: .failed(message), snapshot: nil)
        } catch {
            update(status: .failed(error.localizedDescription), snapshot: nil)
        }
    }

    private func update(
        status newStatus: Status,
        snapshot: PlayerSnapshot?,
        at time: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        if status != newStatus { status = newStatus }
        guard let snapshot else { return }

        var newClock = clock
        newClock.apply(snapshot, at: time)
        if newClock != clock { clock = newClock }

        if snapshot.track != track {
            let previousArtworkURL = track?.artworkURL
            track = snapshot.track
            if track?.artworkURL != previousArtworkURL {
                loadArtwork(track?.artworkURL)
            }
        }
    }

    /// Fixed playing state for rendering previews without Spotify.
    func showPreview(track: Track, position: TimeInterval, artwork: Artwork?) {
        update(status: .ready, snapshot: PlayerSnapshot(track: track, state: .playing, position: position))
        self.artwork = artwork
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
}
