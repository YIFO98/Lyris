import Foundation
import XCTest
@testable import LyrisKit

final class ManualSearchFallbackTests: XCTestCase {
    private let track = Track(
        id: "local", title: "Love Is Gone", artist: "Reza Darmawangsa", album: "Private album", duration: 264
    )
    private let suggestion = "Love Is Gone Reza Darmawangsa"

    private actor Catalogue: HTTPClient {
        private var replies: [Result<String, URLError>]
        private(set) var requests: [HTTPRequest] = []

        init(_ replies: Result<String, URLError>...) {
            self.replies = replies
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            requests.append(request)
            guard !replies.isEmpty else { throw LyricsProviderError.invalidResponse }
            return try HTTPResponse(status: 200, data: Data(replies.removeFirst().get().utf8))
        }
    }

    private func search(_ text: String, for target: Track?, in catalogue: Catalogue) async throws -> ManualLyricsSearch.ResultPage {
        let provider = LRCLIBProvider(client: catalogue, userAgent: "LyrisTests")
        return try await ManualLyricsSearch.search(text, for: target) { try await provider.hits(matching: $0) }
    }

    private func hit(
        _ id: Int, title: String = "Love Is Gone", artist: String = "Reza Darmawangsa",
        duration: Double? = 264, lrc: String = "[00:02]Sample"
    ) -> LyricsSearchHit {
        LyricsSearchHit(id: id, title: title, artist: artist, album: "", duration: duration, isSynced: true, lrc: lrc)
    }

    func testOnlyTwoFreeTextRequestsAndBothCoverTimelinesRemainSelectable() async throws {
        let catalogue = Catalogue(.success("""
        [{"id":1,"trackName":"Love Is Gone","artistName":"Reza Darmawangsa","duration":264,"syncedLyrics":"Untimed"}]
        """), .success("""
        [
          {"id":2,"trackName":"Love Is Gone","artistName":"Other","duration":256,"syncedLyrics":"[00:02]Sample"},
          {"id":3,"trackName":"Love Is Gone","artistName":"Another","duration":263,"syncedLyrics":"[00:03]Sample"},
          {"id":1,"trackName":"Love Is Gone","artistName":"Reza Darmawangsa","duration":264,"syncedLyrics":"Untimed"}
        ]
        """))
        XCTAssertEqual(ManualLyricsSearch.suggestedQuery(for: track), suggestion)
        let page = try await search(suggestion, for: track, in: catalogue)
        XCTAssertTrue(page.usedTitleOnly)
        XCTAssertFalse(page.fallbackFailed)
        XCTAssertEqual(page.hits.map(\.id), [3, 2, 1])
        XCTAssertEqual(page.hits.map(\.isSynced), [true, true, false])
        XCTAssertEqual(page.hits.last?.lrc, "Untimed")
        let requests = await catalogue.requests
        XCTAssertEqual(requests.map(\.url.path), ["/api/search", "/api/search"])
        XCTAssertEqual(requests.map { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems },
                       [[URLQueryItem(name: "q", value: suggestion)], [URLQueryItem(name: "q", value: track.title)]])
    }

