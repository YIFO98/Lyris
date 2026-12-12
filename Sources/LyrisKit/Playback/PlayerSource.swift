import Foundation

/// Repeat as the players name it: Spotify's AppleScript only knows on (the
/// list) and off; repeating one song takes the Web API there.
public enum RepeatMode: String, CaseIterable, Codable, Sendable {
    case off
    case all
    case one

    /// The next mode for a single repeat button: off, the list, one song.
    public func next(allowsOne: Bool) -> RepeatMode {
        switch self {
        case .off: .all
        case .all: allowsOne ? .one : .off
        case .one: .off
        }
    }
}

/// A music app on this Mac that Lyris reads through Apple events.
public enum PlayerSource: String, CaseIterable, Codable, Sendable {
    case spotify
    case appleMusic

    public var bundleIdentifier: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .appleMusic: "com.apple.Music"
        }
    }

    public var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        }
    }

    /// The distributed notification the app posts when a song starts,
    /// pauses or changes.
    public var playbackNotification: String {
        switch self {
        case .spotify: "com.spotify.client.PlaybackStateChanged"
        case .appleMusic: "com.apple.Music.playerInfo"
        }
    }

    /// Which app a track id came from.
    public init?(trackID: String) {
        if trackID.hasPrefix("spotify:") {
            self = .spotify
        } else if trackID.hasPrefix(MusicScriptOutput.idPrefix) {
            self = .appleMusic
        } else {
            return nil
        }
    }
}

/// What the user picked in settings.
public enum PlayerSourcePreference: String, CaseIterable, Codable, Sendable {
    /// Whichever app is playing.
    case automatic
    case spotify
    case appleMusic

    public var fixedSource: PlayerSource? {
        switch self {
        case .automatic: nil
        case .spotify: .spotify
        case .appleMusic: .appleMusic
        }
    }
}

/// Picks the app to follow. Only a running app counts; `nil` in `states`
/// means not running.
public enum PlayerSourceChooser {
    public static func choose(
        preference: PlayerSourcePreference,
        current: PlayerSource,
        states: [PlayerSource: PlayerState]
    ) -> PlayerSource {
        if let fixed = preference.fixedSource { return fixed }
        let playing = PlayerSource.allCases.filter { states[$0] == .playing }
        // The one that is playing; with both playing, stay put so the
        // lyrics do not flip back and forth.
        if playing.count == 1 { return playing[0] }
        if playing.contains(current) { return current }
        // Nothing playing: keep a paused song where it is, else move to
        // an app that has one paused, else to one that is open at all.
        if states[current] == .paused { return current }
        if let paused = PlayerSource.allCases.first(where: { states[$0] == .paused }) { return paused }
        if states[current] != nil { return current }
        return PlayerSource.allCases.first { states[$0] != nil } ?? current
    }

    /// The app a distributed notification is about, when it says a song
    /// started playing there. Both apps put "Player State" in user info.
    public static func startedPlaying(userInfo: [AnyHashable: Any]?) -> Bool {
        (userInfo?["Player State"] as? String)?.lowercased() == "playing"
    }
}

/// Parses the one-line reading of the Music app, put together the same
/// way and separated by U+001F like Spotify's:
///
///     state ␟ position ␟ title ␟ artist ␟ album ␟ duration ␟ persistent ID ␟ shuffle ␟ repeat ␟ volume ␟ favorited
///
/// A stopped player prints only `stopped`.
public enum MusicScriptOutput {
    public static let idPrefix = "music:"

    public static func parse(_ output: String) -> PlayerSnapshot? {
        let trimmed = output.trimmingCharacters(in: .newlines)
        let fields = trimmed.split(separator: SpotifyScriptOutput.separator, omittingEmptySubsequences: false).map(String.init)
        guard let stateText = fields.first else { return nil }
        let stateName = stateText.trimmingCharacters(in: .whitespaces).lowercased()
        let state: PlayerState
        if stateName.contains("stop") {
            return .stopped
        } else if stateName.contains("pause") {
            state = .paused
        } else if stateName.contains("play") || stateName.contains("forward") || stateName.contains("rewind") {
            state = .playing
        } else {
            return nil
        }
        guard fields.count >= 7 else { return nil }

        let title = fields[2]
        let artist = fields[3]
        let album = fields[4]
        // Music reports seconds, as a real.
        let duration = SpotifyScriptOutput.number(fields[5]) ?? 0
        let persistentID = fields[6].trimmingCharacters(in: .whitespaces)
        let position = SpotifyScriptOutput.number(fields[1]) ?? 0
        let id = idPrefix + (persistentID.isEmpty
            ? [title, artist, album, String(Int(duration.rounded()))].joined(separator: "|")
            : persistentID)
        let track = Track(id: id, title: title, artist: artist, album: album, duration: duration)
        return PlayerSnapshot(
            track: track,
            state: state,
            position: max(0, duration > 0 ? min(position, duration) : position),
            volume: fields.count > 9 ? SpotifyScriptOutput.number(fields[9]).map { Int($0.rounded()) } : nil,
            isShuffling: fields.count > 7 ? SpotifyScriptOutput.bool(fields[7]) : nil,
            repeatMode: fields.count > 8 ? repeatMode(fields[8]) : nil,
            isFavorite: fields.count > 10 ? SpotifyScriptOutput.bool(fields[10]) : nil
        )
    }

    /// Music's `song repeat`: "off", "one" or "all".
    static func repeatMode(_ text: String) -> RepeatMode? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "off": .off
        case "one": .one
        case "all": .all
        default: nil
        }
    }
}

/// Volume steps for the scroll wheel and shortcuts.
public enum VolumeStep {
    /// Clamped to 0...100. A trackpad sends many small deltas; they add up
    /// to whole steps instead of being dropped.
    public static func adjusted(_ volume: Int, by delta: Int) -> Int {
        min(100, max(0, volume + delta))
    }

    /// Mute remembers the level to come back to; unmuting a level that was
    /// already 0 goes to a sensible default.
    public static func toggledMute(volume: Int, remembered: Int?) -> (volume: Int, remembered: Int?) {
        if volume > 0 { return (0, volume) }
        let back = remembered ?? 50
        return (back > 0 ? back : 50, nil)
    }
}
