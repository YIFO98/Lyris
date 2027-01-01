import AppKit
import Foundation
import LyrisKit

enum PlayerBridgeError: Error, Equatable {
    /// macOS Automation permission for the app was denied (-1743).
    case notAuthorized
    case notRunning
    /// The app did not answer in time: it is busy, or macOS is still asking
    /// the user whether Lyris may control it.
    case timedOut
    case scriptFailed(String)
}

enum PlayerCommand: Sendable {
    case playPause
    case nextTrack
    case previousTrack
    case seek(TimeInterval)
    /// 0...100.
    case setVolume(Int)
    case setShuffle(Bool)
    case setRepeat(RepeatMode)
    /// Apple Music only; Spotify's heart goes through the Web API.
    case setFavorite(Bool)
    /// Spotify only: starts a playlist or album URI in the local app.
    case playContext(String)
    /// Spotify only: plays a specific track URI, keeping the current playlist/album context when possible.
    case playTrack(uri: String, context: String?)
    /// Music only: plays the track at this place in the playing playlist,
    /// optionally verifying it still matches the item the user clicked.
    case playPlaylistTrack(Int, expected: UpNextItem? = nil)
}

/// Talks to Spotify or the Music app with Apple events, using the terms of
/// their public scripting dictionaries.
///
/// Every event is addressed to the process ID of the app that is running
/// now (see `AppleEventTarget`), never to its bundle identifier: an event
/// to a bundle identifier launches the app, which brought Spotify back a
/// moment after the user quit it.
///
/// Events are sent off the main thread, so a slow player never stalls the
/// interface.
struct PlayerBridge: Sendable {
    let source: PlayerSource

    var bundleIdentifier: String { source.bundleIdentifier }

    /// State readings and commands, in order.
    private static let events = AppleEventThread(name: "Lyris player events")
    /// The queue and the cover: many events, or a lot of data.
    private static let slowEvents = AppleEventThread(name: "Lyris player lists")