    func testTrustedTimedResultStopsSearchAndRanksAheadOfCloserCovers() async throws {
        let catalogue = Catalogue(.success("""
        [
          {"id":1,"trackName":"Love Is Gone","artistName":"Other","duration":264,"syncedLyrics":"[00:02]Sample"},
          {"id":2,"trackName":"Love Is Gone","artistName":"Reza Darmawangsa","duration":260,"syncedLyrics":"[00:02]Sample"}
        ]
        """))
        let page = try await search(suggestion, for: track, in: catalogue)
        XCTAssertFalse(page.usedTitleOnly)
        XCTAssertFalse(page.fallbackFailed)
        XCTAssertEqual(page.hits.map(\.id), [2, 1])
        let requests = await catalogue.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testEmptyFirstPageBroadensButEditedQueriesNeverExpand() async throws {
        let empty = Catalogue(.success("[]"), .success("[]"))
        let page = try await search(suggestion, for: track, in: empty)
        XCTAssertTrue(page.usedTitleOnly)
        XCTAssertFalse(page.fallbackFailed)
        XCTAssertTrue(page.hits.isEmpty)

        var artistOnly = track
        artistOnly.title = ""
        var titleOnly = track
        titleOnly.artist = ""
        let cases: [(String, Track?)] = [
            ("custom words", track), (track.title, track), (suggestion.lowercased(), track),
            (" \(suggestion) ", track), (suggestion, nil), (track.artist, artistOnly), (track.title, titleOnly)
        ]
        for (text, target) in cases {
            let catalogue = Catalogue(.success("[]"))
            let page = try await search(text, for: target, in: catalogue)
            XCTAssertFalse(page.usedTitleOnly)
            let requests = await catalogue.requests
            let queries = requests.compactMap { URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems }
            XCTAssertEqual(queries, [[URLQueryItem(name: "q", value: text.trimmingCharacters(in: .whitespaces))]])
        }
        let blank = Catalogue()
        _ = try await search(" \n ", for: track, in: blank)
        let requests = await blank.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testDifferentEditionArtistOrUnverifiedDurationDoesNotSuppressFallback() async throws {
        let alternatives = [
            hit(1, title: "Love Is Gone (Live)"), hit(2, title: "Love Is Gone (Remix)"),
            hit(3, title: "Love Is Gone Again"), hit(4, artist: "Reza"), hit(5, artist: ""),
            hit(6, duration: 256), hit(7, duration: nil), hit(8, artist: "Another")
        ]
        for candidate in alternatives {
            XCTAssertFalse(ManualLyricsSearch.matchesRecording(candidate, for: track))
        }
        let correct = hit(9, duration: 262)
        let page = try await ManualLyricsSearch.search(suggestion, for: track) { words in
            words == "Love Is Gone" ? [correct] : alternatives
        }
        XCTAssertTrue(page.usedTitleOnly)
        XCTAssertEqual(page.hits.first, correct)
        XCTAssertEqual(page.hits.count, alternatives.count + 1)
        var duet = track
        duet.title += " (feat. Alice)"
        XCTAssertFalse(ManualLyricsSearch.matchesRecording(hit(10, title: "Love Is Gone (feat. Bob)"), for: duet))
        XCTAssertTrue(ManualLyricsSearch.matchesRecording(hit(11, artist: "Alice & Reza Darmawangsa"), for: duet))
    }

    func testUnknownLengthKeepsMatchingArtistFirstWhileOfferingOtherOptions() async throws {
        let unknown = hit(1, duration: nil)
        let other = hit(2, artist: "Another")
        let page = try await ManualLyricsSearch.search(suggestion, for: track) { words in
            words == "Love Is Gone" ? [other] : [unknown]
        }
        XCTAssertTrue(page.usedTitleOnly)
        XCTAssertEqual(page.hits, [unknown, other])
    }

    func testPageLocalIDsAndCrossSourceCollisionsKeepDifferentDrafts() {
        let first = hit(-1)
        let duplicate = hit(-2)
        let otherTiming = hit(-1, lrc: "[00:03]Sample")
        var otherSource = first
        otherSource.source = "Supplemental"
        let hits = ManualLyricsSearch.ranked([first, duplicate, otherTiming, otherSource, first], for: track)
        XCTAssertEqual(hits, [first, otherTiming, otherSource])
    }

    func testSameSingerWithEightSecondGapPrecedesCloserNamesakeButStillNeedsReview() {
        let near = hit(1, artist: "Unrelated", duration: 263)
        let same = hit(2, duration: 256)
        XCTAssertEqual(ManualLyricsSearch.ranked([near, same], for: track), [same, near])
        XCTAssertFalse(ManualLyricsSearch.matchesRecording(same, for: track))
    }

    func testEmptyStampsAreNotTimedLyrics() throws {
        let record = LRCLIBProvider.Record(plainLyrics: "Words", syncedLyrics: "[00:00]\n[00:03]")
        let hit = try XCTUnwrap(LyricsSearchHit(record: record, fallbackID: -1))
        XCTAssertFalse(hit.isSynced)
        XCTAssertEqual(hit.lrc, "Words")
        XCTAssertNil(LyricsSearchHit(record: .init(syncedLyrics: "[00:03]"), fallbackID: -2))
    }

    func testMusicSymbolsAloneDoNotSuppressThePlainVersionOrTitleRetry() throws {
        let record = LRCLIBProvider.Record(plainLyrics: "Test phrase", syncedLyrics: "[00:01]♪\n[00:05]♫")
        let item = try XCTUnwrap(LyricsSearchHit(record: record, fallbackID: -1))
        XCTAssertFalse(item.isSynced)
        XCTAssertEqual(item.lrc, "Test phrase")
        var withWords = record
        withWords.syncedLyrics = "[00:01]♪\n[00:05]一句话"
        XCTAssertTrue(try XCTUnwrap(LyricsSearchHit(record: withWords, fallbackID: -2)).isSynced)
    }

    func testFirstFailureThrowsAndSecondFailurePreservesHits() async throws {
        let first = Catalogue(.failure(URLError(.timedOut)))
        do {
            _ = try await search(suggestion, for: track, in: first)
            XCTFail("First error was lost")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        }
        let firstRequests = await first.requests
        XCTAssertEqual(firstRequests.count, 1)

        let second = Catalogue(.success(#"[{"id":7,"plainLyrics":"Sample"}]"#), .failure(URLError(.timedOut)))
        let page = try await search(suggestion, for: track, in: second)
        XCTAssertEqual(page.hits.map(\.id), [7])
        XCTAssertTrue(page.usedTitleOnly)
        XCTAssertTrue(page.fallbackFailed)
    }

    func testTransportCancellationAtEitherStepNeverReturnsAPartialPage() async throws {
        let cancelled = URLError(.cancelled)
        let catalogues = [Catalogue(.failure(cancelled)), Catalogue(.success("[]"), .failure(cancelled))]
        for (index, catalogue) in catalogues.enumerated() {
            do {
                _ = try await search(suggestion, for: track, in: catalogue)
                XCTFail("Cancellation was swallowed")
            } catch is CancellationError {}
            let requests = await catalogue.requests
            XCTAssertEqual(requests.count, index + 1)
        }
    }

    func testTaskCancellationBetweenRequestsEvenIfLookupIgnoresCancellation() async throws {
        let started = expectation(description: "First request started")
        let task = Task { [suggestion, track] in
            try await ManualLyricsSearch.search(suggestion, for: track) { words in
                XCTAssertNotEqual(words, "Love Is Gone")
                started.fulfill()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                return []
            }
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled task returned results")
        } catch is CancellationError {}
    }

    func testAlreadyCancelledSearchMakesNoRequests() async throws {
        let catalogue = Catalogue()
        let service = LRCLIBProvider(client: catalogue, userAgent: "LyrisTests")
        let task = Task { [suggestion, track] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            return try await ManualLyricsSearch.search(suggestion, for: track) { try await service.hits(matching: $0) }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled task returned results")
        } catch is CancellationError {}
        let requests = await catalogue.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testPlainTextDirectUseBlocksWrongArtistDistantDurationAndSyncedOverwrite() {
        let wrongArtistPlain = LyricsSearchHit(
            id: 101, title: "Love Is Gone", artist: "Different Artist", album: "",
            duration: 200, isSynced: false, lrc: "Plain lyrics line"
        )
        let distantPlain = LyricsSearchHit(
            id: 102, title: "Love Is Gone", artist: "Reza Darmawangsa", album: "",
            duration: 200, isSynced: false, lrc: "Plain lyrics line"
        )
        let unknownDurationPlain = LyricsSearchHit(
            id: 103, title: "Love Is Gone", artist: "Reza Darmawangsa", album: "",
            duration: nil, isSynced: false, lrc: "Plain lyrics line"
        )
        let wrongEditionPlain = LyricsSearchHit(
            id: 104, title: "Love Is Gone <Live>", artist: "Reza Darmawangsa", album: "",
            duration: 264, isSynced: false, lrc: "Plain lyrics line"
        )
        let matchingPlain = LyricsSearchHit(
            id: 105, title: "Love Is Gone", artist: "Reza Darmawangsa", album: "",
            duration: 263, isSynced: false, lrc: "Plain lyrics line"
        )
        for blocked in [wrongArtistPlain, distantPlain, unknownDurationPlain, wrongEditionPlain] {
            XCTAssertFalse(ManualLyricsSearch.matchesRecordingIdentity(blocked, for: track))
            XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(blocked, for: track, hasSyncedLyrics: false))
            XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(blocked, for: track, hasSyncedLyrics: true))
        }
        // Exact-identity plain text still requires review when the song already has synced lyrics.
        XCTAssertTrue(ManualLyricsSearch.matchesRecordingIdentity(matchingPlain, for: track))
        XCTAssertFalse(ManualLyricsSearch.matchesRecording(matchingPlain, for: track))
        XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(matchingPlain, for: track, hasSyncedLyrics: true))
        XCTAssertTrue(ManualLyricsSearch.allowsDirectUse(matchingPlain, for: track, hasSyncedLyrics: false))
    }

    func testAngleBracketEditionsRequireReviewWithoutBreakingOrdinaryTitlesOrFrozenKeys() {
        let baseTrack = Track(
            id: "local-ja", title: "残酷な天使のテーゼ", artist: "高橋洋子", album: "NEON GENESIS", duration: 245.866
        )
        let angleVariants: [(String, Set<String>)] = [
            ("残酷な天使のテーゼ<Director's Edit. Version>", ["ver:director"]),
            ("残酷な天使のテーゼ<Live>", ["live"]),
            ("残酷な天使のテーゼ＜Live＞", ["live"]),
            ("残酷な天使のテーゼ〈Live〉", ["live"]),
            ("残酷な天使のテーゼ<Acoustic>", ["acoustic"]),
            ("残酷な天使のテーゼ〈Acoustic〉", ["acoustic"]),
            ("残酷な天使のテーゼ<Remix>", ["remix"]),
            ("残酷な天使のテーゼ<Radio Edit>", ["short"]),
            ("残酷な天使のテーゼ<Ambivalence Mix>", ["mix:ambivalence"]),
            ("残酷な天使のテーゼ<Instrumental>", ["instrumental"]),
            ("残酷な天使のテーゼ<JP Ver.>", ["lang:ja"]),
            ("残酷な天使のテーゼ〈现场版〉", ["live"]),
            ("残酷な天使のテーゼ＜不插电＞", ["acoustic"]),
        ]
        for (variantTitle, expectedTags) in angleVariants {
            XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: variantTitle), expectedTags, variantTitle)
            let candidate = hit(200, title: variantTitle, artist: "高橋洋子", duration: 245)
            XCTAssertFalse(ManualLyricsSearch.matchesRecording(candidate, for: baseTrack), variantTitle)
            XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(candidate, for: baseTrack, hasSyncedLyrics: false), variantTitle)
            var sameEditionTrack = baseTrack
            sameEditionTrack.title = variantTitle
            XCTAssertTrue(ManualLyricsSearch.matchesRecording(candidate, for: sameEditionTrack), variantTitle)
        }

