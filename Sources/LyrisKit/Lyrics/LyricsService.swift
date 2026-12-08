import Foundation

/// Finds lyrics for a track: imported lyrics first, then the disk cache,
/// then the provider. Cancelled lookups never write to the cache.
public struct LyricsService: Sendable {
    private let provider: LyricsProvider
    private let store: LyricsStore

    public init(provider: LyricsProvider, store: LyricsStore) {
        self.provider = provider
        self.store = store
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
        let result = try await provider.lyrics(for: track)
        try Task.checkCancellation()
        await store.storeProviderResult(result, for: key, title: track.title, artist: track.artist)
        return result
    }
}
