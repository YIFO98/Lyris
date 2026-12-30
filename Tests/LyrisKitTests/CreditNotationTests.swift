import XCTest
@testable import LyrisKit

final class CreditNotationTests: XCTestCase {
    private func checkCredit(_ title: String, artist: String = "Unit",
                             file: StaticString = #filePath, line: UInt = #line) {
        let otherTitle = title.replacingOccurrences(of: "Pine", with: "Moss")
        let otherArtist = artist.replacingOccurrences(of: "Pine", with: "Moss")
        let label = "\(title) / \(artist)"
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: title, artist: artist), ["pine"], label, file: file, line: line)
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: otherTitle, artist: otherArtist), ["moss"], label, file: file, line: line)
        XCTAssertTrue(TextNormalizer.hasConflictingCredits(
            title: title, artist: artist, otherTitle: otherTitle, otherArtist: otherArtist
        ), label, file: file, line: line)
        let a = Track(id: "fixture", title: title, artist: artist, album: "Album", duration: 182)
        let b = LyricsCandidate(title: otherTitle, artist: otherArtist, album: a.album, duration: 182, hasSyncedLyrics: true)
        XCTAssertNil(LyricsMatcher.score(b, for: a), label, file: file, line: line)
    }

    func testGuestSyntaxInBothFields() {
        for (open, close) in [("(", ")"), ("[", "]"), ("（", "）"), ("【", "】")] {
            for marker in ["with", "ft", "w/", "Feat.", "FT.", "featuring"] {
                let note = open + marker + " Pine" + close
                checkCredit("Signal" + note)
                checkCredit("Signal", artist: "Unit" + note)
                XCTAssertEqual(TextNormalizer.primaryArtist("Unit" + note), "Unit")
            }
        }
        for marker in ["with", "ft", "w/", "FT", "W/"] {
            let credit = "Unit \(marker) Pine"
            checkCredit("Signal", artist: credit)
            XCTAssertEqual(TextNormalizer.primaryArtist(credit), "Unit")
            XCTAssertTrue(TextNormalizer.artistCollaborators(credit).contains("Pine"))
        }
    }

    func testEditionBeforeGuestAndLanguageAfterGuest() {
        for prefix in ["Remastered feat.", "Acoustic feat.", "Radio Edit ft", "Remastered with",
                       "Acoustic ft.", "Live w/", "现场版 with", "Acoustic featuring"] {
            let note = "(\(prefix) Pine, JP Ver., 2024 Remaster)"
            checkCredit("Signal " + note)
            checkCredit("Signal", artist: "Unit " + note)
        }
        checkCredit("Signal - Radio Edit feat. Pine")
        checkCredit("Signal (with Pine - Extended)")
        checkCredit("Signal", artist: "Sting with Pine")
        checkCredit("Signal", artist: "Sting With Pine")
        checkCredit("Signal", artist: "B.B. King WITH Pine")
        checkCredit("Signal (with Pine / JP Ver.)")
        checkCredit("Signal (ft Pine / Live)")
        checkCredit("Signal (Radio Edit with Pine, Live, 2024)")
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("Unit feat. Pine ft. Moss"), ["unit", "pine", "moss"])
        XCTAssertTrue(TextNormalizer.hasConflictingCredits(
            title: "Signal (feat. Pine)", artist: "Unit", otherTitle: "Signal (with Moss)", otherArtist: "Unit"
        ))
        XCTAssertEqual(TextNormalizer.recordingCreditNames(
            title: "信号（with Pine，Oliver，日文版）", artist: "周冰/雪峰"
        ), ["周冰", "雪峰", "Pine", "Oliver"])
        XCTAssertFalse(TextNormalizer.titleVariants("信号 (ft Pine)").contains("ft Pine"))
    }

    func testNoGuestInOrdinaryWordsOrAtomicNames() {
        for title in ["Die With A Smile", "Dancing With Myself", "Without You", "Lift Pine", "Swift Pine",
                      "Drift Away", "6 ft Under", "Signal (Without You)", "Signal (Dancing With Myself)"] {
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: title, artist: "Unit"), [], title)
        }
        for artist in ["MAN WITH A MISSION", "Sleeping With Sirens", "sleeping with sirens", "With Confidence", "The Band With No Name", "AC/DC", "HUNTR/X",
                       "K/DA", "R&B", "10,000 Maniacs", "(N)Nova", "[Alexandros]"] {
            XCTAssertEqual(TextNormalizer.primaryArtist(artist), artist)
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal", artist: artist), [], artist)
        }
        XCTAssertEqual(TextNormalizer.recordingCreditNames(title: "Signal", artist: "(N)Nova (with AC/DC)"), ["(N)Nova", "AC/DC"])
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("Unit ft 10,000 Maniacs"), ["unit", "10000maniacs"])
    }

    func testFilenameSlashAndAdjacentVersionLabels() {
        for clause in ["w／ Pine", "W／　Pine", "ft．Pine", "with Pine - Live", "Radio Edit w／ Pine － Live",
                       "Acoustic feat. Pine, KR Ver.", "with Pine, 粤语版", "w/ Pine；Acoustic"] {
            checkCredit("Signal (\(clause))")
            checkCredit("Signal", artist: "Unit【\(clause)】")
        }
        XCTAssertEqual(TextNormalizer.primaryArtist("AC／DC"), "AC／DC")
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("AC／DC，K／DA，HUNTR／X"), ["acdc", "kda", "huntrx"])
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("晴天／云朵＆松林"), ["晴天", "云朵", "松林"])
        XCTAssertEqual(TextNormalizer.recordingCreditKeys(title: "Signal (w／ Pine)", artist: "AC／DC"), ["acdc", "pine"])
    }

    func testLegacyKeyUnchangedAndNotationEquivalent() {
        let a = Track(id: "a", title: "Signal (with Pine)", artist: "Unit", album: "", duration: 182)
        let b = Track(id: "b", title: "Signal", artist: "Unit（ft Pine）", album: "", duration: 182)
        XCTAssertEqual(a.lyricsKey, "signal|unit|182")
        XCTAssertEqual(a.editionStorageKey, b.editionStorageKey)
        XCTAssertEqual(TextNormalizer.matchKey("Signal with Pine"), "signalwithpine")
        XCTAssertEqual(TextNormalizer.matchKey("Unit ft Pine"), "unitftpine")
        XCTAssertEqual(TextNormalizer.matchKey("Unit w/ Pine"), "unitwpine")
        XCTAssertEqual(TextNormalizer.recordingCreditKeys(title: a.title, artist: a.artist),
                       TextNormalizer.recordingCreditKeys(title: b.title, artist: b.artist))
    }
}

