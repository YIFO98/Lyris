import Foundation
import XCTest
@testable import LyrisKit

final class LyricTimingTests: XCTestCase {
    private let track = Track(id: "music:station", title: "Paper map", artist: "Test Unit", album: "Set A", duration: 264)
    private var lyrics: LyricsDocument {
        LRCParser.parse("""
        [00:10.00]Find the copper key
        [00:15.00]Read the paper map
        [00:19.50]Follow the blue thread
        """, source: "Synthetic")
    }

    private func heard(_ offset: Double) -> [LyricAlignment.Heard] {
        [("Find", 10), ("the", 10.6), ("copper", 11), ("key", 11.4),
         ("read", 15.16), ("the", 15.7), ("paper", 16.2), ("map", 16.8),
         ("follow", 19.43), ("the", 20.2), ("blue", 20.6), ("thread", 21.5)].map {
            LyricAlignment.Heard($0.0, at: $0.1 + offset)
        }
    }

    func testEstimateBothDirectionsWithoutUsingTrackLength() throws {
        for offset in [-8.0, -1, 0, 1, 8] {
            let result = try XCTUnwrap(LyricAlignment.estimate(lyrics, heard: heard(offset)))
            XCTAssertEqual(result.matchedLines, 3)
            XCTAssertEqual(result.timing.offset, offset, accuracy: 0.01)
            XCTAssertEqual(result.timing.rate, 1)
        }
    }

