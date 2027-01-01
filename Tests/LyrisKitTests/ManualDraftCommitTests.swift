import Foundation
import XCTest
@testable import LyrisKit

final class ManualDraftCommitTests: XCTestCase {
    private let fm = FileManager.default
    private let old = Data("[00:01]First\r\n".utf8)
    private let incoming = Data("[00:02]Candidate\n".utf8)
    private let latest = Data("[00:03]Later edit\r\n".utf8)

    private func folder() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent("draft-\(UUID().uuidString)")
        try fm.createDirectory(at: root.appendingPathComponent("Manual"), withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func song(_ title: String, _ artist: String = "Unit", seconds: Double = 245) -> Track {
        Track(id: "music:station", title: title, artist: artist, album: "Test", duration: seconds)
    }

    private func assertConflict(_ action: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try action(), line: line) {
            XCTAssertEqual($0 as? LyricsStore.ManualSaveConflictError, .existingDraftChanged, line: line)
        }
    }

    func testReviewedTargetMovedOrEditedDuringBackup() throws {
        let dir = try folder()
        let file = dir.appendingPathComponent("Manual/Signal.lrc")
        let plan = ManualDraftCommit(destination: file, incoming: incoming, replacing: old, retiring: [])
        // The editor moved the file that existed when the plan was built.
        assertConflict { try plan.perform {} }
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        // And separately, changed it after the backup was read.
        try latest.write(to: file)
        assertConflict { try plan.perform {} }
        XCTAssertEqual(try Data(contentsOf: file), latest)
    }

    func testRenamedDraftCannotClaimALateDestinationEvenWhenBytesMatch() throws {
        let dir = try folder()
        let original = dir.appendingPathComponent("Manual/Old name.lrc")
        let file = dir.appendingPathComponent("Manual/New name.lrc")
        let plan = ManualDraftCommit(
            destination: file, incoming: incoming, replacing: nil, retiring: [.init(file: original, bytes: old)]
        )
        try old.write(to: original)
        try old.write(to: file)
        assertConflict { try plan.perform {} }
        XCTAssertEqual(try Data(contentsOf: original), old)
        XCTAssertEqual(try Data(contentsOf: file), old)
    }

    func testRetiringFilesRestoresEarlierNamesIfALaterOneChanged() throws {
        let dir = try folder()
        let a = dir.appendingPathComponent("Manual/A.lrc")
        let b = dir.appendingPathComponent("Manual/B.lrc")
        let target = dir.appendingPathComponent("Manual/New.lrc")
        try old.write(to: a)
        try latest.write(to: b)
        let plan = ManualDraftCommit(destination: target, incoming: incoming, replacing: nil,
                                     retiring: [.init(file: a, bytes: old), .init(file: b, bytes: old)])
        assertConflict { try plan.perform {} }
        XCTAssertEqual(try Data(contentsOf: a), old)
        XCTAssertEqual(try Data(contentsOf: b), latest)
        XCTAssertFalse(fm.fileExists(atPath: target.path))
    }