extension CreditNotationTests {
    func testCompactSlashCreditIsNotAnAtomicBandOrAPlainPreposition() {
        for marker in ["w/", "W／"] {
            checkCredit("Signal (" + marker + "Pine)")
            checkCredit("Signal", artist: "Unit [" + marker + "Pine]")
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "信号【" + marker + "青松】", artist: "合唱团"), ["青松"])
        }
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Without You", artist: "AC/DC"), [])
        XCTAssertEqual(TextNormalizer.primaryArtist("K/DA"), "K/DA")
    }
}

extension CreditNotationTests {
    func testNestedRoleMarkersRejectDifferentGuestsWithoutTakingTheEditionAsAName() {
        for note in ["(Remastered (feat. Pine))", "(Acoustic [with Pine])", "(2024 Remaster (ft Pine))",
                     "(Acoustic、feat. Pine)", "(Acoustic/feat. Pine)", "（2024 Remaster【ft. Pine】）",
                     "【Acoustic（Remastered [with Pine]）】", "(Remastered，feat. Pine, JP Ver.)"] {
            checkCredit("Signal " + note)
            checkCredit("Signal", artist: "Unit " + note)
        }
        for note in ["(Without You)", "(Dancing With Myself)", "(Remastered (Without You))",
                     "(Live [Dancing With Myself])", "(2024 Remaster)"] {
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal " + note, artist: "Unit"), [])
        }
        XCTAssertEqual(TextNormalizer.recordingCreditNames(title: "Signal (feat. Pine (with Moss))", artist: "Unit"),
                       ["Unit", "Pine", "Moss"])
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal (feat. (N)Nova)", artist: "Unit"), ["nnova"])
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal (feat. [Alexandros])", artist: "Unit"), ["alexandros"])
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal (Remastered (feat. [Alexandros]))", artist: "Unit"),
                       ["alexandros"])
        let deep = String(repeating: "(", count: 128) + "ft Pine" + String(repeating: ")", count: 128)
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal " + deep, artist: "Unit"), ["pine"])
    }

    func testPunctuationBeforeRolePreservesCanonicalCreditsAndAtomicNames() {
        for punctuation in ["，", "、", ",", ", ", "， ", "、 ", ";", "；"] {
            for role in ["feat. ", "with ", "ft ", "w/ "] {
                let spelling = "Unit" + punctuation + role + "Pine"
                let canonical = "Unit " + role + "Pine"
                XCTAssertEqual(TextNormalizer.fullArtistCreditKeys(spelling), ["unit", "pine"], spelling)
                XCTAssertEqual(TextNormalizer.primaryArtist(spelling), "Unit", spelling)
                XCTAssertFalse(TextNormalizer.hasConflictingCredits(
                    title: "Signal", artist: spelling, otherTitle: "Signal", otherArtist: canonical
                ), spelling)
                checkCredit("Signal", artist: spelling)
            }
        }
        for band in ["10,000 Maniacs", "MAN WITH A MISSION", "Sleeping With Sirens", "AC/DC", "(N)Nova", "[Alexandros]"] {
            XCTAssertEqual(TextNormalizer.primaryArtist(band), band)
            XCTAssertEqual(TextNormalizer.primaryArtist(band + "，feat. Pine"), band)
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal", artist: band + "、with Pine"), ["pine"])
        }
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("Unit、feat. 10,000 Maniacs"), ["unit", "10000maniacs"])
    }

    func testNestedGuestCannotReadReplaceOrRemoveAnotherRecording() async throws {
        let fm = FileManager.default
        let cases = ["Remastered (feat. GUEST)", "Acoustic [with GUEST]", "2024 Remaster (ft GUEST)", "Acoustic、feat. GUEST"]
        for form in cases {
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: dir) }
            func song(_ guest: String, _ diff: Double = 0) -> Track {
                let title = "Signal (" + form.replacingOccurrences(of: "GUEST", with: guest) + ")"
                return Track(id: "same-id", title: title, artist: "Unit", album: "", duration: 182 + diff)
            }
            let a = song("Pine"), b = song("Moss")
            XCTAssertEqual(a.editionStorageKey, b.editionStorageKey)
            let db = LyricsStore(rootDirectory: dir)
            let text = "[00:01.00]first\r\n"
            try await db.saveManualLyrics(text, for: a.editionStorageKey, title: a.title, artist: a.artist)
            let old = try XCTUnwrap(fm.contentsOfDirectory(at: dir.appendingPathComponent("Manual"), includingPropertiesForKeys: nil).first)
            let original = await db.manualDocument(for: a)
            let selected = try XCTUnwrap(original)
            for delta in -3...3 {
                let other = song("Moss", Double(delta))
                let wrong = await db.manualDocument(for: other)
                let removed = await db.removeManualLyrics(for: other, displaying: selected)
                XCTAssertNil(wrong, form)
                XCTAssertFalse(removed, form)
            }
            try await db.saveManualLyrics("[00:01.00]second", for: b.editionStorageKey, title: b.title, artist: b.artist)
            let again = LyricsStore(rootDirectory: dir)
            let direct = await again.manualDocument(for: b)
            let owned = await again.removeManualLyrics(for: b, displaying: try XCTUnwrap(direct))
            XCTAssertTrue(owned)
            let first = await LyricsStore(rootDirectory: dir).manualDocument(for: a)
            XCTAssertEqual(first?.lines.first?.text, "first")
            XCTAssertEqual(try? Data(contentsOf: old), Data(text.utf8))
        }
    }
}

