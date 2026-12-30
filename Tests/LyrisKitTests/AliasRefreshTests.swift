import Foundation
import XCTest
@testable import LyrisKit

final class AliasRefreshTests: XCTestCase {
    private struct FixedAlias: TrackAliasResolver {
        let name: TrackAlias

        func alias(for track: Track) async throws -> TrackAlias? { name }
    }

    private struct Primary: LyricsProvider {
        var unavailable = false

        func lyrics(for track: Track) async throws -> LyricsLookupResult {
            if unavailable { throw LyricsProviderError.server(status: 503) }
            return .notFound
        }
    }

    private let original = Track(id: "a", title: "Signal", artist: "Stone Field", album: "Test", duration: 210)
    private let regional = Track(id: "b", title: "信号", artist: "石田", album: "Test", duration: 210)

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AliasRefresh-\(UUID().uuidString)")
    }

    func testRefreshingBorrowedManualDoesNotReviveOldMissOrCopiedText() async throws {
        for outage in [false, true] {
            for copied in [false, true] {
                let root = directory()
                defer { try? FileManager.default.removeItem(at: root) }
                let store = LyricsStore(rootDirectory: root)
                let resolved = FixedAlias(name: TrackAlias(title: regional.title, artist: regional.artist, album: regional.album))
                let service = LyricsService(
                    provider: Primary(unavailable: outage), store: store, aliases: resolved, supplemental: Primary()
                )
                let old = LRCParser.parse("[00:01.00]old", source: LyricsDocument.manualSource)
                await store.storeProviderResult(
                    copied ? .found(old) : .notFound,
                    for: original.editionStorageKey, title: original.title, artist: original.artist,
                    triedAliases: true, triedSupplemental: false
                )
                try await store.saveManualLyrics(
                    "[00:01.00]fresh", for: regional.editionStorageKey, title: regional.title, artist: regional.artist
                )
                guard case .found(let borrowed) = try await service.lyrics(for: original, refresh: true) else {
                    return XCTFail("Missing borrowed manual lyrics")
                }
                XCTAssertEqual(borrowed.source, LyricsDocument.manualSource)
                XCTAssertEqual(borrowed.lines.first?.text, "fresh")
                XCTAssertFalse(borrowed.canRemoveManualLyrics)
                let rejected = await store.removeManualLyrics(for: regional, displaying: borrowed)
                XCTAssertFalse(rejected, "A borrowed document cannot authorize deleting the source")
                let stale = await store.cachedEntry(for: original.editionStorageKey)
                XCTAssertNil(stale)

                try await store.saveManualLyrics(
                    "[00:02.00]edited", for: regional.editionStorageKey, title: regional.title, artist: regional.artist
                )
                let reopened = LyricsStore(rootDirectory: root)
                let replay = LyricsService(provider: Primary(), store: reopened, aliases: resolved)
                guard case .found(let current) = try await replay.lyrics(for: original) else {
                    return XCTFail("Replay lost the manual link")
                }
                XCTAssertEqual(current.lines.first?.text, "edited")
                XCTAssertFalse(current.canRemoveManualLyrics)
                let local = await reopened.manualDocument(for: original)
                let source = await reopened.manualDocument(for: regional)
                XCTAssertNil(local)
                XCTAssertEqual(source?.lines.first?.text, "edited")
                XCTAssertTrue(source?.canRemoveManualLyrics == true)
            }
        }
    }

    private struct Search: HTTPClient {
        let correctCredit: String?
        let wrongCredit: String?
        var album = "Test"
        var synced = true

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            if request.url.lastPathComponent == "get" {
                return HTTPResponse(status: 404, data: Data())
            }
            let params = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard params.contains(where: { $0.name == "track_name" && $0.value == "信号" }) else {
                return HTTPResponse(status: 200, data: Data("[]".utf8))
            }
            func row(_ artist: String, _ value: String) -> [String: Any] {
                ["trackName": "信号", "artistName": artist, "albumName": album, "duration": 210,
                 (synced ? "syncedLyrics" : "plainLyrics"): synced ? "[00:04.00]\(value)" : value]
            }
            var rows = wrongCredit.map { [row($0, "other")] } ?? []
            if let correctCredit { rows.append(row(correctCredit, "selected")) }
            return HTTPResponse(status: 200, data: try JSONSerialization.data(withJSONObject: rows))
        }
    }

    func testSoloCataloguesAllowOriginalLeadAndGuestInEitherOrder() async throws {
        var player = original, local = regional
        player.album = "Single"
        local.album = "单曲"
        let alias = TrackAlias(title: local.title, artist: local.artist, album: local.album)
        for artist in ["Stone Field feat. Mira", "Mira & Stone Field", "Mira & 石田"] {
            for synced in [true, false] {
                let row = LyricsCandidate(title: local.title, artist: artist, album: "OST",
                                          duration: 210, hasSyncedLyrics: synced)
                let score = LyricsMatcher.score(row, for: local, alternateArtist: player.artist)
                XCTAssertEqual(score ?? -1, synced ? 8.45 : 7.45, accuracy: 0.001, artist)

                let root = directory()
                defer { try? FileManager.default.removeItem(at: root) }
                let client = Search(correctCredit: artist, wrongCredit: nil, album: "OST", synced: synced)
                let service = LyricsService(provider: LRCLIBProvider(client: client, userAgent: "Tests"),
                                            store: LyricsStore(rootDirectory: root), aliases: FixedAlias(name: alias))
                guard case .found(let doc) = try await service.lyrics(for: player) else {
                    XCTFail("Missing \(artist), synced=\(synced)")
                    continue
                }
                XCTAssertEqual(doc.kind, synced ? .synced : .unsynced)
                XCTAssertEqual(doc.lines.first?.text, "selected")
            }
        }
        let weak = LyricsCandidate(title: local.title, artist: "Mira & Stone Field", album: "OST",
                                   duration: 0, hasSyncedLyrics: false)
        XCTAssertNil(LyricsMatcher.bestIndex([weak], for: local, alternateArtist: player.artist))
    }

    func testRegionalAndOriginalCreditsRemainSeparateWithGuests() async throws {
        var track = original
        track.artist = "Stone Field feat. Mira"
        let cases = [
            ("石田 feat. 米拉", "石田 feat. 米拉", "石田 feat. 艾拉"),
            ("石田 feat. 米拉", "Stone Field feat. Mira", "Stone Field feat. Ella"),
            ("Stone Field feat. 米拉", "Stone Field feat. Mira", "Stone Field feat. Ella")
        ]
        for (localized, right, wrong) in cases {
            let resolved = FixedAlias(name: TrackAlias(title: regional.title, artist: localized, album: "Test"))
            let root = directory()
            defer { try? FileManager.default.removeItem(at: root) }
            let service = LyricsService(
                provider: LRCLIBProvider(client: Search(correctCredit: right, wrongCredit: wrong), userAgent: "Tests"),
                store: LyricsStore(rootDirectory: root), aliases: resolved
            )
            guard case .found(let doc) = try await service.lyrics(for: track) else {
                return XCTFail("Missing mixed-script match for \(right)")
            }
            XCTAssertEqual(doc.lines.first?.text, "selected")
        }
    }

    func testOmittedRegionalGuestDoesNotErasePlayerTitleGuest() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        var track = original
        track.title += " (feat. Mira)"
        let service = LyricsService(
            provider: LRCLIBProvider(client: Search(correctCredit: nil, wrongCredit: "石田 feat. Ella"), userAgent: "Tests"),
            store: LyricsStore(rootDirectory: root),
            aliases: FixedAlias(name: TrackAlias(title: regional.title, artist: regional.artist, album: "Test"))
        )
        let result = try await service.lyrics(for: track)
        XCTAssertEqual(result, .notFound)
    }
}

