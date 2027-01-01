import XCTest
@testable import LyrisKit

final class RadioArtworkTests: XCTestCase {
    private typealias Song = ITunesAliasResolver.Song
    private let playing = Track(id: "music:RADIO", title: "Clouds", artist: "Arden", album: "Lake", duration: 180)
    private let correct = URL(string: "https://is1-ssl.mzstatic.com/lake/100x100bb.jpg")!
    private let wrong = URL(string: "https://is1-ssl.mzstatic.com/single/100x100bb.jpg")!

    func testReusedStationIDAndLateMetadataInvalidateOnlyTheArtworkIdentity() {
        let original = MusicArtworkIdentity(playing)
        var next = playing
        next.title = "Another song"
        XCTAssertNotEqual(original, MusicArtworkIdentity(next))
        next = playing
        next.artist = "Other Artist"
        XCTAssertNotEqual(original, MusicArtworkIdentity(next))
        next = playing
        next.album = "Lake (Deluxe)"
        XCTAssertNotEqual(original, MusicArtworkIdentity(next))
        XCTAssertEqual(next.lyricsKey, playing.lyricsKey)
        next = playing
        next.album = ""
        XCTAssertNotEqual(original, MusicArtworkIdentity(next))
        next = playing
        next.duration += 0.1
        XCTAssertEqual(original, MusicArtworkIdentity(next))
        next.duration += 20
        XCTAssertNotEqual(original, MusicArtworkIdentity(next))
    }

    func testNoIDWithSeparatorsInTitleCanBeVerifiedWithoutSplittingAnID() throws {
        let fields = ["playing", "3", "A | B", "Arden", "Lake", "180.2", ""]
        let output = fields.joined(separator: String(SpotifyScriptOutput.separator))
        let track = try XCTUnwrap(MusicScriptOutput.parse(output)?.track)
        XCTAssertEqual(MusicArtworkIdentity(track), MusicArtworkIdentity(
            persistentID: "", title: "A | B", artist: "Arden", album: "Lake", duration: 180.2
        ))
        XCTAssertNotEqual(MusicArtworkIdentity(track), MusicArtworkIdentity(
            persistentID: "", title: "A | B", artist: "Arden", album: "Sea", duration: 180.2
        ))
    }

    func testAlbumComparisonPreservesReleaseLabelsAndYears() {
        XCTAssertTrue(MusicArtwork.sameAlbum("再見你好嗎", " 再见你好吗 "))
        XCTAssertTrue(MusicArtwork.sameAlbum("Lake - Deluxe", "LAKE (Deluxe)"))
        XCTAssertFalse(MusicArtwork.sameAlbum("", ""))
        XCTAssertFalse(MusicArtwork.sameAlbum("Lake", "Lake - Single"))
        XCTAssertFalse(MusicArtwork.sameAlbum("Lake", "Lake (Deluxe)"))
        XCTAssertFalse(MusicArtwork.sameAlbum("Lake (Remastered 2020)", "Lake (Remastered 2025)"))
    }

    func testCorrectAlbumBeatsExactDurationAndMissingImageWithoutChangingAliasRanking() {
        let single = Song(id: 1, title: "Clouds", artist: "Arden", album: "Clouds - Single", duration: 180, artwork: wrong)
        let noImage = Song(id: 2, title: "Clouds", artist: "Arden", album: "Lake", duration: 180)
        let album = Song(id: 3, title: "Clouds", artist: "Arden", album: "Lake", duration: 181, artwork: correct)
        let songs = [single, noImage, album]
        XCTAssertEqual(ITunesAliasResolver.match(playing, among: songs)?.id, single.id)
        XCTAssertEqual(ITunesAliasResolver.cover(for: playing, among: songs), correct)
        XCTAssertNil(ITunesAliasResolver.cover(for: playing, among: [single, noImage]))
    }

    func testUnknownAlbumNeedsOneVerifiedReleaseAndArtist() {
        var track = playing
        track.album = ""
        let album = Song(id: 1, title: "Clouds", artist: "Arden", album: "Lake", duration: 181, artwork: correct)
        let single = Song(id: 2, title: "Clouds", artist: "Arden", album: "Clouds - Single", duration: 180, artwork: wrong)
        XCTAssertEqual(ITunesAliasResolver.cover(for: track, among: [album]), correct)
        XCTAssertNil(ITunesAliasResolver.cover(for: track, among: [single, album]))
        track.duration = 0
        XCTAssertNil(ITunesAliasResolver.cover(for: track, among: [album]))
        track = playing
        track.artist = ""
        XCTAssertNil(ITunesAliasResolver.cover(for: track, among: [album]))
    }