extension CreditNotationTests {
    func testEarlierNestedCreditsCannotBeClaimedBySoloAndRemainReadOnly() async throws {
        let fm = FileManager.default
        for (label, soloTitle) in [
            ("Signal (Remastered (feat. Pine))", "Signal"),
            ("Signal (Acoustic [with Pine])", "Signal (Acoustic)"),
            ("Signal (2024 Remaster (ft Pine))", "Signal"),
            ("Signal (Acoustic、feat. Pine)", "Signal (Acoustic)")
        ] {
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: dir) }
            let a = Track(id: "a", title: label, artist: "Unit", album: "", duration: 182)
            let key = a.editionStorageKey
            let name = StoredFileName.make(title: label, artist: a.artist,
                tags: ["m1-" + StoredFileName.hash(of: key), "credits2"], key: key, extension: "lrc")
            let old = dir.appendingPathComponent("Manual").appendingPathComponent(name)
            try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = Data("[00:01.00]mislabelled\r\n".utf8)
            try bytes.write(to: old)
            let db = LyricsStore(rootDirectory: dir)
            let recovered = await db.manualDocument(for: a)
            XCTAssertEqual(recovered?.lines.first?.text, "mislabelled")
            XCTAssertEqual(recovered?.canRemoveManualLyrics, false)
            let solo = Track(id: "b", title: soloTitle, artist: "Unit", album: "", duration: 182)
            XCTAssertEqual(solo.editionStorageKey, key)
            for delta in -3...3 {
                var wrong = solo
                wrong.duration += Double(delta)
                let claim = await db.manualDocument(for: wrong)
                let removed = await db.removeManualLyrics(for: wrong)
                XCTAssertNil(claim)
                XCTAssertFalse(removed)
            }
            for song in [solo, a] {
                try await db.saveManualLyrics("[00:02.00]new-" + song.id, for: key, title: song.title, artist: song.artist)
                let fresh = LyricsStore(rootDirectory: dir)
                let shown = await fresh.manualDocument(for: song)
                XCTAssertEqual(shown?.lines.first?.text, "new-" + song.id)
                let removed = await fresh.removeManualLyrics(for: song, displaying: try XCTUnwrap(shown))
                XCTAssertTrue(removed)
                XCTAssertEqual(try? Data(contentsOf: old), bytes)
            }
            let reopened = await LyricsStore(rootDirectory: dir).manualDocument(for: a)
            XCTAssertEqual(reopened?.lines.first?.text, "mislabelled")
            XCTAssertEqual(reopened?.canRemoveManualLyrics, false)
        }
    }

    func testUnverifiableTruncatedCredits2DoNotCollideWithANewImport() async throws {
        let fm = FileManager.default
        for (title, artist) in [("Signal", String(repeating: "长", count: 46)),
                                (String(repeating: "星", count: 52), "Unit")] {
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: dir) }
            let solo = Track(id: "solo", title: title, artist: artist, album: "", duration: 182)
            let key = solo.editionStorageKey
            let oldTitle = title == "Signal" ? title : title + " (Remastered (ft Pine))"
            let oldArtist = title == "Signal" ? artist + " (Remastered (ft Pine))" : artist
            let tags = (title == "Signal" ? [] : ["orig"]) + ["m1-" + StoredFileName.hash(of: key), "credits2"]
            let before = StoredFileName.make(title: oldTitle, artist: oldArtist, tags: tags, key: key, extension: "lrc")
            XCTAssertEqual(before, StoredFileName.make(title: title, artist: artist, tags: tags, key: key, extension: "lrc"))
            let old = dir.appendingPathComponent("Manual").appendingPathComponent(before)
            try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = Data("[00:01.00]hidden".utf8)
            try bytes.write(to: old)
            let db = LyricsStore(rootDirectory: dir)
            let wrong = await db.manualDocument(for: solo)
            XCTAssertNil(wrong)
            try await db.saveManualLyrics("[00:02.00]solo", for: key, title: title, artist: artist)
            let fresh = LyricsStore(rootDirectory: dir)
            let own = await fresh.manualDocument(for: solo)
            XCTAssertEqual(own?.lines.first?.text, "solo")
            let removed = await fresh.removeManualLyrics(for: solo, displaying: try XCTUnwrap(own))
            XCTAssertTrue(removed)
            XCTAssertEqual(try? Data(contentsOf: old), bytes)
        }
    }
}

