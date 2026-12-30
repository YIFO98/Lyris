import Foundation
import XCTest
@testable import LyrisKit

final class ManualOwnershipTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL {
        fm.temporaryDirectory.appendingPathComponent("ManualOwnership-" + UUID().uuidString, isDirectory: true)
    }

    private func track(_ artist: String = "Unit feat. Pine", _ seconds: Int = 182, title: String = "Signal") -> Track {
        Track(id: "fixture-\(artist)", title: title, artist: artist, album: "Test", duration: Double(seconds))
    }

    private func save(_ text: String, in db: LyricsStore, for song: Track) async throws {
        try await db.saveManualLyrics(text, for: song.editionStorageKey, title: song.title, artist: song.artist)
    }

    private func files(_ directory: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    func testSameSessionRemovalPreservesSemicolonsAndLiteralPercentEscapes() async throws {
        for song in [track("Unit", title: "Signal; Part 2"), track("Unit", title: "Signal (Live; Acoustic)"),
                     track("Unit; Guest"), track("Unit", title: "100% Signal%3B; Part 2")] {
            let folder = root
            defer { try? fm.removeItem(at: folder) }
            let db = LyricsStore(rootDirectory: folder)
            let text = "[00:01.00]own-semi\r\n"
            try await save(text, in: db, for: song)
            let shown = await db.manualDocument(for: song)
            let selected = try XCTUnwrap(shown)
            XCTAssertTrue(selected.canRemoveManualLyrics)
            let removed = await db.removeManualLyrics(for: song, displaying: selected)
            XCTAssertTrue(removed, "\(song.title) / \(song.artist)")
            let reopened = await LyricsStore(rootDirectory: folder).manualDocument(for: song)
            XCTAssertNil(reopened)
            guard removed else { continue }
            let backup = try XCTUnwrap(files(folder.appendingPathComponent("ManualBackups/Removed")).first)
            let archived = try XCTUnwrap(files(backup).first)
            XCTAssertEqual(archived.lastPathComponent, selected.manualOrigin?.file.lastPathComponent)
            XCTAssertEqual(try Data(contentsOf: archived), Data(text.utf8))
        }
    }

    func testSemicolonReceiptCannotRemoveChangedBytesOrAnotherPath() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder.appendingPathComponent("draft;"))
        let song = track("Unit", title: "Signal; Part 2")
        let text = "[00:01.00]same\r\n"
        try await save(text, in: db, for: song)
        let shown = await db.manualDocument(for: song)
        let selected = try XCTUnwrap(shown)
        let file = try XCTUnwrap(selected.manualOrigin?.file)
        // A second directory entry for the same inode is still a different path.
        let other = folder.appendingPathComponent("draft%3B")
        let destination = other.appendingPathComponent("Manual").appendingPathComponent(file.lastPathComponent)
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.linkItem(at: file, to: destination)
        let second = LyricsStore(rootDirectory: other)
        let otherCopy = await second.manualDocument(for: song)
        XCTAssertTrue(try XCTUnwrap(otherCopy).canRemoveManualLyrics)
        let wrongPath = await second.removeManualLyrics(for: song, displaying: selected)
        XCTAssertFalse(wrongPath)
        XCTAssertEqual(try Data(contentsOf: destination), Data(text.utf8))
        let edited = Data("[00:01.00]same\n".utf8)
        try edited.write(to: file, options: .atomic)
        let stale = await db.removeManualLyrics(for: song, displaying: selected)
        XCTAssertFalse(stale)
        XCTAssertEqual(try Data(contentsOf: file), edited)
    }

    func testEquivalentFileURLSpellingCanRemoveTheSameManualImport() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let song = track("Unit", title: "Signal%3B; Part 2")
        try await save("[00:01.00]draft", in: db, for: song)
        // Some Foundation versions already use the same spelling for both operations.
        let scanned = await LyricsStore(rootDirectory: folder).manualDocument(for: song)
        var selected = try XCTUnwrap(scanned)
        let receipt = try XCTUnwrap(selected.manualOrigin)
        let raw = receipt.file.absoluteString
        let (from, to) = raw.contains(";") ? (";", "%3B") : ("%3B", ";")
        let alternate = try XCTUnwrap(URL(string: raw.replacingOccurrences(of: from, with: to)))
        XCTAssertEqual(alternate.path, receipt.file.path)
        selected.manualOrigin = .init(file: alternate, key: receipt.key, bytes: receipt.bytes)
        let removed = await db.removeManualLyrics(for: song, displaying: selected)
        XCTAssertTrue(removed)
    }

    func testDifferentGuestCannotReadReplaceOrRemoveEvenAtNearbyDurations() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let a = track()
        let text = "[00:01.00]first\r\n"
        try await save(text, in: db, for: a)
        let before = try XCTUnwrap(files(folder.appendingPathComponent("Manual")).first)
        let first = await db.manualDocument(for: a)
        let selected = try XCTUnwrap(first)
        XCTAssertTrue(selected.canRemoveManualLyrics)
        for offset in -4...4 {
            let b = track("Unit feat. Moss", 182 + offset)
            if offset == 0 { XCTAssertEqual(a.lyricsKey, b.lyricsKey) }
            let other = await db.manualDocument(for: b)
            XCTAssertNil(other)
            let removed = await db.removeManualLyrics(for: b, displaying: selected)
            XCTAssertFalse(removed)
        }
        let b = track("Unit feat. Moss")
        try await save("[00:02.00]second", in: db, for: b)
        let reopened = LyricsStore(rootDirectory: folder)
        let direct = await reopened.manualDocument(for: b)
        let wrongFile = await reopened.removeManualLyrics(for: b, displaying: selected)
        XCTAssertFalse(wrongFile)
        let removed = await reopened.removeManualLyrics(for: b, displaying: try XCTUnwrap(direct))
        XCTAssertTrue(removed)
        let remaining = await LyricsStore(rootDirectory: folder).manualDocument(for: a)
        XCTAssertEqual(remaining?.lines.first?.text, "first")
        XCTAssertEqual(try Data(contentsOf: before), Data(text.utf8))
    }

    func testLongTitlesAndMultiGuestCopiesShareOnlyMatchingCredits() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let long = "序章 - " + String(repeating: "星", count: 55)
        let a = track("Unit", title: long + " (feat. Pine, Reed)")
        let b = track("Unit", title: long + " (feat. Moss, Reed)")
        let c = track("Unit feat. Reed, Pine", title: long)
        XCTAssertEqual(a.editionStorageKey, b.editionStorageKey)
        try await save("[00:01.00]pine", in: db, for: a)
        let other = await db.manualDocument(for: b)
        XCTAssertNil(other)
        let matching = await db.manualDocument(for: c)
        XCTAssertEqual(matching?.lines.first?.text, "pine")
        try await save("[00:01.00]moss", in: db, for: b)
        for (song, label) in [(a, "pine"), (b, "moss")] {
            let read = await LyricsStore(rootDirectory: folder).manualDocument(for: song)
            XCTAssertEqual(read?.lines.first?.text, label)
        }
    }

    func testNearbyDurationIsDisplayOnlyAndOriginalRemovalIsRecoverable() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let original = "[00:01.00]draft\r\n[00:02.00]原稿\r\n"
        try await save(original, in: db, for: track())
        for offset in [-3, -2, -1, 1, 2, 3] {
            let other = track("Unit feat. Pine", 182 + offset)
            let borrowed = await db.manualDocument(for: other)
            XCTAssertEqual(borrowed?.lines.first?.text, "draft")
            XCTAssertFalse(try XCTUnwrap(borrowed).canRemoveManualLyrics)
            let removed = await db.removeManualLyrics(for: other, displaying: try XCTUnwrap(borrowed))
            XCTAssertFalse(removed)
        }
        let direct = await db.manualDocument(for: track())
        let removed = await db.removeManualLyrics(for: track(), displaying: try XCTUnwrap(direct))
        XCTAssertTrue(removed)
        let backup = try XCTUnwrap(files(folder.appendingPathComponent("ManualBackups/Removed")).first)
        let recovered = try XCTUnwrap(files(backup).first)
        XCTAssertEqual(try Data(contentsOf: recovered), Data(original.utf8))
        let afterRestart = await LyricsStore(rootDirectory: folder).manualDocument(for: track())
        XCTAssertNil(afterRestart)
    }

    func testReplacedFileAndDecodedDocumentCannotAuthorizeRemoval() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let a = track()
        try await save("[00:01.00]first", in: db, for: a)
        let initial = await db.manualDocument(for: a)
        let selected = try XCTUnwrap(initial)
        let encoded = try JSONEncoder().encode(selected)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["kind", "lines", "source"])
        let copy = try JSONDecoder().decode(LyricsDocument.self, from: encoded)
        XCTAssertFalse(copy.canRemoveManualLyrics)
        let forged = await db.removeManualLyrics(for: a, displaying: copy)
        XCTAssertFalse(forged)
        let file = try XCTUnwrap(files(folder.appendingPathComponent("Manual")).first)
        // Identical rendered lines need not have identical source bytes.
        let modified = Data("[00:01.00]first\r\n".utf8)
        try modified.write(to: file, options: .atomic)
        let stale = await db.removeManualLyrics(for: a, displaying: selected)
        XCTAssertFalse(stale)
        XCTAssertEqual(try Data(contentsOf: file), modified)
    }

    func testPriorBackupAndFailedRemovalStayRecoverable() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let drafts = ["A", "B", "C"].map { "[00:01.00]" + $0 }
        for text in drafts { try await save(text, in: db, for: track()) }
        let backups = folder.appendingPathComponent("ManualBackups")
        let previous = try fm.subpathsOfDirectory(atPath: backups.path).filter { $0.hasSuffix(".bak") }
        let retained = try previous.map { try Data(contentsOf: backups.appendingPathComponent($0)) }
        XCTAssertEqual(Set(retained), Set(drafts.prefix(2).map { Data($0.utf8) }))
        try Data("blocked".utf8).write(to: backups.appendingPathComponent("Removed"))
        let current = await db.manualDocument(for: track())
        let removed = await db.removeManualLyrics(for: track(), displaying: try XCTUnwrap(current))
        XCTAssertFalse(removed)
        let after = await LyricsStore(rootDirectory: folder).manualDocument(for: track())
        XCTAssertEqual(after?.lines.first?.text, "C")
    }

    func testTruncatedLegacyTitleWithInternalDashNeverBelongsToStudio() async throws {
        struct Legacy: Encodable {
            let key: String
            let storedAt = "2026-01-01T00:00:00Z"
            let lookupRevision = 5
            let document = LRCParser.parse("[00:01.00]live", source: "legacy")
        }
        for (title, artist) in [
            ("序章 - " + String(repeating: "星", count: 51), "Artist"),
            ("序章 - " + String(repeating: "星", count: 45), "Artist"),
            ("序章 - " + String(repeating: "星", count: 51), "Unit - Ensemble"),
            ("Prologue - " + String(repeating: "A", count: 60), "Unit - Ensemble"),
            (String(repeating: "A", count: 60), "Unit - Ensemble")
        ] {
            let folder = root
            defer { try? fm.removeItem(at: folder) }
            let studio = track(artist, title: title)
            let live = studio.title + " (Live)"
            let db = LyricsStore(rootDirectory: folder)
            var originals: [URL: Data] = [:]
            for (area, ext) in [("Manual", "lrc"), ("Cache", "json")] {
                let directory = folder.appendingPathComponent(area)
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = StoredFileName.make(title: live, artist: artist, tags: [], key: studio.lyricsKey, extension: ext)
                let path = directory.appendingPathComponent(name)
                let data = try ext == "lrc" ? Data("[00:01.00]live".utf8) : JSONEncoder().encode(Legacy(key: studio.lyricsKey))
                try data.write(to: path)
                originals[path] = data
            }
            let manual = await db.manualDocument(for: studio)
            let cached = await db.cachedEntry(for: studio.lyricsKey, legacyBaseKey: nil,
                                               expectedEditionQualifiers: [], sourceTitle: studio.title, sourceArtist: artist)
            XCTAssertNil(manual)
            XCTAssertNil(cached)
            await db.storeProviderResult(.notFound, for: studio.lyricsKey, title: studio.title, artist: artist)
            try await save("[00:02.00]studio", in: db, for: studio)
            let current = await db.manualDocument(for: studio)
            XCTAssertEqual(current?.lines.first?.text, "studio")
            let removed = await db.removeManualLyrics(for: studio, displaying: try XCTUnwrap(current))
            XCTAssertTrue(removed)
            let after = await LyricsStore(rootDirectory: folder).manualDocument(for: studio)
            XCTAssertNil(after)
            for (file, data) in originals { XCTAssertEqual(try Data(contentsOf: file), data) }
        }
    }

    func testAliasRefreshCannotDiscardTrustedSyncedProviderDocument() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let a = track()
        let doc = LRCParser.parse("[00:01.00]provider", source: "provider")
        await db.storeProviderResult(.found(doc), for: a.editionStorageKey, title: a.title, artist: a.artist)
        await db.invalidateProviderCache(for: a)
        let cached = await db.cachedEntry(for: a.editionStorageKey)
        XCTAssertEqual(cached, .document(doc))
    }
}