    func testAmbiguousCollectionAndGenericCompilationCreditsCannotLendAnImage() {
        var album = Song(id: 1, title: "Clouds", artist: "Arden", album: "Lake", duration: 180,
                         artwork: correct, collectionId: 11)
        let duplicate = Song(id: 2, title: "Clouds", artist: "Arden", album: "Lake", duration: 180,
                             collectionId: 12)
        XCTAssertNil(ITunesAliasResolver.cover(for: playing, among: [album, duplicate]))
        var compilation = playing
        compilation.artist = "Various Artists"
        album.artist = compilation.artist
        album.title = "Another song"
        XCTAssertNil(ITunesAliasResolver.cover(for: compilation, among: [album]))
    }

    func testInvalidOrUnrelatedHostCannotShadowAnAppleImage() {
        let valid = Song(id: 2, title: "Clouds", artist: "Arden", album: "Lake", duration: 181, artwork: correct)
        for text in ["file:///tmp/cover", "http://is1.mzstatic.com/x", "https://mzstatic.com.example.org/image",
                     "https://i.scdn.co/image", "https://is1.mzstatic.com:8080/image"] {
            let first = Song(id: 1, title: "Clouds", artist: "Arden", album: "Lake", duration: 180,
                             artwork: URL(string: text))
            XCTAssertNil(ITunesAliasResolver.cover(for: playing, among: [first]))
            XCTAssertEqual(ITunesAliasResolver.cover(for: playing, among: [first, valid]), correct)
        }
    }

    func testCatalogueSkipsUnknownArtistsAndHonorsDisabledLookup() async throws {
        let client = RadioArtworkClient([])
        let resolver = makeResolver(client)
        for name in ["", "    ", "Unknown Artist", "未知歌手"] {
            var track = playing
            track.artist = name
            let cover = try await resolver.artworkURL(for: track)
            XCTAssertNil(cover)
        }
        do {
            _ = try await makeResolver(client, allowed: false).artworkURL(for: playing)
            XCTFail("Disabled catalogue lookup should stop before any request")
        } catch is CancellationError {}
        let calls = await client.calls
        XCTAssertEqual(calls, 0)
    }

    func testTransientEmptySearchDoesNotPoisonRetryAndGoodResponseIsReusable() async throws {
        let client = RadioArtworkClient([
            #"{"results":[]}"#,
            #"{"results":[{"kind":"song","trackId":1,"trackName":"Clouds","artistName":"Arden","collectionName":"Lake","trackTimeMillis":180000,"artworkUrl100":"https://is1-ssl.mzstatic.com/lake/100x100bb.jpg"}]}"#,
        ])
        let resolver = makeResolver(client)
        let first = try await resolver.artworkURL(for: playing)
        let second = try await resolver.artworkURL(for: playing)
        let third = try await resolver.artworkURL(for: playing)
        XCTAssertNil(first)
        XCTAssertEqual(second?.absoluteString, "https://is1-ssl.mzstatic.com/lake/600x600bb.jpg")
        XCTAssertEqual(second, third)
        let calls = await client.calls
        XCTAssertEqual(calls, 2)
    }

    func testCrossStorefrontTrackIDAloneDoesNotProveTheAlbum() async throws {
        let local = #"{"results":[{"kind":"song","trackId":1,"trackName":"云","artistName":"夏","collectionName":"原声带","trackTimeMillis":180000,"artworkUrl100":"https://is1-ssl.mzstatic.com/local/100x100bb.jpg"}]}"#
        let other = #"{"results":[{"kind":"song","trackId":1,"trackName":"Clouds","artistName":"Summer","collectionName":"Soundtrack","trackTimeMillis":180000,"artworkUrl100":"https://is1-ssl.mzstatic.com/us/100x100bb.jpg"}]}"#
        var track = playing
        track.artist = "夏"
        let denied = try await makeResolver(RadioArtworkClient([local, other])).artworkURL(for: track)
        XCTAssertNil(denied)
        track.album = "Soundtrack"
        let verified = try await makeResolver(RadioArtworkClient([local, other])).artworkURL(for: track)
        XCTAssertEqual(verified?.absoluteString, "https://is1-ssl.mzstatic.com/us/600x600bb.jpg")
    }