extension AliasRefreshTests {
    /// The selected US result is right. The lookup under the very same
    /// track ID can still be inconsistent with its own source credits.
    private struct RegionalCatalog: HTTPClient {
        var guest: String
        var homeGuest = "Mira"
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let home = request.url.lastPathComponent == "search"
            let row: [String: Any] = [
                "kind": "song", "trackId": 42, "artistId": 7,
                "trackName": home ? "Signal" : "信号",
                "artistName": "Stone Field feat. " + (home ? homeGuest : guest),
                "collectionName": "Test", "trackTimeMillis": 210_000, "primaryGenreName": "Mandopop"
            ]
            return HTTPResponse(status: 200, data: try JSONSerialization.data(withJSONObject: ["results": [row]]))
        }
    }

    func testRegionalGuestChecksPreserveReorderingAndMissingCredits() {
        var song = original
        song.title += " (feat. Mira, Reed)"
        for name in ["Stone Field", "Mira & Reed & Stone Field", "Stone Field feat. 米拉 & Reed"] {
            XCTAssertFalse(LyricsMatcher.hasConflictingAliasGuests(song, title: "信号", artist: name))
        }
        XCTAssertTrue(LyricsMatcher.hasConflictingAliasGuests(song, title: "信号 (feat. Ella, Reed)", artist: "石田"))
    }

    func testRegionalIDCannotReplaceGuestOrBorrowAnotherGuestDraft() async throws {
        let cases = [
            ("Mira", "Ella", false), ("Mira", "Mira", true), ("Mira", "米拉", true),
            ("Mira, 周杰伦", "Ella, Jay", false), ("Mira, 周杰伦", "Jay, Ella", false),
            ("Mira, 周杰伦", "米拉, Jay", true), ("Mira, 周杰伦", "Jay, 米拉", true),
            ("Mira, Reed", "米拉, 里德", true)
        ]
        for (homeGuest, guest, allowed) in cases {
            let root = directory()
            defer { try? FileManager.default.removeItem(at: root) }
            let store = LyricsStore(rootDirectory: root)
            var track = original
            track.artist += " feat. " + homeGuest
            var alias = regional
            alias.artist = "Stone Field feat. " + guest
            XCTAssertEqual(
                LyricsMatcher.hasConflictingAliasGuests(track, title: alias.title, artist: alias.artist),
                !allowed, guest
            )
            try await store.saveManualLyrics(
                "[00:02.00]regional", for: alias.editionStorageKey, title: alias.title, artist: alias.artist
            )
            let resolver = ITunesAliasResolver(
                client: RegionalCatalog(guest: guest, homeGuest: homeGuest),
                pacer: RequestPacer(limit: 100, window: 1), userAgent: "Tests"
            )
            let aliases = try await resolver.aliases(for: track)
            XCTAssertEqual(aliases.contains(where: { $0.title == alias.title }), allowed, guest)
            let service = LyricsService(provider: Primary(), store: store, aliases: resolver)
            let result = try await service.lyrics(for: track)
            if allowed {
                guard case .found(let doc) = result else { return XCTFail("Missing valid translation of guest \(guest)") }
                XCTAssertFalse(doc.canRemoveManualLyrics)
                XCTAssertEqual(doc.lines.first?.text, "regional")
            } else {
                XCTAssertEqual(result, .notFound)
                let source = await store.manualDocument(for: alias)
                XCTAssertEqual(source?.lines.first?.text, "regional")
            }
        }
    }

    func testRegionalGuestTranslationRequiresDistinctPartnersAfterRemovingSharedNames() {
        var track = original
        track.artist += " feat. Mira, 周杰伦, Reed, Sol"
        let cases = [
            ("Stone Field feat. Sol, Ella, Jay, 里德", true),
            ("Stone Field feat. Sol, 米拉, Jay, 里德", false),
            ("Reed & Sol & Stone Field & 周杰伦 & Mira", false),
            ("Stone Field feat. Sol, 周杰伦, 米拉", false)
        ]
        for (credit, conflict) in cases {
            XCTAssertEqual(LyricsMatcher.hasConflictingAliasGuests(track, title: "信号", artist: credit),
                           conflict, credit)
        }
    }

    func testSameLeadPartialOriginalGuestMatchesThroughRegionalSearch() async throws {
        var track = original
        track.artist += " feat. Mira, Reed"
        let alias = TrackAlias(title: "信号", artist: "Stone Field feat. 米拉, 里德", album: "Test")
        for guest in ["Mira", "Reed", "米拉", "里德"] {
            let root = directory()
            defer { try? FileManager.default.removeItem(at: root) }
            let client = Search(correctCredit: "Stone Field feat. " + guest, wrongCredit: "Stone Field feat. Ella")
            let service = LyricsService(provider: LRCLIBProvider(client: client, userAgent: "Tests"),
                                        store: LyricsStore(rootDirectory: root), aliases: FixedAlias(name: alias))
            guard case .found(let doc) = try await service.lyrics(for: track) else {
                return XCTFail("Missing partial guest \(guest)")
            }
            XCTAssertEqual(doc.lines.first?.text, "selected", guest)
        }
    }

    func testPartialOriginalCreditsCannotMixCastsOrIncreaseAdmissionScore() {
        var track = regional
        track.artist = "Stone Field feat. 米拉, 里德"
        let originalArtist = "Stone Field feat. Mira, Reed"
        func row(_ artist: String, title: String = "信号", duration: Double = 210,
                 timed: Bool = true, album: String = "Test") -> LyricsCandidate {
            LyricsCandidate(title: title, artist: artist, album: album, duration: duration, hasSyncedLyrics: timed)
        }
        for credit in ["Stone Field feat. Ella", "Stone Field feat. 艾拉", "Stone Field feat. Mira, 艾拉",
                       "Stone Field feat. Mira, 里德", "Stone Field feat. Mira, Reed, Ella"] {
            let wrong = row(credit)
            XCTAssertNil(LyricsMatcher.bestIndex([wrong], for: track, alternateArtist: originalArtist), credit)
        }
        for valid in [row("Mira & Stone Field"), row("Stone Field", title: "信号 (feat. Reed)"),
                      row("里德 & Stone Field"), row("Stone Field feat. 米拉")] {
            XCTAssertEqual(LyricsMatcher.bestIndex([valid], for: track, alternateArtist: originalArtist), 0)
        }
        let weak = row("Stone Field feat. Mira", duration: 0, timed: false, album: "")
        XCTAssertEqual(LyricsMatcher.minimumScore, 5.5)
        XCTAssertNil(LyricsMatcher.bestIndex([weak], for: track, alternateArtist: originalArtist))
        let live = row("Stone Field feat. Mira", title: "信号 (Live)")
        XCTAssertNil(LyricsMatcher.bestIndex([live], for: track, alternateArtist: originalArtist))

        // A guest listed first may belong to both versions. The rest of the
        // candidate determines which spelling to use for the lead.
        track.artist = "石田 feat. Mira, 里德"
        for reversed in ["Mira & 石田", "Mira & Stone Field"] {
            XCTAssertEqual(LyricsMatcher.bestIndex([row(reversed)], for: track, alternateArtist: originalArtist), 0)
        }
    }
}

extension AliasRefreshTests {
    func testShortExplicitGuestSubstitutionsCannotUseTheSameTranslatedPartnerTwice() {
        var song = original
        song.artist += " feat. Jo, 周杰伦"
        XCTAssertTrue(LyricsMatcher.hasConflictingAliasGuests(song, title: "信号", artist: "Stone Field feat. Ed, Jay"))
        XCTAssertFalse(LyricsMatcher.hasConflictingAliasGuests(song, title: "信号", artist: "Stone Field feat. 乔, Jay"))
        XCTAssertFalse(LyricsMatcher.hasConflictingAliasGuests(song, title: "信号", artist: "Stone Field feat. Jay, Jo"))
    }
}
