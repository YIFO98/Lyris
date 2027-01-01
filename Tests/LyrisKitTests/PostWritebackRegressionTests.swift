import Foundation
import XCTest
@testable import LyrisKit

final class PostWritebackRegressionTests: XCTestCase {

    // MARK: - P0-A: Player & Library Recording Conflict Isolation

    func testMusicLibraryMatcherRejectsChapterDisambiguatorAndGuestConflictsWhilePreservingSingleAlbumSync() {
        let part1 = MusicLibraryCandidate(index: 0, title: "Overture (Part 1)", artist: "Atlas", duration: 180, isLibraryKind: true)
        let part2 = MusicLibraryCandidate(index: 1, title: "Overture (Part 2)", artist: "Atlas", duration: 180, isLibraryKind: true)
        let part1Single = MusicLibraryCandidate(index: 2, title: "Overture (Part 1)", artist: "Atlas", duration: 181, isLibraryKind: true)

        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("Overture (Part 2)", forTitle: "Overture (Part 1)"))
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("序曲（下）", forTitle: "序曲（上）"))
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("Light (Part II)", forTitle: "Light (Part I)"))
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("Suite (Part 2 feat. Pine)", forTitle: "Suite (Part 1 feat. Pine)"))
        XCTAssertTrue(MusicLibraryMatcher.isTitleCandidate("Overture (Part 1)", forTitle: "Overture (Part 1)"))

        // C01 / C04: Part 1 syncs with Single copy of Part 1, never Part 2.
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(
                title: "Overture (Part 1)", artist: "Atlas", duration: 180,
                among: [part2, part1, part1Single]
            ),
            [0, 2]
        )

        // C06 / C07: Same-script guest substitutions never cross-match in title or artist field.
        let pineTitle = MusicLibraryCandidate(index: 0, title: "Clouds (feat. Pine)", artist: "Unit", duration: 180, isLibraryKind: true)
        let mossTitle = MusicLibraryCandidate(index: 1, title: "Clouds (feat. Moss)", artist: "Unit", duration: 180, isLibraryKind: true)
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(title: "Clouds (feat. Pine)", artist: "Unit", duration: 180, among: [mossTitle, pineTitle]),
            [0]
        )
        let pineArtist = MusicLibraryCandidate(index: 0, title: "Clouds", artist: "Unit feat. Pine", duration: 180, isLibraryKind: true)
        let mossArtist = MusicLibraryCandidate(index: 1, title: "Clouds", artist: "Unit feat. Moss", duration: 180, isLibraryKind: true)
        XCTAssertEqual(
            MusicLibraryMatcher.matchingIndices(title: "Clouds", artist: "Unit feat. Pine", duration: 180, among: [mossArtist, pineArtist]),
            [0]
        )

        // Cross-script localized co-artist stays compatible (`Coldplay & Jon Hopkins` ↔ `Coldplay & 乔恩・霍普金斯`).
        let localizedCoArtist = MusicLibraryCandidate(index: 0, title: "MOON MUSiC", artist: "Coldplay & 乔恩・霍普金斯", duration: 276.48, isLibraryKind: true)
        XCTAssertEqual(
            MusicLibraryMatcher.bestMatchIndex(
                title: "MOON MUSiC (feat. Jon Hopkins)", artist: "Coldplay & Jon Hopkins", duration: 275.0,
                among: [localizedCoArtist]
            ),
            0
        )

        // F01 / F03 / F04 / F13 / F14 / Q01–Q06: Playing-song identity rejects chapters, disambiguators, and guest swaps
        // whether persistent ID is reused (station) or distinct.
        let distinctPairs: [(Track, Track)] = [
            (Track(id: "music:STATION", title: "Overture (Part 1)", artist: "Atlas", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "Overture (Part 2)", artist: "Atlas", album: "Lake", duration: 180)),
            (Track(id: "music:A", title: "Overture (Part 1)", artist: "Atlas", album: "Lake", duration: 180),
             Track(id: "music:B", title: "Overture (Part 2)", artist: "Atlas", album: "Lake", duration: 180)),
            (Track(id: "music:STATION", title: "序曲（上）", artist: "Unit", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "序曲（下）", artist: "Unit", album: "Lake", duration: 180)),
            (Track(id: "music:STATION", title: "Clouds", artist: "Orchestra (London)", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "Clouds", artist: "Orchestra (Paris)", album: "Lake", duration: 180)),
            (Track(id: "music:STATION", title: "Air", artist: "Unit (Tokyo)", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "Air", artist: "Unit (Osaka)", album: "Lake", duration: 180)),
            (Track(id: "music:STATION", title: "Suite (Part 1 feat. Pine)", artist: "Unit", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "Suite (Part 2 feat. Pine)", artist: "Unit", album: "Lake", duration: 180)),
            (Track(id: "music:STATION", title: "Light (Part I)", artist: "Unit", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "Light (Part II)", artist: "Unit", album: "Lake", duration: 180)),
            (Track(id: "music:STATION", title: "Clouds (feat. Pine, Reed)", artist: "Unit", album: "Lake", duration: 180),
             Track(id: "music:STATION", title: "Clouds (feat. Pine, Moss)", artist: "Unit", album: "Lake", duration: 180)),
        ]
        for (lhs, rhs) in distinctPairs {
            XCTAssertFalse(MusicLibraryMatcher.isSamePlayingSong(lhs, as: rhs), "\(lhs.title)/\(lhs.artist) vs \(rhs.title)/\(rhs.artist)")
        }

        // Bilingual artist aliases and stylized names stay compatible.
        let bilingualA = Track(id: "music:A", title: "告白气球 (Love Confession)", artist: "Uu(刘梦妤)", album: "Lake", duration: 180)
        let bilingualB = Track(id: "music:B", title: "告白气球", artist: "Uu", album: "Lake", duration: 180.5)
        XCTAssertTrue(MusicLibraryMatcher.isSamePlayingSong(bilingualA, as: bilingualB))
    }

    // MARK: - P0-B: Manual & Cache Isolation for Mixed Guest + Chapter/Subtitle Titles

    func testManualLyricsIsolateChaptersAndSubtitlesMixedWithGuests() async throws {
        let long = String(repeating: "星", count: 55)
        let distinctPairs: [(String, String, String, String)] = [
            ("D04", "Suite (Part 1 feat. Pine)", "Suite (Part 2 feat. Pine)", "Unit"),
            ("D05", "Suite feat. Pine (Part 1)", "Suite feat. Pine (Part 2)", "Unit"),
            ("D08", "Suite (feat. Pine, Part 1)", "Suite (feat. Pine, Part 2)", "Unit"),
            ("D11", "序曲 feat. Pine（上）", "序曲 feat. Pine（下）", "Unit"),
            ("D12", "序曲（上 feat. Pine）", "序曲（下 feat. Pine）", "Unit"),
            ("D13", "Suite (Part I ft. Pine)", "Suite (Part II ft. Pine)", "Unit"),
            ("D14", "Suite (Part 1 featuring Pine)", "Suite (Part 2 featuring Pine)", "Unit"),
            ("D24", long + " (Part 1 feat. Pine)", long + " (Part 2 feat. Pine)", "Unit"),
            ("D25", long + " feat. Pine (Part 1)", long + " feat. Pine (Part 2)", "Unit"),
            ("D26", "Suite feat. Pine (Tokyo)", "Suite feat. Pine (Kyoto)", "Unit"),
            ("D27", "Suite ft Pine (Part 1)", "Suite ft Pine (Part 2)", "Unit"),
        ]

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LyrisP0B-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for (id, titleA, titleB, artist) in distinctPairs {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            let store = LyricsStore(rootDirectory: dir)
            let trackA = Track(id: "music:A", title: titleA, artist: artist, album: "Lake", duration: 180)
            let trackB = Track(id: "music:B", title: titleB, artist: artist, album: "Lake", duration: 180)
            let bodyA = "[00:01]Only-\(id)-A\n"
            let bodyB = "[00:02]Only-\(id)-B\n"

            try await store.saveManualLyrics(bodyA, for: trackA.editionStorageKey, title: trackA.title, artist: trackA.artist)
            let readA = await store.manualDocument(for: trackA)
            XCTAssertEqual(readA?.lines.first?.text, "Only-\(id)-A", id)
            XCTAssertEqual(readA?.canRemoveManualLyrics, true, id)

            // B must not read A, borrow A at +2s, or overwrite A when saving B.
            let readB = await store.manualDocument(for: trackB)
            XCTAssertNil(readB, "\(id) B should not read A")
            let loanB = await store.manualDocument(for: Track(id: "music:B", title: titleB, artist: artist, album: "Lake", duration: 182))
            XCTAssertNil(loanB, "\(id) B should not borrow A at +2s")

            try await store.saveManualLyrics(bodyB, for: trackB.editionStorageKey, title: trackB.title, artist: trackB.artist, expectedExisting: .absent)
            let rereadA = await LyricsStore(rootDirectory: dir).manualDocument(for: trackA)
            let rereadB = await LyricsStore(rootDirectory: dir).manualDocument(for: trackB)
            XCTAssertEqual(rereadA?.lines.first?.text, "Only-\(id)-A", "\(id) A must stay intact")
            XCTAssertEqual(rereadB?.lines.first?.text, "Only-\(id)-B", "\(id) B must save independently")

            // Provider cache must also isolate A and B.
            let cacheStore = LyricsStore(rootDirectory: dir.appendingPathComponent("cache", isDirectory: true))
            await cacheStore.storeProviderResult(.found(LRCParser.parse(bodyA, source: "Mock")), for: trackA.editionStorageKey, title: trackA.title, artist: trackA.artist)
            let leakedCache = await cacheStore.cachedEntry(
                for: trackB.editionStorageKey,
                legacyBaseKey: trackB.lyricsKey,
                expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: trackB.title),
                sourceTitle: trackB.title,
                sourceArtist: trackB.artist
            )
            XCTAssertNil(leakedCache, "\(id) cache must not cross-serve")
        }
    }

    // MARK: - P1-01: Auto Lyrics & Manual Search Reject Wrong Chapter / Disambiguator

    func testAutoAndManualLyricsSearchRejectWrongChapterAndArtistDisambiguator() async throws {
        let cases: [(String, String, String, String, String)] = [
            ("N1", "Overture (Part 1)", "Overture (Part 2)", "Unit", "Unit"),
            ("N2", "序曲（上）", "序曲（下）", "Unit", "Unit"),
            ("N3", "Suite (Part 1 feat. Pine)", "Suite (Part 2 feat. Pine)", "Unit", "Unit"),
            ("N4", "Clouds", "Clouds", "Orchestra (London)", "Orchestra (Paris)"),
        ]
        for (id, wrongTitle, wantedTitle, wrongArtist, wantedArtist) in cases {
            let wanted = Track(id: "music:B", title: wantedTitle, artist: wantedArtist, album: "Lake", duration: 180)
            let wrongCand = LyricsCandidate(title: wrongTitle, artist: wrongArtist, album: "Lake", duration: 180, hasSyncedLyrics: true)
            let rightCand = LyricsCandidate(title: wantedTitle, artist: wantedArtist, album: "Lake", duration: 181.75, hasSyncedLyrics: true)

            XCTAssertNil(LyricsMatcher.score(wrongCand, for: wanted), "\(id) wrong candidate must be rejected")
            XCTAssertNotNil(LyricsMatcher.score(rightCand, for: wanted), "\(id) right candidate must score")
            XCTAssertEqual(LyricsMatcher.bestIndex([wrongCand, rightCand], for: wanted), 1, id)

            let wrongHit = LyricsSearchHit(id: 11, title: wrongTitle, artist: wrongArtist, album: "Lake", duration: 180, isSynced: true, lrc: "[00:01]Wrong")
            let rightHit = LyricsSearchHit(id: 12, title: wantedTitle, artist: wantedArtist, album: "Lake", duration: 181.75, isSynced: true, lrc: "[00:01]Right")
            XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(wrongHit, for: wanted, existingLyrics: .synced), id)
            XCTAssertTrue(ManualLyricsSearch.allowsDirectUse(rightHit, for: wanted, existingLyrics: .synced), id)
            XCTAssertEqual(ManualLyricsSearch.ranked([wrongHit, rightHit], for: wanted).first?.id, 12, id)

            // Wrong chapter on first query must NOT suppress title-only fallback search.
            let counter = CallCounter()
            let page = try await ManualLyricsSearch.search(ManualLyricsSearch.suggestedQuery(for: wanted), for: wanted) { _ in
                let call = await counter.increment()
                return call == 1 ? [wrongHit] : [rightHit]
            }
            XCTAssertTrue(page.usedTitleOnly, "\(id) should trigger title-only fallback")
            XCTAssertEqual(page.hits.first?.id, 12, id)
        }
    }

    // MARK: - P1-03: Equivalent Edition Label Bidirectional Compatibility

    func testEquivalentEditionLabelsMatchBidirectionallyWhileDistinctVersionsStayIsolated() async throws {
        let equivalentPairs: [(String, String, String)] = [
            ("L01", "(Live)", "(Live版)"),
            ("L02", "(Live)", "(现场版)"),
            ("L03", "(Live)", "(Live Version)"),
            ("L04", "(Live)", "(现场)"),
            ("L05", "(Acoustic)", "(Acoustic Version)"),
            ("L07", "(Instrumental)", "(伴奏)"),
            ("L23", "(Live at Tokyo)", "(Live in Tokyo)"),
            ("L24", "(Radio Edit)", "(Radio Edit Version)"),
            ("L28", "(Instrumental)", "(Instrumental Version)"),
            ("L29", "(Acoustic, JP Ver.)", "(JP Ver., Acoustic)"),
            ("L33", "(Live at East Hall, 2021)", "(Live at East Hall 2021)"),
            ("L34", "(Acoustic) (JP Ver.)", "(Acoustic) (日文版)"),
            ("L35", "(JP Ver.) (Acoustic)", "(日文版) (Acoustic)"),
            ("L36", "(Japanese Ver.) (Live)", "(日文版) (Live)"),
        ]
        let distinctPairs: [(String, String, String)] = [
            ("L20", "(Live at Tokyo)", "(Live at Paris)"),
            ("L21", "(Live)", "(Acoustic)"),
            ("L22", "(Japanese Ver.)", "(English Ver.)"),
            ("L30", "(Part 1)", "(Part 2)"),
        ]

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LyrisP103-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for (id, leftSuffix, rightSuffix) in equivalentPairs {
            for reversed in [false, true] {
                let dir = root.appendingPathComponent("\(id)-\(reversed)", isDirectory: true)
                let from = Track(id: "music:CONST", title: "Echo \(reversed ? rightSuffix : leftSuffix)", artist: "Unit", album: "Lake", duration: 190)
                let to = Track(id: "music:CONST", title: "Echo \(reversed ? leftSuffix : rightSuffix)", artist: "Unit", album: "Lake", duration: 190)
                let store = LyricsStore(rootDirectory: dir)
                try await store.saveManualLyrics("[00:01]My version\n", for: from.editionStorageKey, title: from.title, artist: from.artist)
                let reopened = LyricsStore(rootDirectory: dir)
                let seen = await reopened.manualDocument(for: to)
                XCTAssertEqual(seen?.lines.first?.text, "My version", "\(id) reversed=\(reversed)")
            }
        }
        for (id, leftSuffix, rightSuffix) in distinctPairs {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            let from = Track(id: "music:CONST", title: "Echo \(leftSuffix)", artist: "Unit", album: "Lake", duration: 190)
            let to = Track(id: "music:CONST", title: "Echo \(rightSuffix)", artist: "Unit", album: "Lake", duration: 190)
            let store = LyricsStore(rootDirectory: dir)
            try await store.saveManualLyrics("[00:01]My version\n", for: from.editionStorageKey, title: from.title, artist: from.artist)
            let seen = await LyricsStore(rootDirectory: dir).manualDocument(for: to)
            XCTAssertNil(seen, "\(id) distinct pair must stay isolated")
        }
    }

    // MARK: - P1-04 & P2-1: Cover Verification Mixed Guest/Chapter, Multi-Store Ambiguity & Album Cache Refresh

    func testStrictVerifiedCoverMixedGuestAndCrossStoreAmbiguityAndAlbumCacheRefresh() async throws {
        let coverA = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg")!
        let coverB = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg")!
        func makeSong(_ title: String, artist: String = "Arden", album: String = "Lake", id: Int = 101, col: Int = 201, cover: URL = coverA) -> ITunesAliasResolver.Song {
            ITunesAliasResolver.Song(id: id, title: title, artist: artist, album: album, duration: 180, artwork: cover, artistId: 7, collectionId: col)
        }
        func makeTrack(_ title: String, artist: String = "Arden", album: String = "Lake") -> Track {
            Track(id: "music:ST", title: title, artist: artist, album: album, duration: 180)
        }

        // M01 / M04 / M08 / M10 / M13 / M14 / M15 / M16 / M23 / M24
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite (Part 1 feat. Pine)"), among: [makeSong("Suite (Part 2 feat. Pine)")]))
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite (Part 1 feat. Pine)"), among: [makeSong("Suite (Part 1)", artist: "Arden & Pine")]), coverA)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("序曲（上篇 feat. Pine）"), among: [makeSong("序曲（下篇 feat. Pine）")]))
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite (2011 Remaster feat. Pine)"), among: [makeSong("Suite (2024 Remaster feat. Pine)")]))
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite (feat. Pine - 2011 Remaster)"), among: [makeSong("Suite (feat. Pine - 2024 Remaster)")]))
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite feat. Pine (Part 1)"), among: [makeSong("Suite feat. Pine (Part 2)")]))
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite feat. Pine (Part 1)"), among: [makeSong("Suite (Part 1)", artist: "Arden & Pine")]), coverA)
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite feat. Pine (2011 Remaster)"), among: [makeSong("Suite feat. Pine (2024 Remaster)")]))
        XCTAssertNil(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite ft. Pine (Part 1)"), among: [makeSong("Suite ft. Pine (Part 2)")]))
        XCTAssertEqual(ITunesAliasResolver.strictVerifiedCover(for: makeTrack("Suite (Live in Paris)", artist: "Arden & Pine"), among: [makeSong("Suite (Live in Paris feat. Pine)")]), coverA)

        // X01/X02: 3 localized releases with translated album fail closed regardless of order; X09/X10/X12: ambiguity in tw stops before hk/cross-store.
        func rowJSON(_ id: Int, _ title: String, _ artist: String, _ album: String, _ col: Int, _ code: Int) -> String {
            """
            {"kind":"song","trackId":\(id),"artistId":7,"collectionId":\(col),"trackName":"\(title)","artistName":"\(artist)","collectionName":"\(album)","trackTimeMillis":180000,"artworkUrl100":"https://is1-ssl.mzstatic.com/\(code)/100x100bb.jpg"}
            """
        }
        func page(_ rows: [String]) -> String { "{\"results\":[\(rows.joined(separator: ","))]}" }
        let target = makeTrack("Suite", artist: "林", album: "Lake")
        let locA = rowJSON(101, "云", "林", "湖", 201, 61)
        let locB = rowJSON(102, "云", "林", "湖", 202, 62)
        let locC = rowJSON(103, "云", "林", "湖", 203, 63)
        let usA = rowJSON(101, "Suite", "Lin", "Lake", 201, 51)
        let usB = rowJSON(102, "Elsewhere", "Lin", "Lake", 202, 52)
        let usC = rowJSON(103, "Suite", "Lin", "Lake", 203, 53)
        for ordered in [[locA, locB, locC], [locC, locB, locA]] {
            let client = RouteClient([
                "search/tw/-": page(ordered),
                "lookup/us/101": page([usA]),
                "lookup/us/102": page([usB]),
                "lookup/us/103": page([usC]),
            ])
            let resolver = ITunesAliasResolver(client: client, pacer: RequestPacer(limit: 100, window: 1), userAgent: "Test", isArtworkAllowed: { true })
            let url = try await resolver.verifiedArtworkURL(for: target)
            XCTAssertNil(url, "3 localized releases must not depend on order")
        }

        // X09 / X12: Direct ambiguity in tw must NOT continue to hk or cross-store lookup.
        let direct1 = rowJSON(101, "Suite", "林", "Lake", 201, 61)
        let direct2 = rowJSON(103, "Suite", "林", "Lake", 203, 63)
        let ambigClient = RouteClient([
            "search/tw/-": page([direct1, direct2, locA]),
            "search/hk/-": page([direct1]),
            "lookup/us/101": page([usA]),
        ])
        let ambigResolver = ITunesAliasResolver(client: ambigClient, pacer: RequestPacer(limit: 100, window: 1), userAgent: "Test", isArtworkAllowed: { true })
        let ambigURL = try await ambigResolver.verifiedArtworkURL(for: target)
        XCTAssertNil(ambigURL)
        let routes = await ambigClient.routes
        XCTAssertEqual(routes, ["search/tw/-"], "Ambiguity in first storefront must stop immediately")

        // P2-1 (C15a/C16a): Automatic artwork refreshes once when cached query belongs to a different album.
        let albumTrack = makeTrack("Suite", artist: "Arden", album: "Lake")
        let deluxeTrack = makeTrack("Suite", artist: "Arden", album: "Lake Deluxe")
        let seqClient = SequentialClient([
            page([rowJSON(101, "Suite", "Arden", "Lake", 201, 51)]),
            page([rowJSON(102, "Suite", "Arden", "Lake Deluxe", 202, 52)]),
        ])
        let seqResolver = ITunesAliasResolver(client: seqClient, pacer: RequestPacer(limit: 100, window: 1), userAgent: "Test", isArtworkAllowed: { true })
        let firstCover = try await seqResolver.artworkURL(for: albumTrack)
        XCTAssertEqual(firstCover?.absoluteString, "https://is1-ssl.mzstatic.com/51/600x600bb.jpg")
        let secondCover = try await seqResolver.artworkURL(for: deluxeTrack)
        XCTAssertEqual(secondCover?.absoluteString, "https://is1-ssl.mzstatic.com/52/600x600bb.jpg")
        _ = coverB
    }

    // MARK: - P1-05 & P2-4: Repeated Chorus Conflict, Common Prefix Dedup, and 3-Way Span

    func testLyricAlignmentConflictRetentionPrefixDedupAndPermutationInvariantSpan() {
        let phrases = [
            "Verify the blue crate", "Mark the west gate", "Inspect the bronze seal",
            "Relocate the clipboard", "Number the shelf bins", "File the lab request",
        ]
        let p = Array(phrases.prefix(3))
        let times = [10.0, 15.0, 19.5]
        func makeDoc(_ lines: [String], _ ts: [Double], _ name: String) -> LyricsDocument {
            LyricsDocument(kind: .synced, lines: zip(lines, ts).enumerated().map {
                LyricLine(id: $0.offset, time: $0.element.1, text: $0.element.0)
            }, source: name)
        }
        let heard = zip(p, [13.0, 18.0, 22.5]).map { LyricAlignment.Heard($0.0, at: $0.1) }
        let repeated3 = makeDoc(p + p, times + times.map { $0 + 12 }, "repeated3")
        let partial2 = makeDoc([p[0], p[1], phrases[3]], times, "partial2")
        let full3 = makeDoc(p, times, "full3")
        let better4 = makeDoc(p + [phrases[3]], times + [21.0], "better4")

        // C03 / C04 / C06: 3-line repeated conflict blocks weaker 2-line and tied 3-line drafts.
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [repeated3, partial2], runs: [[heard]]), .noMatch)
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [partial2, repeated3], runs: [[heard]]), .noMatch)
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [repeated3, full3], runs: [[heard]]), .noMatch)

        // C05: Strictly stronger 4-line draft still resolves cleanly.
        let stronger = heard + [LyricAlignment.Heard(phrases[3], at: 24.0)]
        if case .matched(let sel) = LyricAlignment.evaluateRanked(in: [repeated3, better4], runs: [[stronger]]) {
            XCTAssertEqual(sel.index, 1)
            XCTAssertEqual(sel.suggestion.matchedLines, 4)
        } else {
            XCTFail("4-line positive control must win")
        }

        // C08 / C09: Repeated identical heard phrase cannot create two anchors via unverified suffixes past 20 chars.
        let common = "Verify the tool cabinet number "
        let near = makeDoc([common + "four", common + "five"], [10, 15], "commonPrefix")
        let twice = [LyricAlignment.Heard(common + "nine", at: 13), LyricAlignment.Heard(common + "nine", at: 18)]
        XCTAssertEqual(LyricAlignment.evaluate(in: [near], observations: [twice]), .noMatch)
        let distinct = [LyricAlignment.Heard(common + "four", at: 13), LyricAlignment.Heard(common + "five", at: 18)]
        if case .matched(let sel) = LyricAlignment.evaluate(in: [near], observations: [distinct]) {
            XCTAssertEqual(sel.suggestion.matchedLines, 2)
        } else {
            XCTFail("Genuinely distinct suffixes past 20 chars must still align")
        }

        // C10: 3-way equal groups spanning 0.96s must reject in all 6 permutations.
        let splitTimes = [10.0, 12.5, 15.0, 17.5, 20.0, 22.5]
        let splitDoc = makeDoc(phrases, splitTimes, "threeGroups")
        let shifts = [3.0, 3.48, 2.52]
        for order in [[0,1,2], [0,2,1], [1,0,2], [1,2,0], [2,0,1], [2,1,0]] {
            let obs = zip(phrases, splitTimes.enumerated().map { $0.element + shifts[order[$0.offset / 2]] })
                .map { LyricAlignment.Heard($0.0, at: $0.1) }
            XCTAssertEqual(LyricAlignment.evaluateRanked(in: [splitDoc], runs: [[obs]]), .noMatch, "order=\(order)")
        }
    }

    // MARK: - P2-2: External Manual File Discovery on Explicit Refresh

    func testRefreshDiscoversExternallyAddedManualLyricsWithoutProviderCalls() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LyrisP22-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let song = Track(id: "music:station", title: "Sky", artist: "Arden", album: "Lake", duration: 180)
        let warmStore = LyricsStore(rootDirectory: root)
        let provider = CountingProvider()
        let service = LyricsService(provider: provider, store: warmStore)

        // Populate warm index while Manual/ is empty.
        let initial = await warmStore.manualDocument(for: song)
        XCTAssertNil(initial)

        // Another store instance writes a legitimate manual file into Manual/.
        let externalStore = LyricsStore(rootDirectory: root)
        try await externalStore.saveManualLyrics("[00:01]ExternalDraft\n", for: song.editionStorageKey, title: song.title, artist: song.artist)

        // Explicit refresh must invalidate the manual index and pick up the file with 0 provider calls.
        let refreshed = try await service.lyrics(for: song, refresh: true)
        guard case .found(let doc) = refreshed else {
            return XCTFail("Expected refreshed manual lyrics")
        }
        XCTAssertEqual(doc.lines.first?.text, "ExternalDraft")
        let calls = await provider.calls
        XCTAssertEqual(calls, 0)
    }

    // MARK: - R5 Adversarial Regressions: Bare Guests + Chapters, Multi-Disambiguators & Non-Latin Guests

    func testUnbracketedGuestsPreserveChaptersEditionsAndArtistDisambiguators() async throws {
        let barePairs: [(String, String, String, String)] = [
            ("Suite feat. Pine, Part 1", "Unit", "Suite feat. Pine, Part 2", "Unit"),
            ("序曲 feat. Pine；上篇", "Unit", "序曲 feat. Pine；下篇", "Unit"),
            ("Suite feat. Pine; Part 1", "Unit", "Suite feat. Pine; Part 2", "Unit"),
            ("Suite feat. Pine - Part 1", "Unit", "Suite feat. Pine - Part 2", "Unit"),
            ("Suite feat. Pine / Part 1", "Unit", "Suite feat. Pine / Part 2", "Unit"),
            ("Suite feat. Pine、Part 1", "Unit", "Suite feat. Pine、Part 2", "Unit"),
            ("Suite feat. Pine, Live", "Unit", "Suite feat. Pine", "Unit"),
            ("Suite feat. Pine, JP Ver.", "Unit", "Suite feat. Pine, KR Ver.", "Unit"),
            ("Suite feat. Pine, Live in London", "Unit", "Suite feat. Pine, Live in Paris", "Unit"),
            ("Suite (Part 1 - Remastered 2019)", "Unit", "Suite (Part 2 - Remastered 2019)", "Unit"),
            ("夜曲 (Part One)", "Unit", "夜曲 (Part Two)", "Unit"),
            ("夜曲 (Pt. XIII)", "Unit", "夜曲 (Pt. XIV)", "Unit"),
            ("Suite (上部)", "Unit", "Suite (下部)", "Unit"),
            ("Suite (前編)", "Unit", "Suite (後編)", "Unit"),
            ("夜曲 (Part 1 Acoustic Version)", "Unit", "夜曲 (Part 2 Acoustic Version)", "Unit"),
            ("Night", "Orchestra (London feat. Moss)", "Night", "Orchestra (Paris feat. Moss)"),
            ("Track", "Unit (London, feat. Pine)", "Track", "Unit (Paris, feat. Pine)"),
            ("雨", "乐团（上海，feat. 林）", "雨", "乐团（北京，feat. 林）"),
            ("Light", "Orchestra (London) & Orchestra (Rome)", "Light", "Orchestra (Paris) & Orchestra (Rome)"),
            ("Light", "Atlas (LA)", "Light", "Atlas (NY)"),
            ("Light", "Muse (US)", "Light", "Muse (UK)"),
            ("Light", "(N)Nova (East)", "Light", "(N)Nova (West)"),
            ("Light", "Unit feat. Анна", "Light", "Unit feat. Ирина"),
            ("Light", "Unit feat. آمال", "Light", "Unit feat. نور"),
            ("Light", "Unit feat. แก้ว", "Light", "Unit feat. พลอย"),
            ("Light", "Unit feat. Έλλη", "Light", "Unit feat. Μαρία"),
            ("Light", "Unit feat. Жан, 张三", "Light", "Unit feat. Иван, 李四"),
            ("Light (feat. Анна)", "Unit", "Light (feat. Ирина)", "Unit"),
        ]

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LyrisR5Bare-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for (idx, item) in barePairs.enumerated() {
            let (titleA, artistA, titleB, artistB) = item
            XCTAssertFalse(
                MusicLibraryMatcher.isSamePlayingSong(
                    persistentID: "ST", title: titleA, artist: artistA, duration: 180,
                    asPersistentID: "ST", title: titleB, artist: artistB, duration: 180
                ),
                "Pair \(idx) must not match as same playing song: \(titleA) / \(artistA)"
            )
            let store = LyricsStore(rootDirectory: root.appendingPathComponent("p\(idx)", isDirectory: true))
            let trackA = Track(id: "music:a\(idx)", title: titleA, artist: artistA, album: "Lake", duration: 180)
            let trackB = Track(id: "music:b\(idx)", title: titleB, artist: artistB, album: "Lake", duration: 180)
            try await store.saveManualLyrics("[00:01]A-\(idx)\n", for: trackA.editionStorageKey, title: trackA.title, artist: trackA.artist)
            let readB = await store.manualDocument(for: trackB)
            XCTAssertNil(readB, "Pair \(idx) B must not claim A's manual lyrics")
        }

        // Title-only queue fallback must also reject same-script non-Latin guests when artist is empty.
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("Light (feat. Ирина)", forTitle: "Light (feat. Анна)"))
        XCTAssertFalse(MusicLibraryMatcher.isTitleCandidate("Light (feat. آمال)", forTitle: "Light (feat. نور)"))
        // Equivalent guest placement with bare chapter stays compatible.
        XCTAssertEqual(
            TextNormalizer.strictManualTitleKey("Suite feat. Pine, Part 1"),
            TextNormalizer.strictManualTitleKey("Suite (Part 1)")
        )
    }

    func testUnicodeNFCAndNFDTitleGuestsRoundTripCleanly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LyrisR5Unicode-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for guest in ["カズ", "がく", "민수", "가온", "آمال", "أمل", "إيمان"] {
            let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let store = LyricsStore(rootDirectory: dir)
            let nfcTitle = "Light (feat. \(guest))".precomposedStringWithCanonicalMapping
            let track = Track(id: "music:u", title: nfcTitle, artist: "Unit", album: "Lake", duration: 180)

            try await store.saveManualLyrics("[00:01]First\n", for: track.editionStorageKey, title: track.title, artist: track.artist)
            let live = await store.manualDocument(for: track)
            XCTAssertEqual(live?.lines.first?.text, "First", "Live read failed for \(guest)")
            XCTAssertTrue(live?.canRemoveManualLyrics == true, "Missing receipt for \(guest)")

            let reopened = LyricsStore(rootDirectory: dir)
            let afterReopen = await reopened.manualDocument(for: track)
            XCTAssertEqual(afterReopen?.lines.first?.text, "First", "Reopen read failed for \(guest)")
            XCTAssertTrue(afterReopen?.canRemoveManualLyrics == true, "Reopen receipt missing for \(guest)")

            try await reopened.saveManualLyrics("[00:01]Second\n", for: track.editionStorageKey, title: track.title, artist: track.artist)
            let replaced = await reopened.manualDocument(for: track)
            XCTAssertEqual(replaced?.lines.first?.text, "Second", "Second save failed for \(guest)")
        }
    }

    func testLegacyPreMetadataCacheHonorsVisibleChaptersAndArtistDisambiguators() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LyrisR5Rev5-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let cases: [(String, String, String, String)] = [
            ("Suite (Part 1)", "Unit", "Suite (Part 2)", "Unit"),
            ("Suite", "Unit (London)", "Suite", "Unit (Paris)"),
            ("序曲（上篇）", "Unit", "序曲（下篇）", "Unit"),
            ("Suite feat. Pine, Part 1", "Unit", "Suite feat. Pine, Part 2", "Unit"),
        ]
        for (idx, item) in cases.enumerated() {
            let dir = root.appendingPathComponent("rev5_\(idx)", isDirectory: true)
            let cacheDir = dir.appendingPathComponent("Cache", isDirectory: true)
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

            let trackA = Track(id: "music:a", title: item.0, artist: item.1, album: "Lake", duration: 180)
            let trackB = Track(id: "music:b", title: item.2, artist: item.3, album: "Lake", duration: 180)
            // Seed a pre-metadata rev5 JSON with NO `title`/`artist` fields inside JSON,
            // only the readable filename carrying A's chapter / artist disambiguator.
            let oldName = StoredFileName.make(title: trackA.title, artist: trackA.artist, tags: [], key: trackA.editionStorageKey, extension: "json")
            let oldURL = cacheDir.appendingPathComponent(oldName)
            let docBytes = try JSONEncoder().encode(LRCParser.parse("[00:01]LegacyA-\(idx)", source: "LRCLIB"))
            let docObj = try JSONSerialization.jsonObject(with: docBytes)
            let payload: [String: Any] = [
                "key": trackA.editionStorageKey,
                "storedAt": "2026-01-01T00:00:00Z",
                "lookupRevision": 5,
                "document": docObj,
            ]
            let oldBytes = try JSONSerialization.data(withJSONObject: payload)
            try oldBytes.write(to: oldURL)

            let store = LyricsStore(rootDirectory: dir)
            let hitA = await store.cachedEntry(
                for: trackA.editionStorageKey, legacyBaseKey: nil,
                expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: trackA.title),
                sourceTitle: trackA.title, sourceArtist: trackA.artist
            )
            if case .document(let docA) = hitA {
                XCTAssertEqual(docA.lines.first?.text, "LegacyA-\(idx)")
            } else {
                XCTFail("Owner A must still read its readable rev5 cache (case \(idx))")
            }

            let hitB = await store.cachedEntry(
                for: trackB.editionStorageKey, legacyBaseKey: nil,
                expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: trackB.title),
                sourceTitle: trackB.title, sourceArtist: trackB.artist
            )
            XCTAssertNil(hitB, "Different recording B must not read A's rev5 cache (case \(idx))")

            // Refreshing B must NOT overwrite or remove A's original rev5 JSON on disk.
            let docB = LRCParser.parse("[00:01]FreshB-\(idx)", source: "LRCLIB")
            await store.storeProviderResult(.found(docB), for: trackB.editionStorageKey, title: trackB.title, artist: trackB.artist)
            XCTAssertEqual(try Data(contentsOf: oldURL), oldBytes, "Refreshing B must preserve A's original rev5 JSON bytes")
        }
    }

    func testCrossRegionCoverMultiTrackOrderIndependenceMissingArtworkAndSameScriptConflict() async throws {
        func row(_ id: Int, _ release: Int, _ title: String, _ artist: String, _ album: String, _ ms: Int, _ art: String?) -> String {
            let artField = art.map { #","artworkUrl100":"\#($0)""# } ?? ""
            return #"{"kind":"song","trackId":\#(id),"artistId":301,"collectionId":\#(release),"trackName":"\#(title)","artistName":"\#(artist)","collectionName":"\#(album)","trackTimeMillis":\#(ms)\#(artField)}"#
        }
        let target = Track(id: "music:r", title: "Breeze", artist: "林", album: "Lake", duration: 180)
        let a0 = row(101, 201, "雨", "林", "湖", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg")
        let a1 = row(102, 201, "风", "林", "湖", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg")
        let b0 = row(103, 202, "云", "林", "湖", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg")
        let b1 = row(104, 202, "风", "林", "湖", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg")
        let lookups: [String: String] = [
            "lookup/us/101": #"{"results":[\#(row(101, 201, "Rain", "Lin", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))]}"#,
            "lookup/us/102": #"{"results":[\#(row(102, 201, "Breeze", "Lin", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))]}"#,
            "lookup/us/103": #"{"results":[\#(row(103, 202, "Clouds", "Lin", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg"))]}"#,
            "lookup/us/104": #"{"results":[\#(row(104, 202, "Breeze", "Lin", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg"))]}"#,
        ]

        // X02 & X07: Two releases each with a matching and non-matching track must stay ambiguous regardless of order.
        for order in [[a0, b1, a1, b0], [a1, b0, a0, b1]] {
            var pages = lookups
            pages["search/tw/-"] = #"{"results":[\#(order.joined(separator: ","))]}"#
            let resolver = ITunesAliasResolver(client: RouteClient(pages), pacer: RequestPacer(limit: 100, window: 1), userAgent: "Tests")
            let url = try await resolver.verifiedArtworkURL(for: target, side: 600)
            XCTAssertNil(url, "Unruled-out competing release must fail closed as ambiguous")
        }

        // I01: Two matching releases where one lacks artwork must still fail closed as ambiguous.
        let noArtLocal = row(102, 201, "风", "林", "湖", 180_000, nil)
        let noArtUS = row(102, 201, "Breeze", "Lin", "Lake", 180_000, nil)
        let imgPages: [String: String] = [
            "search/tw/-": #"{"results":[\#(noArtLocal),\#(b1)]}"#,
            "lookup/us/102": #"{"results":[\#(noArtUS)]}"#,
            "lookup/us/104": lookups["lookup/us/104"]!,
        ]
        let imgResolver = ITunesAliasResolver(client: RouteClient(imgPages), pacer: RequestPacer(limit: 100, window: 1), userAgent: "Tests")
        let imgURL = try await imgResolver.verifiedArtworkURL(for: target, side: 600)
        XCTAssertNil(imgURL)

        // X30/X31: Literal-album non-matching track (Rain) must not block unique translated-album match (Breeze).
        let literalRain = row(101, 201, "雨", "林", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg")
        for order in [[literalRain, b1], [b1, literalRain]] {
            var pages = lookups
            pages["search/tw/-"] = #"{"results":[\#(order.joined(separator: ","))]}"#
            let resolver = ITunesAliasResolver(client: RouteClient(pages), pacer: RequestPacer(limit: 100, window: 1), userAgent: "Tests")
            let url = try await resolver.verifiedArtworkURL(for: target, side: 600)
            XCTAssertEqual(url?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/b/600x600bb.jpg")
        }

        // X34/X35: Same-script conflicting branch disambiguators across storefronts must reject.
        let orchTrack = Track(id: "music:o", title: "Breeze", artist: "乐团（伦敦）", album: "Lake", duration: 180)
        let conflictPages: [String: String] = [
            "search/tw/-": #"{"results":[\#(row(102, 201, "风", "乐团（巴黎）", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))]}"#,
            "lookup/us/102": #"{"results":[\#(row(102, 201, "Breeze", "乐团（伦敦）", "Lake", 180_000, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"))]}"#,
        ]
        let orchResolver = ITunesAliasResolver(client: RouteClient(conflictPages), pacer: RequestPacer(limit: 100, window: 1), userAgent: "Tests")
        let orchURL = try await orchResolver.verifiedArtworkURL(for: orchTrack, side: 600)
        XCTAssertNil(orchURL)
    }

    func testLyricAlignmentRejectsPrefixOnlyDuplicateVoteAndResolvesRealFourthTail() {
        func makeDoc(_ lines: [String], _ times: [Double], _ source: String) -> LyricsDocument {
            let lrc = zip(lines, times).map { String(format: "[00:%05.2f]%@", $0.1, $0.0) }.joined(separator: "\n")
            return LRCParser.parse(lrc, source: source)
        }
        let a4 = "Verify the tool cabinet number four"
        let a5 = "Verify the tool cabinet number five"
        let b = "Mark the west gate"
        let c = "Inspect the bronze seal"
        let times6 = [10.0, 14.0, 18.0, 22.0, 26.0, 30.0]

        // T02/T03/T05: Hearing the same suffix twice cannot manufacture two anchors.
        let pairDoc = makeDoc([a4, a5], [10, 14], "four-five")
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [pairDoc], runs: [[[LyricAlignment.Heard(a4, at: 13), LyricAlignment.Heard(a4, at: 17)]]]), .noMatch)
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [pairDoc], runs: [[[LyricAlignment.Heard(a5, at: 13), LyricAlignment.Heard(a5, at: 17)]]]), .noMatch)

        // T12/T13: 20-letter exact length phrases cannot split into 20 vs 19 char heard slices.
        let shortA = "Inspect the blue crate A"
        let shortB = "Inspect the blue crate B"
        let shortDoc = makeDoc([shortA, shortB], [10, 14], "short")
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [shortDoc], runs: [[[LyricAlignment.Heard(shortA, at: 13), LyricAlignment.Heard(shortA, at: 17)]]]), .noMatch)
        if case .matched(let sel) = LyricAlignment.evaluateRanked(in: [shortDoc], runs: [[[LyricAlignment.Heard(shortA, at: 13), LyricAlignment.Heard(shortB, at: 17)]]]) {
            XCTAssertEqual(sel.suggestion.matchedLines, 2)
        } else {
            XCTFail("Distinct 20-char tails must align")
        }

        // M04/M06/M10: Repeated ABCABC vs ABCA' — hearing ABCA must reject, hearing ABCA' must select ABCA'.
        let repeated = makeDoc([a4, b, c, a4, b, c], times6, "ABCABC")
        let withFive = makeDoc([a4, b, c, a5], Array(times6.prefix(4)), "ABCA5")
        let heardABCA = [LyricAlignment.Heard(a4, at: 13), LyricAlignment.Heard(b, at: 17), LyricAlignment.Heard(c, at: 21), LyricAlignment.Heard(a4, at: 25)]
        let heardABCA5 = [LyricAlignment.Heard(a4, at: 13), LyricAlignment.Heard(b, at: 17), LyricAlignment.Heard(c, at: 21), LyricAlignment.Heard(a5, at: 25)]
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [repeated, withFive], runs: [[heardABCA]]), .noMatch)
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [withFive, repeated], runs: [[heardABCA]]), .noMatch)
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [repeated], runs: [[heardABCA5]]), .noMatch)
        if case .matched(let sel) = LyricAlignment.evaluateRanked(in: [repeated, withFive], runs: [[heardABCA5]]) {
            XCTAssertEqual(sel.index, 1)
            XCTAssertEqual(sel.suggestion.matchedLines, 4)
        } else {
            XCTFail("Real distinct fourth tail ABCA5 must beat repeated ABCABC")
        }

        // Truncated second repetition at the end of a 20s capture must not count unverified prefix chars as distinct.
        let truncDoc = makeDoc(["Counting the stars one one", "Counting the stars two two"], [10, 14], "trunc")
        let truncHeard = [
            LyricAlignment.Heard("Countang the stars one one", at: 13),
            LyricAlignment.Heard("Counting thes", at: 17),
        ]
        XCTAssertEqual(LyricAlignment.evaluateRanked(in: [truncDoc], runs: [[truncHeard]]), .noMatch)
    }

    func testAuditRegressionsLinuxFallbackOneSidedGuestsAliasesAndLiveVenueSubtitles() {
        // Linux Traditional->Simplified fallback table must stay equal length and include chapter characters.
        XCTAssertEqual(
            TextNormalizer.fallbackTraditionalCharacters.count,
            TextNormalizer.fallbackSimplifiedCharacters.count
        )
        let fallbackMap = Dictionary(
            zip(TextNormalizer.fallbackTraditionalCharacters, TextNormalizer.fallbackSimplifiedCharacters),
            uniquingKeysWith: { first, _ in first }
        )
        for (trad, simp) in [("編", "编"), ("後", "后"), ("節", "节"), ("貳", "贰"), ("參", "参"), ("陸", "陆")] as [(Character, Character)] {
            XCTAssertEqual(fallbackMap[trad], simp, "Linux fallback table missing \(trad)->\(simp)")
        }

        // One-sided empty artist must still reject conflicting title guests while keeping reversed co-billing.
        XCTAssertTrue(TextNormalizer.hasConflictingAliasGuests(
            title: "Light (feat. Pine)", artist: "",
            otherTitle: "Light (feat. Moss)", otherArtist: "Unit"
        ))
        XCTAssertFalse(TextNormalizer.hasConflictingAliasGuests(
            title: "Light (feat. Pine)", artist: "",
            otherTitle: "Light", otherArtist: "Pine, Unit"
        ))
        XCTAssertFalse(TextNormalizer.hasConflictingAliasGuests(
            title: "Light (feat. Pine)", artist: "",
            otherTitle: "Light (feat. Pine)", otherArtist: "Unit"
        ))

        // Comma-delimited Live venue/year continuation must not trigger false subtitle conflict.
        XCTAssertFalse(TextNormalizer.hasConflictingTitleSubtitle(
            "Overture (Live, Tokyo, 2024)",
            "Overture (Live, Tokyo 2024)"
        ))
        XCTAssertFalse(TextNormalizer.hasConflictingTitleSubtitle(
            "Overture (Part 1, Live, Tokyo)",
            "Overture (Live in Tokyo, Part 1)"
        ))
        XCTAssertTrue(TextNormalizer.hasConflictingTitleSubtitle(
            "Overture (Part 1, Live, Tokyo)",
            "Overture (Part 2, Live, Tokyo)"
        ))

        // Alias & cover matcher must block cross-chapter and cross-disambiguator songs.
        let part1 = Track(id: "music:p1", title: "Suite (Part 1)", artist: "Unit", album: "Works", duration: 200)
        let part2Song = ITunesAliasResolver.Song(
            id: 1, title: "Suite (Part 2)", artist: "Unit", album: "Works", duration: 200,
            artwork: URL(string: "https://is1-ssl.mzstatic.com/image/thumb/p2/100x100bb.jpg")
        )
        XCTAssertFalse(ITunesAliasResolver.isCompatibleAlias(part2Song, for: part1))
        XCTAssertNil(ITunesAliasResolver.match(part1, among: [part2Song]))

        let london = Track(id: "music:lon", title: "Wind", artist: "Orchestra (London)", album: "Air", duration: 200)
        let parisSong = ITunesAliasResolver.Song(
            id: 2, title: "Wind", artist: "Orchestra (Paris)", album: "Air", duration: 200,
            artwork: URL(string: "https://is1-ssl.mzstatic.com/image/thumb/pa/100x100bb.jpg")
        )
        XCTAssertFalse(ITunesAliasResolver.isCompatibleAlias(parisSong, for: london))
        XCTAssertNil(ITunesAliasResolver.match(london, among: [parisSong]))
        XCTAssertNil(ITunesAliasResolver.cover(for: london, among: [parisSong]))
    }
}

private actor CallCounter {
    private var count = 0
    func increment() -> Int {
        count += 1
        return count
    }
}

private actor CountingProvider: LyricsProvider {
    private(set) var calls = 0
    func lyrics(for track: Track) async throws -> LyricsLookupResult {
        calls += 1
        return .found(LRCParser.parse("[00:01]FromProvider", source: "Mock"))
    }
}

private actor RouteClient: HTTPClient {
    let pages: [String: String]
    private(set) var routes: [String] = []
    init(_ pages: [String: String]) { self.pages = pages }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let q = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let country = q.first { $0.name == "country" }?.value ?? "-"
        let tid = q.first { $0.name == "id" }?.value ?? "-"
        let key = "\(request.url.lastPathComponent)/\(country)/\(tid)"
        routes.append(key)
        return HTTPResponse(status: 200, data: Data((pages[key] ?? "{\"results\":[]}").utf8))
    }
}

private actor SequentialClient: HTTPClient {
    let pages: [String]
    private var index = 0
    init(_ pages: [String]) { self.pages = pages }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = index < pages.count ? pages[index] : "{\"results\":[]}"
        index += 1
        return HTTPResponse(status: 200, data: Data(body.utf8))
    }
}
