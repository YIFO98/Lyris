import AppKit
import Foundation

enum SpotifyBridgeError: Error, Equatable {
    /// macOS Automation permission for Spotify was denied (-1743).
    case notAuthorized
    case notRunning
    case scriptFailed(String)
}

enum SpotifyCommand: Sendable {
    case playPause
    case nextTrack
    case previousTrack
    case seek(TimeInterval)
}

/// Talks to the Spotify desktop app through its public AppleScript
/// dictionary. Every script first checks that Spotify is running, because
/// a plain `tell application` would launch it.
///
/// Scripts run through `/usr/bin/osascript` off the main thread, so a slow
/// Spotify never stalls the interface.
struct SpotifyBridge: Sendable {
    static let bundleIdentifier = "com.spotify.client"

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    static func launch() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Returns `notrunning`, `stopped`, or a line for `SpotifyScriptOutput`.
    func readState() async throws -> String {
        try await run(Self.readScript)
    }

    func perform(_ command: SpotifyCommand) async throws {
        switch command {
        case .playPause:
            _ = try await run(Self.commandScript("playpause"))
        case .nextTrack:
            _ = try await run(Self.commandScript("next track"))
        case .previousTrack:
            _ = try await run(Self.commandScript("previous track"))
        case .seek(let position):
            // Milliseconds as an integer: a decimal string would break in
            // locales that use a comma.
            let milliseconds = String(Int((max(0, position) * 1000).rounded()))
            _ = try await run(
                Self.commandScript("set player position to ((item 1 of argv) as integer) / 1000"),
                arguments: [milliseconds]
            )
        }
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
                continuation.resume(throwing: SpotifyBridgeError.scriptFailed(error.localizedDescription))
            }
        }
    }

    private static func error(from message: String) -> SpotifyBridgeError {
        if message.contains("-1743") { return .notAuthorized }
        if message.contains("-600") || message.contains("-609") { return .notRunning }
        return .scriptFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func commandScript(_ statement: String) -> String {
        """
        on run argv
            if application id "\(bundleIdentifier)" is not running then return "notrunning"
            tell application id "\(bundleIdentifier)" to \(statement)
            return "ok"
        end run
        """
    }

    private static let readScript = """
    on safeText(candidate)
        try
            if candidate is missing value then return ""
            return candidate as text
        on error
            return ""
        end try
    end safeText

    on run argv
        if application id "\(bundleIdentifier)" is not running then return "notrunning"
        tell application id "\(bundleIdentifier)"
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
}