final class ArchiveSaveFeedbackTests: XCTestCase {
    private actor Fixture: LyricsTranslator {
        nonisolated let cacheIdentity = "offline:usage"
        var calls = 0
        func translate(_ request: TranslationRequest) async throws -> [String] {
            calls += 1
            return request.lines.map { "译-" + $0 }
        }
        func translateReportingUsage(_ request: TranslationRequest) async throws -> TranslatedLines {
            TranslatedLines(lines: try await translate(request), usage: TokenUsage(inputTokens: 10, outputTokens: 2))
        }
    }

    func testFailedWriteKeepsTranslationAndUsageWithoutRetrying() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let blocker = root.appendingPathComponent("Translations")
        try Data("occupied".utf8).write(to: blocker)
        let engine = Fixture()
        let song = Track(id: "fixture", title: "Signal", artist: "Unit", album: "Album", duration: 182)
        let doc = LRCParser.parse("[00:01.00]hello", source: "fixture")
        let service = TranslationService(translator: engine, store: LyricsStore(rootDirectory: root))
        let outcome = try await service.translateWithDetails(doc, for: song, targetLanguage: "zh-Hans")
        XCTAssertTrue(outcome.archiveSaveFailed)
        XCTAssertFalse(outcome.fromArchive)
        XCTAssertEqual(outcome.document.lines.first?.translation, "译-hello")
        XCTAssertEqual(outcome.usage, TokenUsage(inputTokens: 10, outputTokens: 2))
        XCTAssertEqual(try Data(contentsOf: blocker), Data("occupied".utf8))
        let attempts = await engine.calls
        XCTAssertEqual(attempts, 1)
    }

    func testSuccessfulSaveAndReplayDoNotWarnOrTranslateAgain() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let engine = Fixture()
        let song = Track(id: "fixture", title: "Signal", artist: "Unit", album: "Album", duration: 182)
        let doc = LRCParser.parse("[00:01.00]hello", source: "fixture")
        for replay in [false, true] {
            let service = TranslationService(translator: engine, store: LyricsStore(rootDirectory: root))
            let result = try await service.translateWithDetails(doc, for: song, targetLanguage: "zh-Hans")
            XCTAssertFalse(result.archiveSaveFailed)
            XCTAssertEqual(result.fromArchive, replay)
            XCTAssertEqual(result.usage == nil, replay)
        }
        let attempts = await engine.calls
        XCTAssertEqual(attempts, 1)
    }
}

