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
    /// Music only: plays the track at this place in the playing playlist.
    case playPlaylistTrack(Int)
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
    func readState() async throws -> String {
        let source = source
        return try await Self.events.perform {
            guard let app = Self.target(source) else { return "notrunning" }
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

    /// Music only: sets `favorited` and reads it right back so silent ignores
    /// on unadded Apple Music streaming tracks (`URL track`) are caught instead
    /// of leaving a false heart on screen. When an online stream belongs to a
    /// song already in the user's Library, updates the matching library track.
    func setMusicFavorite(_ on: Bool) async throws -> MusicFavoriteResult {
        guard source == .appleMusic else { return .requiresLibrary }
        return try await Self.events.perform {
            guard var app = Self.target(.appleMusic) else { throw PlayerBridgeError.notRunning }
            app.timeout = 5
            return try Self.guarded(app) { try Self.updateMusicFavorite(on, in: app) }
        }
    }

    /// Music only: plays a matching track already in the user's Music Library
    /// (`shared track` or `file track`). Returns `false` when the song is an
    /// online catalog stream that has not been added to the Library.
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
                    duration: duration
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

    /// Writes the playing song's cover to `path`. Music has no cover
    /// address like Spotify's, only the image data. False when the song has
    /// no cover (radio, some streams).
    func exportArtwork(to path: String) async -> Bool {
        guard source == .appleMusic else { return false }
        let written = try? await Self.slowEvents.perform {
            guard var app = Self.target(.appleMusic) else { return false }
            app.timeout = 5
            let cover = AppleEventTarget.element(Music.artwork, at: 1, of: AppleEventTarget.property(Music.currentTrack))
            guard let data = try? app.get(AppleEventTarget.property(Music.rawData, of: cover)).data, !data.isEmpty else { return false }
            return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
        }
        return written ?? false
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
        /// The code is still the one of "loved", the term's old name.
        static let favorited = fourCharCode("pLov") // Music sdef: property favorited
        static let index = fourCharCode("pidx") // Music sdef: property index
        static let rawData = fourCharCode("pRaw") // Music sdef: property raw data
    }

    private struct LibraryLookupCache {
        var key: String
        var checkedAt: TimeInterval
        var specifier: NSAppleEventDescriptor?
    }

    /// Accessed exclusively on `events` (`AppleEventThread`).
    nonisolated(unsafe) private static var cachedLibraryLookup: LibraryLookupCache?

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
    private static func musicState(_ app: AppleEventTarget) throws -> String {
        let property = AppleEventTarget.property
        guard let state = stateName(try app.get(property(Music.playerState, nil))) else {
            throw PlayerBridgeError.scriptFailed("player state")
        }
        if state == "stopped" { return "stopped" }
        let track = property(Music.currentTrack, nil)
        let title = try value(app, property(Music.name, track))?.scriptText ?? ""
        let artist = try value(app, property(Music.artist, track))?.scriptText ?? ""
        let album = try value(app, property(Music.album, track))?.scriptText ?? ""
        let durationText = try value(app, property(Music.duration, track))?.scriptNumber ?? ""
        let persistentID = try value(app, property(Music.persistentID, track))?.scriptText ?? ""
        var favorited = try value(app, property(Music.favorited, track))?.scriptBoolean ?? ""

        // Online Apple Music pages play a transient `URL track` whose own
        // `favorited` stays false even when the song is in the user's Library
        // or Favorite Songs. Check the cached library match when applicable.
        if !title.isEmpty,
           (try? value(app, track))?.objectClassCode == Music.urlTrack {
            let lookupKey = "\(title)\u{1F}\(artist)\u{1F}\(durationText)"
            if let libTrack = resolvedLibraryTrack(
                app,
                key: lookupKey,
                title: title,
                artist: artist,
                duration: Double(durationText) ?? 0,
                maxAge: 6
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

    private static func updateMusicFavorite(_ on: Bool, in app: AppleEventTarget) throws -> MusicFavoriteResult {
        let property = AppleEventTarget.property
        let currentTrack = property(Music.currentTrack, nil)
        let trackClass = try value(app, currentTrack)?.objectClassCode
        let title = try value(app, property(Music.name, currentTrack))?.scriptText ?? ""
        let artist = try value(app, property(Music.artist, currentTrack))?.scriptText ?? ""
        let durationText = try value(app, property(Music.duration, currentTrack))?.scriptNumber ?? ""
        let duration = Double(durationText) ?? 0
        let lookupKey = "\(title)\u{1F}\(artist)\u{1F}\(durationText)"

        if trackClass == Music.urlTrack, !title.isEmpty {
            // Re-query freshly in case the user just clicked `+` in Music.app.
            let libTrack = findLibraryTrack(app, title: title, artist: artist, duration: duration)
            cachedLibraryLookup = LibraryLookupCache(
                key: lookupKey,
                checkedAt: ProcessInfo.processInfo.systemUptime,
                specifier: libTrack
            )
            if let libTrack {
                let readBack = try setAndReadBackFavorite(on, on: libTrack, in: app)
                return MusicLibraryMatcher.evaluateToggle(requested: on, readBack: readBack)
            }
        }

        let directReadBack = try setAndReadBackFavorite(on, on: currentTrack, in: app)
        if directReadBack == on {
            return .updated(on)
        }

        if trackClass != Music.urlTrack, !title.isEmpty,
           let libTrack = findLibraryTrack(app, title: title, artist: artist, duration: duration) {
            cachedLibraryLookup = LibraryLookupCache(
                key: lookupKey,
                checkedAt: ProcessInfo.processInfo.systemUptime,
                specifier: libTrack
            )
            let readBack = try setAndReadBackFavorite(on, on: libTrack, in: app)
            return MusicLibraryMatcher.evaluateToggle(requested: on, readBack: readBack)
        }

        return .requiresLibrary
    }

    private static func setAndReadBackFavorite(
        _ on: Bool,
        on trackSpecifier: NSAppleEventDescriptor,
        in app: AppleEventTarget
    ) throws -> Bool? {
        let favoritedProperty = AppleEventTarget.property(Music.favorited, of: trackSpecifier)
        do {
            try app.set(favoritedProperty, to: NSAppleEventDescriptor(boolean: on))
        } catch let error as AppleEventError where !error.endsTheReading {
            return nil
        }
        return try value(app, favoritedProperty)?.booleanFlag
    }

    private static func resolvedLibraryTrack(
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
        let found = findLibraryTrack(app, title: title, artist: artist, duration: duration)
        cachedLibraryLookup = LibraryLookupCache(key: key, checkedAt: now, specifier: found)
        return found
    }

    /// Searches `library playlist 1` by name for a `shared track` or `file track`
    /// matching the playing song. Never mutates or duplicates tracks.
    private static func findLibraryTrack(
        _ app: AppleEventTarget,
        title: String,
        artist: String,
        duration: TimeInterval
    ) -> NSAppleEventDescriptor? {
        let property = AppleEventTarget.property
        let library = AppleEventTarget.element(Music.libraryPlaylist, at: 1)
        for term in MusicLibraryMatcher.searchTerms(forTitle: title) {
            let reply: NSAppleEventDescriptor?
            do {
                reply = try app.send(
                    Music.suite,
                    Music.search,
                    direct: library,
                    parameters: [
                        (Music.searchFor, NSAppleEventDescriptor(string: term)),
                        (Music.searchOnly, NSAppleEventDescriptor(enumCode: Music.searchNames)),
                    ]
                )
            } catch {
                continue
            }
            let items = reply?.listItems ?? []
            guard !items.isEmpty else { continue }
            var candidates: [MusicLibraryCandidate] = []
            var specifiers: [Int: NSAppleEventDescriptor] = [:]
            for (offset, item) in items.prefix(25).enumerated() {
                let kind = item.objectClassCode
                let isLibraryKind = kind == Music.sharedTrack || kind == Music.fileTrack
                guard isLibraryKind else { continue }
                let itemTitle = (try? value(app, property(Music.name, item)))?.scriptText ?? ""
                let itemArtist = (try? value(app, property(Music.artist, item)))?.scriptText ?? ""
                let itemDurationText = (try? value(app, property(Music.duration, item)))?.scriptNumber ?? ""
                let itemDuration = Double(itemDurationText) ?? 0
                candidates.append(MusicLibraryCandidate(
                    index: offset,
                    title: itemTitle,
                    artist: itemArtist,
                    duration: itemDuration,
                    isLibraryKind: true
                ))
                specifiers[offset] = item
            }
            if let best = MusicLibraryMatcher.bestMatchIndex(
                title: title,
                artist: artist,
                duration: duration,
                among: candidates
            ), let matched = specifiers[best] {
                return matched
            }
        }
        return nil
    }

    /// A song played from Apple Music's online pages is a URL track with
    /// no `current playlist`: asking for it is an error, which is told
    /// apart here from a library playlist that has reached its last song.
    private static func musicUpNext(_ app: AppleEventTarget, limit: Int, earlier: Int) -> String {
        let property = AppleEventTarget.property
        let playlist = property(Music.currentPlaylist, nil)
        guard let currentIndex = (try? app.get(property(Music.index, property(Music.currentTrack, nil))))
                .flatMap({ $0.scriptNumber.isEmpty ? nil : Int($0.int32Value) }),
              let total = try? app.count(Music.track, of: playlist)
        else {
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
                ]
                output += fields.joined(separator: separator) + "\n"
            } catch let error as AppleEventError where !error.endsTheReading {
                continue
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
        case .playPlaylistTrack(let index):
            guard source == .appleMusic else { return }
            try app.send(
                Music.suite,
                Music.play,
                direct: AppleEventTarget.element(Music.track, at: index, of: property(Music.currentPlaylist, nil))
            )
        }
    }
}