    func testAnotherWriterDuringRollbackSurvivesWithAndWithoutBackupDirectory() throws {
        for blockBackup in [false, true] {
            let dir = try folder()
            if blockBackup { try Data().write(to: dir.appendingPathComponent("ManualBackups")) }
            let file = dir.appendingPathComponent("Manual/Title; Artist.lrc")
            try old.write(to: file)
            let plan = ManualDraftCommit(destination: file, incoming: incoming, replacing: old, retiring: [])
            assertConflict {
                try plan.perform {
                    XCTAssertEqual(try Data(contentsOf: file), incoming)
                    try latest.write(to: file, options: .atomic)
                    throw LyricsStore.ManualSaveConflictError.existingDraftChanged
                }
            }
            XCTAssertEqual(try Data(contentsOf: file), latest)
            let snapshots = try fm.subpathsOfDirectory(atPath: dir.path)
            XCTAssertFalse(snapshots.contains { $0.contains(".lyris-") })
            let saved = try XCTUnwrap(snapshots.first { $0.hasSuffix(".bak") })
            XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(saved)), old)
        }
    }

    func testPreexistingClippedVersionProofIsNotAssumedFromTheOldKey() async throws {
        let dir = try folder()
        let stem = String(repeating: "风", count: 55)
        let vocal = song(stem + " (映画「カラオケに行こう」主題歌)")
        let backing = song(stem + " (Instrumental)")
        let key = backing.editionStorageKey
        let tags = ["m1-" + StoredFileName.hash(of: key), "credits3", "suffix", "ed2"]
        let name = StoredFileName.make(title: vocal.title, artist: vocal.artist, tags: tags, key: key, extension: "lrc")
        XCTAssertEqual(name, StoredFileName.make(title: backing.title, artist: backing.artist,
                                                 tags: tags, key: key, extension: "lrc"))
        let physical = dir.appendingPathComponent("Manual").appendingPathComponent(name)
        try old.write(to: physical)
        let store = LyricsStore(rootDirectory: dir)
        for track in [vocal, backing, song(backing.title, seconds: 247)] {
            let seen = await store.manualDocument(for: track)
            XCTAssertNil(seen)
        }
        for track in [vocal, backing] {
            try await store.saveManualLyrics("[00:01]Own", for: track.editionStorageKey,
                                             title: track.title, artist: track.artist, expectedExisting: .absent)
            let mine = await store.manualDocument(for: track)
            let removed = await store.removeManualLyrics(for: track, displaying: try XCTUnwrap(mine))
            XCTAssertTrue(removed)
            XCTAssertEqual(try Data(contentsOf: physical), old)
        }
    }

    func testOnlyCorrectChapterAndEnsembleCanUseManualAndProviderResults() async throws {
        let long = String(repeating: "风", count: 55)
        let artist = String(repeating: "Wind", count: 12)
        for (a, b) in [
            (song("Overture (Part 1)"), song("Overture (Part 2)")),
            (song("序曲（上）"), song("序曲（下）")),
            (song("Echo", "Orchestra (London)"), song("Echo", "Orchestra (Paris)")),
            (song("Echo", artist + " (London)"), song("Echo", artist + " (Paris)")),
            (song(long + " (Part 1)"), song(long + " (Part 2)")),
            (song("Echo (Part 1) (日文版)"), song("Echo (Part 2) (Japanese Ver.)"))
        ] {
            let dir = try folder()
            let store = LyricsStore(rootDirectory: dir)
            XCTAssertEqual(a.editionStorageKey, b.editionStorageKey)
            try await store.saveManualLyrics("[00:01]First", for: a.editionStorageKey, title: a.title, artist: a.artist)
            let direct = await store.manualDocument(for: a)
            let cross = await store.manualDocument(for: b)
            XCTAssertNil(cross)
            let removed = await store.removeManualLyrics(for: b, displaying: try XCTUnwrap(direct))
            XCTAssertFalse(removed)
            try await store.saveManualLyrics("[00:02]Second", for: b.editionStorageKey,
                                             title: b.title, artist: b.artist, expectedExisting: .absent)
            let first = await store.manualDocument(for: a)
            let second = await store.manualDocument(for: b)
            XCTAssertEqual(first?.lines.first?.text, "First")
            XCTAssertEqual(second?.lines.first?.text, "Second")

            await store.storeProviderResult(.notFound, for: a.editionStorageKey, title: a.title, artist: a.artist)
            let leaked = await store.cachedEntry(for: b.editionStorageKey, legacyBaseKey: nil,
                                                 expectedEditionQualifiers: MusicLibraryMatcher.recordingQualifiers(forTitle: b.title),
                                                 sourceTitle: b.title, sourceArtist: b.artist)
            XCTAssertNil(leaked)
        }
    }

    func testDotOnlyManualLabelsCanBeReadAndReplaced() async throws {
        for track in [song("...", "..."), song(".", "")] {
            let store = LyricsStore(rootDirectory: try folder())
            try await store.saveManualLyrics("[00:01]First", for: track.editionStorageKey,
                                             title: track.title, artist: track.artist)
            let first = await store.manualDocument(for: track)
            try await store.saveManualLyrics("[00:02]Second", for: track.editionStorageKey,
                                             title: track.title, artist: track.artist,
                                             expectedExisting: .exact(try XCTUnwrap(first?.manualDraftOrigin)))
            let second = await store.manualDocument(for: track)
            XCTAssertEqual(second?.lines.first?.text, "Second")
        }
    }
}