extension ManualOwnershipTests {
    func testHashOnlyImportCannotIdentifyAGuestThatWasRemovedFromItsKey() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let a = track()
        let b = track("Unit feat. Moss")
        XCTAssertEqual(a.lyricsKey, b.lyricsKey)
        let old = Data("[00:01.00]unknown-credit\r\n".utf8)
        let directory = folder.appendingPathComponent("Manual")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let unlabelled = directory.appendingPathComponent(StoredFileName.hash(of: a.lyricsKey) + ".lrc")
        try old.write(to: unlabelled)
        for other in [b, track("Unit feat. Moss", 183), track("Unit", title: "Signal (feat. Moss)")] {
            let guessed = await db.manualDocument(for: other)
            XCTAssertNil(guessed, "No guest identifier survived in this hash-only legacy file")
        }
        try await save("[00:02.00]moss", in: db, for: b)
        let reopened = LyricsStore(rootDirectory: folder)
        let shown = await reopened.manualDocument(for: b)
        XCTAssertEqual(shown?.lines.first?.text, "moss")
        let removed = await reopened.removeManualLyrics(for: b, displaying: try XCTUnwrap(shown))
        XCTAssertTrue(removed)
        XCTAssertEqual(try? Data(contentsOf: unlabelled), old)
    }
}

