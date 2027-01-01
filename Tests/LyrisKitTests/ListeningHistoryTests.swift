import Foundation
import XCTest
@testable import LyrisKit

final class ListeningHistoryTests: XCTestCase {
    private var rootDirectory: URL!
    private var historyDirectory: URL!
    private var trashDirectory: URL!
    private var calendar: Calendar!
    private var timeZone: TimeZone!

    override func setUp() {
        super.setUp()
        L10n.language = .chinese
        rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyris-history-tests-\(UUID().uuidString)", isDirectory: true)
        historyDirectory = rootDirectory.appendingPathComponent("History", isDirectory: true)
        trashDirectory = rootDirectory.appendingPathComponent("MockTrash", isDirectory: true)
        timeZone = TimeZone(identifier: "America/Los_Angeles")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        calendar = cal
    }

    override func tearDown() {
        L10n.language = .chinese
        try? FileManager.default.removeItem(at: rootDirectory)
        super.tearDown()
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = timeZone
        return calendar.date(from: components)!
    }

    // MARK: - 1. Qualifying Thresholds (30s / 50%), Rapid Skip, Pause, Scrub, Toggle

    func testThirtySecondAndFiftyPercentThresholdsRejectRapidSkipsAndScrubs() {
        var tracker = ListeningSessionTracker(isEnabled: true)
        let baseDate = makeDate(2026, 12, 16, 10, 0, 0)

        let normalSong = Track(
            id: "spotify:track:normal",
            title: "夜曲",
            artist: "周杰伦",
            album: "十一月的萧邦",
            duration: 226
        )
        let skippedSong = Track(
            id: "spotify:track:skip",
            title: "秒切路过",
            artist: "测试歌手",
            album: "测试专辑",
            duration: 210
        )
        let shortInterlude = Track(
            id: "music:SHORT01",
            title: "Dawn Interlude",
            artist: "Lyris Quartet",
            album: "Vignettes",
            duration: 36 // 50% = 18s
        )

        XCTAssertEqual(ListeningSessionTracker.qualifyingSeconds(forDuration: 226), 30, accuracy: 0.001)
        XCTAssertEqual(ListeningSessionTracker.qualifyingSeconds(forDuration: 36), 18, accuracy: 0.001)

        // 1) Rapid skip after 12s + forward seek jump to 140s after 1s -> must emit 0 plays.
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: skippedSong, state: .playing, position: 0),
            source: .spotify,
            at: 0,
            now: baseDate
        ).isEmpty)
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: skippedSong, state: .playing, position: 12),
            source: .spotify,
            at: 12,
            now: baseDate.addingTimeInterval(12)
        ).isEmpty)
        // Scrub bar jumped to 140s in 1 second of real time: only 1s of actual audio played (total 13s < 30s).
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: skippedSong, state: .playing, position: 140),
            source: .spotify,
            at: 13,
            now: baseDate.addingTimeInterval(13)
        ).isEmpty)

        // 2) Switch to normalSong: play 20s, pause for 300s (paused time ignored), resume 9s (29s < 30s), then 1s (30s -> qualifies!).
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 0),
            source: .spotify,
            at: 14,
            now: baseDate.addingTimeInterval(14)
        ).isEmpty)
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 20),
            source: .spotify,
            at: 34,
            now: baseDate.addingTimeInterval(34)
        ).isEmpty)
        // Pause at 20s
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: normalSong, state: .paused, position: 20),
            source: .spotify,
            at: 34,
            now: baseDate.addingTimeInterval(34)
        ).isEmpty)
        // 5 minutes pass while paused -> must NOT qualify!
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 20),
            source: .spotify,
            at: 334,
            now: baseDate.addingTimeInterval(334)
        ).isEmpty)
        // Play 9 more seconds -> 29s total -> still below 30s.
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 29),
            source: .spotify,
            at: 343,
            now: baseDate.addingTimeInterval(343)
        ).isEmpty)
        // Play 1 more second -> 30s total -> qualifies as 1 valid play!
        let qualifiedAt = baseDate.addingTimeInterval(344)
        let actionsAt30 = tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 30),
            source: .spotify,
            at: 344,
            now: qualifiedAt
        )
        XCTAssertEqual(actionsAt30, [
            .recordPlay(track: normalSong, source: .spotify, playedAt: qualifiedAt, listenedSeconds: 30),
        ])

        // Keep listening up to 90s and switch to shortInterlude -> flushes updated listenedSeconds = 90s!
        _ = tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 90),
            source: .spotify,
            at: 404,
            now: baseDate.addingTimeInterval(404)
        )
        let switchActions = tracker.observe(
            PlayerSnapshot(track: shortInterlude, state: .playing, position: 0),
            source: .appleMusic,
            at: 405,
            now: baseDate.addingTimeInterval(405)
        )
        // At t=404 (60s after 30s), periodic flush already updated to 90s, so switch emits no duplicate.
        XCTAssertTrue(switchActions.isEmpty)

        // 3) Short 36s track qualifies right at 18s (50% of 36s).
        XCTAssertTrue(tracker.observe(
            PlayerSnapshot(track: shortInterlude, state: .playing, position: 17),
            source: .appleMusic,
            at: 422,
            now: baseDate.addingTimeInterval(422)
        ).isEmpty)
        let shortQualifiedAt = baseDate.addingTimeInterval(423)
        let shortActions = tracker.observe(
            PlayerSnapshot(track: shortInterlude, state: .playing, position: 18),
            source: .appleMusic,
            at: 423,
            now: shortQualifiedAt
        )
        XCTAssertEqual(shortActions, [
            .recordPlay(track: shortInterlude, source: .appleMusic, playedAt: shortQualifiedAt, listenedSeconds: 18),
        ])

        // 4) Turning off master switch stops all recording immediately.
        tracker.isEnabled = false
        let disabledActions = tracker.observe(
            PlayerSnapshot(track: normalSong, state: .playing, position: 45),
            source: .spotify,
            at: 500,
            now: baseDate.addingTimeInterval(500)
        )
        XCTAssertTrue(disabledActions.isEmpty)
    }

    // MARK: - 2. Single-Track Repeat (+1 on Loop) & Mid-Song Rewind Safety

    func testSingleTrackRepeatIncrementsPlayCountWhileMidSongRewindDoesNot() async {
        let store = ListeningHistoryStore(directory: historyDirectory, fallbackTrashDirectory: trashDirectory)
        var tracker = ListeningSessionTracker(isEnabled: true)
        let t0 = makeDate(2026, 12, 16, 15, 0, 0)
        let track = Track(
            id: "music:790BEEF1B4911716",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            duration: 100
        )

        func feed(pos: TimeInterval, uptime: TimeInterval) async {
            let actions = tracker.observe(
                PlayerSnapshot(track: track, state: .playing, position: pos, repeatMode: .one),
                source: .appleMusic,
                at: uptime,
                now: t0.addingTimeInterval(uptime)
            )
            for action in actions {
                switch action {
                case .recordPlay(let t, let src, let playedAt, let secs):
                    await store.recordPlay(track: t, source: src, playedAt: playedAt, listenedSeconds: secs)
                case .updatePlayDuration(let key, let playedAt, let secs):
                    await store.updatePlayDuration(key: key, playedAt: playedAt, listenedSeconds: secs)
                }
            }
        }

        // Cycle 1: 0s -> 30s qualifies Play #1
        await feed(pos: 0, uptime: 0)
        await feed(pos: 30, uptime: 30)
        var entries = await store.entries()
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.record.totalPlays, 1)

        // Mid-song rewind from 70s back to 58s (still mid-song, > 15s from start): MUST NOT count as Play #2!
        await feed(pos: 70, uptime: 70)
        await feed(pos: 58, uptime: 71)
        await feed(pos: 98, uptime: 111)
        entries = await store.entries()
        XCTAssertEqual(entries.first?.record.totalPlays, 1)

        // Single-track repeat wraps from 98s back to 1s: finalizes Cycle 1, starts Cycle 2.
        await feed(pos: 1, uptime: 114)
        // Playing only 15s into Cycle 2 is not yet 30s -> still 1 play.
        await feed(pos: 15, uptime: 128)
        entries = await store.entries()
        XCTAssertEqual(entries.first?.record.totalPlays, 1)

        // Playing to 31s in Cycle 2 crosses 30s threshold -> automatically +1 (totalPlays == 2)!
        await feed(pos: 31, uptime: 144)
        entries = await store.entries()
        XCTAssertEqual(entries.first?.record.totalPlays, 2)
        XCTAssertEqual(entries.first?.record.plays.count, 2)
        // Cycle 1 recorded the full ~112s listened (including the 12s rewound verse)!
        XCTAssertGreaterThanOrEqual(entries.first?.record.plays.first?.listenedSeconds ?? 0, 110)
    }

    // MARK: - 3. Readable Finder Originals & Manual Finder Deletion + Refresh Recalculation

    func testFinderReadableJSONAndManualDeletionRefreshSync() async throws {
        let store = ListeningHistoryStore(directory: historyDirectory, fallbackTrashDirectory: trashDirectory)
        let appleSong = Track(id: "music:1", title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 269)
        let spotifySong = Track(id: "spotify:track:2", title: "Morning Light", artist: "Lyris", album: "Aurora", duration: 200)

        let d1 = makeDate(2026, 12, 16, 9, 0, 0)
        let d2 = makeDate(2026, 12, 16, 9, 10, 0)
        let rawApple = await store.recordPlay(track: appleSong, source: .appleMusic, playedAt: d1, listenedSeconds: 269)
        let rawSpotify = await store.recordPlay(track: spotifySong, source: .spotify, playedAt: d2, listenedSeconds: 200)
        let storedApple = try XCTUnwrap(rawApple)
        let storedSpotify = try XCTUnwrap(rawSpotify)

        // Verify Finder-readable file names and pretty-printed indented JSON contents.
        XCTAssertTrue(storedApple.fileURL.lastPathComponent.hasPrefix("晴天 - 周杰伦 [AppleMusic·"))
        XCTAssertTrue(storedApple.fileURL.lastPathComponent.hasSuffix("].json"))
        XCTAssertTrue(storedSpotify.fileURL.lastPathComponent.hasPrefix("Morning Light - Lyris [Spotify·"))

        let rawJSON = try String(contentsOf: storedApple.fileURL, encoding: .utf8)
        XCTAssertTrue(rawJSON.contains("\n  \"title\" : \"晴天\""))
        XCTAssertTrue(rawJSON.contains("\"source\" : \"appleMusic\""))
        XCTAssertTrue(rawJSON.contains("\"playedAt\" : \"2026-12-16T17:00:00Z\""))

        // Simulate user manually dragging `Morning Light` to Trash in Finder.
        try FileManager.default.removeItem(at: storedSpotify.fileURL)

        // Late duration flush on a manually deleted file must NOT resurrect it.
        let resurrected = await store.updatePlayDuration(key: storedSpotify.record.key, playedAt: d2, listenedSeconds: 205)
        XCTAssertNil(resurrected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedSpotify.fileURL.path))

        // Clicking "刷新" (`reloadFromDisk`) immediately recalculates recent items and all stats.
        let refreshed = await store.reloadFromDisk()
        XCTAssertEqual(refreshed.map(\.record.title), ["晴天"])
        let summary = ListeningHistoryAnalytics.summarize(entries: refreshed, range: .allTime, calendar: calendar)
        XCTAssertEqual(summary.uniqueTracks, 1)
        XCTAssertEqual(summary.totalPlays, 1)
        XCTAssertEqual(summary.spotifyPlays, 0)
        XCTAssertEqual(summary.appleMusicPlays, 1)
    }

    // MARK: - 4. Day / 7-Day / 30-Day / All-Time Aggregation, Rankings & Duration Formatting

    func testDayWeekMonthAggregationAndTopRankings() async {
        let store = ListeningHistoryStore(directory: historyDirectory, fallbackTrashDirectory: trashDirectory)
        let now = makeDate(2026, 12, 16, 18, 0, 0)

        let trackA = Track(id: "music:a", title: "七里香", artist: "周杰伦", album: "七里香", duration: 299)
        let trackB = Track(id: "music:b", title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 269)
        let trackC = Track(id: "spotify:track:c", title: "夜に駆ける", artist: "YOASOBI", album: "THE BOOK", duration: 261)
        let trackD = Track(id: "spotify:track:d", title: "群青", artist: "YOASOBI", album: "THE BOOK", duration: 248)
        let trackE = Track(id: "spotify:track:e", title: "Yellow", artist: "Coldplay", album: "Parachutes", duration: 266)
        let trackF = Track(id: "music:f", title: "First Love", artist: "宇多田光", album: "First Love", duration: 257)

        // Today (2026-12-16): trackA x3, trackC x2
        for h in [10, 11, 12] {
            await store.recordPlay(track: trackA, source: .appleMusic, playedAt: makeDate(2026, 12, 16, h), listenedSeconds: 300)
        }
        for h in [14, 15] {
            await store.recordPlay(track: trackC, source: .spotify, playedAt: makeDate(2026, 12, 16, h), listenedSeconds: 260)
        }

        // 4 days ago (within Last 7 Days): trackA x1, trackB x2, trackD x2
        await store.recordPlay(track: trackA, source: .appleMusic, playedAt: makeDate(2026, 12, 12, 20), listenedSeconds: 300)
        await store.recordPlay(track: trackB, source: .appleMusic, playedAt: makeDate(2026, 12, 12, 21), listenedSeconds: 270)
        await store.recordPlay(track: trackB, source: .appleMusic, playedAt: makeDate(2026, 12, 12, 22), listenedSeconds: 270)
        await store.recordPlay(track: trackD, source: .spotify, playedAt: makeDate(2026, 12, 13, 9), listenedSeconds: 250)
        await store.recordPlay(track: trackD, source: .spotify, playedAt: makeDate(2026, 12, 13, 10), listenedSeconds: 250)

        // 18 days ago (within Last 30 Days, outside Last 7 Days): trackE x5
        for h in 10..<15 {
            await store.recordPlay(track: trackE, source: .spotify, playedAt: makeDate(2026, 11, 28, h), listenedSeconds: 266)
        }

        // 45 days ago (All Time only, outside Last 30 Days): trackA x2, trackF x1
        await store.recordPlay(track: trackA, source: .appleMusic, playedAt: makeDate(2026, 11, 1, 10), listenedSeconds: 300)
        await store.recordPlay(track: trackA, source: .appleMusic, playedAt: makeDate(2026, 11, 1, 11), listenedSeconds: 300)
        await store.recordPlay(track: trackF, source: .appleMusic, playedAt: makeDate(2026, 11, 1, 12), listenedSeconds: 257)

        let entries = await store.entries()

        // Today check: M vs N on trackA (3 today, 6 total!)
        let today = ListeningHistoryAnalytics.summarize(entries: entries, range: .today, sortOrder: .mostPlayed, relativeTo: now, calendar: calendar)
        XCTAssertEqual(today.totalPlays, 5)
        XCTAssertEqual(today.uniqueTracks, 2)
        XCTAssertEqual(today.appleMusicPlays, 3)
        XCTAssertEqual(today.spotifyPlays, 2)
        XCTAssertEqual(today.items.first?.title, "七里香")
        XCTAssertEqual(today.items.first?.periodPlays, 3)
        XCTAssertEqual(today.items.first?.totalPlays, 6)

        // Last 7 Days check: 10 plays across 4 songs;
        // 周杰伦 = 6 plays (4*300 + 2*270 = 1740s), YOASOBI = 4 plays (2*260 + 2*250 = 1020s)
        // Top Artists scales bars by actual listening seconds so equal-play artists still differentiate!
        let week = ListeningHistoryAnalytics.summarize(entries: entries, range: .last7Days, relativeTo: now, calendar: calendar)
        XCTAssertEqual(week.totalPlays, 10)
        XCTAssertEqual(week.uniqueTracks, 4)
        XCTAssertEqual(week.topArtists.map(\.artist), ["周杰伦", "YOASOBI"])
        XCTAssertEqual(week.topArtists.map(\.periodPlays), [6, 4])
        XCTAssertEqual(week.topArtists[0].proportion, 1.0, accuracy: 0.001)
        XCTAssertEqual(week.topArtists[1].proportion, 1020.0 / 1740.0, accuracy: 0.001)

        // Last 30 Days check: includes Coldplay (5 plays 18 days ago), excludes Nov 1 plays
        let month = ListeningHistoryAnalytics.summarize(entries: entries, range: .last30Days, relativeTo: now, calendar: calendar)
        XCTAssertEqual(month.totalPlays, 15)
        XCTAssertEqual(month.uniqueTracks, 5)
        XCTAssertEqual(month.topTracks.count, 5)
        XCTAssertEqual(month.topTracks.first?.title, "Yellow")
        XCTAssertEqual(month.topTracks.first?.periodPlays, 5)
        XCTAssertEqual(month.topArtists.count, 3)
        XCTAssertEqual(month.topArtists.map(\.artist), ["周杰伦", "Coldplay", "YOASOBI"])

        // All-Time + Spotify source filter check
        let allSpotify = ListeningHistoryAnalytics.summarize(
            entries: entries,
            range: .allTime,
            sourceFilter: .spotify,
            sortOrder: .mostPlayed,
            relativeTo: now,
            calendar: calendar
        )
        XCTAssertEqual(allSpotify.totalPlays, 9)
        XCTAssertEqual(allSpotify.appleMusicPlays, 0)
        XCTAssertEqual(allSpotify.spotifyPlays, 9)

        // Duration formatting check (`约 6 小时 18 分` & English `About 6 hr 18 min`)
        let sixHoursEighteen = Double(6 * 3600 + 18 * 60)
        XCTAssertEqual(ListeningDurationFormatter.string(seconds: sixHoursEighteen), "约 6 小时 18 分")
        L10n.language = .english
        XCTAssertEqual(ListeningDurationFormatter.string(seconds: sixHoursEighteen), "About 6 hr 18 min")
    }

    // MARK: - 5. Export Formats & Time-Window Prune to Trash Without Damaging Earlier Plays

    func testExportFormatsAndPeriodClearDeductsOnlySelectedRangeViaTrash() async throws {
        let store = ListeningHistoryStore(directory: historyDirectory, fallbackTrashDirectory: trashDirectory)
        let now = makeDate(2026, 12, 16, 20, 0, 0)

        let mixedSong = Track(id: "music:10", title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 269)
        let todayOnlySong = Track(id: "spotify:track:20", title: "Golden Hour", artist: "JVKE", album: "this is what ____ feels like", duration: 209)

        // mixedSong: 2 plays 15 days ago + 1 play today (total 3)
        await store.recordPlay(track: mixedSong, source: .appleMusic, playedAt: makeDate(2026, 12, 1, 10), listenedSeconds: 269)
        await store.recordPlay(track: mixedSong, source: .appleMusic, playedAt: makeDate(2026, 12, 1, 12), listenedSeconds: 269)
        await store.recordPlay(track: mixedSong, source: .appleMusic, playedAt: makeDate(2026, 12, 16, 18), listenedSeconds: 269)

        // todayOnlySong: 2 plays today only
        await store.recordPlay(track: todayOnlySong, source: .spotify, playedAt: makeDate(2026, 12, 16, 19, 0), listenedSeconds: 209)
        await store.recordPlay(track: todayOnlySong, source: .spotify, playedAt: makeDate(2026, 12, 16, 19, 10), listenedSeconds: 209)

        let todaySummary = ListeningHistoryAnalytics.summarize(
            entries: await store.entries(),
            range: .today,
            relativeTo: now,
            calendar: calendar
        )
        XCTAssertEqual(todaySummary.totalPlays, 3)
        XCTAssertEqual(todaySummary.uniqueTracks, 2)

        // Verify all 4 export formats (.csv, .md, .m3u8, .json)
        let csv = try ListeningHistoryExporter.exportString(summary: todaySummary, format: .csv, exportedAt: now)
        XCTAssertTrue(csv.contains("歌名,歌手,专辑,来源,本周期次数,总次数,首次播放时间,最近播放时间"))
        XCTAssertTrue(csv.contains("晴天,周杰伦,叶惠美,Apple Music,1,3,"))
        XCTAssertTrue(csv.contains("Golden Hour,JVKE,this is what ____ feels like,Spotify,2,2,"))

        let md = try ListeningHistoryExporter.exportString(summary: todaySummary, format: .markdown, exportedAt: now)
        XCTAssertTrue(md.contains("# Lyris 听歌足迹（今天）"))
        XCTAssertTrue(md.contains("**Golden Hour** — JVKE"))
        XCTAssertTrue(md.contains("**晴天** — 周杰伦 ·《叶惠美》"))

        let m3u8 = try ListeningHistoryExporter.exportString(summary: todaySummary, format: .m3u8, exportedAt: now)
        XCTAssertTrue(m3u8.hasPrefix("#EXTM3U\n"))
        XCTAssertTrue(m3u8.contains("#EXTINF:209,JVKE - Golden Hour\nspotify:track:20"))
        XCTAssertTrue(m3u8.contains("#EXTINF:269,周杰伦 - 晴天\n晴天 - 周杰伦"))

        let jsonData = try ListeningHistoryExporter.exportData(summary: todaySummary, format: .json, exportedAt: now)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedPayload = try decoder.decode(ListeningHistoryExporter.JSONExportPayload.self, from: jsonData)
        XCTAssertEqual(decodedPayload.summary.totalPlays, 3)
        XCTAssertEqual(decodedPayload.tracks.count, 2)

        XCTAssertEqual(
            ListeningHistoryExporter.replacingExtension(of: "Lyris-听歌足迹-今天-2026-12-16.csv", with: .markdown),
            "Lyris-听歌足迹-今天-2026-12-16.md"
        )

        // Now clear ONLY "Today" (`导出后清除这批记录（移入废纸篓）`):
        // - `todayOnlySong` had plays ONLY today -> moved to Trash, gone from History/
        // - `mixedSong` had 1 play today + 2 plays on Dec 1 -> pre-clear original moved to Trash,
        //   and rewritten in History/ with ONLY the 2 Dec 1 timestamps intact!
        let clearResult = await store.clearRecords(in: .today, relativeTo: now, calendar: calendar)
        XCTAssertEqual(clearResult.removedPlays, 3)
        XCTAssertEqual(clearResult.trashedFiles, 2)
        XCTAssertEqual(clearResult.keptPartialTracks, 1)

        // Both pre-clear originals must exist inside Trash (zero permanent deletions!).
        let trashedFiles = try FileManager.default.contentsOfDirectory(at: trashDirectory, includingPropertiesForKeys: nil)
        XCTAssertEqual(trashedFiles.count, 2)

        // Active History/ keeps ONLY mixedSong with its 2 earlier plays from Dec 1!
        let remaining = await store.reloadFromDisk()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.record.title, "晴天")
        XCTAssertEqual(remaining.first?.record.totalPlays, 2)
        XCTAssertEqual(remaining.first?.record.plays.count, 2)

        let afterTodaySummary = ListeningHistoryAnalytics.summarize(
            entries: remaining,
            range: .today,
            relativeTo: now,
            calendar: calendar
        )
        XCTAssertEqual(afterTodaySummary.totalPlays, 0)

        let afterAllTimeSummary = ListeningHistoryAnalytics.summarize(
            entries: remaining,
            range: .allTime,
            relativeTo: now,
            calendar: calendar
        )
        XCTAssertEqual(afterAllTimeSummary.totalPlays, 2)
    }

    // MARK: - 6. Isolation From Shared Translation Pack

    func testListeningHistoryNeverLeaksIntoSharedTranslationContributionPack() async {
        let lyricsRoot = rootDirectory.appendingPathComponent("Lyrics", isDirectory: true)
        let lyricsStore = LyricsStore(rootDirectory: lyricsRoot)
        let historyStore = ListeningHistoryStore(directory: historyDirectory, fallbackTrashDirectory: trashDirectory)

        let privateTrack = Track(id: "music:secret", title: "私人循环曲", artist: "秘密歌手", album: "私密专辑", duration: 180)
        await historyStore.recordPlay(track: privateTrack, source: .appleMusic, playedAt: makeDate(2026, 12, 16, 21), listenedSeconds: 180)

        let pack = await lyricsStore.exportSanitizedPack(generatedOn: "2026-12-16")
        XCTAssertTrue(pack.entries.isEmpty)
    }

    // MARK: - 7. Large Library (800+ Tracks) Search, Pagination & Expanded Top-N Rankings

    func testLargeLibrarySearchPaginationAndExpandedTopRankings() {
        let now = makeDate(2026, 12, 16, 20, 0, 0)
        var entries: [ListeningHistoryStore.StoredEntry] = []
        entries.reserveCapacity(820)
        for i in 1...820 {
            let artist = i <= 15 ? "Artist \(i)" : "Artist \((i % 12) + 1)"
            let title = i == 777 ? "晴天 Acoustic" : "Track #\(i)"
            let playCount = i <= 25 ? (30 - i) : 1
            let playedAt = now.addingTimeInterval(Double(-i * 60))
            let plays = (0..<playCount).map { offset in
                ListeningPlayEvent(playedAt: playedAt.addingTimeInterval(Double(-offset * 5)), listenedSeconds: 180)
            }
            let record = ListeningTrackRecord(
                key: "spotify:track:\(i)",
                title: title,
                artist: artist,
                album: "Album \(i % 20)",
                source: i.isMultiple(of: 2) ? .spotify : .appleMusic,
                trackID: nil,
                durationSeconds: 200,
                totalPlays: playCount,
                plays: plays
            )
            entries.append(
                ListeningHistoryStore.StoredEntry(
                    fileURL: historyDirectory.appendingPathComponent("track-\(i).json"),
                    record: record
                )
            )
        }

        // Expanded Top 20 tracks & Top 10 artists work cleanly without changing default Top 5/3.
        let expanded = ListeningHistoryAnalytics.summarize(
            entries: entries,
            range: .allTime,
            sortOrder: .mostPlayed,
            topTracksLimit: 20,
            topArtistsLimit: 10,
            relativeTo: now,
            calendar: calendar
        )
        XCTAssertEqual(expanded.uniqueTracks, 820)
        XCTAssertEqual(expanded.topTracks.count, 20)
        XCTAssertEqual(expanded.topArtists.count, 10)
        XCTAssertEqual(expanded.topTracks.first?.title, "Track #1")
        XCTAssertEqual(expanded.topTracks.first?.periodPlays, 29)

        // Page 1 of 17 (50 per page)
        let firstPage = ListeningHistoryAnalytics.filterAndPaginate(items: expanded.items, query: "", pageIndex: 0, pageSize: 50)
        XCTAssertEqual(firstPage.totalPages, 17)
        XCTAssertEqual(firstPage.items.count, 50)
        XCTAssertEqual(firstPage.displayStart, 1)
        XCTAssertEqual(firstPage.displayEnd, 50)

        // Jump straight to last page (clamping out-of-range page index cleanly)
        let lastPage = ListeningHistoryAnalytics.filterAndPaginate(items: expanded.items, query: "", pageIndex: 999, pageSize: 50)
        XCTAssertEqual(lastPage.pageIndex, 16)
        XCTAssertEqual(lastPage.items.count, 20)
        XCTAssertEqual(lastPage.displayStart, 801)
        XCTAssertEqual(lastPage.displayEnd, 820)

        // Instant search across 820 tracks finds track #777 regardless of page index
        let hit = ListeningHistoryAnalytics.filterAndPaginate(items: expanded.items, query: "晴天", pageIndex: 5, pageSize: 50)
        XCTAssertEqual(hit.filteredCount, 1)
        XCTAssertEqual(hit.pageIndex, 0)
        XCTAssertEqual(hit.items.first?.title, "晴天 Acoustic")
    }

    // MARK: - 8. Dynamic Source Availability (Hide Uninstalled Empty Spotify)

    func testSourceAvailabilityHidesSpotifyWhenUninstalledWithZeroPlays() {
        let now = makeDate(2027, 1, 1, 10, 0, 0)
        let amEntry = ListeningHistoryStore.StoredEntry(
            fileURL: historyDirectory.appendingPathComponent("am.json"),
            record: ListeningTrackRecord(
                key: "apple:drip",
                title: "DRIP",
                artist: "BABYMONSTER",
                album: "DRIP",
                source: .appleMusic,
                trackID: nil,
                durationSeconds: 180,
                totalPlays: 3,
                plays: [ListeningPlayEvent(playedAt: now, listenedSeconds: 180)]
            )
        )

        let amOnly = ListeningHistoryAnalytics.sourceAvailability(
            entries: [amEntry],
            appleMusicInstalled: true,
            spotifyInstalled: false
        )
        XCTAssertTrue(amOnly.showsAppleMusic)
        XCTAssertFalse(amOnly.showsSpotify)
        XCTAssertFalse(amOnly.showsSourceSelector)
        XCTAssertEqual(amOnly.availableFilters, [.all, .appleMusic])
        XCTAssertEqual(amOnly.normalizedFilter(.spotify), .all)
        XCTAssertEqual(amOnly.normalizedFilter(.appleMusic), .all)
        XCTAssertEqual(amOnly.normalizedFilter(.all), .all)

        // Keeping legacy Spotify history still shows Spotify even after uninstalling the app.
        let spEntry = ListeningHistoryStore.StoredEntry(
            fileURL: historyDirectory.appendingPathComponent("sp.json"),
            record: ListeningTrackRecord(
                key: "spotify:old",
                title: "Old Track",
                artist: "Artist",
                album: "Album",
                source: .spotify,
                trackID: nil,
                durationSeconds: 180,
                totalPlays: 1,
                plays: [ListeningPlayEvent(playedAt: now, listenedSeconds: 180)]
            )
        )
        let withLegacySpotify = ListeningHistoryAnalytics.sourceAvailability(
            entries: [amEntry, spEntry],
            appleMusicInstalled: true,
            spotifyInstalled: false
        )
        XCTAssertTrue(withLegacySpotify.showsAppleMusic)
        XCTAssertTrue(withLegacySpotify.showsSpotify)
        XCTAssertTrue(withLegacySpotify.showsSourceSelector)
        XCTAssertEqual(withLegacySpotify.availableFilters, [.all, .appleMusic, .spotify])
        XCTAssertEqual(withLegacySpotify.normalizedFilter(.spotify), .spotify)

        // Installed Spotify with zero history still exposes the Spotify selector.
        let installedSpotify = ListeningHistoryAnalytics.sourceAvailability(
            entries: [amEntry],
            appleMusicInstalled: true,
            spotifyInstalled: true
        )
        XCTAssertTrue(installedSpotify.showsSourceSelector)
        XCTAssertTrue(installedSpotify.showsSpotify)

        // Empty-play Spotify stub does not falsely keep Spotify visible when uninstalled.
        let emptySpEntry = ListeningHistoryStore.StoredEntry(
            fileURL: historyDirectory.appendingPathComponent("sp-empty.json"),
            record: ListeningTrackRecord(
                key: "spotify:empty",
                title: "Cleared",
                artist: "Artist",
                album: "Album",
                source: .spotify,
                trackID: nil,
                durationSeconds: 180,
                totalPlays: 0,
                plays: []
            )
        )
        let clearedSpotify = ListeningHistoryAnalytics.sourceAvailability(
            entries: [amEntry, emptySpEntry],
            appleMusicInstalled: true,
            spotifyInstalled: false
        )
        XCTAssertFalse(clearedSpotify.showsSpotify)
        XCTAssertFalse(clearedSpotify.showsSourceSelector)

        // Fallback when neither app is installed and no history exists keeps Apple Music.
        let fallback = ListeningHistoryAnalytics.sourceAvailability(
            entries: [],
            appleMusicInstalled: false,
            spotifyInstalled: false
        )
        XCTAssertTrue(fallback.showsAppleMusic)
        XCTAssertFalse(fallback.showsSpotify)
        XCTAssertEqual(fallback.normalizedFilter(.spotify), .all)
    }
}
