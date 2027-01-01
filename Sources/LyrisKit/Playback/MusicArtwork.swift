import Foundation

/// A station can keep its persistent ID through many songs. Use the same
/// metadata on both sides of an artwork read, including the actual release.
/// This identity is deliberately independent of lyric and library keys.
public struct MusicArtworkIdentity: Hashable, Sendable {
    private let persistentID: String
    private let title: String
    private let artist: String
    private let album: String
    private let duration: TimeInterval

    public init(_ track: Track) {
        self.init(
            persistentID: MusicTrackTarget(track: track).persistentID,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration
        )
    }

    public init(persistentID: String, title: String, artist: String, album: String, duration: TimeInterval) {
        self.persistentID = persistentID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration.rounded()
    }
}

public enum MusicArtwork {
    /// Radio streams sometimes supply a placeholder rather than an artist.
    public static func hasArtist(_ artist: String) -> Bool {
        let key = TextNormalizer.toSimplified(artist.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
        return !["", "unknown artist", "unknown", "未知艺人", "未知艺术家", "未知歌手"].contains(key)
    }

    /// Only Apple image hosts are eligible for catalogue covers, even when
    /// the app also supports other players' CDNs.
    public static func isCatalogueImage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return ["mzstatic.com", "apple.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Stricter Apple artwork CDN check for explicit manual cover verification:
    /// restricts to HTTPS on `mzstatic.com` (excluding broader `apple.com` pages).
    public static func isStrictCatalogueImage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "mzstatic.com" || host.hasSuffix(".mzstatic.com")
    }

    /// Preserve release labels such as Single, Deluxe, Live and remaster years.
    /// The regular song comparison key intentionally removes these details.
    static func albumKey(_ album: String) -> String {
        let folded = TextNormalizer.toSimplified(album.trimmingCharacters(in: .whitespacesAndNewlines))
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        // Regional tour names sometimes spell a bracketed label twice, e.g.
        // "[춤 (CHOOM)]" and "[CHOOM]". Keep the label itself in the key.
        let localized = folded.replacingOccurrences(
            of: #"\[[\p{Hangul}\p{Han}\p{Hiragana}\p{Katakana} ]+\(([a-z0-9 ]+)\)\]"#,
            with: "[$1]", options: .regularExpression
        )
        let key = localized.filter { $0.isLetter || $0.isNumber || $0.isSymbol }
        return key.isEmpty ? folded : key
    }

    public static func hasAlbum(_ album: String) -> Bool {
        !albumKey(album).isEmpty
    }

    public static func sameAlbum(_ lhs: String, _ rhs: String) -> Bool {
        let wanted = albumKey(lhs)
        return !wanted.isEmpty && wanted == albumKey(rhs)
    }
}