extension ManualOwnershipTests {
    func testLegacyReadableIdentityMustAgreeWithShortLookupSuffix() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let a = track("Unit")
        let directory = folder.appendingPathComponent("Manual")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let old = Data("[00:01.00]unrelated\r\n".utf8)
        var paths = [URL]()
        for (title, artist) in [("Signal", "Other"), ("Another", "Unit")] {
            // Finder rename or copied file with the short lookup suffix left intact.
            let name = StoredFileName.make(title: title, artist: artist, tags: [], key: a.lyricsKey, extension: "lrc")
            let path = directory.appendingPathComponent(name)
            try old.write(to: path)
            paths.append(path)
        }
        let guessed = await db.manualDocument(for: a)
        XCTAssertNil(guessed)
        try await save("[00:02.00]signal", in: db, for: a)
        let own = await db.manualDocument(for: a)
        XCTAssertEqual(own?.lines.first?.text, "signal")
        let removed = await db.removeManualLyrics(for: a, displaying: try XCTUnwrap(own))
        XCTAssertTrue(removed)
        let after = await LyricsStore(rootDirectory: folder).manualDocument(for: a)
        XCTAssertNil(after)
        for url in paths { XCTAssertEqual(try? Data(contentsOf: url), old) }
    }
}

extension ManualOwnershipTests {
    // The pre-rev-8 writer did not persist the title or artist in JSON.
    private struct PreMetadataRecord: Encodable {
        let key: String
        let storedAt = "2026-01-01T00:00:00Z"
        let lookupRevision = 5
        let document: LyricsDocument
    }

