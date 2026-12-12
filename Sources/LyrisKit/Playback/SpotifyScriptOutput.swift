import Foundation

/// Parses the one-line reading the app target puts together from what
/// Spotify answers over its scripting interface. Fields are separated by
/// U+001F so titles may contain any visible character:
///
///     state ␟ position ␟ title ␟ artist ␟ album ␟ duration ␟ uri ␟ artwork ␟ shuffling ␟ repeating ␟ volume
///
/// A stopped player prints only `stopped`.
public enum SpotifyScriptOutput {
    public static let separator: Character = "\u{1F}"

    public static func parse(_ output: String) -> PlayerSnapshot? {
        let trimmed = output.trimmingCharacters(in: .newlines)
        let fields = trimmed.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        guard let stateText = fields.first else { return nil }
        let state: PlayerState
        let stateName = stateText.trimmingCharacters(in: .whitespaces).lowercased()
        if stateName.contains("stop") {
            return .stopped
        } else if stateName.contains("pause") {
            state = .paused
        } else if stateName.contains("play") {
            state = .playing
        } else {
            return nil
        }
        guard fields.count >= 8 else { return nil }

        let title = fields[2]
        let artist = fields[3]
        let album = fields[4]
        let duration = number(fields[5]).map(durationSeconds) ?? 0
        let uri = fields[6].trimmingCharacters(in: .whitespaces)
        let artwork = URL(string: fields[7].trimmingCharacters(in: .whitespaces))
            .flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
        let position = number(fields[1]) ?? 0

        let id = uri.isEmpty
            ? "local:" + [title, artist, album, String(Int(duration.rounded()))].joined(separator: "|")
            : uri
        let track = Track(
            id: id,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            artworkURL: artwork
        )
        return PlayerSnapshot(
            track: track,
            state: state,
            position: max(0, duration > 0 ? min(position, duration) : position),
            volume: fields.count > 10 ? number(fields[10]).map { Int($0.rounded()) } : nil,
            isShuffling: fields.count > 8 ? bool(fields[8]) : nil,
            repeatMode: fields.count > 9 ? bool(fields[9]).map { $0 ? .all : .off } : nil
        )
    }

    /// Spotify documents `duration` in seconds but reports milliseconds.
    /// Anything longer than three hours is read as milliseconds.
    static func durationSeconds(_ raw: Double) -> TimeInterval {
        raw > 10_800 ? raw / 1000 : raw
    }

    /// Reads "12.5" and the "12,5" some locales produce.
    static func number(_ text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        if !cleaned.contains("."), cleaned.contains(",") {
            cleaned = cleaned.replacingOccurrences(of: ",", with: ".")
        }
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    static func bool(_ text: String) -> Bool? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "1": return true
        case "false", "no", "0": return false
        default: return nil
        }
    }
}