    func testRegionalArtworkChecksBothGuestListsInAllDirections() async throws {
        for route in GuestCatalogue.Route.allCases {
            for album in ["", "Lake"] {
                let track = Track(id: "music:STATION", title: route.title + " (feat. Pine)",
                                  artist: route.artist, album: album, duration: 180)
                for (local, us) in [("Moss", "Pine"), ("Pine", "Moss"), ("Moss", "Moss"), ("Pine", "Pine")] {
                    let client = GuestCatalogue(route: route, local: local, us: us)
                    let resolver = ITunesAliasResolver(client: client, pacer: RequestPacer(limit: 100, window: 1),
                                                       userAgent: "Tests", isArtworkAllowed: { true })
                    let art = try await resolver.artworkURL(for: track)
                    XCTAssertEqual(art != nil, local == "Pine" && us == "Pine",
                                   "\(route), \(album), local \(local), US \(us)")
                }
            }
        }
    }

    private func makeResolver(_ client: RadioArtworkClient, allowed: Bool = true) -> ITunesAliasResolver {
        ITunesAliasResolver(client: client, pacer: RequestPacer(limit: 100, window: 1),
                            userAgent: "Tests", isArtworkAllowed: { allowed })
    }

    func testStrictVerifiedArtworkRejectsSameAlbumBorrowingBadHostsAndBypassesStaleCache() async throws {
        // M13: Strict catalogue host allows only mzstatic.com (rejects music.apple.com).
        XCTAssertTrue(MusicArtwork.isStrictCatalogueImage(URL(string: "https://is1-ssl.mzstatic.com/image/thumb/a/600x600bb.jpg")))
        XCTAssertFalse(MusicArtwork.isStrictCatalogueImage(URL(string: "https://music.apple.com/cover.jpg")))
        XCTAssertFalse(MusicArtwork.isStrictCatalogueImage(URL(string: "http://is1-ssl.mzstatic.com/cover.jpg")))

        // Reject M04 (+64s), M05 (different title), M06 (Live), M25 (<Live>), M07 (nil duration), M24 (+2.01s), M13 (apple.com).
        let rejectedSongs: [Song] = [
            Song(id: 1, title: "Clouds", artist: "Arden", album: "Lake", duration: 244, artwork: correct),
            Song(id: 2, title: "Rain", artist: "Arden", album: "Lake", duration: 180, artwork: correct),
            Song(id: 3, title: "Clouds (Live)", artist: "Arden", album: "Lake", duration: 180, artwork: correct),
            Song(id: 4, title: "Clouds<Live>", artist: "Arden", album: "Lake", duration: 180, artwork: correct),
            Song(id: 5, title: "Clouds", artist: "Arden", album: "Lake", duration: nil, artwork: correct),
            Song(id: 6, title: "Clouds", artist: "Arden", album: "Lake", duration: 182.01, artwork: correct),
            Song(id: 7, title: "Clouds", artist: "Arden", album: "Lake", duration: 180,
                 artwork: URL(string: "https://music.apple.com/lake/100x100bb.jpg")!),
        ]
        for bad in rejectedSongs {
            XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: playing, among: [bad]), "Should reject \(bad.id)")
        }

        // Reject M18 (track missing duration) and M19/M29 (missing album).
        let exactSong = Song(id: 8, title: "Clouds", artist: "Arden", album: "Lake", duration: 182.0, artwork: correct)
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: playing, among: [exactSong]), correct)
        var noDur = playing; noDur.duration = 0
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: noDur, among: [exactSong]))
        var noAlb = playing; noAlb.album = ""
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: noAlb, among: [exactSong]))

        // C01/C02: Manual verification bypasses shared 600s ResponseCache and refuses stale 180s cover for 244s / Live track.
        let studioJSON = #"{"results":[{"kind":"song","trackId":1,"trackName":"Clouds","artistName":"Arden","collectionName":"Lake","trackTimeMillis":180000,"artworkUrl100":"https://is1-ssl.mzstatic.com/lake/100x100bb.jpg"}]}"#
        let client = RadioArtworkClient([studioJSON, studioJSON, studioJSON])
        let resolver = makeResolver(client)
        let first = try await resolver.verifiedArtworkURL(for: playing)
        XCTAssertEqual(first?.absoluteString, "https://is1-ssl.mzstatic.com/lake/600x600bb.jpg")
        var longer = playing; longer.duration = 244
        let second = try await resolver.verifiedArtworkURL(for: longer)
        XCTAssertNil(second)
        var liveTrack = playing; liveTrack.title = "Clouds (Live)"
        let third = try await resolver.verifiedArtworkURL(for: liveTrack)
        XCTAssertNil(third)
        let calls = await client.calls
        XCTAssertEqual(calls, 3)
    }

    func testStrictVerifiedCoverPreservesChaptersCreditsDisambiguatorsAndCrossStoreGuests() async throws {
        typealias Song = ITunesAliasResolver.Song
        let good = URL(string: "https://is1-ssl.mzstatic.com/good/100x100bb.jpg")!
        let wrong = URL(string: "https://is1-ssl.mzstatic.com/wrong/100x100bb.jpg")!

        // T01/T03/T29: Part 1 must never match Part 2 even when Part 2 is closer in duration or different collectionId.
        let part1 = Track(id: "t1", title: "Overture (Part 1)", artist: "Arden", album: "Lake", duration: 180)
        let candPart2 = Song(id: 1, title: "Overture (Part 2)", artist: "Arden", album: "Lake", duration: 180, artwork: wrong, collectionId: 201)
        let candPart1 = Song(id: 2, title: "Overture (Part 1)", artist: "Arden", album: "Lake", duration: 180.75, artwork: good, collectionId: 202)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: part1, among: [candPart2]))
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: part1, among: [candPart2, candPart1]), good)

        // T02/T31: Chinese chapters 上 vs 下 rejected; equivalent punctuation (上) vs （上） accepted.
        let chUp = Track(id: "t2", title: "序曲（上）", artist: "Arden", album: "Lake", duration: 180)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: chUp, among: [Song(id: 3, title: "序曲（下）", artist: "Arden", album: "Lake", duration: 180, artwork: wrong)]))
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: chUp, among: [Song(id: 4, title: "序曲 (上)", artist: "Arden", album: "Lake", duration: 180, artwork: good)]), good)

        // T05/T06/T07/T10/T12/T28/T30: Complete credit set equality & parenthetical artist disambiguators.
        let withPine = Track(id: "t5", title: "Clouds (feat. Pine)", artist: "Arden", album: "Lake", duration: 180)
        let soloCand = Song(id: 5, title: "Clouds", artist: "Arden", album: "Lake", duration: 180, artwork: wrong, collectionId: 201)
        let pineCand = Song(id: 6, title: "Clouds (feat. Pine)", artist: "Arden", album: "Lake", duration: 181.2, artwork: good, collectionId: 202)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: withPine, among: [soloCand]))
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: withPine, among: [soloCand, pineCand]), good)
        // T10: title guest == artist co-credit
        let artistPine = Song(id: 7, title: "Clouds", artist: "Arden & Pine", album: "Lake", duration: 180, artwork: good)
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: withPine, among: [artistPine]), good)
        // T12: Orchestra (Paris) != Orchestra (London)
        let paris = Track(id: "t12", title: "Clouds", artist: "Orchestra (Paris)", album: "Lake", duration: 180)
        let london = Song(id: 8, title: "Clouds", artist: "Orchestra (London)", album: "Lake", duration: 180, artwork: wrong)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: paris, among: [london]))
        // T16: Nested angle-bracket location Tokyo != Kyoto
        let tokyo = Track(id: "t16", title: "Clouds <Live at <Tokyo>>", artist: "Arden", album: "Lake", duration: 180)
        let kyoto = Song(id: 9, title: "Clouds <Live at <Kyoto>>", artist: "Arden", album: "Lake", duration: 180, artwork: wrong)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: tokyo, among: [kyoto]))
    }

    func testManualCoverPreservesDistinctNamesAndNormalizesCompleteCommaGuests() {
        var target = playing
        target.artist = "Orchestra (London) & Orchestra (Paris)"
        var row = Song(id: 1, title: "Clouds", artist: "Orchestra (London)", album: "Lake",
                       duration: 180, artwork: correct)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]))
        row.artist = "Orchestra (London) & Orchestra (Tokyo)"
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]))
        row.artist = "Orchestra (Paris) & Orchestra (London)"
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]), correct)

        target = playing
        target.title = "Clouds (feat. Pine, Moss, Live)"
        row.title = "Clouds (Live)"
        row.artist = "Arden, Pine & Moss"
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]), correct)
        row.title = "Clouds"
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]))
        target.title = "Clouds (feat. Pine, Moss)"
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]), correct)
        row.artist = "Arden & Pine"
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: target, among: [row]))
    }

    func testManualRegionalCoverRequiresVerifiedIDsAndUniqueReleaseAfterMatching() async throws {
        var target = playing
        target.artist = "林"
        func item(_ id: Int, _ title: String, _ artist: String, _ release: Int?, artistID: Int? = 7) -> String {
            let artistField = artistID.map { "\"artistId\":\($0)," } ?? ""
            let albumField = release.map { "\"collectionId\":\($0)," } ?? ""
            return """
            {"kind":"song","trackId":\(id),\(artistField)\(albumField)"trackName":"\(title)",
             "artistName":"\(artist)","collectionName":"Lake","trackTimeMillis":180000,
             "artworkUrl100":"https://is1-ssl.mzstatic.com/\(id)/100x100bb.jpg"}
            """
        }
        func results(_ rows: [String]) -> String { "{\"results\":[\(rows.joined(separator: ","))]}" }
        let a = item(1, "云", "林", 100)
        let b = item(2, "云", "林", 200)
        let usA = results([item(1, "Clouds", "Lin", 100)])
        let usB = results([item(2, "Clouds", "Lin", 200)])
        for responses in [
            [results([a,b]), usA, usB],
            [results([b,a]), usB, usA],
            [results([a, item(3, "云", "林", 100), b]), usA, usB],
            [results([a]), results([item(1, "Clouds", "Lin", nil)])],
            [results([a]), results([item(1, "Clouds", "Lin", 100, artistID: nil)])],
        ] {
            let url = try await makeResolver(RadioArtworkClient(responses)).verifiedArtworkURL(for: target)
            XCTAssertNil(url)
        }
        let valid = [results([a,b]), usA, results([item(2, "Rain", "Lin", 200)])]
        let url = try await makeResolver(RadioArtworkClient(valid)).verifiedArtworkURL(for: target)
        XCTAssertEqual(url?.absoluteString, "https://is1-ssl.mzstatic.com/1/600x600bb.jpg")

        target.title = "Clouds (feat. Pine)"
        let client = RadioArtworkClient([
            results([a, b, item(3, "云 (feat. Pine)", "林", 300)]),
            results([item(3, target.title, "Lin", 300)])
        ])
        let cover = try await makeResolver(client).verifiedArtworkURL(for: target)
        XCTAssertEqual(cover?.absoluteString, "https://is1-ssl.mzstatic.com/3/600x600bb.jpg")
        let calls = await client.calls
        XCTAssertEqual(calls, 2, "Incomplete credits must not consume the two verification slots")
    }
}

