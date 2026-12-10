import AppKit
import Foundation
import LyrisKit

enum PlayerBridgeError: Error, Equatable {
    /// macOS Automation permission for the app was denied (-1743).
    case notAuthorized
    case notRunning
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

/// Talks to Spotify or the Music app through their public AppleScript
/// dictionaries. Every script first checks that the app is running,
/// because a plain `tell application` would launch it.
///
/// Scripts run through `/usr/bin/osascript` off the main thread, so a slow
/// player never stalls the interface.
struct PlayerBridge: Sendable {
    let source: PlayerSource

    var bundleIdentifier: String { source.bundleIdentifier }

    static func isInstalled(_ source: PlayerSource) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) != nil
    }

    static func isRunning(_ source: PlayerSource) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: source.bundleIdentifier).isEmpty
    }

    static func launch(_ source: PlayerSource) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Returns `notrunning`, `stopped`, or a line for `SpotifyScriptOutput`
    /// or `MusicScriptOutput`.
    func readState() async throws -> String {
        try await run(source == .spotify ? Self.spotifyReadScript : Self.musicReadScript)
    }

    func perform(_ command: PlayerCommand) async throws {
        switch command {
        case .playPause:
            _ = try await run(commandScript("playpause"))
        case .nextTrack:
            _ = try await run(commandScript("next track"))
        case .previousTrack:
            _ = try await run(commandScript("previous track"))
        case .seek(let position):
            // Milliseconds as an integer: a decimal string would break in
            // locales that use a comma.
            let milliseconds = String(Int((max(0, position) * 1000).rounded()))
            _ = try await run(
                commandScript("set player position to ((item 1 of argv) as integer) / 1000"),
                arguments: [milliseconds]
            )
        case .setVolume(let volume):
            _ = try await run(
                commandScript("set sound volume to ((item 1 of argv) as integer)"),
                arguments: [String(min(100, max(0, volume)))]
            )
        case .setShuffle(let on):
            let property = source == .spotify ? "shuffling" : "shuffle enabled"
            _ = try await run(commandScript("set \(property) to \(on ? "true" : "false")"))
        case .setRepeat(let mode):
            switch source {
            case .spotify:
                // AppleScript has on and off; one song needs the Web API.
                _ = try await run(commandScript("set repeating to \(mode == .off ? "false" : "true")"))
            case .appleMusic:
                let value = switch mode {
                case .off: "off"
                case .all: "all"
                case .one: "one"
                }
                _ = try await run(commandScript("set song repeat to \(value)"))
            }
        case .setFavorite(let on):
            guard source == .appleMusic else { return }
            _ = try await run(commandScript("set favorited of current track to \(on ? "true" : "false")"))
        case .playContext(let uri):
            guard source == .spotify else { return }
            _ = try await run(commandScript("play track (item 1 of argv)"), arguments: [uri])
        case .playTrack(let uri, let context):
            guard source == .spotify else { return }
            if let context, !context.isEmpty {
                let script = """
                on run argv
                    if application id "\(bundleIdentifier)" is not running then return "notrunning"
                    tell application id "\(bundleIdentifier)"
                        try
                            play track (item 1 of argv) in context (item 2 of argv)
                        on error
                            play track (item 1 of argv)
                        end try
                    end tell
                    return "ok"
                end run
                """
                _ = try await run(script, arguments: [uri, context])
            } else {
                _ = try await run(commandScript("play track (item 1 of argv)"), arguments: [uri])
            }
        case .playPlaylistTrack(let index):
            guard source == .appleMusic else { return }
            _ = try await run(
                commandScript("play track ((item 1 of argv) as integer) of current playlist"),
                arguments: [String(index)]
            )
        }
    }

    /// Music only: the songs around the playing one in its playlist, as
    /// lines for `MusicUpNextOutput`; "unavailable" when the playing song
    /// has no playlist (Apple Music's online pages), empty at the end of one.
    func readUpNext(limit: Int, earlier: Int) async -> String {
        guard source == .appleMusic else { return "" }
        return (try? await run(Self.musicUpNextScript, arguments: [String(limit), String(earlier)])) ?? ""
    }

    /// Writes the playing song's cover to `path`. Music has no cover
    /// address like Spotify's, only the image data. False when the song has
    /// no cover (radio, some streams).
    func exportArtwork(to path: String) async -> Bool {
        guard source == .appleMusic else { return false }
        let output = try? await run(Self.musicArtworkScript, arguments: [path])
        return output == "ok"
    }

    private func run(_ source: String, arguments: [String] = []) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let output = Pipe()
            let errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", source] + arguments
            process.standardOutput = output
            process.standardError = errors
            process.terminationHandler = { process in
                let stdout = output.fileHandleForReading.readDataToEndOfFile()
                let stderr = errors.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus == 0 {
                    let text = String(decoding: stdout, as: UTF8.self)
                        .trimmingCharacters(in: .newlines)
                    continuation.resume(returning: text)
                } else {
                    let message = String(decoding: stderr, as: UTF8.self)
                    continuation.resume(throwing: Self.error(from: message))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: PlayerBridgeError.scriptFailed(error.localizedDescription))
            }
        }
    }

    private static func error(from message: String) -> PlayerBridgeError {
        if message.contains("-1743") { return .notAuthorized }
        if message.contains("-600") || message.contains("-609") { return .notRunning }
        return .scriptFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func commandScript(_ statement: String) -> String {
        """
        on run argv
            if application id "\(bundleIdentifier)" is not running then return "notrunning"
            tell application id "\(bundleIdentifier)" to \(statement)
            return "ok"
        end run
        """
    }

    private static let safeTextHandler = """
    on safeText(candidate)
        try
            if candidate is missing value then return ""
            return candidate as text
        on error
            return ""
        end try
    end safeText
    """

    private static let spotifyReadScript = safeTextHandler + """

    on run argv
        if application id "\(PlayerSource.spotify.bundleIdentifier)" is not running then return "notrunning"
        tell application id "\(PlayerSource.spotify.bundleIdentifier)"
            set playbackState to player state as text
            if playbackState is "stopped" then return "stopped"
            set sep to ASCII character 31
            set t to current track
            set output to playbackState & sep & my safeText(player position)
            set output to output & sep & my safeText(name of t) & sep & my safeText(artist of t)
            set output to output & sep & my safeText(album of t) & sep & my safeText(duration of t)
            set output to output & sep & my safeText(spotify url of t) & sep & my safeText(artwork url of t)
            set output to output & sep & my safeText(shuffling) & sep & my safeText(repeating)
            set output to output & sep & my safeText(sound volume)
            return output
        end tell
    end run
    """

    /// Field order matches `MusicScriptOutput`. A radio stream has no
    /// album, length or persistent ID; those come back empty.
    private static let musicReadScript = safeTextHandler + """

    on run argv
        if application id "\(PlayerSource.appleMusic.bundleIdentifier)" is not running then return "notrunning"
        tell application id "\(PlayerSource.appleMusic.bundleIdentifier)"
            set playbackState to player state as text
            if playbackState is "stopped" then return "stopped"
            set sep to ASCII character 31
            set t to current track
            set output to playbackState & sep & my safeText(player position)
            set output to output & sep & my safeText(name of t) & sep & my safeText(artist of t)
            set output to output & sep & my safeText(album of t) & sep & my safeText(duration of t)
            set output to output & sep & my safeText(persistent ID of t)
            set output to output & sep & my safeText(shuffle enabled) & sep & my safeText(song repeat)
            set output to output & sep & my safeText(sound volume)
            set favoriteText to ""
            try
                set favoriteText to (favorited of t) as text
            end try
            return output & sep & favoriteText
        end tell
    end run
    """

    /// A song played from Apple Music's online pages is a URL track with
    /// no `current playlist`: asking for it is an error, which is told
    /// apart here from a library playlist that has reached its last song.
    private static let musicUpNextScript = safeTextHandler + """

    on run argv
        if application id "\(PlayerSource.appleMusic.bundleIdentifier)" is not running then return ""
        set maxCount to (item 1 of argv) as integer
        set earlierCount to (item 2 of argv) as integer
        tell application id "\(PlayerSource.appleMusic.bundleIdentifier)"
            try
                set pl to current playlist
                set currentIndex to index of current track
                set total to count of tracks of pl
            on error
                return "\(MusicUpNextOutput.unavailable)"
            end try
            set sep to ASCII character 31
            set output to ""
            set firstIndex to currentIndex - earlierCount
            if firstIndex < 1 then set firstIndex to 1
            set lastIndex to currentIndex + maxCount
            if lastIndex > total then set lastIndex to total
            repeat with k from firstIndex to lastIndex
                if k is not currentIndex then
                    try
                        set t to track k of pl
                        set place to "n"
                        if k < currentIndex then set place to "e"
                        set favoriteText to ""
                        try
                            set favoriteText to (favorited of t) as text
                        end try
                        set output to output & my safeText(name of t) & sep & my safeText(artist of t) & sep & my safeText(duration of t) & sep & (k as text) & sep & place & sep & favoriteText & linefeed
                    end try
                end if
            end repeat
            return output
        end tell
    end run
    """

    /// The file is written outside the `tell` block: inside it the Music
    /// app, not osascript, would be asked to open the file.
    private static let musicArtworkScript = """
    on run argv
        if application id "\(PlayerSource.appleMusic.bundleIdentifier)" is not running then return "notrunning"
        tell application id "\(PlayerSource.appleMusic.bundleIdentifier)"
            try
                set coverData to raw data of artwork 1 of current track
            on error
                return "none"
            end try
        end tell
        set coverFile to open for access (POSIX file (item 1 of argv)) with write permission
        try
            set eof coverFile to 0
            write coverData to coverFile
            close access coverFile
        on error
            try
                close access coverFile
            end try
            return "none"
        end try
        return "ok"
    end run
    """
}