    private func seedLegacy(_ song: Track, at folder: URL, source: String = "LRCLIB") throws -> [URL: Data] {
        let bytes = Data("[00:01.00]prior\r\n".utf8)
        let record = PreMetadataRecord(key: song.lyricsKey, document: LRCParser.parse("[00:01.00]prior", source: source))
        var original: [URL: Data] = [:]
        for (area, ext, data) in [("Cache", "json", try JSONEncoder().encode(record)), ("Manual", "lrc", bytes)] {
            let directory = folder.appendingPathComponent(area)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = StoredFileName.make(title: song.title, artist: song.artist, tags: [], key: song.lyricsKey, extension: ext)
            let url = directory.appendingPathComponent(name)
            try data.write(to: url, options: .withoutOverwriting)
            original[url] = data
        }
        return original
    }

    private func providerEntry(_ song: Track, in db: LyricsStore) async -> LyricsStore.CachedEntry? {
        await db.cachedEntry(for: song.editionStorageKey, legacyBaseKey: song.lyricsKey,
                             expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: song.title),
                             sourceTitle: song.title, sourceArtist: song.artist)
    }

    func testTruncatedLegacyArtistCannotBeClaimedOrReplaced() async throws {
        let cases = [
            ("Signal", "The Very Long Orchestra Collective Names!"),
            ("Signal", String(repeating: "字", count: 40)),
            (String(repeating: "星", count: 40), "Very Long Orchestra Name"),
            ("Prologue - Signal", "Unit - " + String(repeating: "A", count: 40)),
            ("Cloud", String(repeating: "长", count: 46))
        ]
        for (title, lead) in cases {
            let folder = root
            defer { try? fm.removeItem(at: folder) }
            let guest = track(lead + " feat. Pine", title: title)
            let solo = track(lead, title: title)
            XCTAssertEqual(solo.lyricsKey, guest.lyricsKey)
            let originals = try seedLegacy(guest, at: folder)
            let db = LyricsStore(rootDirectory: folder)
            for song in [solo, guest, track(lead, 185, title: title)] {
                let shown = await db.manualDocument(for: song)
                let cached = await providerEntry(song, in: db)
                let removed = await db.removeManualLyrics(for: song)
                XCTAssertNil(shown)
                XCTAssertNil(cached)
                XCTAssertFalse(removed)
            }
            let byKey = await db.manualDocument(for: solo.lyricsKey)
            let rawCache = await db.cachedEntry(for: solo.lyricsKey)
            XCTAssertNil(byKey)
            XCTAssertNil(rawCache)
            await db.storeProviderResult(.notFound, for: solo.lyricsKey, title: title, artist: lead)
            let miss = await providerEntry(solo, in: db)
            guard case .notFound = miss else { return XCTFail("New negative cache unavailable") }
            let synced = LRCParser.parse("[00:01.00]current", source: "LRCLIB")
            await db.storeProviderResult(.found(synced), for: solo.lyricsKey, title: title, artist: lead)
            try await save("[00:01.00]studio", in: db, for: solo)
            let fresh = LyricsStore(rootDirectory: folder)
            let current = await fresh.manualDocument(for: solo)
            XCTAssertEqual(current?.lines.first?.text, "studio")
            let read = await providerEntry(solo, in: fresh)
            XCTAssertEqual(read, .document(synced))
            let ownRemoved = await fresh.removeManualLyrics(for: solo, displaying: try XCTUnwrap(current))
            XCTAssertTrue(ownRemoved)
            let after = await fresh.manualDocument(for: solo)
            XCTAssertNil(after)
            for (url, data) in originals { XCTAssertEqual(try? Data(contentsOf: url), data, url.lastPathComponent) }
        }
    }

    func testCompleteLegacyNamesAndLiteralEllipsesStillResolve() async throws {
        for (title, artist) in [("Loading…", "Unit"), ("Signal", "Band…"), ("Paper", String(repeating: "Z", count: 40))] {
            let folder = root
            defer { try? fm.removeItem(at: folder) }
            let song = track(artist, title: title)
            _ = try seedLegacy(song, at: folder)
            let db = LyricsStore(rootDirectory: folder)
            let manual = await db.manualDocument(for: song)
            let cached = await providerEntry(song, in: db)
            XCTAssertEqual(manual?.lines.first?.text, "prior")
            XCTAssertNotNil(cached)
        }
    }

    func testPreviouslyUnrecognizedGuestTagNeverAuthorizesSoloRemoval() async throws {
        for title in ["Signal (with Pine)", "Signal (ft Pine)", "Signal (w/ Pine)", "Signal (Remastered feat. Pine)"] {
            let folder = root
            defer { try? fm.removeItem(at: folder) }
            let guest = track("Unit", title: title)
            let solo = track("Unit")
            let legacy = "m1-" + StoredFileName.hash(of: guest.editionStorageKey)
            let name = StoredFileName.make(title: title, artist: guest.artist, tags: [legacy],
                                           key: guest.editionStorageKey, extension: "lrc")
            let directory = folder.appendingPathComponent("Manual")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let path = directory.appendingPathComponent(name)
            let bytes = Data("[00:01.00]pine".utf8)
            try bytes.write(to: path)
            let db = LyricsStore(rootDirectory: folder)
            let direct = await db.manualDocument(for: guest)
            XCTAssertEqual(direct?.lines.first?.text, "pine")
            XCTAssertFalse(try XCTUnwrap(direct).canRemoveManualLyrics)
            let wrong = await db.manualDocument(for: solo)
            let removed = await db.removeManualLyrics(for: solo)
            XCTAssertNil(wrong)
            XCTAssertFalse(removed)
            try await save("[00:01.00]solo", in: db, for: solo)
            XCTAssertEqual(try? Data(contentsOf: path), bytes)
        }
    }

    func testOldAmbiguousEmptyTagAndNewVerifiedLongArtistCanCoexist() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let artist = String(repeating: "木", count: 46)
        let solo = track(artist)
        let guest = track(artist + " (with Pine)")
        let key = guest.editionStorageKey
        let name = StoredFileName.make(title: guest.title, artist: guest.artist,
                                       tags: ["m1-" + StoredFileName.hash(of: key)], key: key, extension: "lrc")
        let dir = folder.appendingPathComponent("Manual")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appendingPathComponent(name)
        let bytes = Data("[00:01.00]uncertain".utf8)
        try bytes.write(to: old)
        let db = LyricsStore(rootDirectory: folder)
        let unknown = await db.manualDocument(for: solo)
        XCTAssertNil(unknown)
        try await save("[00:01.00]verified", in: db, for: solo)
        let current = await LyricsStore(rootDirectory: folder).manualDocument(for: solo)
        XCTAssertTrue(current?.canRemoveManualLyrics == true)
        XCTAssertEqual(current?.lines.first?.text, "verified")
        XCTAssertEqual(try? Data(contentsOf: old), bytes)
    }

    func testBorrowedLegacyEditionNeverOutranksLiveAliasOrTrustedSync() async throws {
        let song = track("Stone Field", title: "Signal (Live)")
        for source in [LyricsDocument.manualSource, "LRCLIB"] {
            let folder = root
            defer { try? fm.removeItem(at: folder) }
            let originals = try seedLegacy(song, at: folder, source: source)
            let db = LyricsStore(rootDirectory: folder)
            await db.invalidateProviderCache(for: song)
            let cached = await providerEntry(song, in: LyricsStore(rootDirectory: folder))
            if source == LyricsDocument.manualSource {
                XCTAssertNil(cached)
            } else {
                guard case .document(let document) = cached else { return XCTFail("Missing trusted legacy sync") }
                XCTAssertEqual(document.source, source)
            }
            for (url, data) in originals { XCTAssertEqual(try Data(contentsOf: url), data) }
        }
    }

    func testUnrelatedShortSuffixNeverCreatesBackupOrPreventsSaving() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let song = track("Unit")
        let db = LyricsStore(rootDirectory: folder)
        let dir = folder.appendingPathComponent("Manual")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let bytes = Data("[00:01.00]another".utf8)
        var strangers = [URL]()
        for (title, artist) in [("Another", "Other"), ("Signal", "Other"), ("Another Signal", "Unit")] {
            let file = dir.appendingPathComponent(StoredFileName.make(title: title, artist: artist, tags: [],
                                                                     key: song.lyricsKey, extension: "lrc"))
            try bytes.write(to: file)
            strangers.append(file)
        }
        try await save("[00:01.00]first", in: db, for: song)
        XCTAssertFalse(fm.fileExists(atPath: folder.appendingPathComponent("ManualBackups").path))
        for file in strangers { try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path) }
        defer {
            for file in strangers { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        }
        try await save("[00:01.00]second", in: db, for: song)
        let second = await db.manualDocument(for: song)
        XCTAssertEqual(second?.lines.first?.text, "second")
        for file in strangers {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            let spurious = folder.appendingPathComponent("ManualBackups/" + file.lastPathComponent + ".bak")
            XCTAssertFalse(fm.fileExists(atPath: spurious.path))
        }
    }
}