    func testPunctuationAndJitterLeaveReliableOnsetsIntact() throws {
        var sample = heard(8)
        sample[2] = .init("copper", at: 18.55)
        sample.insert(.init(",", at: 10), at: 1)
        sample.append(.init("  。", at: 10))
        let match = try XCTUnwrap(LyricAlignment.estimate(lyrics, heard: sample))
        XCTAssertEqual(match.matchedLines, 3)
        XCTAssertEqual(match.timing.offset, 8, accuracy: 0.01)
        sample[3] = .init("copper", at: 18.549)
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: sample))
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: heard(8) + [.init("second verse", at: 11)]))
    }

    func testClipRelativeSentinelAndTrueRegressionAreDistinct() throws {
        let words = [("Find", 0.0, 0.3), ("the", 0.3, 0.1), ("copper", 0.29, 0.3),
                     ("key", 1.0, 0.2), ("，", 0.0, 0.0), ("Read the paper map", 5.0, 2.0),
                     ("Follow the blue thread", 9.5, 2.0)]
        let spoken = LyricAlignment.timedWords(words + [("now", 0, 0)], clipStart: 18, clipLength: 15)
        XCTAssertEqual(spoken.count, 6)
        XCTAssertEqual(spoken.first?.start, 18)
        XCTAssertEqual(spoken[1].start, spoken[2].start)
        let match = try XCTUnwrap(LyricAlignment.estimate(lyrics, heard: spoken))
        XCTAssertEqual(match.timing.offset, 8, accuracy: 0.01)
        let oneReal = LyricAlignment.timedWords([
            ("Find the copper key", 0.0, 0.0), ("Read the paper map", 5.0, 1.0)
        ], clipStart: 18, clipLength: 15)
        XCTAssertEqual(oneReal.count, 1)
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: oneReal))
        let edge = LyricAlignment.timedWords([("a", 0.4, 0.1), ("b", 0.35, 0.1)], clipStart: 0, clipLength: 2)
        XCTAssertEqual(edge.map(\.start), [0.4, 0.4])
        XCTAssertTrue(LyricAlignment.timedWords([("a", 0.4, 0.1), ("b", 0.349, 0.1)],
                                               clipStart: 0, clipLength: 2).isEmpty)
        for (time, duration) in [(0.0, 0.2), (4, 0), (-0.01, 1), (9.44, 1),
                                 (.nan, 1), (.infinity, 1), (9.6, -.infinity), (9.7, .nan)] {
            let invalid = LyricAlignment.timedWords(words + [("now", time, duration)], clipStart: 18, clipLength: 15)
            XCTAssertTrue(invalid.isEmpty)
        }
    }

    func testDeduplicatesAvailableLanguagesAndFallsBackAcrossChineseScripts() {
        func chosen(_ languages: [String?], _ installed: Set<String>) -> [String] {
            LyricAlignment.offlineRecognizers(for: languages) { installed.contains($0) ? $0 : nil }
        }
        XCTAssertEqual(chosen(["zh-Hant", "zh-Hans"], ["zh-CN"]), ["zh-CN"])
        XCTAssertEqual(chosen(["zh-Hans", "zh-Hant"], ["zh-TW"]), ["zh-TW"])
        XCTAssertEqual(chosen(["zh-Hant", "zh-Hans", "en", "en-US", "ja", "ko"],
                              ["zh-CN", "zh-TW", "ja-JP", "en-US", "ko-KR"]), ["zh-TW", "en-US", "ja-JP"])
        XCTAssertEqual(chosen(["fr", "en", "zh-Hant", "ja", "ko"], ["ko-KR", "ja-JP", "zh-CN"]),
                       ["zh-CN", "ja-JP", "ko-KR"])
        XCTAssertEqual(chosen([nil, "ja"], ["ja-JP", "en-US"]), ["ja-JP", "en-US"])
        XCTAssertTrue(chosen(["en", "ja", "zh-Hant"], []).isEmpty)
    }

    func testMultilingualSelectionDoesNotPoolWeakMatchesOrFollowCallbackOrder() throws {
        let other = LRCParser.parse("[00:10]打开蓝色画本\n[00:15]找到绿灯", source: "B")
        let chinese: [LyricAlignment.Heard] = [.init("打開藍色畫本", at: 12), .init("找到綠燈", at: 17)]
        let english = heard(8)
        for samples in [[english, chinese], [chinese, english]] {
            let match = try XCTUnwrap(LyricAlignment.select(in: [other, lyrics], observations: samples))
            XCTAssertEqual(match.index, 1)
            XCTAssertEqual(match.suggestion.matchedLines, 3)
        }
        XCTAssertNil(LyricAlignment.select(in: [lyrics], observations: [Array(english.prefix(4)), Array(english.suffix(4))]))
        XCTAssertNil(LyricAlignment.select(in: [lyrics], observations: [english, heard(1)]))
        XCTAssertNil(LyricAlignment.select(in: [other, lyrics], observations: [chinese, Array(english.prefix(8))]))
    }

    func testEquivalentDraftIgnoresOnlyEmptyInterludes() throws {
        let sample = lyrics.lines.map { LyricAlignment.Heard($0.text, at: $0.time + 8) }
        var other = LRCParser.parse("""
        [00:00]
        [00:10]Find the copper key
        [00:12]
        [00:15]Read the paper map
        [00:19.50]Follow the blue thread
        [00:23]
        """, source: "interludes")
        for drafts in [[other, lyrics], [lyrics, other]] {
            XCTAssertEqual(LyricAlignment.select(in: drafts, heard: sample)?.index, 0)
        }
        other.lines[2].text = "Extra phrase"
        XCTAssertNil(LyricAlignment.select(in: [lyrics, other], heard: sample))
        other.lines[2].text = ""
        other.lines[3].time += 0.36
        XCTAssertNil(LyricAlignment.select(in: [lyrics, other], heard: sample))
    }

    func testThreeTiedTranscriptsCannotBridgeConflictingClocks() {
        var early = lyrics, late = lyrics
        early.lines[2].time -= 0.30
        late.lines[2].time += 0.30
        let sample = lyrics.lines.map { LyricAlignment.Heard($0.text, at: $0.time + 8) }
        for drafts in [[lyrics, early, late], [early, lyrics, late], [late, early, lyrics]] {
            XCTAssertNil(LyricAlignment.select(in: drafts, heard: sample))
        }
        for offsets in [[8, 7.7, 8.3], [7.7, 8, 8.3], [8.3, 8, 7.7]] {
            XCTAssertNil(LyricAlignment.select(in: [lyrics], observations: offsets.map(heard)))
        }
        XCTAssertNotNil(LyricAlignment.select(in: [lyrics, early], heard: sample))
    }

    func testNegativeZeroUsesTheExistingPositiveZeroTimingKey() {
        var original = track
        original.duration = 0
        var document = lyrics
        document.lines[0].time = 0
        let key = LyricTiming.key(for: original, document: document)
        XCTAssertNotNil(key)
        original.duration = -0.0
        XCTAssertEqual(key, LyricTiming.key(for: original, document: document))
        document.lines[0].time = -0.0
        XCTAssertEqual(key, LyricTiming.key(for: original, document: document))
        document.lines[0].time = 0.001
        XCTAssertNotEqual(key, LyricTiming.key(for: original, document: document))
    }

    func testMinorRecognitionMistakeAndNoiseDoNotChangeClock() throws {
        var sample = heard(8)
        sample[2] = .init("coper", at: sample[2].start)
        sample.insert(.init("noise", at: 15.8), at: 0)
        let result = try XCTUnwrap(LyricAlignment.estimate(lyrics, heard: sample))
        XCTAssertEqual(result.matchedLines, 3)
        XCTAssertEqual(result.timing.offset, 8, accuracy: 0.1)
    }

    func testOneSampleCanSelectCoverOverWrongSameNameHitButNotBreakConflictingTies() throws {
        let unrelated = LRCParser.parse("[00:11]Other opening words\n[00:16]Other closing words", source: "other")
        var equivalent = lyrics
        for i in equivalent.lines.indices { equivalent.lines[i].time += 2 }
        let correct = try XCTUnwrap(LyricAlignment.select(in: [unrelated, lyrics, equivalent], heard: heard(8)))
        XCTAssertEqual(correct.index, 1)
        XCTAssertEqual(correct.suggestion.timing.offset, 8, accuracy: 0.001)
        equivalent.lines.append(.init(id: 3, time: 65, text: "extra verse"))
        XCTAssertNil(LyricAlignment.select(in: [lyrics, equivalent], heard: heard(8)))
        XCTAssertNil(LyricAlignment.select(in: [unrelated], heard: heard(8)))
    }

    func testSimplifiedTraditionalAndWordBoundaries() throws {
        let doc = LRCParser.parse("[00:09.00]打开，蓝色画本！\n[00:15.00]找到绿灯", source: "Synthetic")
        let sample: [LyricAlignment.Heard] = [
            .init("打開", at: 10), .init("藍色", at: 10.5), .init("畫本", at: 13),
            .init("找", at: 16), .init("到", at: 16.2), .init("綠燈", at: 17)
        ]
        let aligned = try XCTUnwrap(LyricAlignment.estimate(doc, heard: sample))
        XCTAssertEqual(aligned.timing.offset, 1, accuracy: 0.001)
    }

    func testRejectsInsufficientEvidenceSilenceDifferentSongAndRepeatedChorus() {
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: []))
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: Array(heard(1).prefix(5))))
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: [.init("another phrase", at: 10), .init("along the path", at: 16)]))
        let repeats = LRCParser.parse("[00:10]Counting objects\n[00:16]Counting objects", source: "test")
        XCTAssertNil(LyricAlignment.estimate(repeats, heard: [.init("Counting objects", at: 11), .init("Counting objects", at: 17)]))
        var ambiguous = lyrics
        ambiguous.lines += lyrics.lines.map { LyricLine(id: $0.id + 3, time: $0.time + 14, text: $0.text) }
        XCTAssertNil(LyricAlignment.estimate(ambiguous, heard: heard(1)))
    }

    func testRejectsBadTimestampsAndInconsistentOffsets() {
        var changed = heard(0)
        changed[3] = .init("key", at: .nan)
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: changed))
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: heard(21)))
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: heard(0).reversed()))
        XCTAssertNil(LyricAlignment.estimate(lyrics, heard: [
            .init("Find the copper key", at: 10), .init("Read the paper map", at: 16.5),
            .init("Follow the blue thread", at: 24)
        ]))
        XCTAssertNil(LyricAlignment.estimate(LRCParser.parse("plain words", source: "test"), heard: heard(0)))
    }

    func testSingleTapWithGlobalDelayAndTwoTapDriftAreReversible() throws {
        let global = 0.5
        let first = LyricTiming.Anchor(lineTime: 10, playbackTime: 18.5 - global)
        let one = try XCTUnwrap(LyricTiming.aligned(to: first))
        XCTAssertEqual(one.offset, 8)
        XCTAssertEqual(one.rate, 1)
        let second = LyricTiming.Anchor(lineTime: 110, playbackTime: 121.5 - global)
        let two = try XCTUnwrap(LyricTiming.aligned(to: first, and: second))
        XCTAssertEqual(two.rate, 1.03, accuracy: 0.0001)
        XCTAssertEqual(two.playbackTime(for: 110) + global, 121.5, accuracy: 0.01)
        XCTAssertEqual(two.lyricTime(at: 18.5 - global), 10, accuracy: 0.001)
        for point in stride(from: 0.0, to: 264.0, by: 0.35) {
            let playing = two.playbackTime(for: point) + global
            XCTAssertEqual(two.lyricTime(at: playing - global), point, accuracy: 0.00001)
        }
    }

    func testGuardUnreasonableCorrections() {
        let start = LyricTiming.Anchor(lineTime: 10, playbackTime: 18)
        XCTAssertNil(LyricTiming.aligned(to: start, and: .init(lineTime: 21, playbackTime: 29)))
        XCTAssertNil(LyricTiming.aligned(to: start, and: .init(lineTime: 50, playbackTime: 82)))
        XCTAssertNil(LyricTiming.aligned(to: start, and: .init(lineTime: 82, playbackTime: 7)))
        XCTAssertNil(LyricTiming(offset: .infinity))
        XCTAssertNil(LyricTiming(offset: 62))
        XCTAssertNil(LyricTiming(offset: 1, rate: .nan))
        XCTAssertNil(LyricTiming(offset: 0, rate: 0))
    }

    func testSongKeyIgnoresTranslationsButNotNewDraftOrChangedStationMetadata() throws {
        let key = try XCTUnwrap(LyricTiming.key(for: track, document: lyrics))
        XCTAssertEqual(key.count, 64)
        XCTAssertFalse(key.contains(track.title))
        var doc = lyrics
        doc.lines[1].translation = "translation"
        XCTAssertEqual(key, LyricTiming.key(for: track, document: doc))
        doc.lines[1].time += 0.01
        XCTAssertNotEqual(key, LyricTiming.key(for: track, document: doc))
        doc = lyrics
        doc.lines[0].text = "different phrase"
        XCTAssertNotEqual(key, LyricTiming.key(for: track, document: doc))
        var other = track
        other.album = "Set B"
        XCTAssertNotEqual(key, LyricTiming.key(for: other, document: lyrics))
        other = track
        other.title += " (feat. Guest)"
        XCTAssertNotEqual(key, LyricTiming.key(for: other, document: lyrics))
        other = track
        other.artist += " (with Guest)"
        XCTAssertNotEqual(key, LyricTiming.key(for: other, document: lyrics))
        other = track
        other.id = "music:other"
        XCTAssertNotEqual(key, LyricTiming.key(for: other, document: lyrics))
        other.id = "spotify:track:local"
        XCTAssertNotEqual(key, LyricTiming.key(for: other, document: lyrics))
        XCTAssertNil(LyricTiming.key(for: track, document: LRCParser.parse("plain", source: "fake")))
    }

    func testOfflinePlanReportsSkippedLanguagesExplicitly() {
        let plan = LyricAlignment.offlinePlan(for: ["ja", "en", "ko", "zh-Hant", nil]) { id in
            ["en-US", "zh-CN"].contains(id) ? id : nil
        }
        XCTAssertEqual(plan.selected.map(\.identifier), ["en-US", "zh-CN"])
        XCTAssertEqual(plan.selected.map(\.base), ["en", "zh"])
        XCTAssertEqual(plan.skipped, ["ja", "ko"])

        let allInstalled = LyricAlignment.offlinePlan(for: ["ja", "ko", "en"]) { $0 }
        XCTAssertEqual(allInstalled.selected.map(\.identifier), ["ja-JP", "ko-KR", "en-US"])
        XCTAssertTrue(allInstalled.skipped.isEmpty)
    }

    func testEvaluateDistinguishesAmbiguousMultiDraftTiesFromSingleDraftConflict() {
        var variantA = lyrics
        variantA.lines.append(.init(id: 99, time: 60, text: "Outro A"))
        var variantB = lyrics
        variantB.lines.append(.init(id: 99, time: 62, text: "Outro B"))

        // Two distinct drafts both match 3 lines cleanly, but differ in full timeline:
        // select() still refuses to auto-pick, while evaluate() exposes both for highlight!
        let outcome = LyricAlignment.evaluate(in: [variantA, variantB], observations: [heard(8)])
        if case .ambiguous(let selections) = outcome {
            XCTAssertEqual(selections.map(\.index), [0, 1])
            XCTAssertEqual(selections.map(\.suggestion.matchedLines), [3, 3])
        } else {
            XCTFail("Expected .ambiguous for two non-equivalent tied drafts, got \(outcome)")
        }
        XCTAssertNil(LyricAlignment.select(in: [variantA, variantB], observations: [heard(8)]))

        // Single draft with conflicting clocks still returns .noMatch (never .ambiguous).
        let conflict = LyricAlignment.evaluate(in: [lyrics], observations: [heard(8), heard(1)])
        XCTAssertEqual(conflict, .noMatch)
    }

    func testEvaluateRankedUsesPrimaryFirstAndFallsBackToWholeClipAlternative() throws {
        let misheardPrimary: [LyricAlignment.Heard] = [
            .init("unrelated", at: 18), .init("noise", at: 23), .init("words", at: 27.5),
        ]
        let altGood = heard(8)
        // Primary fails -> alternative rescues match.
        let rescued = LyricAlignment.evaluateRanked(in: [lyrics], runs: [[misheardPrimary, altGood]])
        if case .matched(let sel) = rescued {
            XCTAssertEqual(sel.index, 0)
            XCTAssertEqual(sel.suggestion.timing.offset, 8, accuracy: 0.01)
        } else {
            XCTFail("Expected alternative to rescue match, got \(rescued)")
        }

        // When primary already matches cleanly, a conflicting secondary alternative must not cancel it.
        let primaryWins = LyricAlignment.evaluateRanked(in: [lyrics], runs: [[heard(8), heard(1)]])
        if case .matched(let sel) = primaryWins {
            XCTAssertEqual(sel.suggestion.timing.offset, 8, accuracy: 0.01)
        } else {
            XCTFail("Expected primary match to win cleanly, got \(primaryWins)")
        }
    }

    func testContextualPhrasesSelectNearPlaybackWindowAndCapBudget() {
        let longDoc = LRCParser.parse("""
        [00:02.00]Opening line far earlier
        [00:40.00]Find the copper key
        [00:45.00]♪
        [00:48.00]Read the paper map
        [00:52.00]Find the copper key
        [02:30.00]Far later verse
        """, source: "Synthetic")
        let near = LyricAlignment.contextualPhrases(for: [longDoc], around: 50, limit: 10)
        XCTAssertEqual(near, ["Find the copper key", "Read the paper map"])
        let fallback = LyricAlignment.contextualPhrases(for: [longDoc], around: 500, limit: 2)
        XCTAssertEqual(fallback.count, 2)
    }

    func testFastCharacterLevelJapaneseTranscriptBeyond400RunsAlignsCleanly() throws {
        let jaDoc = LRCParser.parse("""
        [00:10.00]残酷な天使のように
        [00:15.00]少年よ神話になれ
        [00:20.00]蒼い風がいま胸のドアを叩いても
        """, source: "Synthetic")
        var stream: [LyricAlignment.Heard] = []
        // Prefix 420 filler single-char runs spanning 0.0..11.5s, then exact onset lyrics at +2.0s offset.
        for i in 0..<420 {
            stream.append(.init("あ", at: Double(i) * 0.025))
        }
        let phrases: [(String, Double)] = [
            ("残酷な天使のように", 12.0),
            ("少年よ神話になれ", 17.0),
            ("蒼い風がいま胸のドアを叩いても", 22.0),
        ]
        for (line, start) in phrases {
            for (idx, ch) in line.enumerated() {
                stream.append(.init(String(ch), at: start + Double(idx) * 0.15))
            }
        }
        let matched = try XCTUnwrap(LyricAlignment.estimate(jaDoc, heard: stream))
        XCTAssertEqual(matched.matchedLines, 3)
        XCTAssertEqual(matched.timing.offset, 2.0, accuracy: 0.05)
    }

    func testEvaluateRankedNeverPromotesEmptyPrimaryOrOverridesPrimaryConflict() {
        // S08: English primary matches draft 0; Japanese primary is empty while its alt1 matches draft 1.
        // Slot 0 must stay empty so alt1 is NOT promoted into tier 0 to create a false tie!
        let jaDoc = LRCParser.parse("[00:10]打开蓝色画本\n[00:15]找到绿灯\n[00:20]看见微光", source: "B")
        let jaAlt: [LyricAlignment.Heard] = [.init("打开蓝色画本", at: 12), .init("找到绿灯", at: 17), .init("看见微光", at: 22)]
        let s08 = LyricAlignment.evaluateRanked(
            in: [lyrics, jaDoc],
            runs: [[heard(8)], [[], jaAlt]]
        )
        if case .matched(let sel) = s08 {
            XCTAssertEqual(sel.index, 0)
        } else {
            XCTFail("Expected English primary to win without false alt promotion, got \(s08)")
        }

        // M10: Primary tier has conflicting clocks (+3s and +4s) on the same draft.
        // Even though tier 1 has a clean single observation (+4.2s), primary conflict MUST block fallback!
        let m10 = LyricAlignment.evaluateRanked(
            in: [lyrics],
            runs: [[heard(3), heard(4.2)], [heard(4), []]]
        )
        XCTAssertEqual(m10, .noMatch)
    }

    func testLanguageDisplayNameLocalizesUnknownISOShortCodes() {
        let pa = LyricAlignment.languageDisplayName(for: "pa")
        XCTAssertNotEqual(pa, "PA")
        XCTAssertFalse(pa.isEmpty)
    }

    func testSingleTranscriptRepeatedChorusConflictBlocksLowerTierFallback() {
        // P1-03 (T01/T02/X07): A single transcript matches two identical choruses
        // in draft 0 equally well (+3s and -9s). That internal conflict MUST block
        // falling through to a lower-ranked alternative that matches unrelated draft 1.
        let repeatChorus = LRCParser.parse("""
        [00:10.00]Garden window opens
        [00:15.00]Wooden stairs descend
        [00:22.00]Garden window opens
        [00:27.00]Wooden stairs descend
        """, source: "A")
        let unrelated = LRCParser.parse("""
        [00:10.00]Check the copper cable
        [00:15.00]Enter the room slowly
        [00:19.50]Confirm the parcel number
        """, source: "B")
        let repeatedObs: [LyricAlignment.Heard] = [
            .init("Garden window opens", at: 13),
            .init("Wooden stairs descend", at: 18),
        ]
        let altUnrelated: [LyricAlignment.Heard] = [
            .init("Check the copper cable", at: 13),
            .init("Enter the room slowly", at: 18),
            .init("Confirm the parcel number", at: 22.5),
        ]
        // T01: conflict in tier 0 blocks tier 1
        XCTAssertEqual(
            LyricAlignment.evaluateRanked(in: [repeatChorus, unrelated], runs: [[repeatedObs, altUnrelated]]),
            .noMatch
        )
        // T02: conflict in tier 1 blocks tier 2
        XCTAssertEqual(
            LyricAlignment.evaluateRanked(in: [repeatChorus, unrelated], runs: [[[], repeatedObs, altUnrelated]]),
            .noMatch
        )
    }
}