    static func isInstalled(_ source: PlayerSource) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) != nil
    }

    /// The process of the app, when it runs and has not just quit.
    static func runningProcess(_ source: PlayerSource) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier)
            .first { !$0.isTerminated && $0.processIdentifier > 0 }?
            .processIdentifier
    }

    static func isRunning(_ source: PlayerSource) -> Bool {
        runningProcess(source) != nil
    }

    static func launch(_ source: PlayerSource) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Returns `notrunning`, `stopped`, or a line for `SpotifyScriptOutput`
    /// or `MusicScriptOutput`.
    func readState(expectedPID: pid_t? = nil) async throws -> String {
        let source = source
        return try await Self.events.perform {
            guard let app = Self.target(source) else { return "notrunning" }
            if let expectedPID, app.processID != expectedPID { return "notrunning" }
            return try Self.guarded(app) {
                switch source {
                case .spotify: return try Self.spotifyState(app)
                case .appleMusic: return try Self.musicState(app)
                }
            }
        }
    }

    func perform(_ command: PlayerCommand) async throws {
        let source = source
        try await Self.events.perform {
            guard var app = Self.target(source) else { throw PlayerBridgeError.notRunning }
            // Starting a song can take the app a moment longer.
            app.timeout = 5
            try Self.guarded(app) { try Self.send(command, to: app, source: source) }
        }
    }

    /// Music only: updates `favorited` on the playing track and confirms
    /// persistence. Online Apple Music catalog streams (`URL track`) sync
    /// `favorited` asynchronously in the cloud (~1.5–7s on cold catalog
    /// imports) and materialize as a `shared track` inside `喜爱歌曲` / `Favorite Songs`.
    func setMusicFavorite(
        _ on: Bool,
        target: MusicTrackTarget? = nil,
        expectedPID: pid_t? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async throws -> MusicFavoriteResult {
        guard source == .appleMusic else { return .requiresLibrary }
        if Task.isCancelled || isCancelled?() == true { return .interrupted }
        let initial: MusicFavoriteUpdateStep
        do {
            initial = try await Self.events.perform(isCancelled: isCancelled) {
                guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
                if let expectedPID, app.processID != expectedPID { return .resolved(.interrupted) }
                if isCancelled?() == true { return .resolved(.interrupted) }
                app.timeout = 5
                return try Self.guarded(app) {
                    try Self.beginMusicFavoriteUpdate(
                        on,
                        target: target,
                        isCancelled: isCancelled,
                        in: app
                    )
                }
            }
        } catch is CancellationError {
            return .interrupted
        }
        switch initial {
        case .resolved(let result):
            return result
        case .awaitingCloud(let identity):
            let delaysMs: [UInt64] = on
                ? [350, 400, 450, 500, 550, 600, 650, 700, 700, 700, 700, 700, 750, 750, 750, 750, 750, 750]
                : [350, 400, 450, 500, 550, 600]
            for (index, delayMs) in delaysMs.enumerated() {
                let attempt = index + 1
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                if Task.isCancelled || isCancelled?() == true { return .interrupted }
                let forceRefresh = attempt == 2 || attempt == 8
                let searchPlaylists = !on || attempt == 1 || attempt.isMultiple(of: 2)
                let step: MusicFavoritePollStep
                do {
                    step = try await Self.events.perform(isCancelled: isCancelled) {
                        guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
                        if let expectedPID, app.processID != expectedPID { return .trackChanged }
                        if isCancelled?() == true { return .trackChanged }
                        app.timeout = 5
                        return try Self.guarded(app) {
                            try Self.pollCloudFavoriteUpdate(
                                on,
                                for: identity,
                                searchPlaylists: searchPlaylists,
                                forcePlaylistRefresh: forceRefresh,
                                isCancelled: isCancelled,
                                in: app
                            )
                        }
                    }
                } catch is CancellationError {
                    return .interrupted
                }
                if Task.isCancelled || isCancelled?() == true { return .interrupted }
                switch step {
                case .confirmed(let confirmed):
                    return .updated(confirmed)
                case .trackChanged:
                    return .interrupted
                case .pending:
                    continue
                }
            }
            return .requiresLibrary
        }
    }

    /// Music only: plays a matching track already in the user's Music Library,
    /// `喜爱歌曲` (`Favorite Songs`), or user playlists (`shared track` or `file track`).
    /// Returns `false` when the song is an unadded online catalog stream.
    func playMusicLibraryTrack(title: String, artist: String, duration: TimeInterval) async throws -> Bool {
        guard source == .appleMusic else { return false }
        return try await Self.events.perform {
            guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
            app.timeout = 5
            return try Self.guarded(app) {
                guard let libTrack = Self.findLibraryTrack(
                    app,
                    title: title,
                    artist: artist,
                    duration: duration,
                    includeUserPlaylists: true
                ) else {
                    return false
                }
                try app.send(Music.suite, Music.play, direct: libTrack)
                return true
            }
        }
    }

    /// Music only: the songs around the playing one in its playlist, as
    /// lines for `MusicUpNextOutput`; "unavailable" when the playing song
    /// has no playlist (Apple Music's online pages), empty at the end of one.
    func readUpNext(limit: Int, earlier: Int) async -> String {
        guard source == .appleMusic else { return "" }
        let output = try? await Self.slowEvents.perform {
            guard let app = Self.target(.appleMusic) else { return "" }
            return Self.musicUpNext(app, limit: limit, earlier: earlier)
        }
        return output ?? ""
    }

    struct MusicArtworkRead: Sendable {
        let data: Data
        let fromLibrary: Bool
    }

    /// A floating radio track can change songs without changing persistent ID.
    /// Bracket the read with all of the metadata and pass the bytes directly to
    /// the decoder so successive generations never share an exported file.
    func readMusicArtwork(for track: Track, includeLibraryFallback: Bool) async -> MusicArtworkRead? {
        guard source == .appleMusic, !Task.isCancelled else { return nil }
        let expected = MusicArtworkIdentity(track)
        let cancellation = CancellationFlag()
        return await withTaskCancellationHandler {
            try? await Self.slowEvents.perform { () -> MusicArtworkRead? in
                guard let app = Self.target(.appleMusic), !cancellation.isCancelled else { return nil }
                let current = AppleEventTarget.property(Music.currentTrack)
                func stillPlaying() throws -> Bool {
                    guard !cancellation.isCancelled else { return false }
                    func field(_ code: FourCharCode) throws -> NSAppleEventDescriptor? {
                        try Self.value(app, AppleEventTarget.property(code, of: current))
                    }
                    return try MusicArtworkIdentity(
                        persistentID: field(Music.persistentID)?.scriptText ?? "",
                        title: field(Music.name)?.scriptText ?? "",
                        artist: field(Music.artist)?.scriptText ?? "",
                        album: field(Music.album)?.scriptText ?? "",
                        duration: Double(field(Music.duration)?.scriptNumber ?? "") ?? 0
                    ) == expected
                }
                guard try stillPlaying() else { return nil }
                if let data = Self.artworkData(of: current, in: app) {
                    guard try stillPlaying() else { return nil }
                    return MusicArtworkRead(data: data, fromLibrary: false)
                }
                guard includeLibraryFallback, !cancellation.isCancelled,
                      !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      MusicArtwork.hasArtist(track.artist),
                      !track.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      try Self.value(app, current)?.objectClassCode == Music.urlTrack,
                      let data = Self.libraryArtwork(for: track, in: app, cancellation: cancellation),
                      try stillPlaying() else { return nil }
                return MusicArtworkRead(data: data, fromLibrary: true)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func matchesExpectedTrackID(
        _ expectedTrackID: String,
        currentTrack: NSAppleEventDescriptor,
        in app: AppleEventTarget
    ) -> Bool {
        guard expectedTrackID.hasPrefix(MusicScriptOutput.idPrefix) else { return true }
        let body = String(expectedTrackID.dropFirst(MusicScriptOutput.idPrefix.count))
        if !body.contains("|") {
            let wantedPID = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wantedPID.isEmpty else { return false }
            let actualPID = (try? Self.value(app, AppleEventTarget.property(Music.persistentID, of: currentTrack)))?.scriptText
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !actualPID.isEmpty else { return false }
            return wantedPID == actualPID
        }
        let parts = body.components(separatedBy: "|")
        let expectedTitle = parts.first ?? ""
        let expectedArtist = parts.count > 1 ? parts[1] : ""
        let expectedDuration = parts.count > 3 ? (Double(parts[3]) ?? 0) : 0
        guard !expectedTitle.isEmpty else { return false }
        let actualTitle = (try? Self.value(app, AppleEventTarget.property(Music.name, of: currentTrack)))?.scriptText ?? ""
        guard !actualTitle.isEmpty else { return false }
        guard TextNormalizer.comparisonKey(actualTitle) == TextNormalizer.comparisonKey(expectedTitle),
              MusicLibraryMatcher.recordingQualifiers(forTitle: actualTitle)
                  == MusicLibraryMatcher.recordingQualifiers(forTitle: expectedTitle) else {
            return false
        }
        if !expectedArtist.isEmpty {
            let actualArtist = (try? Self.value(app, AppleEventTarget.property(Music.artist, of: currentTrack)))?.scriptText ?? ""
            guard !actualArtist.isEmpty else { return false }
            let expectedArtists = Set(([expectedArtist, TextNormalizer.primaryArtist(expectedArtist)]
                + TextNormalizer.artistVariants(expectedArtist))
                .map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
            let actualArtists = Set(([actualArtist, TextNormalizer.primaryArtist(actualArtist)]
                + TextNormalizer.artistVariants(actualArtist))
                .map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
            guard !expectedArtists.isDisjoint(with: actualArtists) else { return false }
        }
        if expectedDuration > 0 {
            let actualDurationText = (try? Self.value(app, AppleEventTarget.property(Music.duration, of: currentTrack)))?.scriptNumber ?? ""
            let actualDuration = Double(actualDurationText) ?? 0
            if actualDuration > 0 {
                guard abs(actualDuration - expectedDuration) <= MusicLibraryMatcher.durationTolerance else {
                    return false
                }
            }
        }
        return true
    }

    /// Music only: reads custom / ID3 lyrics embedded on the playing track
    /// (`lyrics of current track`), returning nil for streaming tracks that
    /// carry none. Verifies full track identity both before and after reading
    /// (including library fallback) so radio same-ID switches or mid-read
    /// changes never attach another song's embedded lyrics to the current track.
    func readCurrentTrackLyrics(expectedTrackID: String?) async -> String? {
        guard source == .appleMusic else { return nil }
        let expectedTrack = Self.expectedLyricsTrack
        let text = try? await Self.slowEvents.perform { () -> String? in
            guard let app = Self.target(.appleMusic) else { return nil }

            struct ExpectedLyricsIdentity {
                var persistentID: String
                var title: String
                var artist: String
                var album: String
                var duration: TimeInterval
            }

            let expected: ExpectedLyricsIdentity? = {
                if let expectedTrack {
                    let target = MusicTrackTarget(track: expectedTrack)
                    return ExpectedLyricsIdentity(
                        persistentID: target.persistentID,
                        title: target.title,
                        artist: target.artist,
                        album: expectedTrack.album,
                        duration: target.duration
                    )
                }
                guard let expectedTrackID, expectedTrackID.hasPrefix(MusicScriptOutput.idPrefix) else {
                    return nil
                }
                let body = String(expectedTrackID.dropFirst(MusicScriptOutput.idPrefix.count))
                if body.contains("|") {
                    let parts = body.components(separatedBy: "|")
                    return ExpectedLyricsIdentity(
                        persistentID: "",
                        title: parts.first ?? "",
                        artist: parts.count > 1 ? parts[1] : "",
                        album: parts.count > 2 ? parts[2] : "",
                        duration: parts.count > 3 ? (Double(parts[3]) ?? 0) : 0
                    )
                }
                let wantedPID = body.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !wantedPID.isEmpty else {
                    return ExpectedLyricsIdentity(persistentID: "", title: "", artist: "", album: "", duration: 0)
                }
                let observed = Self.observedTrackLock.withLock { Self.lastObservedMusicTrack }
                if let observed,
                   observed.appPID == app.processID,
                   observed.persistentID == wantedPID {
                    return ExpectedLyricsIdentity(
                        persistentID: wantedPID,
                        title: observed.title,
                        artist: observed.artist,
                        album: observed.album,
                        duration: observed.duration
                    )
                }
                return ExpectedLyricsIdentity(persistentID: wantedPID, title: "", artist: "", album: "", duration: 0)
            }()

            func readVerifiedSnapshot() -> (snapshot: MusicTrackSnapshot, album: String)? {
                guard let snapshot = try? Self.readConsistentCurrentTrackSnapshot(in: app) else {
                    return nil
                }
                let album = (try? Self.value(app, AppleEventTarget.property(Music.album, of: snapshot.specifier)))?.scriptText ?? ""
                if !snapshot.isConcrete {
                    let pidRecheck = ((try? Self.value(app, AppleEventTarget.property(Music.persistentID, of: snapshot.specifier)))?.scriptText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let titleRecheck = (try? Self.value(app, AppleEventTarget.property(Music.name, of: snapshot.specifier)))?.scriptText ?? ""
                    let artistRecheck = (try? Self.value(app, AppleEventTarget.property(Music.artist, of: snapshot.specifier)))?.scriptText ?? ""
                    guard pidRecheck == snapshot.persistentID,
                          titleRecheck == snapshot.title,
                          artistRecheck == snapshot.artist else {
                        return nil
                    }
                }
                if let expected {
                    if expected.persistentID.isEmpty && expected.title.isEmpty {
                        return nil
                    }
                    if !expected.persistentID.isEmpty {
                        guard !snapshot.persistentID.isEmpty else { return nil }
                        if !snapshot.isConcrete || expected.title.isEmpty {
                            guard snapshot.persistentID == expected.persistentID else { return nil }
                        }
                    }
                    if !expected.title.isEmpty {
                        guard MusicLibraryMatcher.isSamePlayingSong(
                            persistentID: expected.persistentID,
                            title: expected.title,
                            artist: expected.artist,
                            duration: expected.duration,
                            asPersistentID: snapshot.persistentID,
                            title: snapshot.title,
                            artist: snapshot.artist,
                            duration: snapshot.duration
                        ) else {
                            return nil
                        }
                    }
                    if !expected.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !MusicArtwork.sameAlbum(expected.album, album) {
                        return nil
                    }
                }
                return (snapshot, album)
            }

            func snapshotsAgree(
                _ before: (snapshot: MusicTrackSnapshot, album: String),
                _ after: (snapshot: MusicTrackSnapshot, album: String)
            ) -> Bool {
                if !before.snapshot.isConcrete,
                   !before.snapshot.persistentID.isEmpty,
                   !after.snapshot.persistentID.isEmpty,
                   before.snapshot.persistentID != after.snapshot.persistentID {
                    return false
                }
                guard MusicLibraryMatcher.isSamePlayingSong(
                    persistentID: before.snapshot.persistentID,
                    title: before.snapshot.title,
                    artist: before.snapshot.artist,
                    duration: before.snapshot.duration,
                    asPersistentID: after.snapshot.persistentID,
                    title: after.snapshot.title,
                    artist: after.snapshot.artist,
                    duration: after.snapshot.duration
                ) else {
                    return false
                }
                if !before.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !after.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !MusicArtwork.sameAlbum(before.album, after.album) {
                    return false
                }
                return true
            }

            guard let before = readVerifiedSnapshot() else { return nil }
            let direct = (try? Self.value(app, AppleEventTarget.property(Music.lyrics, of: before.snapshot.specifier)))?.scriptText
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !direct.isEmpty {
                guard let after = readVerifiedSnapshot(), snapshotsAgree(before, after) else {
                    return nil
                }
                return direct
            }

            if before.snapshot.trackClass == Music.urlTrack,
               !before.snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               MusicLibraryMatcher.hasReliableRecordingIdentity(
                   title: before.snapshot.title,
                   artist: before.snapshot.artist,
                   duration: before.snapshot.duration
               ),
               let libTrack = Self.findLibraryTrack(
                   app,
                   title: before.snapshot.title,
                   artist: before.snapshot.artist,
                   duration: before.snapshot.duration
               ) {
                let fromLib = (try? Self.value(app, AppleEventTarget.property(Music.lyrics, of: libTrack)))?.scriptText
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !fromLib.isEmpty {
                    guard let after = readVerifiedSnapshot(), snapshotsAgree(before, after) else {
                        return nil
                    }
                    return fromLib
                }
            }
            return nil
        }
        return text ?? nil
    }

    /// Music only: reads the user's playlists (`喜爱歌曲`, custom playlists,
    /// and subscribed Apple Music playlists) without requiring any login.
    func readMusicPlaylists() async throws -> [MusicPlaylist] {
        guard source == .appleMusic else { return [] }
        // The worker runs on its own thread. Let an in-progress enumeration
        // yield to a newer refresh, even if its first count was still pending.
        let cancellation = CancellationFlag()
        let raw = try await withTaskCancellationHandler {
            try await Self.slowEvents.perform { () -> String in
                guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
                app.timeout = 5
                return try Self.guarded(app) { try Self.musicPlaylists(app, cancellation: cancellation) }
            }
        } onCancel: {
            cancellation.cancel()
        }
        return MusicPlaylistsOutput.parse(raw)
    }

    /// Music only: starts playing `playlist` in the local Music app.
    func playMusicPlaylist(_ playlist: MusicPlaylist) async throws {
        guard source == .appleMusic else { return }
        try await Self.events.perform {
            guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
            app.timeout = 5
            try Self.guarded(app) {
                guard let target = try Self.findPlaylistSpecifier(app, id: playlist.id, name: playlist.name) else {
                    throw PlayerBridgeError.scriptFailed("Playlist not found")
                }
                try app.send(Music.suite, Music.play, direct: target)
            }
        }
    }

    /// Music only: adds the playing song to an editable user playlist, avoiding duplicates.
    func addCurrentTrackToMusicPlaylist(
        _ playlist: MusicPlaylist,
        target: MusicTrackTarget? = nil,
        expectedPID: pid_t? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) async throws -> MusicPlaylistAddResult {
        guard source == .appleMusic else { return .requiresLibrary }
        if Task.isCancelled || isCancelled?() == true { return .interrupted }
        do {
            return try await Self.events.perform(isCancelled: isCancelled) {
                guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
                if let expectedPID, app.processID != expectedPID { return .interrupted }
                if isCancelled?() == true { return .interrupted }
                app.timeout = 5
                return try Self.guarded(app) {
                    try Self.addCurrentTrack(
                        to: playlist,
                        expectedTrack: target,
                        isCancelled: isCancelled,
                        in: app
                    )
                }
            }
        } catch is CancellationError {
            return .interrupted
        }
    }

    // MARK: Sending

    private static func target(_ source: PlayerSource) -> AppleEventTarget? {
        runningProcess(source).map { AppleEventTarget(processID: $0) }
    }

    /// Runs `work`, turning Apple event errors into the bridge's own.
    private static func guarded<Value>(_ app: AppleEventTarget, _ work: () throws -> Value) throws -> Value {
        do {
            return try work()
        } catch let error as AppleEventError {
            switch error.code {
            case AppleEventError.notPermitted:
                throw PlayerBridgeError.notAuthorized
            case AppleEventError.processNotFound, AppleEventError.connectionInvalid:
                throw PlayerBridgeError.notRunning
            case AppleEventError.timedOut:
                throw PlayerBridgeError.timedOut
            default:
                // Whatever the number, a process that is gone is "not running".
                if NSRunningApplication(processIdentifier: app.processID)?.isTerminated != false {
                    throw PlayerBridgeError.notRunning
                }
                throw PlayerBridgeError.scriptFailed("Apple event error \(error.code)")
            }
        }
    }

    /// One property, read like the scripts' `safeText`: an error that is
    /// only about this property (no such object, not available for this
    /// kind of track) reads as nothing.
    private static func value(_ app: AppleEventTarget, _ specifier: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor? {
        do {
            return try app.get(specifier)
        } catch let error as AppleEventError where !error.endsTheReading {
            return nil
        }
    }

    // MARK: Spotify

    /// Codes from Spotify.sdef in the Spotify app (read 2026-12 from
    /// published copies of the file; CI has no Spotify to check against).
    private enum Spotify {
        static let suite = fourCharCode("spfy")
        static let playPause = fourCharCode("PlPs")
        static let nextTrack = fourCharCode("Next")
        static let previousTrack = fourCharCode("Prev")
        static let playTrack = fourCharCode("PCtx")
        static let inContext = fourCharCode("cotx")

        static let playerState = fourCharCode("pPlS")
        static let playerPosition = fourCharCode("pPos")
        static let currentTrack = fourCharCode("pTrk")
        static let soundVolume = fourCharCode("pVol")
        static let shuffling = fourCharCode("pShu")
        static let repeating = fourCharCode("pRep")

        static let name = fourCharCode("pnam")
        static let artist = fourCharCode("pArt")
        static let album = fourCharCode("pAlb")
        static let duration = fourCharCode("pDur")
        static let spotifyURL = fourCharCode("spur")
        static let artworkURL = fourCharCode("aUrl")
    }

    /// Both apps use iTunes' codes for the player state.
    private static func stateName(_ descriptor: NSAppleEventDescriptor) -> String? {
        switch descriptor.enumCodeValue {
        case fourCharCode("kPSP"): "playing" // Music sdef: enumerator playing
        case fourCharCode("kPSp"): "paused" // Music sdef: enumerator paused
        case fourCharCode("kPSS"): "stopped" // Music sdef: enumerator stopped
        case fourCharCode("kPSF"): "fast forwarding" // Music sdef: enumerator fast forwarding
        case fourCharCode("kPSR"): "rewinding" // Music sdef: enumerator rewinding
        default: nil
        }
    }

    /// Field order matches `SpotifyScriptOutput`.
    private static func spotifyState(_ app: AppleEventTarget) throws -> String {
        let property = AppleEventTarget.property
        guard let state = stateName(try app.get(property(Spotify.playerState, nil))) else {
            throw PlayerBridgeError.scriptFailed("player state")
        }
        if state == "stopped" { return "stopped" }
        let track = property(Spotify.currentTrack, nil)
        let fields: [String] = [
            state,
            try value(app, property(Spotify.playerPosition, nil))?.scriptNumber ?? "",
            try value(app, property(Spotify.name, track))?.scriptText ?? "",
            try value(app, property(Spotify.artist, track))?.scriptText ?? "",
            try value(app, property(Spotify.album, track))?.scriptText ?? "",
            try value(app, property(Spotify.duration, track))?.scriptNumber ?? "",
            try value(app, property(Spotify.spotifyURL, track))?.scriptText ?? "",
            try value(app, property(Spotify.artworkURL, track))?.scriptText ?? "",
            try value(app, property(Spotify.shuffling, nil))?.scriptBoolean ?? "",
            try value(app, property(Spotify.repeating, nil))?.scriptBoolean ?? "",
            try value(app, property(Spotify.soundVolume, nil))?.scriptNumber ?? "",
        ]
        return fields.joined(separator: String(SpotifyScriptOutput.separator))
    }

    // MARK: Music

    /// Codes from the Music app's scripting dictionary. The comment on
    /// each line names the term; `scripts/sdef-check.sh` reads these lines
    /// and checks every pair against the Music app on the build machine.
    private enum Music {
        static let suite = fourCharCode("hook") // Music sdef: suite
        static let playPause = fourCharCode("PlPs") // Music sdef: command playpause
        static let nextTrack = fourCharCode("Next") // Music sdef: command next track
        static let previousTrack = fourCharCode("Prev") // Music sdef: command previous track
        static let play = fourCharCode("Play") // Music sdef: command play
        static let search = fourCharCode("Srch") // Music sdef: command search
        static let searchFor = fourCharCode("pTrm") // Music sdef: parameter for
        static let searchOnly = fourCharCode("pAre") // Music sdef: parameter only
        static let searchNames = fourCharCode("kSrS") // Music sdef: enumerator names

        static let playerState = fourCharCode("pPlS") // Music sdef: property player state
        static let playerPosition = fourCharCode("pPos") // Music sdef: property player position
        static let currentTrack = fourCharCode("pTrk") // Music sdef: property current track
        static let currentPlaylist = fourCharCode("pPla") // Music sdef: property current playlist
        static let soundVolume = fourCharCode("pVol") // Music sdef: property sound volume
        static let shuffleEnabled = fourCharCode("pShE") // Music sdef: property shuffle enabled
        static let songRepeat = fourCharCode("pRpt") // Music sdef: property song repeat
        static let repeatOff = fourCharCode("kRpO") // Music sdef: enumerator off
        static let repeatOne = fourCharCode("kRp1") // Music sdef: enumerator one
        static let repeatAll = fourCharCode("kAll") // Music sdef: enumerator all

        static let libraryPlaylist = fourCharCode("cLiP") // Music sdef: class library playlist
        static let playlist = fourCharCode("cPly") // Music sdef: class playlist
        static let userPlaylist = fourCharCode("cUsP") // Music sdef: class user playlist
        static let subscriptionPlaylist = fourCharCode("cSuP") // Music sdef: class subscription playlist
        static let track = fourCharCode("cTrk") // Music sdef: class track
        static let urlTrack = fourCharCode("cURT") // Music sdef: class URL track
        static let fileTrack = fourCharCode("cFlT") // Music sdef: class file track
        static let sharedTrack = fourCharCode("cShT") // Music sdef: class shared track
        static let artwork = fourCharCode("cArt") // Music sdef: class artwork
        static let name = fourCharCode("pnam") // Music sdef: property name
        static let artist = fourCharCode("pArt") // Music sdef: property artist
        static let album = fourCharCode("pAlb") // Music sdef: property album
        static let duration = fourCharCode("pDur") // Music sdef: property duration
        static let persistentID = fourCharCode("pPIS") // Music sdef: property persistent ID
        static let lyrics = fourCharCode("pLyr") // Music sdef: property lyrics
        /// The code is still the one of "loved", the term's old name.
        static let favorited = fourCharCode("pLov") // Music sdef: property favorited
        static let specialKind = fourCharCode("pSpK") // Music sdef: property special kind
        static let specialNone = fourCharCode("kNon") // Music sdef: enumerator none
        static let smart = fourCharCode("pSmt") // Music sdef: property smart
        static let genius = fourCharCode("pGns") // Music sdef: property genius
        static let index = fourCharCode("pidx") // Music sdef: property index
        static let rawData = fourCharCode("pRaw") // Music sdef: property raw data
        static let pictureData = fourCharCode("pPCT") // Music sdef: property data
    }

    private struct LibraryLookupCache {
        var key: String
        var checkedAt: TimeInterval
        var specifier: NSAppleEventDescriptor?
    }

    private struct FavoritePlaylistCache: Sendable {
        var pid: pid_t
        var persistentID: String?
        var name: String?
        var position: Int?
        var checkedAt: TimeInterval
    }

    private struct MusicTrackSnapshot {
        var specifier: NSAppleEventDescriptor
        var trackClass: FourCharCode?
        var isConcrete: Bool
        var persistentID: String
        var title: String
        var artist: String
        var duration: TimeInterval
        var durationText: String
    }

    private struct MusicTrackIdentity: Sendable {
        var persistentID: String
        var title: String
        var artist: String
        var duration: TimeInterval
        var lookupKey: String
    }

    private enum MusicFavoriteUpdateStep: Sendable {
        case resolved(MusicFavoriteResult)
        case awaitingCloud(MusicTrackIdentity)
    }

    private enum MusicFavoritePollStep: Sendable {
        case confirmed(Bool)
        case pending
        case trackChanged
    }

    /// Accessed exclusively on `events` (`AppleEventThread`).
    nonisolated(unsafe) private static var cachedLibraryLookup: LibraryLookupCache?

    private struct ObservedMusicTrack: Sendable {
        var appPID: pid_t
        var persistentID: String
        var title: String
        var artist: String
        var album: String
        var duration: TimeInterval
    }

    private static let favoritePlaylistLock = NSLock()
    nonisolated(unsafe) private static var cachedFavoritePlaylist: FavoritePlaylistCache?

    /// Task-scoped full track identity passed by `LyricsController.load` so
    /// embedded-lyrics reads verify full title/artist/album/duration/PID
    /// without altering the `readCurrentTrackLyrics(expectedTrackID:)` signature.
    @TaskLocal static var expectedLyricsTrack: Track?

    private static let observedTrackLock = NSLock()
    nonisolated(unsafe) private static var lastObservedMusicTrack: ObservedMusicTrack?

    private static func repeatName(_ descriptor: NSAppleEventDescriptor) -> String {
        switch descriptor.enumCodeValue {
        case Music.repeatOff: "off"
        case Music.repeatOne: "one"
        case Music.repeatAll: "all"
        default: ""
        }
    }

    /// Field order matches `MusicScriptOutput`. A radio stream has no
    /// album, length or persistent ID; those come back empty.
    /// Guarantees that title, artist, album, duration, persistent ID, and
    /// favorited all come from the same track object: concrete `file track` /
    /// `shared track` items are resolved once and read from that pinned
    /// specifier, while floating `URL track` items are bracketed before and
    /// after reading metadata/favorited and retried if a track change occurs
    /// mid-poll.
    private static func musicState(_ app: AppleEventTarget) throws -> String {
        let property = AppleEventTarget.property
        guard let state = stateName(try app.get(property(Music.playerState, nil))) else {
            throw PlayerBridgeError.scriptFailed("player state")
        }
        if state == "stopped" { return "stopped" }
        let currentTrack = property(Music.currentTrack, nil)

        var title = ""
        var artist = ""
        var album = ""
        var durationText = ""
        var persistentID = ""
        var favorited = ""
        var trackClass: FourCharCode?
        var capturedConsistent = false

        for _ in 0..<3 {
            let resolved = try value(app, currentTrack)
            trackClass = resolved?.objectClassCode
            let isConcrete = (trackClass == Music.sharedTrack || trackClass == Music.fileTrack)
                && resolved != nil
            if isConcrete, let spec = resolved {
                persistentID = (try value(app, property(Music.persistentID, spec))?.scriptText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                title = try value(app, property(Music.name, spec))?.scriptText ?? ""
                artist = try value(app, property(Music.artist, spec))?.scriptText ?? ""
                album = try value(app, property(Music.album, spec))?.scriptText ?? ""
                durationText = try value(app, property(Music.duration, spec))?.scriptNumber ?? ""
                favorited = try value(app, property(Music.favorited, spec))?.scriptBoolean ?? ""
                capturedConsistent = true
                break
            }

            let pidBefore = (try value(app, property(Music.persistentID, currentTrack))?.scriptText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let titleBefore = try value(app, property(Music.name, currentTrack))?.scriptText ?? ""
            let artistBefore = try value(app, property(Music.artist, currentTrack))?.scriptText ?? ""
            let albumRead = try value(app, property(Music.album, currentTrack))?.scriptText ?? ""
            let durationRead = try value(app, property(Music.duration, currentTrack))?.scriptNumber ?? ""
            let favoritedRead = try value(app, property(Music.favorited, currentTrack))?.scriptBoolean ?? ""
            let pidAfter = (try value(app, property(Music.persistentID, currentTrack))?.scriptText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let titleAfter = try value(app, property(Music.name, currentTrack))?.scriptText ?? ""
            let artistAfter = try value(app, property(Music.artist, currentTrack))?.scriptText ?? ""
            guard pidBefore == pidAfter,
                  titleBefore == titleAfter,
                  artistBefore == artistAfter else {
                continue
            }
            if pidAfter.isEmpty {
                // Without an ID, the album and duration are part of the
                // track key. Same-title releases can have different hearts.
                let albumAfter = try value(app, property(Music.album, currentTrack))?.scriptText ?? ""
                let durationAfter = try value(app, property(Music.duration, currentTrack))?.scriptNumber ?? ""
                guard albumRead == albumAfter,
                      Double(durationRead)?.rounded() == Double(durationAfter)?.rounded() else { continue }
            }
            persistentID = pidAfter
            title = titleBefore
            artist = artistBefore
            album = albumRead
            durationText = durationRead
            favorited = favoritedRead
            capturedConsistent = true
            break
        }

        guard capturedConsistent else {
            throw PlayerBridgeError.timedOut
        }

        if !persistentID.isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let observed = ObservedMusicTrack(
                appPID: app.processID,
                persistentID: persistentID,
                title: title,
                artist: artist,
                album: album,
                duration: Double(durationText) ?? 0
            )
            observedTrackLock.withLock {
                lastObservedMusicTrack = observed
            }
        }

        // Online Apple Music pages play a transient `URL track` whose own
        // `favorited` often stays false even when the song is in the user's
        // Library or Favorite Songs. When `currentTrack` itself has not
        // reported `true`, check the cached persisted match (preferring a
        // favorited entry if duplicate Single/Album releases exist).
        if favorited != "true",
           !title.isEmpty,
           trackClass == Music.urlTrack {
            let lookupKey = "\(title)\u{1F}\(artist)\u{1F}\(durationText)"
            if let libTrack = resolvedFavoriteReferenceTrack(
                app,
                key: lookupKey,
                title: title,
                artist: artist,
                duration: Double(durationText) ?? 0,
                maxAge: 10
            ) {
                if let libFav = try value(app, property(Music.favorited, libTrack))?.booleanFlag {
                    favorited = libFav ? "true" : "false"
                } else {
                    cachedLibraryLookup = nil
                }
            }
        }

        let fields: [String] = [
            state,
            try value(app, property(Music.playerPosition, nil))?.scriptNumber ?? "",
            title,
            artist,
            album,
            durationText,
            persistentID,
            try value(app, property(Music.shuffleEnabled, nil))?.scriptBoolean ?? "",
            try value(app, property(Music.songRepeat, nil)).map(repeatName) ?? "",
            try value(app, property(Music.soundVolume, nil))?.scriptNumber ?? "",
            favorited,
        ]
        return fields.joined(separator: String(SpotifyScriptOutput.separator))
    }

    /// Reads a self-consistent snapshot of Music's currently playing track.
    /// Concrete `shared track` / `file track` objects are resolved once and all
    /// properties are read from that pinned specifier. Transient floating
    /// `URL track` references are bracketed (`persistentID`, `name`, `artist`
    /// before and after reading `duration`) so a mid-read track switch can
    /// never stitch A's metadata onto B's persistent ID.
    private static func readConsistentCurrentTrackSnapshot(
        in app: AppleEventTarget
    ) throws -> MusicTrackSnapshot? {
        let property = AppleEventTarget.property
        let currentTrack = property(Music.currentTrack, nil)
        let resolvedCurrent = try value(app, currentTrack)
        let trackClass = resolvedCurrent?.objectClassCode
        let isConcrete = (trackClass == Music.sharedTrack || trackClass == Music.fileTrack)
            && resolvedCurrent != nil
        if isConcrete, let spec = resolvedCurrent {
            let pid = (try value(app, property(Music.persistentID, spec))?.scriptText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let title = try value(app, property(Music.name, spec))?.scriptText ?? ""
            let artist = try value(app, property(Music.artist, spec))?.scriptText ?? ""
            let durationText = try value(app, property(Music.duration, spec))?.scriptNumber ?? ""
            return MusicTrackSnapshot(
                specifier: spec,
                trackClass: trackClass,
                isConcrete: true,
                persistentID: pid,
                title: title,
                artist: artist,
                duration: Double(durationText) ?? 0,
                durationText: durationText
            )
        }
        let pidBefore = (try value(app, property(Music.persistentID, currentTrack))?.scriptText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let titleBefore = try value(app, property(Music.name, currentTrack))?.scriptText ?? ""
        let artistBefore = try value(app, property(Music.artist, currentTrack))?.scriptText ?? ""
        let durationText = try value(app, property(Music.duration, currentTrack))?.scriptNumber ?? ""
        let pidAfter = (try value(app, property(Music.persistentID, currentTrack))?.scriptText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let titleAfter = try value(app, property(Music.name, currentTrack))?.scriptText ?? ""
        let artistAfter = try value(app, property(Music.artist, currentTrack))?.scriptText ?? ""
        guard pidBefore == pidAfter,
              titleBefore == titleAfter,
              artistBefore == artistAfter else {
            return nil
        }
        if pidAfter.isEmpty {
            let durationAfter = try value(app, property(Music.duration, currentTrack))?.scriptNumber ?? ""
            guard Double(durationAfter)?.rounded() == Double(durationText)?.rounded() else { return nil }
        }
        return MusicTrackSnapshot(
            specifier: currentTrack,
            trackClass: trackClass,
            isConcrete: false,
            persistentID: pidAfter,
            title: titleBefore,
            artist: artistBefore,
            duration: Double(durationText) ?? 0,
            durationText: durationText
        )
    }

    private static func verifiedCurrentTrack(
        matching identity: MusicTrackIdentity,
        target: MusicTrackTarget?,
        in app: AppleEventTarget
    ) throws -> MusicTrackSnapshot? {
        guard let snapshot = try readConsistentCurrentTrackSnapshot(in: app) else {
            return nil
        }
        // Reject distinct non-empty persistent IDs when both states are still
        // floating URL tracks (legitimate library materialization changes the
        // track class to a concrete shared/file track).
        if !snapshot.isConcrete,
           !identity.persistentID.isEmpty,
           !snapshot.persistentID.isEmpty,
           snapshot.persistentID != identity.persistentID {
            return nil
        }
        guard MusicLibraryMatcher.isSamePlayingSong(
            persistentID: identity.persistentID,
            title: identity.title,
            artist: identity.artist,
            duration: identity.duration,
            asPersistentID: snapshot.persistentID,
            title: snapshot.title,
            artist: snapshot.artist,
            duration: snapshot.duration
        ) else {
            return nil
        }
        if let target {
            guard MusicLibraryMatcher.isSamePlayingSong(
                persistentID: target.persistentID,
                title: target.title,
                artist: target.artist,
                duration: target.duration,
                asPersistentID: snapshot.persistentID,
                title: snapshot.title,
                artist: snapshot.artist,
                duration: snapshot.duration
            ) else {
                return nil
            }
        }
        return snapshot
    }

    private static func currentTrackStillMatches(
        _ identity: MusicTrackIdentity,
        target: MusicTrackTarget?,
        in app: AppleEventTarget
    ) throws -> Bool {
        try verifiedCurrentTrack(matching: identity, target: target, in: app) != nil
    }

    private static func beginMusicFavoriteUpdate(
        _ on: Bool,
        target: MusicTrackTarget?,
        isCancelled: (@Sendable () -> Bool)?,
        in app: AppleEventTarget
    ) throws -> MusicFavoriteUpdateStep {
        if isCancelled?() == true { return .resolved(.interrupted) }
        let property = AppleEventTarget.property
        guard let snapshot = try readConsistentCurrentTrackSnapshot(in: app) else {
            return .resolved(.interrupted)
        }
        let trackClass = snapshot.trackClass
        let isConcreteTrack = snapshot.isConcrete
        let directTrackSpec = snapshot.specifier
        let title = snapshot.title
        let artist = snapshot.artist
        let duration = snapshot.duration
        let persistentID = snapshot.persistentID

        if let target {
            let matchesTarget = MusicLibraryMatcher.isSamePlayingSong(
                persistentID: target.persistentID,
                title: target.title,
                artist: target.artist,
                duration: target.duration,
                asPersistentID: persistentID,
                title: title,
                artist: artist,
                duration: duration
            )
            guard matchesTarget else {
                return .resolved(.interrupted)
            }
        }

        if isCancelled?() == true { return .resolved(.interrupted) }

        // Retain verified click-time metadata whenever live Apple Events omit
        // a field (such as a transient duration == 0) so downstream multi-copy
        // matching never broadens into unrelated recordings.
        let effectiveTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (target?.title ?? "")
            : title
        let effectiveArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (target?.artist ?? "")
            : artist
        let effectiveDuration = duration > 0 ? duration : (target?.duration ?? 0)
        let effectiveDurationText = !snapshot.durationText.isEmpty
            ? snapshot.durationText
            : (effectiveDuration > 0 ? String(effectiveDuration) : "")

        let trimmedTitle = effectiveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty, persistentID.isEmpty {
            return .resolved(.requiresLibrary)
        }
        let lookupKey = "\(effectiveTitle)\u{1F}\(effectiveArtist)\u{1F}\(effectiveDurationText)"
        let identity = MusicTrackIdentity(
            persistentID: persistentID,
            title: effectiveTitle,
            artist: effectiveArtist,
            duration: effectiveDuration,
            lookupKey: lookupKey
        )
        let canMatchLibraryCopies = MusicLibraryMatcher.hasReliableRecordingIdentity(
            title: effectiveTitle,
            artist: effectiveArtist,
            duration: effectiveDuration
        )

        if on {
            var hadPersistedCopies = false
            var urlDirectDidSet = false
            if canMatchLibraryCopies {
                let persisted = try findAllPersistedTracks(
                    app,
                    title: effectiveTitle,
                    artist: effectiveArtist,
                    duration: effectiveDuration,
                    propagateFatalErrors: true
                )
                if !persisted.isEmpty {
                    hadPersistedCopies = true
                    if isCancelled?() == true { return .resolved(.interrupted) }
                    if trackClass == Music.urlTrack,
                       let verified = try verifiedCurrentTrack(matching: identity, target: target, in: app) {
                        if isCancelled?() == true { return .resolved(.interrupted) }
                        let urlWrite = try setAndReadBackFavorite(true, on: verified.specifier, in: app)
                        urlDirectDidSet = urlWrite.didSet
                    }
                    var confirmedSpec: NSAppleEventDescriptor?
                    var allConfirmedTrue = true
                    for spec in persisted {
                        if isCancelled?() == true { return .resolved(.interrupted) }
                        let readBack = try setAndReadBackFavorite(true, on: spec, in: app).readBack
                        if readBack == true {
                            if confirmedSpec == nil { confirmedSpec = spec }
                        } else {
                            allConfirmedTrue = false
                        }
                    }
                    if let confirmedSpec, allConfirmedTrue {
                        cachedLibraryLookup = LibraryLookupCache(
                            key: lookupKey,
                            checkedAt: ProcessInfo.processInfo.systemUptime,
                            specifier: confirmedSpec
                        )
                        return .resolved(.updated(true))
                    }
                }
            }

            if isCancelled?() == true { return .resolved(.interrupted) }
            if hadPersistedCopies {
                if trackClass == Music.urlTrack, !trimmedTitle.isEmpty, urlDirectDidSet,
                   try currentTrackStillMatches(identity, target: target, in: app) {
                    return .awaitingCloud(identity)
                }
                return .resolved(.requiresLibrary)
            }
            var writeTarget = directTrackSpec
            if !isConcreteTrack {
                guard let verified = try verifiedCurrentTrack(matching: identity, target: target, in: app) else {
                    return .resolved(.interrupted)
                }
                if isCancelled?() == true { return .resolved(.interrupted) }
                writeTarget = verified.specifier
            }
            let direct = try setAndReadBackFavorite(true, on: writeTarget, in: app)
            if direct.readBack == true {
                cachedLibraryLookup = nil
                return .resolved(.updated(true))
            }
            if direct.didSet, trackClass == Music.urlTrack, !trimmedTitle.isEmpty {
                // Apple Music syncs catalog stream favorites asynchronously (~1.5–7s)
                // and materializes a `shared track` in `喜爱歌曲` / `Favorite Songs`.
                return .awaitingCloud(identity)
            }
            return .resolved(.requiresLibrary)
        } else {
            cachedLibraryLookup = nil
            var hadPersistedCopies = false
            if canMatchLibraryCopies {
                var persisted = try findAllPersistedTracks(
                    app,
                    title: effectiveTitle,
                    artist: effectiveArtist,
                    duration: effectiveDuration,
                    propagateFatalErrors: true
                )
                if persisted.isEmpty, trackClass == Music.urlTrack {
                    if isCancelled?() == true { return .resolved(.interrupted) }
                    _ = favoriteSongsPlaylistSpecifier(app, forceRefresh: true)
                    persisted = try findAllPersistedTracks(
                        app,
                        title: effectiveTitle,
                        artist: effectiveArtist,
                        duration: effectiveDuration,
                        propagateFatalErrors: true
                    )
                }
                if !persisted.isEmpty {
                    hadPersistedCopies = true
                    if isCancelled?() == true { return .resolved(.interrupted) }
                    if trackClass == Music.urlTrack,
                       let verified = try verifiedCurrentTrack(matching: identity, target: target, in: app) {
                        if isCancelled?() == true { return .resolved(.interrupted) }
                        do {
                            try app.set(property(Music.favorited, verified.specifier), to: NSAppleEventDescriptor(boolean: false))
                        } catch let error as AppleEventError where !error.endsTheReading {
                            // Ignore property-level failure on transient URL track.
                        }
                    }
                    var anySetSucceeded = false
                    for spec in persisted {
                        if isCancelled?() == true { return .resolved(.interrupted) }
                        let favProp = property(Music.favorited, spec)
                        do {
                            try app.set(favProp, to: NSAppleEventDescriptor(boolean: false))
                            anySetSucceeded = true
                        } catch let error as AppleEventError where !error.endsTheReading {
                            continue
                        }
                    }
                    if anySetSucceeded {
                        if isCancelled?() == true { return .resolved(.interrupted) }
                        // Clear any remaining duplicate Single/Album copies and require
                        // explicit `false` read-back on every surviving copy (never
                        // treating a timeout or `missing value` as confirmed unfavorite).
                        let remaining = try findAllPersistedTracks(
                            app,
                            title: effectiveTitle,
                            artist: effectiveArtist,
                            duration: effectiveDuration,
                            propagateFatalErrors: true
                        )
                        var allConfirmedFalse = true
                        for spec in remaining {
                            if isCancelled?() == true { return .resolved(.interrupted) }
                            let favProp = property(Music.favorited, spec)
                            let readBack = try value(app, favProp)?.booleanFlag
                            if readBack == false {
                                continue
                            }
                            if readBack == true {
                                if isCancelled?() == true { return .resolved(.interrupted) }
                                do {
                                    try app.set(favProp, to: NSAppleEventDescriptor(boolean: false))
                                } catch let error as AppleEventError where !error.endsTheReading {
                                    allConfirmedFalse = false
                                    continue
                                }
                                let retryReadBack = try value(app, favProp)?.booleanFlag
                                if retryReadBack != false {
                                    allConfirmedFalse = false
                                }
                            } else {
                                // `nil` / unreadable flag: cannot claim unfavorite succeeded.
                                allConfirmedFalse = false
                            }
                        }
                        if allConfirmedFalse {
                            if trackClass != Music.urlTrack {
                                if !remaining.isEmpty {
                                    return .resolved(.updated(false))
                                }
                                if (try value(app, property(Music.favorited, directTrackSpec))?.booleanFlag) == false {
                                    return .resolved(.updated(false))
                                }
                            } else {
                                if let verified = try verifiedCurrentTrack(matching: identity, target: target, in: app) {
                                    let currentFlag = try value(app, property(Music.favorited, verified.specifier))?.booleanFlag
                                    if currentFlag == false {
                                        return .resolved(.updated(false))
                                    }
                                    if !trimmedTitle.isEmpty {
                                        return .awaitingCloud(identity)
                                    }
                                    return .resolved(.requiresLibrary)
                                }
                                return .resolved(.interrupted)
                            }
                        } else {
                            // At least one persisted copy stayed favorited or unreadable:
                            // never claim `.updated(false)` by falling back to directTrackSpec alone.
                            if trackClass == Music.urlTrack, !trimmedTitle.isEmpty {
                                if try currentTrackStillMatches(identity, target: target, in: app) {
                                    return .awaitingCloud(identity)
                                }
                                return .resolved(.interrupted)
                            }
                            return .resolved(.requiresLibrary)
                        }
                    }
                }
            }

            if isCancelled?() == true { return .resolved(.interrupted) }
            if hadPersistedCopies {
                return .resolved(.requiresLibrary)
            }
            var writeTarget = directTrackSpec
            if !isConcreteTrack {
                guard let verified = try verifiedCurrentTrack(matching: identity, target: target, in: app) else {
                    return .resolved(.interrupted)
                }
                if isCancelled?() == true { return .resolved(.interrupted) }
                writeTarget = verified.specifier
            }
            let direct = try setAndReadBackFavorite(false, on: writeTarget, in: app)
            if direct.readBack == false, trackClass != Music.urlTrack {
                return .resolved(.updated(false))
            }
            if direct.didSet, trackClass == Music.urlTrack, !trimmedTitle.isEmpty {
                return .awaitingCloud(identity)
            }
            return .resolved(MusicLibraryMatcher.evaluateToggle(requested: false, readBack: direct.readBack))
        }
    }

    private static func pollCloudFavoriteUpdate(
        _ on: Bool,
        for identity: MusicTrackIdentity,
        searchPlaylists: Bool,
        forcePlaylistRefresh: Bool,
        isCancelled: (@Sendable () -> Bool)?,
        in app: AppleEventTarget
    ) throws -> MusicFavoritePollStep {
        if isCancelled?() == true { return .trackChanged }
        let property = AppleEventTarget.property
        if forcePlaylistRefresh {
            _ = favoriteSongsPlaylistSpecifier(app, forceRefresh: true)
        }
        let verified = try verifiedCurrentTrack(matching: identity, target: nil, in: app)
        let sameCurrentTrack = verified != nil

        let canMatchLibraryCopies = MusicLibraryMatcher.hasReliableRecordingIdentity(
            title: identity.title,
            artist: identity.artist,
            duration: identity.duration
        )

        if on {
            if let verified,
               (try value(app, property(Music.favorited, verified.specifier))?.booleanFlag) == true {
                let matched = canMatchLibraryCopies
                    ? findFavoritedOrPersistedTrack(
                        app,
                        title: identity.title,
                        artist: identity.artist,
                        duration: identity.duration
                    )
                    : nil
                cachedLibraryLookup = matched.map {
                    LibraryLookupCache(
                        key: identity.lookupKey,
                        checkedAt: ProcessInfo.processInfo.systemUptime,
                        specifier: $0
                    )
                }
                return .confirmed(true)
            }
            if searchPlaylists,
               canMatchLibraryCopies,
               let libTrack = findFavoritedOrPersistedTrack(
                   app,
                   title: identity.title,
                   artist: identity.artist,
                   duration: identity.duration
               ),
               (try value(app, property(Music.favorited, libTrack))?.booleanFlag) == true {
                cachedLibraryLookup = LibraryLookupCache(
                    key: identity.lookupKey,
                    checkedAt: ProcessInfo.processInfo.systemUptime,
                    specifier: libTrack
                )
                return .confirmed(true)
            }
            return sameCurrentTrack ? .pending : .trackChanged
        } else {
            if searchPlaylists, canMatchLibraryCopies {
                let persisted = try findAllPersistedTracks(
                    app,
                    title: identity.title,
                    artist: identity.artist,
                    duration: identity.duration,
                    propagateFatalErrors: true
                )
                var hadFavoritedPersisted = false
                for spec in persisted {
                    if isCancelled?() == true { return .trackChanged }
                    let favProp = property(Music.favorited, spec)
                    if (try value(app, favProp)?.booleanFlag) == true {
                        hadFavoritedPersisted = true
                        do {
                            try app.set(favProp, to: NSAppleEventDescriptor(boolean: false))
                        } catch let error as AppleEventError where !error.endsTheReading {
                            continue
                        }
                    }
                }
                if hadFavoritedPersisted {
                    cachedLibraryLookup = nil
                    let after = try findAllPersistedTracks(
                        app,
                        title: identity.title,
                        artist: identity.artist,
                        duration: identity.duration,
                        propagateFatalErrors: true
                    )
                    var allConfirmedFalse = true
                    for spec in after {
                        let flag = try value(app, property(Music.favorited, spec))?.booleanFlag
                        if flag != false {
                            allConfirmedFalse = false
                            break
                        }
                    }
                    if allConfirmedFalse {
                        if let verified {
                            if (try value(app, property(Music.favorited, verified.specifier))?.booleanFlag) == false {
                                return .confirmed(false)
                            }
                            return .pending
                        }
                        return .trackChanged
                    }
                    return .pending
                }
            }
            if let verified {
                if (try value(app, property(Music.favorited, verified.specifier))?.booleanFlag) == false {
                    cachedLibraryLookup = nil
                    return .confirmed(false)
                }
                return .pending
            }
            return .trackChanged
        }
    }

    private static func setAndReadBackFavorite(
        _ on: Bool,
        on trackSpecifier: NSAppleEventDescriptor,
        in app: AppleEventTarget
    ) throws -> (didSet: Bool, readBack: Bool?) {
        let favoritedProperty = AppleEventTarget.property(Music.favorited, of: trackSpecifier)
        do {
            try app.set(favoritedProperty, to: NSAppleEventDescriptor(boolean: on))
        } catch let error as AppleEventError where !error.endsTheReading {
            return (false, nil)
        }
        return (true, try value(app, favoritedProperty)?.booleanFlag)
    }

    private static func resolvedFavoriteReferenceTrack(
        _ app: AppleEventTarget,
        key: String,
        title: String,
        artist: String,
        duration: TimeInterval,
        maxAge: TimeInterval
    ) -> NSAppleEventDescriptor? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cachedLibraryLookup, cached.key == key, now - cached.checkedAt < maxAge {
            return cached.specifier
        }
        let found = findFavoritedOrPersistedTrack(app, title: title, artist: artist, duration: duration)
        cachedLibraryLookup = LibraryLookupCache(key: key, checkedAt: now, specifier: found)
        return found
    }

    /// Prefers a `favorited == true` match across `library playlist 1` and
    /// `喜爱歌曲` (`Favorite Songs`) after unified cross-playlist disambiguation,
    /// so an unfavorited Single copy in `资料库` never masks a favorited Album
    /// copy in `喜爱歌曲` and conflicting artists across playlists never leak.
    private static func findFavoritedOrPersistedTrack(
        _ app: AppleEventTarget,
        title: String,
        artist: String,
        duration: TimeInterval
    ) -> NSAppleEventDescriptor? {
        let property = AppleEventTarget.property
        let matches = (try? findAllPersistedTracks(
            app,
            title: title,
            artist: artist,
            duration: duration,
            propagateFatalErrors: false
        )) ?? []
        if let favorited = matches.first(where: {
            (try? value(app, property(Music.favorited, $0)))?.booleanFlag == true
        }) {
            return favorited
        }
        return matches.first
    }

    private static func isConfirmedSmartFavoritesPlaylist(
        _ playlistSpec: NSAppleEventDescriptor,
        expectedPersistentID: String?,
        in app: AppleEventTarget
    ) -> Bool {
        let property = AppleEventTarget.property
        guard (try? value(app, property(Music.smart, playlistSpec)))?.booleanFlag == true,
              (try? value(app, property(Music.genius, playlistSpec)))?.booleanFlag == false else {
            return false
        }
        if let expectedPID = expectedPersistentID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expectedPID.isEmpty {
            let actualPID = (try? value(app, property(Music.persistentID, playlistSpec)))?.scriptText
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard actualPID == expectedPID else { return false }
        }
        return true
    }

    /// Resolves and caches Apple Music's built-in `喜爱歌曲` / `Favorite Songs`
    /// playlist so tracks favorited when "Add Favorite Songs to Library" is off
    /// are still found in a single Apple event. Cached and discovered entries
    /// are always verified against `smart == true`, `genius == false`, and
    /// their persistent ID; when an ordinary editable playlist shares the same
    /// name and resolves first by name, falls back to the verified positional
    /// specifier so the ordinary playlist never hijacks lookups.
    private static func favoriteSongsPlaylistSpecifier(
        _ app: AppleEventTarget,
        forceRefresh: Bool = false
    ) -> NSAppleEventDescriptor? {
        let now = ProcessInfo.processInfo.systemUptime
        let cached: FavoritePlaylistCache? = favoritePlaylistLock.withLock { cachedFavoritePlaylist }
        if !forceRefresh, let cached, cached.pid == app.processID {
            if let name = cached.name {
                let byName = AppleEventTarget.element(Music.playlist, named: name)
                if isConfirmedSmartFavoritesPlaylist(byName, expectedPersistentID: cached.persistentID, in: app) {
                    return byName
                }
                if let pos = cached.position, pos > 0, cached.persistentID != nil {
                    let byPos = AppleEventTarget.element(Music.playlist, at: pos)
                    if isConfirmedSmartFavoritesPlaylist(byPos, expectedPersistentID: cached.persistentID, in: app) {
                        return byPos
                    }
                }
                // Cache invalidated: playlist was replaced, moved, or changed type.
                favoritePlaylistLock.withLock { cachedFavoritePlaylist = nil }
            } else if now - cached.checkedAt < 60 {
                return nil
            }
        }

        let property = AppleEventTarget.property
        var discoveredName: String?
        var discoveredPID: String?
        var discoveredPosition: Int?
        for candidateName in MusicPlaylist.favoriteSongsKnownNames {
            let candidate = AppleEventTarget.element(Music.playlist, named: candidateName)
            if let pid = (try? value(app, property(Music.persistentID, candidate)))?.scriptText
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !pid.isEmpty,
               (try? value(app, property(Music.smart, candidate)))?.booleanFlag == true,
               (try? value(app, property(Music.genius, candidate)))?.booleanFlag == false {
                discoveredName = candidateName
                discoveredPID = pid
                break
            }
        }

        if discoveredName == nil,
           let total = try? app.count(Music.playlist, of: NSAppleEventDescriptor.null()),
           total > 0 {
            var smartFavoritedCandidates: [(name: String, pid: String, position: Int)] = []
            for position in 1...min(total, 200) {
                let playlist = AppleEventTarget.element(Music.playlist, at: position)
                guard (try? value(app, playlist))?.objectClassCode == Music.userPlaylist else { continue }
                let special = (try? value(app, property(Music.specialKind, playlist)))?.enumCodeValue
                guard special == nil || special == 0 || special == Music.specialNone else { continue }
                let itemName = (try? value(app, property(Music.name, playlist)))?.scriptText
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !itemName.isEmpty else { continue }
                let itemPID = (try? value(app, property(Music.persistentID, playlist)))?.scriptText
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let isSmart = (try? value(app, property(Music.smart, playlist)))?.booleanFlag == true
                let isGenius = (try? value(app, property(Music.genius, playlist)))?.booleanFlag == true
                if isSmart, !isGenius, MusicPlaylist.isFavoriteSongsName(itemName) {
                    discoveredName = itemName
                    discoveredPID = itemPID.isEmpty ? nil : itemPID
                    discoveredPosition = position
                    break
                }
                if isSmart, !isGenius,
                   (try? value(app, property(Music.favorited, playlist)))?.booleanFlag == true {
                    smartFavoritedCandidates.append((itemName, itemPID, position))
                }
            }
            if discoveredName == nil, smartFavoritedCandidates.count == 1 {
                discoveredName = smartFavoritedCandidates[0].name
                discoveredPID = smartFavoritedCandidates[0].pid.isEmpty ? nil : smartFavoritedCandidates[0].pid
                discoveredPosition = smartFavoritedCandidates[0].position
            }
        }

        favoritePlaylistLock.withLock {
            cachedFavoritePlaylist = FavoritePlaylistCache(
                pid: app.processID,
                persistentID: discoveredPID,
                name: discoveredName,
                position: discoveredPosition,
                checkedAt: now
            )
        }
        guard let discoveredName else { return nil }
        let byName = AppleEventTarget.element(Music.playlist, named: discoveredName)
        if isConfirmedSmartFavoritesPlaylist(byName, expectedPersistentID: discoveredPID, in: app) {
            return byName
        }
        if let discoveredPosition {
            let byPos = AppleEventTarget.element(Music.playlist, at: discoveredPosition)
            if isConfirmedSmartFavoritesPlaylist(byPos, expectedPersistentID: discoveredPID, in: app) {
                return byPos
            }
        }
        return nil
    }

    private static func noteFavoritePlaylist(
        name: String?,
        persistentID: String?,
        position: Int? = nil,
        pid: pid_t
    ) {
        favoritePlaylistLock.withLock {
            cachedFavoritePlaylist = FavoritePlaylistCache(
                pid: pid,
                persistentID: persistentID?.isEmpty == true ? nil : persistentID,
                name: name,
                position: position,
                checkedAt: ProcessInfo.processInfo.systemUptime
            )
        }
    }

    private struct CollectedLibraryCandidate {
        var persistentID: String
        var title: String
        var artist: String
        var duration: TimeInterval
        var specifier: NSAppleEventDescriptor
    }

    /// Searches `library playlist 1` and `喜爱歌曲` (`Favorite Songs`) — and
    /// optionally custom user playlists — for a `shared track` or `file track`
    /// matching the playing song and recording edition. Never mutates tracks.
    /// When `artist` is missing, merges candidates across all checked playlists
    /// before disambiguating so an unrelated song in an earlier user playlist
    /// cannot win over a conflicting artist in another playlist.
    private static func findLibraryTrack(
        _ app: AppleEventTarget,
        title: String,
        artist: String,
        duration: TimeInterval,
        includeUserPlaylists: Bool = false
    ) -> NSAppleEventDescriptor? {
        let hasKnownArtist = !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasKnownArtist,
           let primary = (try? findAllPersistedTracks(
               app,
               title: title,
               artist: artist,
               duration: duration,
               propagateFatalErrors: false
           ))?.first {
            return primary
        }
        var rawCandidates: [CollectedLibraryCandidate] = []
        var seenPersistentIDs: Set<String> = []
        func appendUnique(_ list: [CollectedLibraryCandidate]) {
            for item in list {
                if !item.persistentID.isEmpty {
                    guard seenPersistentIDs.insert(item.persistentID).inserted else { continue }
                }
                rawCandidates.append(item)
            }
        }
        if !hasKnownArtist {
            let library = AppleEventTarget.element(Music.libraryPlaylist, at: 1)
            appendUnique((try? collectPlaylistCandidates(
                library,
                in: app,
                title: title,
                artist: artist,
                duration: duration,
                propagateFatalErrors: false
            )) ?? [])
            if let favorites = favoriteSongsPlaylistSpecifier(app) {
                appendUnique((try? collectPlaylistCandidates(
                    favorites,
                    in: app,
                    title: title,
                    artist: artist,
                    duration: duration,
                    propagateFatalErrors: false
                )) ?? [])
            }
            if !rawCandidates.isEmpty {
                let primaryInput = rawCandidates.enumerated().map { offset, item in
                    MusicLibraryCandidate(
                        index: offset,
                        title: item.title,
                        artist: item.artist,
                        duration: item.duration,
                        isLibraryKind: true
                    )
                }
                let matched = MusicLibraryMatcher.matchingIndices(
                    title: title,
                    artist: artist,
                    duration: duration,
                    among: primaryInput
                )
                if let first = matched.first {
                    return rawCandidates[first].specifier
                }
                // If library + Favorites already contained ambiguous conflicting
                // artists, refuse to guess from custom user playlists either.
                if MusicLibraryMatcher.hasMatchingCandidates(
                    title: title,
                    artist: artist,
                    duration: duration,
                    among: primaryInput
                ) {
                    return nil
                }
            }
        }
        if includeUserPlaylists,
           let total = try? app.count(Music.playlist, of: NSAppleEventDescriptor.null()),
           total > 0 {
            let property = AppleEventTarget.property
            var checked = 0
            for position in 1...min(total, 120) {
                guard checked < 25 else { break }
                let playlist = AppleEventTarget.element(Music.playlist, at: position)
                guard (try? value(app, playlist))?.objectClassCode == Music.userPlaylist else { continue }
                let special = (try? value(app, property(Music.specialKind, playlist)))?.enumCodeValue
                guard special == nil || special == 0 || special == Music.specialNone else { continue }
                let itemName = (try? value(app, property(Music.name, playlist)))?.scriptText
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if MusicPlaylist.isFavoriteSongsName(itemName) { continue }
                checked += 1
                if hasKnownArtist {
                    if let found = searchPlaylist(playlist, in: app, title: title, artist: artist, duration: duration) {
                        return found
                    }
                } else {
                    appendUnique((try? collectPlaylistCandidates(
                        playlist,
                        in: app,
                        title: title,
                        artist: artist,
                        duration: duration,
                        propagateFatalErrors: false
                    )) ?? [])
                }
            }
        }
        guard !hasKnownArtist, !rawCandidates.isEmpty else { return nil }
        let matcherInput = rawCandidates.enumerated().map { offset, item in
            MusicLibraryCandidate(
                index: offset,
                title: item.title,
                artist: item.artist,
                duration: item.duration,
                isLibraryKind: true
            )
        }
        guard let first = MusicLibraryMatcher.matchingIndices(
            title: title,
            artist: artist,
            duration: duration,
            among: matcherInput
        ).first else {
            return nil
        }
        return rawCandidates[first].specifier
    }

    /// Finds all matching persisted `shared track` / `file track` items across
    /// both `library playlist 1` and `喜爱歌曲` (`Favorite Songs`), merging raw
    /// candidates BEFORE running `MusicLibraryMatcher.matchingIndices` so
    /// conflicting artists across playlists are rejected as ambiguous while
    /// genuine Single + Album releases of the same recording still synchronize.
    private static func findAllPersistedTracks(
        _ app: AppleEventTarget,
        title: String,
        artist: String,
        duration: TimeInterval,
        propagateFatalErrors: Bool = false
    ) throws -> [NSAppleEventDescriptor] {
        var rawCandidates: [CollectedLibraryCandidate] = []
        var seenPersistentIDs: Set<String> = []
        func appendUnique(_ list: [CollectedLibraryCandidate]) {
            for item in list {
                if !item.persistentID.isEmpty {
                    guard seenPersistentIDs.insert(item.persistentID).inserted else { continue }
                }
                rawCandidates.append(item)
            }
        }

        let library = AppleEventTarget.element(Music.libraryPlaylist, at: 1)
        appendUnique(try collectPlaylistCandidates(
            library,
            in: app,
            title: title,
            artist: artist,
            duration: duration,
            propagateFatalErrors: propagateFatalErrors
        ))
        if let favorites = favoriteSongsPlaylistSpecifier(app) {
            appendUnique(try collectPlaylistCandidates(
                favorites,
                in: app,
                title: title,
                artist: artist,
                duration: duration,
                propagateFatalErrors: propagateFatalErrors
            ))
        }
        guard !rawCandidates.isEmpty else { return [] }
        let matcherInput = rawCandidates.enumerated().map { offset, item in
            MusicLibraryCandidate(
                index: offset,
                title: item.title,
                artist: item.artist,
                duration: item.duration,
                isLibraryKind: true
            )
        }
        let matchedIndices = MusicLibraryMatcher.matchingIndices(
            title: title,
            artist: artist,
            duration: duration,
            among: matcherInput
        )
        return matchedIndices.map { rawCandidates[$0].specifier }
    }

    private static func searchPlaylist(
        _ playlistSpec: NSAppleEventDescriptor,
        in app: AppleEventTarget,
        title: String,
        artist: String,
        duration: TimeInterval
    ) -> NSAppleEventDescriptor? {
        guard let collected = try? collectPlaylistCandidates(
            playlistSpec,
            in: app,
            title: title,
            artist: artist,
            duration: duration,
            propagateFatalErrors: false
        ), !collected.isEmpty else {
            return nil
        }
        let matcherInput = collected.enumerated().map { offset, item in
            MusicLibraryCandidate(
                index: offset,
                title: item.title,
                artist: item.artist,
                duration: item.duration,
                isLibraryKind: true
            )
        }
        guard let first = MusicLibraryMatcher.matchingIndices(
            title: title,
            artist: artist,
            duration: duration,
            among: matcherInput
        ).first else {
            return nil
        }
        return collected[first].specifier
    }

    private static func collectPlaylistCandidates(
        _ playlistSpec: NSAppleEventDescriptor,
        in app: AppleEventTarget,
        title: String,
        artist: String,
        duration: TimeInterval,
        propagateFatalErrors: Bool = false,
        artworkAlbum: String? = nil,
        shouldStop: (() -> Bool)? = nil
    ) throws -> [CollectedLibraryCandidate] {
        let property = AppleEventTarget.property
        for query in MusicLibraryMatcher.searchQueries(forTitle: title, artist: artist) {
            if shouldStop?() == true { return [] }
            var parameters: [(FourCharCode, NSAppleEventDescriptor)] = [
                (Music.searchFor, NSAppleEventDescriptor(string: query.term)),
            ]
            if query.namesOnly {
                parameters.append((Music.searchOnly, NSAppleEventDescriptor(enumCode: Music.searchNames)))
            }
            let reply: NSAppleEventDescriptor?
            do {
                reply = try app.send(
                    Music.suite,
                    Music.search,
                    direct: playlistSpec,
                    parameters: parameters
                )
            } catch let error as AppleEventError where propagateFatalErrors && error.endsTheReading {
                throw error
            } catch {
                continue
            }
            let items = reply?.listItems ?? []
            guard !items.isEmpty else { continue }
            let scanCap = 1000
            let prefilterByTitle = items.count > 20
            var collected: [CollectedLibraryCandidate] = []
            for item in items.prefix(scanCap) {
                if shouldStop?() == true { return [] }
                let kind = item.objectClassCode
                let isLibraryKind = kind == Music.sharedTrack || kind == Music.fileTrack
                guard isLibraryKind else { continue }
                let itemTitle: String
                do {
                    itemTitle = try value(app, property(Music.name, item))?.scriptText ?? ""
                } catch let error as AppleEventError where error.endsTheReading {
                    if propagateFatalErrors { throw error }
                    continue
                }
                if prefilterByTitle || artworkAlbum != nil,
                   !MusicLibraryMatcher.isTitleCandidate(itemTitle, forTitle: title) {
                    continue
                }
                // Filter before the query's early exit. Another release can
                // be the first hit, even with the exact title and duration.
                if let artworkAlbum {
                    let album = try value(app, property(Music.album, item))?.scriptText ?? ""
                    guard MusicArtwork.sameAlbum(artworkAlbum, album) else { continue }
                }
                let itemArtist: String
                let itemDuration: TimeInterval
                let itemPID: String
                do {
                    itemArtist = try value(app, property(Music.artist, item))?.scriptText ?? ""
                    let itemDurationText = try value(app, property(Music.duration, item))?.scriptNumber ?? ""
                    itemDuration = Double(itemDurationText) ?? 0
                    itemPID = (try value(app, property(Music.persistentID, item))?.scriptText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } catch let error as AppleEventError where error.endsTheReading {
                    if propagateFatalErrors { throw error }
                    continue
                }
                collected.append(CollectedLibraryCandidate(
                    persistentID: itemPID,
                    title: itemTitle,
                    artist: itemArtist,
                    duration: itemDuration,
                    specifier: item
                ))
            }
            let probeInput = collected.enumerated().map { offset, item in
                MusicLibraryCandidate(
                    index: offset,
                    title: item.title,
                    artist: item.artist,
                    duration: item.duration,
                    isLibraryKind: true
                )
            }
            if MusicLibraryMatcher.hasMatchingCandidates(
                title: title,
                artist: artist,
                duration: duration,
                among: probeInput
            ) {
                return collected
            }
        }
        return []
    }

    /// Read-only and time-limited. Do not occupy the shared Apple-event
    /// queue with an obsolete search when the listener skips a song.
    private static func libraryArtwork(
        for track: Track, in app: AppleEventTarget, cancellation: CancellationFlag
    ) -> Data? {
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        func shouldStop() -> Bool {
            cancellation.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline
        }
        func cover(in playlist: NSAppleEventDescriptor) -> Data? {
            guard !shouldStop(), let items = try? collectPlaylistCandidates(
                playlist, in: app, title: track.title, artist: track.artist, duration: track.duration,
                propagateFatalErrors: true, artworkAlbum: track.album, shouldStop: shouldStop
            ), !items.isEmpty else { return nil }
            let candidates = items.enumerated().map { index, item in
                MusicLibraryCandidate(index: index, title: item.title, artist: item.artist,
                                      duration: item.duration, isLibraryKind: true)
            }
            for index in MusicLibraryMatcher.matchingIndices(
                title: track.title, artist: track.artist, duration: track.duration, among: candidates
            ) {
                guard !shouldStop() else { return nil }
                let item = items[index]
                guard !TextNormalizer.hasConflictingCredits(
                    title: track.title, artist: track.artist, otherTitle: item.title, otherArtist: item.artist
                ) else { continue }
                if let data = artworkData(of: item.specifier, in: app) { return data }
            }
            return nil
        }
        if let data = cover(in: AppleEventTarget.element(Music.libraryPlaylist, at: 1)) { return data }
        guard !shouldStop(), let count = try? app.count(Music.playlist, of: .null()), count > 0 else { return nil }
        // Favorite Songs is itself a user playlist. No smart-playlist
        // discovery or mutation is needed when only borrowing a cover.
        var checked = 0
        for index in 1...min(count, 120) {
            guard !shouldStop(), checked < 25 else { break }
            let playlist = AppleEventTarget.element(Music.playlist, at: index)
            guard (try? value(app, playlist))?.objectClassCode == Music.userPlaylist else { continue }
            checked += 1
            if let data = cover(in: playlist) { return data }
        }
        return nil
    }

    private static func artworkData(of trackSpecifier: NSAppleEventDescriptor, in app: AppleEventTarget) -> Data? {
        let cover = AppleEventTarget.element(Music.artwork, at: 1, of: trackSpecifier)
        if let raw = (try? app.get(AppleEventTarget.property(Music.rawData, of: cover)))?.data,
           !raw.isEmpty, raw.count <= ArtworkLoader.maximumLocalNativeBytes, NSImage(data: raw) != nil {
            return raw
        }
        if let picture = (try? app.get(AppleEventTarget.property(Music.pictureData, of: cover)))?.data,
           !picture.isEmpty, picture.count <= ArtworkLoader.maximumLocalNativeBytes, NSImage(data: picture) != nil {
            return picture
        }
        return nil
    }

    private static func musicPlaylists(_ app: AppleEventTarget, cancellation: CancellationFlag) throws -> String {
        let property = AppleEventTarget.property
        let separator = String(MusicPlaylistsOutput.separator)
        struct RawPlaylistRow {
            var persistentID: String
            var name: String
            var position: Int
            var trackCount: Int
            var editable: Bool
            var knownFavoritesName: Bool
            var smartAndFavorited: Bool
        }

        // Validate individual rows and the assembled list before publishing
        // either the menu or the Favorites lookup cache.
        for _ in 0..<3 {
            if cancellation.isCancelled { throw CancellationError() }
            let totalBefore = try app.count(Music.playlist, of: NSAppleEventDescriptor.null())
            guard totalBefore > 0 else { return "" }
            var rows: [RawPlaylistRow] = []
            var seenPIDs: Set<String> = []
            var fallbackPositions: [String: Int] = [:]
            var snapshotMutated = false

            for position in 1...min(totalBefore, 200) {
                if cancellation.isCancelled { throw CancellationError() }
                let playlist = AppleEventTarget.element(Music.playlist, at: position)
                do {
                    let pidBefore = (try value(app, property(Music.persistentID, playlist))?.scriptText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    // A vanished slot must invalidate the pass. value() would
                    // turn -1728 into nil, just like a missing property.
                    let kindCode = try app.get(playlist).objectClassCode
                    guard kindCode == Music.userPlaylist || kindCode == Music.subscriptionPlaylist else {
                        let pidCheck = (try value(app, property(Music.persistentID, playlist))?.scriptText ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if pidCheck != pidBefore {
                            snapshotMutated = true
                            break
                        }
                        continue
                    }
                    let special = try value(app, property(Music.specialKind, playlist))?.enumCodeValue
                    guard special == nil || special == 0 || special == Music.specialNone else {
                        continue
                    }
                    let name = try value(app, property(Music.name, playlist))?.scriptText
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let pidMid = (try value(app, property(Music.persistentID, playlist))?.scriptText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let nameMid = try value(app, property(Music.name, playlist))?.scriptText
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if pidMid != pidBefore || nameMid != name {
                        snapshotMutated = true
                        break
                    }
                    guard !name.isEmpty else { continue }
                    let trackCount = (try? app.count(Music.track, of: playlist)) ?? 0
                    var editable = false
                    var knownFavorites = false
                    var smartAndFavorited = false
                    if kindCode == Music.userPlaylist {
                        // Only treat a playlist as editable when BOTH `smart` and
                        // `genius` are explicitly confirmed `false`; timeouts or
                        // unreadable attributes fail closed (`editable = false`).
                        let smartFlag = (try? value(app, property(Music.smart, playlist)))?.booleanFlag
                        let geniusFlag = (try? value(app, property(Music.genius, playlist)))?.booleanFlag
                        editable = (smartFlag == false) && (geniusFlag == false)
                        if smartFlag == true, geniusFlag == false {
                            if MusicPlaylist.isFavoriteSongsName(name) {
                                knownFavorites = true
                            }
                            if (try? value(app, property(Music.favorited, playlist)))?.booleanFlag == true {
                                smartAndFavorited = true
                            }
                        }
                    }
                    let pidAfter = (try value(app, property(Music.persistentID, playlist))?.scriptText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let nameAfter = try value(app, property(Music.name, playlist))?.scriptText
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if pidAfter != pidBefore || nameAfter != name {
                        snapshotMutated = true
                        break
                    }
                    if pidBefore.isEmpty {
                        // A move can repeat a row under a different index. Only
                        // revisit the first slot on a name collision: two
                        // genuinely same-named playlists need no retry.
                        if let first = fallbackPositions[name] {
                            let earlier = AppleEventTarget.element(Music.playlist, at: first)
                            let earlierName = try value(app, property(Music.name, earlier))?.scriptText
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if earlierName != name {
                                snapshotMutated = true
                                break
                            }
                        } else {
                            fallbackPositions[name] = position
                        }
                    } else if !seenPIDs.insert(pidBefore).inserted {
                        snapshotMutated = true
                        break
                    }
                    rows.append(RawPlaylistRow(
                        persistentID: pidBefore,
                        name: name,
                        position: position,
                        trackCount: max(0, trackCount),
                        editable: editable,
                        knownFavoritesName: knownFavorites,
                        smartAndFavorited: smartAndFavorited
                    ))
                } catch let error as AppleEventError where !error.endsTheReading {
                    // An index disappearing mid-enumeration indicates the
                    // playlist list shrank; re-read the whole list cleanly.
                    snapshotMutated = true
                    break
                }
            }
            if cancellation.isCancelled { throw CancellationError() }
            // An insert or removal between complete rows can skip a playlist
            // without corrupting any individual row. One count closes the pass.
            guard !snapshotMutated,
                  try app.count(Music.playlist, of: NSAppleEventDescriptor.null()) == totalBefore else { continue }
            if cancellation.isCancelled { throw CancellationError() }

            let hasKnownFavorites = rows.contains(where: \.knownFavoritesName)
            let smartFavoritedCount = rows.filter(\.smartAndFavorited).count
            var discoveredFavorites = false
            var output = ""
            for row in rows {
                let isFallbackFavorites = !hasKnownFavorites && smartFavoritedCount == 1 && row.smartAndFavorited
                if row.knownFavoritesName || isFallbackFavorites {
                    discoveredFavorites = true
                    noteFavoritePlaylist(
                        name: row.name,
                        persistentID: row.persistentID,
                        position: row.position,
                        pid: app.processID
                    )
                }
                let isFavorites = row.knownFavoritesName || isFallbackFavorites
                let fields = [
                    row.persistentID,
                    row.name,
                    String(row.trackCount),
                    row.editable ? "true" : "false",
                    isFavorites ? "true" : "false",
                ]
                output += fields.joined(separator: separator) + "\n"
            }
            if !discoveredFavorites {
                // Invalidate any stale cached name from earlier in the same process
                // (e.g. if the smart Favorites playlist was removed or replaced by
                // an ordinary editable playlist sharing the same name).
                noteFavoritePlaylist(name: nil, persistentID: nil, pid: app.processID)
            }
            return output
        }
        throw PlayerBridgeError.scriptFailed("Playlists changed while reading")
    }

    private static func findPlaylistSpecifier(
        _ app: AppleEventTarget,
        id: String,
        name: String,
        allowNameFallbackWhenIDMissing: Bool = false
    ) throws -> NSAppleEventDescriptor? {
        let property = AppleEventTarget.property
        let total = try app.count(Music.playlist, of: NSAppleEventDescriptor.null())
        guard total > 0 else { return nil }
        let wantedPID = id.hasPrefix("name:") ? "" : id.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxPlaylists = 2000
        let scanCount = min(total, maxPlaylists)
        var pidMatch: NSAppleEventDescriptor?
        var pidMatchName: String?
        var nameMatches: [NSAppleEventDescriptor] = []
        var nameScanIncomplete = total > maxPlaylists
        let checkNameUniquenessForPID = !wantedPID.isEmpty && total <= 200
        for position in 1...scanCount {
            let playlist = AppleEventTarget.element(Music.playlist, at: position)
            if !wantedPID.isEmpty, pidMatch == nil {
                let pid = (try value(app, property(Music.persistentID, playlist))?.scriptText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if pid == wantedPID {
                    pidMatch = playlist
                    let matchedName = try value(app, property(Music.name, playlist))?.scriptText
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if let matchedName, !matchedName.isEmpty {
                        pidMatchName = matchedName
                    }
                    if !checkNameUniquenessForPID {
                        return playlist
                    }
                }
            }
            if wantedPID.isEmpty || allowNameFallbackWhenIDMissing {
                let rawName = try value(app, property(Music.name, playlist))?.scriptText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let itemName = rawName, !itemName.isEmpty else {
                    nameScanIncomplete = true
                    continue
                }
                if itemName == name {
                    nameMatches.append(playlist)
                }
            } else if checkNameUniquenessForPID {
                let rawName = (try? value(app, property(Music.name, playlist)))?.scriptText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let itemName = rawName, !itemName.isEmpty else {
                    nameScanIncomplete = true
                    continue
                }
                if itemName == (pidMatchName ?? name) {
                    nameMatches.append(playlist)
                }
            }
        }
        if let pidMatch {
            // When the target playlist's name is verified unique across all
            // playlists, bind by name so index reordering between verification
            // and `duplicate` cannot redirect the write to another playlist.
            if checkNameUniquenessForPID,
               !nameScanIncomplete,
               let uniqueName = pidMatchName,
               nameMatches.count == 1 {
                let byName = AppleEventTarget.element(Music.playlist, named: uniqueName)
                let resolvedPID = (try value(app, property(Music.persistentID, byName))?.scriptText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if resolvedPID == wantedPID {
                    return byName
                }
            }
            return pidMatch
        }
        // When the caller identified a playlist by persistent ID and that ID
        // no longer exists, NEVER fall back to a different same-name playlist.
        guard wantedPID.isEmpty || allowNameFallbackWhenIDMissing else { return nil }
        // Refuse to infer name uniqueness if any playlist name was unreadable
        // or the playlist list exceeded the scan ceiling.
        guard !nameScanIncomplete else { return nil }
        return nameMatches.count == 1 ? nameMatches[0] : nil
    }

    private static func isConfirmedEditableUserPlaylist(
        _ playlistSpec: NSAppleEventDescriptor,
        in app: AppleEventTarget
    ) throws -> Bool {
        let property = AppleEventTarget.property
        guard try value(app, playlistSpec)?.objectClassCode == Music.userPlaylist else {
            return false
        }
        let special = try value(app, property(Music.specialKind, playlistSpec))?.enumCodeValue
        guard special == nil || special == 0 || special == Music.specialNone else {
            return false
        }
        guard (try value(app, property(Music.smart, playlistSpec))?.booleanFlag) == false,
              (try value(app, property(Music.genius, playlistSpec))?.booleanFlag) == false else {
            return false
        }
        return true
    }

    private static func playlistContainsTrack(
        _ playlistSpec: NSAppleEventDescriptor,
        title: String,
        artist: String,
        duration: TimeInterval,
        sourcePID: String,
        isCancelled: (@Sendable () -> Bool)?,
        in app: AppleEventTarget
    ) throws -> Bool? {
        let property = AppleEventTarget.property
        let hardCap = 2000
        if title.isEmpty {
            guard !sourcePID.isEmpty else {
                throw PlayerBridgeError.scriptFailed("Could not check playlist for duplicates")
            }
            let fallbackTerms = [artist.trimmingCharacters(in: .whitespacesAndNewlines), sourcePID]
                .filter { !$0.isEmpty }
            for term in fallbackTerms {
                if isCancelled?() == true { return nil }
                let reply: NSAppleEventDescriptor?
                do {
                    reply = try app.send(
                        Music.suite,
                        Music.search,
                        direct: playlistSpec,
                        parameters: [(Music.searchFor, NSAppleEventDescriptor(string: term))]
                    )
                } catch let error as AppleEventError where error.endsTheReading {
                    throw error
                } catch {
                    continue
                }
                let items = reply?.listItems ?? []
                if items.count > hardCap {
                    throw PlayerBridgeError.scriptFailed("Playlist duplicate check incomplete")
                }
                for item in items {
                    if isCancelled?() == true { return nil }
                    if let pid = (try value(app, property(Music.persistentID, item)))?.scriptText
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       pid == sourcePID {
                        return true
                    }
                }
            }
            let total = try app.count(Music.track, of: playlistSpec)
            if total > hardCap {
                throw PlayerBridgeError.scriptFailed("Playlist duplicate check incomplete")
            }
            if total > 0 {
                for position in 1...total {
                    if isCancelled?() == true { return nil }
                    let item = AppleEventTarget.element(Music.track, at: position, of: playlistSpec)
                    if let pid = (try value(app, property(Music.persistentID, item)))?.scriptText
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       pid == sourcePID {
                        return true
                    }
                }
            }
            return false
        }
        let queries = Array(MusicLibraryMatcher.searchQueries(forTitle: title, artist: artist).prefix(3))
        var succeededSearches = 0
        for query in queries {
            if isCancelled?() == true { return nil }
            var parameters: [(FourCharCode, NSAppleEventDescriptor)] = [
                (Music.searchFor, NSAppleEventDescriptor(string: query.term)),
            ]
            if query.namesOnly {
                parameters.append((Music.searchOnly, NSAppleEventDescriptor(enumCode: Music.searchNames)))
            }
            let reply: NSAppleEventDescriptor?
            do {
                reply = try app.send(
                    Music.suite,
                    Music.search,
                    direct: playlistSpec,
                    parameters: parameters
                )
                succeededSearches += 1
            } catch let error as AppleEventError where error.endsTheReading {
                throw error
            } catch {
                continue
            }
            let items = reply?.listItems ?? []
            guard !items.isEmpty else { continue }
            if items.count > hardCap {
                throw PlayerBridgeError.scriptFailed("Playlist duplicate check incomplete")
            }
            let prefilterByTitle = items.count > 20
            var candidates: [MusicLibraryCandidate] = []
            for (offset, item) in items.enumerated() {
                if isCancelled?() == true { return nil }
                if !sourcePID.isEmpty,
                   let pid = (try value(app, property(Music.persistentID, item)))?.scriptText
                       .trimmingCharacters(in: .whitespacesAndNewlines),
                   pid == sourcePID {
                    return true
                }
                let itemTitle = (try value(app, property(Music.name, item)))?.scriptText ?? ""
                if prefilterByTitle, !MusicLibraryMatcher.isTitleCandidate(itemTitle, forTitle: title) {
                    continue
                }
                let itemArtist = (try value(app, property(Music.artist, item)))?.scriptText ?? ""
                let itemDuration = Double((try value(app, property(Music.duration, item)))?.scriptNumber ?? "") ?? 0
                candidates.append(MusicLibraryCandidate(
                    index: offset,
                    title: itemTitle,
                    artist: itemArtist,
                    duration: itemDuration,
                    isLibraryKind: true
                ))
            }
            if MusicLibraryMatcher.bestMatchIndex(title: title, artist: artist, duration: duration, among: candidates) != nil {
                return true
            }
        }
        if !queries.isEmpty, succeededSearches == 0 {
            throw PlayerBridgeError.scriptFailed("Could not check playlist for duplicates")
        }
        return false
    }

    private static func verifyOrRelocatePlaylist(
        _ playlistSpec: NSAppleEventDescriptor,
        for target: MusicPlaylist,
        in app: AppleEventTarget
    ) throws -> (spec: NSAppleEventDescriptor, relocated: Bool)? {
        let property = AppleEventTarget.property
        let wantedPID = target.id.hasPrefix("name:") ? "" : target.id.trimmingCharacters(in: .whitespacesAndNewlines)
        if !wantedPID.isEmpty {
            let currentPID = (try value(app, property(Music.persistentID, playlistSpec))?.scriptText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if currentPID == wantedPID {
                return (playlistSpec, false)
            }
            guard let relocated = try findPlaylistSpecifier(
                app,
                id: target.id,
                name: target.name,
                allowNameFallbackWhenIDMissing: false
            ) else {
                return nil
            }
            let relocatedPID = (try value(app, property(Music.persistentID, relocated))?.scriptText ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard relocatedPID == wantedPID else { return nil }
            return (relocated, true)
        }
        let currentName = (try value(app, property(Music.name, playlistSpec))?.scriptText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let relocated = try findPlaylistSpecifier(
            app,
            id: target.id,
            name: target.name,
            allowNameFallbackWhenIDMissing: false
        ) else {
            return nil
        }
        let relocatedName = (try value(app, property(Music.name, relocated))?.scriptText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard relocatedName == target.name else { return nil }
        let oldPos = playlistSpec.elementPositionIndex
        let newPos = relocated.elementPositionIndex
        let didMove = currentName != target.name || (oldPos != nil && newPos != nil && oldPos != newPos)
        return (relocated, didMove)
    }

    private static func addCurrentTrack(
        to target: MusicPlaylist,
        expectedTrack: MusicTrackTarget?,
        isCancelled: (@Sendable () -> Bool)?,
        in app: AppleEventTarget
    ) throws -> MusicPlaylistAddResult {
        if isCancelled?() == true { return .interrupted }
        guard var playlistSpec = try findPlaylistSpecifier(
            app,
            id: target.id,
            name: target.name,
            allowNameFallbackWhenIDMissing: false
        ) else {
            throw PlayerBridgeError.scriptFailed("Playlist not found")
        }
        guard try isConfirmedEditableUserPlaylist(playlistSpec, in: app) else {
            throw PlayerBridgeError.scriptFailed("Playlist is not editable")
        }

        let property = AppleEventTarget.property
        guard let snapshot = try readConsistentCurrentTrackSnapshot(in: app) else {
            return .interrupted
        }
        let isConcreteTrack = snapshot.isConcrete
        let title = snapshot.title
        let artist = snapshot.artist
        let duration = snapshot.duration
        let currentPID = snapshot.persistentID

        if let expectedTrack {
            let stillMatches = MusicLibraryMatcher.isSamePlayingSong(
                persistentID: expectedTrack.persistentID,
                title: expectedTrack.title,
                artist: expectedTrack.artist,
                duration: expectedTrack.duration,
                asPersistentID: currentPID,
                title: title,
                artist: artist,
                duration: duration
            )
            guard stillMatches else { return .interrupted }
        }
        if isCancelled?() == true { return .interrupted }

        let effectiveTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (expectedTrack?.title ?? "")
            : title
        let effectiveArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (expectedTrack?.artist ?? "")
            : artist
        let effectiveDuration = duration > 0 ? duration : (expectedTrack?.duration ?? 0)

        let sourceTrack: NSAppleEventDescriptor
        if isConcreteTrack {
            sourceTrack = snapshot.specifier
        } else if MusicLibraryMatcher.hasReliableRecordingIdentity(
            title: effectiveTitle,
            artist: effectiveArtist,
            duration: effectiveDuration
        ),
                  let matched = findLibraryTrack(
                      app,
                      title: effectiveTitle,
                      artist: effectiveArtist,
                      duration: effectiveDuration,
                      includeUserPlaylists: true
                  ) {
            sourceTrack = matched
        } else {
            return .requiresLibrary
        }

        let sourcePID = (try value(app, property(Music.persistentID, sourceTrack))?.scriptText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Confirm playlist identity before dedup, after dedup, and again
        // immediately after the final editability check so a reorder at any
        // point cannot attribute P2's dedup hit to P or copy into P2.
        var dedupConfirmedForTarget = false
        for _ in 0..<3 {
            if isCancelled?() == true { return .interrupted }
            guard let preConfirm = try verifyOrRelocatePlaylist(playlistSpec, for: target, in: app) else {
                return .interrupted
            }
            if preConfirm.relocated {
                playlistSpec = preConfirm.spec
                dedupConfirmedForTarget = false
            }
            if !dedupConfirmedForTarget {
                guard let duplicateCheck = try playlistContainsTrack(
                    playlistSpec,
                    title: effectiveTitle,
                    artist: effectiveArtist,
                    duration: effectiveDuration,
                    sourcePID: sourcePID,
                    isCancelled: isCancelled,
                    in: app
                ) else {
                    return .interrupted
                }
                if isCancelled?() == true { return .interrupted }
                guard let postSearchConfirm = try verifyOrRelocatePlaylist(playlistSpec, for: target, in: app) else {
                    return .interrupted
                }
                if postSearchConfirm.relocated {
                    // The playlist slot moved before or during search; discard
                    // that search result (even if `true`) and re-check on the
                    // relocated target.
                    playlistSpec = postSearchConfirm.spec
                    dedupConfirmedForTarget = false
                    continue
                }
                if duplicateCheck { return .alreadyInPlaylist }
                dedupConfirmedForTarget = true
            }

            if isCancelled?() == true { return .interrupted }
            guard try isConfirmedEditableUserPlaylist(playlistSpec, in: app) else {
                throw PlayerBridgeError.scriptFailed("Playlist is not editable")
            }
            // Re-verify playlist identity immediately AFTER the editability
            // read so a reorder triggered during `smart`/`genius` inspection
            // never leaks into `duplicate`.
            guard let postEditableConfirm = try verifyOrRelocatePlaylist(playlistSpec, for: target, in: app) else {
                return .interrupted
            }
            if postEditableConfirm.relocated {
                playlistSpec = postEditableConfirm.spec
                dedupConfirmedForTarget = false
                continue
            }

            if isCancelled?() == true { return .interrupted }
            let inserted = try app.duplicate(sourceTrack, to: playlistSpec) {
                guard isCancelled?() != true,
                      let rechecked = try verifyOrRelocatePlaylist(playlistSpec, for: target, in: app) else {
                    throw CancellationError()
                }
                guard try isConfirmedEditableUserPlaylist(rechecked.spec, in: app) else {
                    throw PlayerBridgeError.scriptFailed("Playlist is not editable")
                }
                // Another writer may have added the song while Music was
                // rejecting the first insertion form. Reuse the same full check.
                guard let exists = try playlistContainsTrack(
                    rechecked.spec,
                    title: effectiveTitle,
                    artist: effectiveArtist,
                    duration: effectiveDuration,
                    sourcePID: sourcePID,
                    isCancelled: isCancelled,
                    in: app
                ), let finalCheck = try verifyOrRelocatePlaylist(rechecked.spec, for: target, in: app),
                   !finalCheck.relocated, isCancelled?() != true else {
                    throw CancellationError()
                }
                return exists ? nil : finalCheck.spec
            }
            return inserted ? .added : .alreadyInPlaylist
        }
        return .interrupted
    }

    /// A song played from Apple Music's online pages is a URL track with
    /// no `current playlist`: asking for it is an error, which is told
    /// apart here from a timeout (-1712) or a library playlist that has
    /// reached its last song.
    private static func musicUpNext(_ app: AppleEventTarget, limit: Int, earlier: Int) -> String {
        let property = AppleEventTarget.property
        let playlist = property(Music.currentPlaylist, nil)
        let currentIndex: Int
        let total: Int
        do {
            let indexDesc = try app.get(property(Music.index, property(Music.currentTrack, nil)))
            guard !indexDesc.scriptNumber.isEmpty else {
                return MusicUpNextOutput.unavailable
            }
            currentIndex = Int(indexDesc.int32Value)
            total = try app.count(Music.track, of: playlist)
        } catch let error as AppleEventError {
            if error.code == AppleEventError.timedOut {
                return MusicUpNextOutput.timedOut
            }
            if error.code == AppleEventError.processNotFound || error.code == AppleEventError.connectionInvalid {
                return ""
            }
            return MusicUpNextOutput.unavailable
        } catch {
            return MusicUpNextOutput.unavailable
        }
        let separator = String(SpotifyScriptOutput.separator)
        let first = max(1, currentIndex - earlier)
        let last = min(total, currentIndex + limit)
        var output = ""
        guard first <= last else { return output }
        for position in first...last where position != currentIndex {
            let track = AppleEventTarget.element(Music.track, at: position, of: playlist)
            do {
                // A track without a name is not one to list.
                let name = try app.get(property(Music.name, track)).scriptText
                let fields: [String] = [
                    name,
                    try value(app, property(Music.artist, track))?.scriptText ?? "",
                    try value(app, property(Music.duration, track))?.scriptNumber ?? "",
                    String(position),
                    position < currentIndex ? "e" : "n",
                    try value(app, property(Music.favorited, track))?.scriptBoolean ?? "",
                    try value(app, property(Music.persistentID, track))?.scriptText ?? "",
                ]
                output += fields.joined(separator: separator) + "\n"
            } catch let error as AppleEventError where !error.endsTheReading {
                continue
            } catch let error as AppleEventError where error.code == AppleEventError.timedOut {
                return output.isEmpty ? MusicUpNextOutput.timedOut : (output + MusicUpNextOutput.timedOut + "\n")
            } catch {
                // The app quit or stopped answering: what was read so far.
                break
            }
        }
        return output
    }

    // MARK: Commands

    private static func send(_ command: PlayerCommand, to app: AppleEventTarget, source: PlayerSource) throws {
        let property = AppleEventTarget.property
        let suite = source == .spotify ? Spotify.suite : Music.suite
        switch command {
        case .playPause:
            try app.send(suite, source == .spotify ? Spotify.playPause : Music.playPause)
        case .nextTrack:
            try app.send(suite, source == .spotify ? Spotify.nextTrack : Music.nextTrack)
        case .previousTrack:
            try app.send(suite, source == .spotify ? Spotify.previousTrack : Music.previousTrack)
        case .seek(let position):
            // Whole milliseconds, as before.
            let seconds = (max(0, position) * 1000).rounded() / 1000
            let code = source == .spotify ? Spotify.playerPosition : Music.playerPosition
            try app.set(property(code, nil), to: NSAppleEventDescriptor(double: seconds))
        case .setVolume(let volume):
            let code = source == .spotify ? Spotify.soundVolume : Music.soundVolume
            try app.set(property(code, nil), to: NSAppleEventDescriptor(int32: Int32(min(100, max(0, volume)))))
        case .setShuffle(let on):
            let code = source == .spotify ? Spotify.shuffling : Music.shuffleEnabled
            try app.set(property(code, nil), to: NSAppleEventDescriptor(boolean: on))
        case .setRepeat(let mode):
            switch source {
            case .spotify:
                // The dictionary has on and off; one song needs the Web API.
                try app.set(property(Spotify.repeating, nil), to: NSAppleEventDescriptor(boolean: mode != .off))
            case .appleMusic:
                let value = switch mode {
                case .off: Music.repeatOff
                case .all: Music.repeatAll
                case .one: Music.repeatOne
                }
                try app.set(property(Music.songRepeat, nil), to: NSAppleEventDescriptor(enumCode: value))
            }
        case .setFavorite(let on):
            guard source == .appleMusic else { return }
            try app.set(
                property(Music.favorited, property(Music.currentTrack, nil)),
                to: NSAppleEventDescriptor(boolean: on)
            )
        case .playContext(let uri):
            guard source == .spotify else { return }
            try app.send(Spotify.suite, Spotify.playTrack, direct: NSAppleEventDescriptor(string: uri))
        case .playTrack(let uri, let context):
            guard source == .spotify else { return }
            if let context, !context.isEmpty {
                do {
                    try app.send(
                        Spotify.suite,
                        Spotify.playTrack,
                        direct: NSAppleEventDescriptor(string: uri),
                        parameters: [(Spotify.inContext, NSAppleEventDescriptor(string: context))]
                    )
                    return
                } catch let error as AppleEventError where !error.endsTheReading {
                    // Not playable in that playlist or album: on its own.
                }
            }
            try app.send(Spotify.suite, Spotify.playTrack, direct: NSAppleEventDescriptor(string: uri))
        case .playPlaylistTrack(let index, let expected):
            guard source == .appleMusic else { return }
            let playlist = property(Music.currentPlaylist, nil)
            let directTrack = AppleEventTarget.element(Music.track, at: index, of: playlist)
            let resolvedTrack = try value(app, directTrack)
            let isConcreteTrack = resolvedTrack?.objectClassCode == Music.sharedTrack
                || resolvedTrack?.objectClassCode == Music.fileTrack
            let playTarget = isConcreteTrack ? resolvedTrack! : directTrack
            if let expected {
                let expectedPID = expected.persistentID ?? ""
                func matchesItem(_ pid: String) throws -> Bool {
                    guard expectedPID.isEmpty || pid.isEmpty || expectedPID == pid else { return false }
                    let title = try value(app, property(Music.name, playTarget))?.scriptText ?? ""
                    let artist = try value(app, property(Music.artist, playTarget))?.scriptText ?? ""
                    let duration = Double(try value(app, property(Music.duration, playTarget))?.scriptNumber ?? "") ?? 0
                    guard !title.isEmpty else { return false }
                    if MusicLibraryMatcher.isSamePlayingSong(
                        persistentID: expectedPID, title: expected.title, artist: expected.artist,
                        duration: expected.duration ?? 0, asPersistentID: pid,
                        title: title, artist: artist, duration: duration
                    ) { return true }
                    return (expectedPID.isEmpty || pid.isEmpty)
                        && expected.artist.isEmpty && (expected.duration ?? 0) <= 0
                        && TextNormalizer.comparisonKey(title) == TextNormalizer.comparisonKey(expected.title)
                        && MusicLibraryMatcher.recordingQualifiers(forTitle: title)
                            == MusicLibraryMatcher.recordingQualifiers(forTitle: expected.title)
                        && !TextNormalizer.hasConflictingTitleSubtitle(title, expected.title)
                        && !TextNormalizer.hasConflictingAliasGuests(
                            title: title, artist: "",
                            otherTitle: expected.title, otherArtist: ""
                        )
                }
                let actualPID = (try value(app, property(Music.persistentID, playTarget))?.scriptText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard try matchesItem(actualPID) else {
                    throw PlayerBridgeError.scriptFailed("Playlist item changed")
                }
                // A floating index can change under us, even while the player
                // keeps returning the same station ID. Recheck both immediately.
                if !isConcreteTrack {
                    let finalPID = (try value(app, property(Music.persistentID, playTarget))?.scriptText ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard finalPID == (expectedPID.isEmpty ? actualPID : expectedPID),
                          try matchesItem(finalPID) else {
                        throw PlayerBridgeError.scriptFailed("Playlist item changed")
                    }
                }
            }
            try app.send(
                Music.suite,
                Music.play,
                direct: playTarget
            )
        }
    }
}