        // Ordinary angle-bracket symbols, hearts, inequalities, standalone titles and credits are never misparsed.
        for ordinary in ["I <3 You", "A < B > C", "<3", "Song <Part 1>", "<Live>", "残酷な天使のテーゼ<feat. Alpha>"] {
            XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: ordinary).isEmpty, ordinary)
        }

        // Frozen matchKey remains untouched for angle-bracket titles.
        XCTAssertEqual(
            TextNormalizer.matchKey("残酷な天使のテーゼ<Director's Edit. Version>"),
            "残酷な天使のテーゼdirectorseditversion"
        )
    }

    func testLegacyPreQualifierAngleBracketManualImportRemainsReadableAndIsolated() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyris-angle-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LyricsStore(rootDirectory: dir)
        let studio = Track(id: "s1", title: "残酷な天使のテーゼ", artist: "高橋洋子", album: "", duration: 246)
        let director = Track(id: "s2", title: "残酷な天使のテーゼ<Director's Edit. Version>", artist: "高橋洋子", album: "", duration: 245)

        // Simulate a pre-fix `credits3` manual file written under the bare `lyricsKey`
        // before `<Director's Edit. Version>` produced an `|ed:` edition suffix.
        let legacyKey = director.lyricsKey
        let legacyTag = "m1-" + StoredFileName.hash(of: ([legacyKey] + TextNormalizer.guestCreditKeys(title: director.title, artist: director.artist)).joined(separator: "\u{1F}"))
        let manualDir = dir.appendingPathComponent("Manual", isDirectory: true)
        try FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)
        let legacyName = StoredFileName.make(
            title: director.title,
            artist: director.artist,
            tags: [legacyTag, "credits2"],
            key: legacyKey,
            extension: "lrc"
        )
        let legacyURL = manualDir.appendingPathComponent(legacyName)
        let legacyBytes = Data("[00:01.00]Legacy Director Cut\n".utf8)
        try legacyBytes.write(to: legacyURL)

        // Director track recovers its old file read-only without mutating or deleting it.
        let recovered = await store.manualDocument(for: director)
        XCTAssertEqual(recovered?.lines.first?.text, "Legacy Director Cut")
        XCTAssertEqual(recovered?.canRemoveManualLyrics, false)

        // Studio track cannot read, overwrite, or delete the angle-bracket file.
        let studioRead = await store.manualDocument(for: studio)
        XCTAssertNil(studioRead)
        try await store.saveManualLyrics("[00:01.00]Studio Official\n", for: studio.editionStorageKey, title: studio.title, artist: studio.artist)
        XCTAssertEqual(try Data(contentsOf: legacyURL), legacyBytes)

        // And a regular `(Live)` track still must never read a studio `credits3` file.
        let live = Track(id: "s3", title: "残酷な天使のテーゼ (Live)", artist: "高橋洋子", album: "", duration: 246)
        let liveDoc = await store.manualDocument(for: live)
        XCTAssertNil(liveDoc)
    }

    func testPlainTextUnknownStateBlocksDirectUseAndStoreCASRejectsStaleOrigin() async throws {
        let matchingPlain = LyricsSearchHit(
            id: 301, title: "Love Is Gone", artist: "Reza Darmawangsa", album: "",
            duration: 264, isSynced: false, lrc: "Plain words"
        )
        XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(matchingPlain, for: track, existingLyrics: .unknown))
        XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(matchingPlain, for: track, existingLyrics: .synced))
        XCTAssertTrue(ManualLyricsSearch.allowsDirectUse(matchingPlain, for: track, existingLyrics: .noneOrUnsynced))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyris-cas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LyricsStore(rootDirectory: dir)
        try await store.saveManualLyrics("[00:01.00]Draft V1\n", for: track.editionStorageKey, title: track.title, artist: track.artist)
        let rawV1 = await store.manualDocument(for: track)
        let loadedV1 = try XCTUnwrap(rawV1)
        let originV1 = try XCTUnwrap(loadedV1.manualDraftOrigin)

        // Expected `.absent` fails when a manual draft exists on disk.
        do {
            try await store.saveManualLyrics("Plain", for: track.editionStorageKey, title: track.title, artist: track.artist, expectedExisting: .absent)
            XCTFail("Expected conflict when .absent sees an existing manual draft")
        } catch let error as LyricsStore.ManualSaveConflictError {
            XCTAssertEqual(error, .existingDraftChanged)
        }

        // Simulate external modification / newer save on disk (V2).
        try await store.saveManualLyrics("[00:01.00]Draft V2\n", for: track.editionStorageKey, title: track.title, artist: track.artist)
        let rawV2 = await store.manualDocument(for: track)
        let loadedV2 = try XCTUnwrap(rawV2)
        XCTAssertEqual(loadedV2.lines.first?.text, "Draft V2")

        // Stale confirmation bound to V1 must abort without overwriting V2.
        do {
            try await store.saveManualLyrics("Stale Plain", for: track.editionStorageKey, title: track.title, artist: track.artist, expectedExisting: .exact(originV1))
            XCTFail("Expected conflict for stale V1 origin")
        } catch let error as LyricsStore.ManualSaveConflictError {
            XCTAssertEqual(error, .existingDraftChanged)
        }
        let rawAfterConflict = await store.manualDocument(for: track)
        let afterConflict = try XCTUnwrap(rawAfterConflict)
        XCTAssertEqual(afterConflict.lines.first?.text, "Draft V2")

        // Matching V2 origin succeeds cleanly.
        let originV2 = try XCTUnwrap(loadedV2.manualDraftOrigin)
        try await store.saveManualLyrics("Confirmed Plain", for: track.editionStorageKey, title: track.title, artist: track.artist, expectedExisting: .exact(originV2))
        let rawFinal = await store.manualDocument(for: track)
        let finalDoc = try XCTUnwrap(rawFinal)
        XCTAssertEqual(finalDoc.lines.first?.text, "Confirmed Plain")
    }

    func testLongAndNestedAngleBracketsAndJapaneseKaraokeQualifiersAreIntercepted() {
        let baseTrack = Track(
            id: "local-ja2", title: "残酷な天使のテーゼ", artist: "高橋洋子", album: "NEON GENESIS", duration: 245.866
        )
        let blockedVariants = [
            // P1-02: 9+ words / >80 chars / nested same-kind angle brackets
            "残酷な天使のテーゼ<Live at the Royal Albert Hall in London 2024>",
            "残酷な天使のテーゼ〈Live at the Royal Albert Hall in London 2024〉",
            "残酷な天使のテーゼ＜Live at the Royal Albert Hall in London 2024＞",
            "残酷な天使のテーゼ<Live at the Royal Albert Hall in London During the Grand Autumn Anniversary Concert Tour 2024>",
            "残酷な天使のテーゼ<Live at <Tokyo>>",
            "残酷な天使のテーゼ<Live <Studio Mix>>",
            // P1-05: Japanese karaoke & compact offvocal in qualifier segments
            "残酷な天使のテーゼ(オリジナルカラオケ)",
            "残酷な天使のテーゼ（カラオケ）",
            "残酷な天使のテーゼ(オリジナル・カラオケ)",
            "残酷な天使のテーゼ(offvocal)",
            "残酷な天使のテーゼ<オリジナルカラオケ>",
            "残酷な天使のテーゼ - カラオケ",
        ]
        for variant in blockedVariants {
            XCTAssertFalse(MusicLibraryMatcher.recordingQualifiers(forTitle: variant).isEmpty, variant)
            let candidate = hit(400, title: variant, artist: "高橋洋子", duration: 245)
            XCTAssertFalse(ManualLyricsSearch.matchesRecording(candidate, for: baseTrack), variant)
            XCTAssertFalse(ManualLyricsSearch.allowsDirectUse(candidate, for: baseTrack, existingLyrics: .noneOrUnsynced), variant)
        }
        // Ordinary main titles containing カラオケ outside version qualifiers are NOT misclassified.
        XCTAssertFalse(TextNormalizer.hasInstrumentalMarker("カラオケ行こう"))
        XCTAssertFalse(TextNormalizer.hasInstrumentalMarker("カラオケ"))
        XCTAssertTrue(TextNormalizer.hasInstrumentalMarker("残酷な天使のテーゼ(オリジナルカラオケ)"))
        XCTAssertTrue(TextNormalizer.hasInstrumentalMarker("残酷な天使のテーゼ(offvocal)"))
    }

    func testLegacyAngleBracketManualsAndCompositeCachesPreventCrossEditionClaimAndPreserveOriginals() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyris-p02-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LyricsStore(rootDirectory: dir)
        let manualDir = dir.appendingPathComponent("Manual", isDirectory: true)
        try FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)

        func writePreUpgradeManual(title: String, artist: String, oldKey: String, truncatedTitle: Bool, truncatedArtist: Bool, body: String) throws -> URL {
            let guests = TextNormalizer.guestCreditKeys(title: title, artist: artist)
            let tag = "m1-" + StoredFileName.hash(of: ([oldKey] + guests).joined(separator: "\u{1F}"))
            var tags: [String] = []
            if truncatedTitle && !oldKey.contains("|ed:") { tags.append("orig") }
            tags.append(tag)
            tags.append(truncatedTitle || truncatedArtist ? "credits3" : "credits2")
            if truncatedTitle { tags.append("suffix") }
            let name = StoredFileName.make(title: title, artist: artist, tags: tags, key: oldKey, extension: "lrc")
            let url = manualDir.appendingPathComponent(name)
            try Data(body.utf8).write(to: url)
            return url
        }

        // 1. Short-artist credits2 (`Echo<Live>` vs `Echo Live`)
        let a2 = Track(id: "m:a2", title: "Echo<Live>", artist: "Studio Pair", album: "", duration: 245)
        let b2 = Track(id: "m:b2", title: "Echo Live", artist: "Studio Pair", album: "", duration: 245)
        let b2Near = Track(id: "m:b2n", title: "Echo Live", artist: "Studio Pair", album: "", duration: 247)
        let a2URL = try writePreUpgradeManual(title: a2.title, artist: a2.artist, oldKey: a2.lyricsKey, truncatedTitle: false, truncatedArtist: false, body: "[00:01.00]A2_LIVE\n")

        // A recovers read-only; B (exact and +2s) gets nil and saving B leaves A untouched.
        let rawRecA2 = await store.manualDocument(for: a2)
        let recA2 = try XCTUnwrap(rawRecA2)
        XCTAssertEqual(recA2.lines.first?.text, "A2_LIVE")
        XCTAssertFalse(recA2.canRemoveManualLyrics)
        let readB2 = await store.manualDocument(for: b2)
        XCTAssertNil(readB2)
        let readB2Near = await store.manualDocument(for: b2Near)
        XCTAssertNil(readB2Near)
        try await store.saveManualLyrics("[00:01.00]B2_STUDIO\n", for: b2.editionStorageKey, title: b2.title, artist: b2.artist)
        XCTAssertEqual(try Data(contentsOf: a2URL), Data("[00:01.00]A2_LIVE\n".utf8))

        // 2. Partial-edition old key (`Echo<Live> (Remix)` under `|ed:remix` vs `Echo Live (Remix)`)
        let longArtist = "Synthetic Ensemble With A Deliberately Long Name"
        let a7 = Track(id: "m:a7", title: "Echo<Live> (Remix)", artist: longArtist, album: "", duration: 245)
        let b7 = Track(id: "m:b7", title: "Echo Live (Remix)", artist: longArtist, album: "", duration: 245)
        let a7OldKey = "\(a7.lyricsKey)|ed:remix"
        let a7URL = try writePreUpgradeManual(title: a7.title, artist: a7.artist, oldKey: a7OldKey, truncatedTitle: false, truncatedArtist: true, body: "[00:01.00]A7_LIVE_REMIX\n")

        let store2 = LyricsStore(rootDirectory: dir)
        let rawRecA7 = await store2.manualDocument(for: a7)
        let recA7 = try XCTUnwrap(rawRecA7)
        XCTAssertEqual(recA7.lines.first?.text, "A7_LIVE_REMIX")
        XCTAssertFalse(recA7.canRemoveManualLyrics)
        let readB7 = await store2.manualDocument(for: b7)
        XCTAssertNil(readB7)
        try await store2.saveManualLyrics("[00:01.00]B7_REMIX\n", for: b7.editionStorageKey, title: b7.title, artist: b7.artist)
        XCTAssertEqual(try Data(contentsOf: a7URL), Data("[00:01.00]A7_LIVE_REMIX\n".utf8))

        // 3. Truncated pre-ed2 `credits3·suffix` (A10): neither A10 nor B10 claims/removes it; saving B10 preserves A10 bytes!
        let prefix55 = String(repeating: "风", count: 55)
        let a10 = Track(id: "m:a10", title: "\(prefix55)<Live>", artist: "团体", album: "", duration: 245)
        let b10 = Track(id: "m:b10", title: "\(prefix55) Live", artist: "团体", album: "", duration: 245)
        let a10URL = try writePreUpgradeManual(title: a10.title, artist: a10.artist, oldKey: a10.lyricsKey, truncatedTitle: true, truncatedArtist: false, body: "[00:01.00]A10_TRUNC\n")

        let store3 = LyricsStore(rootDirectory: dir)
        let readA10 = await store3.manualDocument(for: a10)
        XCTAssertNil(readA10)
        let readB10 = await store3.manualDocument(for: b10)
        XCTAssertNil(readB10)
        try await store3.saveManualLyrics("[00:01.00]B10_NEW\n", for: b10.editionStorageKey, title: b10.title, artist: b10.artist)
        XCTAssertEqual(try Data(contentsOf: a10URL), Data("[00:01.00]A10_TRUNC\n".utf8))
        let rawB10After = await store3.manualDocument(for: b10)
        let readB10After = try XCTUnwrap(rawB10After)
        XCTAssertEqual(readB10After.lines.first?.text, "B10_NEW")
        XCTAssertTrue(readB10After.canRemoveManualLyrics)

        // 4. P1-03: Old composite provider cache (`Echo<Live> (Remix)` written under `|ed:remix`) must NOT supply `Echo Live (Remix)`!
        let a7Doc = LRCParser.parse("[00:01.00]CACHED_A7\n", source: "LRCLIB")
        await store3.storeProviderResult(.found(a7Doc), for: a7OldKey, title: a7.title, artist: a7.artist)
        let b7Cached = await store3.cachedEntry(
            for: b7.editionStorageKey,
            legacyBaseKey: b7.lyricsKey,
            expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: b7.title),
            sourceTitle: b7.title,
            sourceArtist: b7.artist
        )
        XCTAssertNil(b7Cached)
    }

    func testTieInsAndCreditsAreNotInstrumentalWhileVariantsAndLongAnglesAreIntercepted() {
        // P0-B1 (G01–G16 / N01–N15): Media tie-ins and performer/producer credits must NOT trigger instrumental.
        let nonInstrumental = [
            "Echo (映画「カラオケに行こう」主題歌)",
            "Echo (from カラオケ行こう)",
            "Echo (feat. カラオケ少年)",
            "Echo (feat. Offvocal)",
            "Echo (prod. オフボーカルP)",
            "Echo (with カラオケ部)",
            "Echo [映画「カラオケ」より]",
            "Echo - From カラオケ行こう",
            "Echo (配信番組「カラオケに行こう」テーマ曲)",
            "Echo（映画『カラオケ行こう』挿入歌）",
            "Echo (カラオケに行こう！ 主題歌)",
            "Echo (Instrumentalist)",
            "Echo (KaraokeClub)",
            "Echo (OffVocalist)",
        ]
        for title in nonInstrumental {
            XCTAssertFalse(TextNormalizer.hasInstrumentalMarker(title), "False positive instrumental on: \(title)")
            XCTAssertFalse(MusicLibraryMatcher.recordingQualifiers(forTitle: title).contains("instrumental"), title)
        }

        // P0-B1 (F01–F11 / K01–K20 / half-width katakana in angle brackets): ALL must trigger instrumental.
        let instrumentalVariants = [
            "Echo (Off\u{3000}Vocal)",
            "Echo (Off  Vocal)",
            "Echo (Off\u{2011}Vocal)",
            "Echo (Off\u{2013}Vocal)",
            "Echo (Off_Vocal)",
            "Echo (Off.Vocal)",
            "Echo (Ｏｆｆ Ｖｏｃａｌ)",
            "Echo (Ｏｆｆ－Ｖｏｃａｌ)",
            "Echo (オフ・ボーカル)",
            "Echo (オフ ボーカル)",
            "Echo (オフヴォーカル)",
            "Echo (オフ・ヴォーカル)",
            "Echo (インストルメンタル)",
            "Echo (インスト)",
            "Echo<ｵﾌﾎﾞｰｶﾙ>",
            "Echo〈ｵﾌﾎﾞｰｶﾙ〉",
            "Echo＜ｵﾌﾎﾞｰｶﾙ＞",
        ]
        for title in instrumentalVariants {
            XCTAssertTrue(TextNormalizer.hasInstrumentalMarker(title), "Missed instrumental variant: \(title)")
            XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: title).contains("instrumental"), title)
        }

        // P2-2: Explicit Live angle-bracket clauses beyond 32 words / 240 chars are still intercepted.
        let veryLong = "残酷な天使のテーゼ<Live at the Royal Albert Hall in London with the Northern Lights Chamber Orchestra and the New City Choir for the Annual Spring Charity Concert Series on the Final Sunday of May 2025>"
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: veryLong).contains("live"))
    }

    func testTruncatedSuffixEllipsisCollisionMiddleEraRecoveryAndLossyFilenameSelfRead() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyris-r3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let manualDir = dir.appendingPathComponent("Manual", isDirectory: true)
        try FileManager.default.createDirectory(at: manualDir, withIntermediateDirectories: true)

        // P0-B2 (E01): Pre-ed2 truncated `credits3·suffix` from `title59 + " (offvocal)"`
        // must NOT be claimed, removed, or overwritten by `title59 + "…"` (literal ellipsis).
        let stem59 = "The Other Side of the Moon at the End of the Winter Holiday"
        let e1A = Track(id: "e1a", title: stem59 + " (offvocal)", artist: "Studio Pair", album: "", duration: 245)
        let e1B = Track(id: "e1b", title: stem59 + "…", artist: "Studio Pair", album: "", duration: 245)
        let oldKey = e1A.lyricsKey
        let oldTag = "m1-" + StoredFileName.hash(of: oldKey)
        let oldFileName = StoredFileName.make(
            title: e1A.title, artist: e1A.artist,
            tags: ["orig", oldTag, "credits3", "suffix"],
            key: oldKey, extension: "lrc"
        )
        let oldURL = manualDir.appendingPathComponent(oldFileName)
        let oldBytes = Data("[00:02]E01_ORIGINAL\n".utf8)
        try oldBytes.write(to: oldURL)

        let store = LyricsStore(rootDirectory: dir)
        let e1BRead = await store.manualDocument(for: e1B)
        XCTAssertNil(e1BRead)
        try await store.saveManualLyrics("[00:02]E01_B_NEW\n", for: e1B.editionStorageKey, title: e1B.title, artist: e1B.artist, expectedExisting: .absent)
        XCTAssertEqual(try Data(contentsOf: oldURL), oldBytes)

        // P1-02 (J01): Middle-era `|ed:live` file for `Echo<Live> (offvocal)` recovers read-only for A, rejected by B (`Echo<Live>`).
        let j1A = Track(id: "j1a", title: "Echo<Live> (offvocal)", artist: "Studio Pair", album: "", duration: 245)
        let j1B = Track(id: "j1b", title: "Echo<Live>", artist: "Studio Pair", album: "", duration: 245)
        let midKey = "\(j1A.lyricsKey)|ed:live"
        let midTag = "m1-" + StoredFileName.hash(of: midKey)
        let midName = StoredFileName.make(title: j1A.title, artist: j1A.artist, tags: [midTag, "credits2"], key: midKey, extension: "lrc")
        try Data("[00:02]J01_MIDDLE\n".utf8).write(to: manualDir.appendingPathComponent(midName))

        let store2 = LyricsStore(rootDirectory: dir)
        let j1ARec = await store2.manualDocument(for: j1A)
        XCTAssertEqual(j1ARec?.lines.first?.text, "J01_MIDDLE")
        XCTAssertEqual(j1ARec?.canRemoveManualLyrics, false)
        let j1BRead = await store2.manualDocument(for: j1B)
        XCTAssertNil(j1BRead)

        // P1-02 (P01/P03/P04/P10 + F01/F02): Lossy-cleaned titles/artists must self-read as owned and resave without Cocoa 516.
        let trickyTracks = [
            Track(id: "p01", title: "...", artist: "Studio Pair", album: "", duration: 245),
            Track(id: "p03", title: ".", artist: "Studio Pair", album: "", duration: 245),
            Track(id: "p04", title: "///", artist: "Studio Pair", album: "", duration: 245),
            Track(id: "p10", title: "Song (Live)", artist: "...", album: "", duration: 245),
            Track(id: "f01", title: "Echo (Off\u{3000}Vocal)", artist: "Studio Pair", album: "", duration: 245),
            Track(id: "f02", title: "Echo (Off  Vocal)", artist: "Studio Pair", album: "", duration: 245),
        ]
        for t in trickyTracks {
            let sub = dir.appendingPathComponent("tricky-\(t.id)")
            let s = LyricsStore(rootDirectory: sub)
            try await s.saveManualLyrics("[00:01]V1_\(t.id)\n", for: t.editionStorageKey, title: t.title, artist: t.artist)
            let d1 = await s.manualDocument(for: t)
            let unwrapped1 = try XCTUnwrap(d1, "Failed to self-read \(t.id)")
            XCTAssertTrue(unwrapped1.canRemoveManualLyrics, "Should be owned for \(t.id)")
            let origin1 = try XCTUnwrap(unwrapped1.manualDraftOrigin)
            try await s.saveManualLyrics("[00:01]V2_\(t.id)\n", for: t.editionStorageKey, title: t.title, artist: t.artist, expectedExisting: .exact(origin1))
            let d2 = await s.manualDocument(for: t)
            XCTAssertEqual(d2?.lines.first?.text, "V2_\(t.id)")
        }
    }
}
