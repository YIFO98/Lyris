import Foundation

/// Finds lyrics for a track: imported lyrics first, then the disk cache,
/// then the provider. Cancelled lookups never write to the cache.
///
/// When the provider has nothing and an alias resolver is given, the song
/// is asked for once more under its other name (see `ITunesAliasResolver`).
/// The answer is stored under the song's own key either way, so the detour
/// is made once per song, not on every play.
public struct LyricsService: Sendable {
    private let provider: LyricsProvider
    private let store: LyricsStore
    private let aliases: TrackAliasResolver?

    public init(provider: LyricsProvider, store: LyricsStore, aliases: TrackAliasResolver? = nil) {
        self.provider = provider
        self.store = store
        self.aliases = aliases
    }

    public func lyrics(for track: Track, refresh: Bool = false) async throws -> LyricsLookupResult {
        if track.isSpotifyNonMusic { return .notFound }
        let key = track.lyricsKey
        if let manual = await store.manualDocument(for: key) {
            return .found(manual)
        }
        if !refresh, let cached = await store.cachedEntry(for: key) {
            switch cached {
            case .document(let document): return .found(document)
            case .notFound: return .notFound
            }
        }
        var result = try await provider.lyrics(for: track)
        try Task.checkCancellation()
        if result == .notFound, let aliases {
            result = try await lyricsUnderAnotherName(for: track, aliases: aliases)
            try Task.checkCancellation()
        }
        await store.storeProviderResult(result, for: key, title: track.title, artist: track.artist)
        return result
    }

    /// A failure of the alias service is not a failure to find lyrics: the
    /// provider already answered "not found", and that answer stands.
    private func lyricsUnderAnotherName(for track: Track, aliases: TrackAliasResolver) async throws -> LyricsLookupResult {
        let alias: TrackAlias?
        do {
            alias = try await aliases.alias(for: track)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return .notFound
        }
        guard let alias else { return .notFound }
        var renamed = track
        renamed.title = alias.title
        if !alias.artist.isEmpty { renamed.artist = alias.artist }
        renamed.album = alias.album
        return try await provider.lyrics(for: renamed)
    }
}