private struct GuestCatalogue: HTTPClient {
    enum Route: CaseIterable {
        case localizedTitle, localizedArtist, reverseArtist
        var title: String { self == .localizedArtist ? "云" : "Clouds" }
        var artist: String {
            switch self {
            case .localizedTitle: "Arden 林"
            case .localizedArtist: "Arden"
            case .reverseArtist: "林"
            }
        }
    }
    let route: Route
    let local: String
    let us: String

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let country = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "country" }?.value
        let search = request.url.lastPathComponent == "search"
        let american = search == (route == .reverseArtist)
        guard country == (american ? "us" : "tw") else {
            return HTTPResponse(status: 200, data: Data(#"{"results":[]}"#.utf8))
        }
        let title = american || route == .reverseArtist ? "Clouds" : "云"
        let artist = route == .localizedTitle ? route.artist : (american ? "Arden" : "林")
        let guest = american ? us : local
        let item: [String: Any] = [
            "kind": "song", "trackId": 10, "artistId": 4, "collectionId": 7,
            "trackName": "\(title) (feat. \(guest))", "artistName": artist,
            "collectionName": "Lake", "trackTimeMillis": 180000,
            "artworkUrl100": "https://is1-ssl.mzstatic.com/\(guest)/100x100bb.jpg"
        ]
        return try HTTPResponse(status: 200, data: JSONSerialization.data(withJSONObject: ["results": [item]]))
    }
}

private actor RadioArtworkClient: HTTPClient {
    private let replies: [String]
    private(set) var calls = 0

    init(_ replies: [String]) { self.replies = replies }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = calls < replies.count ? replies[calls] : #"{"results":[]}"#
        calls += 1
        return HTTPResponse(status: 200, data: Data(body.utf8))
    }
}