extension ManualOwnershipTests {
    func testOldPartialGuestTagCannotIdentifyTheMissingSecondGuest() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let longTitle = "Title - " + String(repeating: "星", count: 58)
        let two = track("Unit feat. Pine", title: longTitle + " (with Moss)")
        let one = track("Unit feat. Pine", title: longTitle)
        XCTAssertEqual(two.editionStorageKey, one.editionStorageKey)
        let key = two.editionStorageKey
        // The first-generation recognizer saw Pine but not the title guest.
        let oldTag = "m1-" + StoredFileName.hash(of: key + "\u{1F}pine")
        let name = StoredFileName.make(title: two.title, artist: two.artist,
                                       tags: ["orig", oldTag], key: key, extension: "lrc")
        let dir = folder.appendingPathComponent("Manual")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let original = Data("[00:01.00]two-voices".utf8)
        try original.write(to: url)
        let db = LyricsStore(rootDirectory: folder)
        let unexpected = await db.manualDocument(for: one)
        XCTAssertNil(unexpected)
        let removed = await db.removeManualLyrics(for: one)
        XCTAssertFalse(removed)
        try await save("[00:01.00]one-voice", in: db, for: one)
        let fresh = await LyricsStore(rootDirectory: folder).manualDocument(for: one)
        XCTAssertEqual(fresh?.lines.first?.text, "one-voice")
        XCTAssertEqual(try? Data(contentsOf: url), original)
    }

    func testTruncatedNewCreditsAreSeparateAtEveryNearbyDuration() async throws {
        let folder = root
        defer { try? fm.removeItem(at: folder) }
        let db = LyricsStore(rootDirectory: folder)
        let artist = "The Very Long Orchestra Collective Names!"
        let pine = track(artist + " (with Pine)")
        let moss = track(artist + " (ft Moss)")
        let solo = track(artist)
        XCTAssertEqual(Set([pine, moss, solo].map(\.lyricsKey)).count, 1)
        try await save("[00:01.00]pine", in: db, for: pine)
        for delta in -3...3 {
            for credit in [moss.artist, solo.artist] {
                let other = track(credit, 182 + delta)
                let wrong = await db.manualDocument(for: other)
                let removed = await db.removeManualLyrics(for: other)
                XCTAssertNil(wrong)
                XCTAssertFalse(removed)
            }
        }
        try await save("[00:01.00]moss", in: db, for: moss)
        try await save("[00:01.00]solo", in: db, for: solo)
        let fresh = LyricsStore(rootDirectory: folder)
        for (song, text) in [(pine, "pine"), (moss, "moss"), (solo, "solo")] {
            let doc = await fresh.manualDocument(for: song)
            XCTAssertTrue(doc?.canRemoveManualLyrics == true)
            XCTAssertEqual(doc?.lines.first?.text, text)
        }
    }
}