extension CreditNotationTests {
    private var editionCredits: [String] {
        ["Acoustic、feat. Pine", "Remastered，feat. Pine", "Acoustic,feat. Pine",
         "Live;ft Pine", "Acoustic/feat. Pine", "Acoustic with Pine"]
    }

    func testDashEditionCreditsAndOrdinarySubtitles() {
        for credit in editionCredits + ["Remastered w/ Pine", "Acoustic feat. Pine", "Acoustic；ft Pine",
                                         "Acoustic／feat. Pine", "Acoustic With Pine", "Radio Edit,with Pine"] {
            checkCredit("Signal - " + credit)
        }
        for title in ["Die With A Smile", "Signal - Dancing With Myself", "Signal - Without You",
                      "Signal - Live With Me", "Signal - Live With You", "Signal - With Or Without You",
                      "Signal - Dancing With Myself - Remastered"] {
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: title, artist: "Unit"), [], title)
        }
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal - Acoustic with Pine - Remastered，feat. Moss",
                                                      artist: "Unit"), ["moss", "pine"])
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal - Acoustic with Pine - 2024 Remaster",
                                                      artist: "Unit"), ["pine"])
    }

    func testDashGuestOwnershipSurvivesReopenAndRejectsWrongRemoval() async throws {
        let fm = FileManager.default
        for credit in editionCredits {
            let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: dir) }
            let title = "Signal - " + credit
            let a = Track(id: "fixture", title: title, artist: "Unit", album: "Test", duration: 182)
            var b = a
            b.title = title.replacingOccurrences(of: "Pine", with: "Moss")
            XCTAssertEqual(a.editionStorageKey, b.editionStorageKey)
            let db = LyricsStore(rootDirectory: dir)
            let text = "[00:01.00]first\r\n"
            try await db.saveManualLyrics(text, for: a.editionStorageKey, title: a.title, artist: a.artist)
            let folder = dir.appendingPathComponent("Manual")
            let file = try XCTUnwrap(fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
            let selected = await db.manualDocument(for: a)
            XCTAssertTrue(selected?.canRemoveManualLyrics == true, credit)
            for store in [db, LyricsStore(rootDirectory: dir)] {
                let wrong = await store.manualDocument(for: b)
                XCTAssertNil(wrong, credit)
                let rejected = await store.removeManualLyrics(for: b, displaying: try XCTUnwrap(selected))
                XCTAssertFalse(rejected, credit)
                XCTAssertEqual(try? Data(contentsOf: file), Data(text.utf8), credit)
            }
            try await db.saveManualLyrics("[00:02.00]second", for: b.editionStorageKey, title: b.title, artist: b.artist)
            let again = LyricsStore(rootDirectory: dir)
            let owned = await again.manualDocument(for: b)
            let removed = await again.removeManualLyrics(for: b, displaying: try XCTUnwrap(owned))
            XCTAssertTrue(removed, credit)
            let retained = await again.manualDocument(for: a)
            XCTAssertEqual(retained?.lines.first?.text, "first", credit)
            XCTAssertEqual(try? Data(contentsOf: file), Data(text.utf8), credit)
        }
    }

    func testBandWithPrepositionKeepsItsNameAsACollaborator() {
        for artist in ["Unit & Sleeping With Sirens", "Unit, Sleeping With Sirens"] {
            XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal", artist: artist), ["sleepingwithsirens"])
        }
        XCTAssertEqual(TextNormalizer.guestCreditKeys(title: "Signal (feat. Pine & Sleeping With Sirens)", artist: "Unit"),
                       ["pine", "sleepingwithsirens"])
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("Unit & With Confidence"), ["unit", "withconfidence"])
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("Unit & MAN WITH A MISSION"), ["unit", "manwithamission"])
        XCTAssertEqual(TextNormalizer.fullArtistCreditKeys("Unit，with Pine"), ["unit", "pine"])
    }
}

