import Foundation
import XCTest
@testable import LyrisKit

final class RecordingQualifierContinuityTests: XCTestCase {
    private func song(_ title: String) -> Track {
        Track(id: "fixture", title: title, artist: "Studio Pair", album: "QA", duration: 245)
    }

    func testVersionNextToCreditOrSourceStillBelongsToRecording() {
        for (note, tag) in [
            ("from Summer - Off Vocal", "instrumental"),
            ("feat. Pine - Instrumental", "instrumental"),
            ("映画「夏」主題歌・カラオケ", "instrumental"),
            ("映画「夏」主題歌 ／ Acoustic", "acoustic"),
            ("from Summer / Live", "live"),
            ("from Summer / JP Ver.", "lang:ja"),
            ("Live at 「Tokyo Dome」", "live:tokyo_dome"),
            ("Instrumental from 「Sunrise」", "instrumental")
        ] {
            XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Echo (\(note))").contains(tag), note)
        }
        for note in ["w/ Offvocal", "w/ Karaoke", "from 「One / Karaoke / Two」", "Live at 「Karaoke Club」"] {
            XCTAssertFalse(TextNormalizer.hasInstrumentalMarker("Echo (\(note))"), note)
        }
        XCTAssertNotEqual(song("Echo (Pine - Remix)").editionStorageKey, song("Echo (Moss - Remix)").editionStorageKey)
        XCTAssertNotEqual(song("Echo (Live at 「Tokyo Dome」)").editionStorageKey, song("Echo (Live at 「Budokan」)").editionStorageKey)
    }

    func testJointJapaneseModifiersAndAdjacentSourceNotes() {
        for (vocal, backing) in [
            ("Echo (Acoustic)", "Echo (Acoustic カラオケ)"),
            ("Echo (TV Size)", "Echo (カラオケ TV Size)"),
            ("Echo (映画「夏」主題歌)", "Echo (映画「夏」主題歌 Instrumental)"),
            ("Echo", "Echo (オリジナルカラオケ・ショートバージョン)")
        ] {
            XCTAssertFalse(TextNormalizer.hasInstrumentalMarker(vocal))
            XCTAssertTrue(TextNormalizer.hasInstrumentalMarker(backing))
            XCTAssertNotEqual(song(vocal).editionStorageKey, song(backing).editionStorageKey)
        }
    }

    func testEarlierCreditRulesRemainAvailableOnlyForOldLookups() {
        let note = "Echo (映画「カラオケに行こう」主題歌)"
        XCTAssertEqual(MusicLibraryMatcher.recordingQualifiers(forTitle: note, era: .extendedAngles), ["instrumental"])
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: note).isEmpty)
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Echo<w/ Live>", era: .middle).isEmpty)
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Echo<w/ offvocal>", era: .extendedAngles).isEmpty)
        XCTAssertTrue(MusicLibraryMatcher.recordingQualifiers(forTitle: "Echo (from Summer - Off Vocal)", era: .singleClause).isEmpty)
    }

    func testFormerSourceFalsePositiveAndFormerCompoundEditionRecoverOnlyForOwner() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qualifiers-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("Manual")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for (owner, other, previousKey) in [
            ("Echo (映画「カラオケに行こう」主題歌)", "Echo (Instrumental)", "echo|studiopair|245|ed:instrumental"),
            ("Light (from Summer - Off Vocal)", "Light (from Summer)", "light|studiopair|245"),
            ("Sea (Acoustic カラオケ)", "Sea (Acoustic)", "sea|studiopair|245|ed:acoustic")
        ] {
            let a = song(owner), b = song(other)
            let label = StoredFileName.make(
                title: a.title, artist: a.artist, tags: ["m1-" + StoredFileName.hash(of: previousKey), "credits2"],
                key: previousKey, extension: "lrc"
            )
            let file = dir.appendingPathComponent(label)
            let original = Data("[00:02]Original".utf8)
            try original.write(to: file)
            let store = LyricsStore(rootDirectory: root)
            let recovered = await store.manualDocument(for: a)
            XCTAssertEqual(recovered?.lines.first?.text, "Original", owner)
            XCTAssertEqual(recovered?.canRemoveManualLyrics, false, owner)
            let wrong = await store.manualDocument(for: b)
            XCTAssertNil(wrong, other)
            try await store.saveManualLyrics(
                "[00:04]Separate", for: b.editionStorageKey, title: b.title, artist: b.artist, expectedExisting: .absent
            )
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }
}