extension CreditNotationTests {
    func testOlderClippedDashCreditsCannotBeClaimedOrOverwrittenBySolo() async throws {
        let fm = FileManager.default
        for (title, artist) in [(String(repeating: "星", count: 56), "Unit"),
                                (String(repeating: "A", count: 64), "Unit"),
                                ("Signal", String(repeating: "长", count: 46))] {
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: folder) }
            let solo = Track(id: "b", title: title + " - Acoustic", artist: artist, album: "", duration: 182)
            let key = solo.editionStorageKey
            // The previous writer missed the dash guest and tagged the file as solo.
            let name = StoredFileName.make(title: solo.title + " with Pine", artist: artist,
                tags: ["m1-" + StoredFileName.hash(of: key), "credits3"], key: key, extension: "lrc")
            let old = folder.appendingPathComponent("Manual").appendingPathComponent(name)
            try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = Data("[00:01.00]hidden-guest".utf8)
            try bytes.write(to: old)
            let db = LyricsStore(rootDirectory: folder)
            let claim = await db.manualDocument(for: solo)
            let removed = await db.removeManualLyrics(for: solo)
            XCTAssertNil(claim)
            XCTAssertFalse(removed)
            try await db.saveManualLyrics("[00:02.00]solo", for: key, title: solo.title, artist: artist)
            let again = LyricsStore(rootDirectory: folder)
            let shown = await again.manualDocument(for: solo)
            XCTAssertEqual(shown?.lines.first?.text, "solo")
            let own = await again.removeManualLyrics(for: solo, displaying: try XCTUnwrap(shown))
            XCTAssertTrue(own)
            XCTAssertEqual(try? Data(contentsOf: old), bytes)
        }
    }
}
