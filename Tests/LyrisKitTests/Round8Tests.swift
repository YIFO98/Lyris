import XCTest
@testable import LyrisKit

final class EdgeSnapTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1920, height: 1050)

    func testFarFromEverythingStaysPut() {
        let card = CGRect(x: 300, y: 300, width: 336, height: 122)
        XCTAssertEqual(EdgeSnap.offset(for: card, in: visible), .zero)
    }

    func testNearTheTopRightCornerSnapsBothWays() {
        // 10 from the right edge and 16 below the top: both within reach.
        let card = CGRect(x: 1920 - 336 - 10, y: 1050 - 122 - 16, width: 336, height: 122)
        let move = EdgeSnap.offset(for: card, in: visible)
        XCTAssertEqual(move.width, -2)
        XCTAssertEqual(move.height, 4)
        let placed = card.offsetBy(dx: move.width, dy: move.height)
        XCTAssertEqual(visible.maxX - placed.maxX, EdgeSnap.gap)
        XCTAssertEqual(visible.maxY - placed.maxY, EdgeSnap.gap)
    }

    func testSnappedPanelSurvivesTheLayoutClamp() {
        let display = DisplayDescriptor(id: 1, name: "External", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visibleFrame: visible, notch: nil, isBuiltIn: false, hasMenuBar: true)
        let card = CGRect(x: 1920 - 336 - 20, y: 400, width: 336, height: 122)
        let snapped = card.offsetBy(dx: EdgeSnap.offset(for: card, in: visible).width, dy: 0)
        let placement = FloatingLayout.placement(for: snapped, style: .card, on: display)
        let again = FloatingLayout.frame(size: snapped.size, placement: placement, on: display, defaultCenter: .zero)
        XCTAssertEqual(again.maxX, snapped.maxX, accuracy: 1)
    }

    func testCentersLeftToRightWhenClose() {
        let bar = CGRect(x: 960 - 380 + 11, y: 100, width: 760, height: 120)
        let move = EdgeSnap.offset(for: bar, in: visible)
        XCTAssertEqual(move.width, -11)
        XCTAssertEqual(bar.offsetBy(dx: move.width, dy: 0).midX, visible.midX)
    }

    func testBottomEdgeAboveTheDockOnASecondScreen() {
        let screen = CGRect(x: -1512, y: 80, width: 1512, height: 870)
        let card = CGRect(x: -1200, y: 80 + 15, width: 336, height: 122)
        let move = EdgeSnap.offset(for: card, in: screen)
        XCTAssertEqual(move.height, -3)
        XCTAssertEqual(move.width, 0)
    }

    func testPicksTheNearestTarget() {
        // A narrow screen where the left edge and the center are both near.
        let narrow = CGRect(x: 0, y: 0, width: 380, height: 800)
        let card = CGRect(x: 4, y: 300, width: 336, height: 122)
        // Left edge wants +8, center wants +18: the left edge wins.
        XCTAssertEqual(EdgeSnap.offset(for: card, in: narrow).width, 8)
    }
}

final class GlassLevelTests: XCTestCase {
    func testClearestFadesTheGlassItself() {
        let level = GlassLevel(0)
        XCTAssertEqual(level.layerOpacity, 0.15, accuracy: 0.001)
        XCTAssertEqual(level.tintOpacity, 0)
    }

    func testOldDefaultIsALightVeilWithoutTint() {
        // 0.25 was the saved default before round 8.
        let level = GlassLevel(0.25)
        XCTAssertEqual(level.layerOpacity, 0.45, accuracy: 0.02)
        XCTAssertEqual(level.tintOpacity, 0)
    }

    func testRightEndIsSolidGlassWithATint() {
        let level = GlassLevel(1)
        XCTAssertEqual(level.layerOpacity, 1)
        XCTAssertEqual(level.tintOpacity, 0.45, accuracy: 0.001)
    }

    func testNeverGetsClearerWhileSliding() {
        var previous = GlassLevel(0)
        for step in 1...100 {
            let level = GlassLevel(Double(step) / 100)
            XCTAssertGreaterThanOrEqual(level.layerOpacity, previous.layerOpacity - 0.0001)
            XCTAssertGreaterThanOrEqual(level.tintOpacity, previous.tintOpacity - 0.0001)
            previous = level
        }
    }

    func testFrostLevelSpansAllMaterials() {
        XCTAssertEqual(FrostLevel(0).materialStep, 0)
        XCTAssertEqual(FrostLevel(1).materialStep, 4)
        XCTAssertEqual(FrostLevel(0).opacity, 0.5)
        XCTAssertEqual(FrostLevel(1).opacity, 1)
    }

    func testPrismGlassOpticsBendsAtRimAndFlattensAtCenter() {
        let clear = PrismGlassOptics(0)
        let dense = PrismGlassOptics(1)

        // Outer edge gets full refraction pull; inner bevel end drops smoothly to 0
        // so lyric text in the center stays crisp and undistorted.
        XCTAssertEqual(clear.bezelPull(atNormalizedDepth: 0), clear.refractionPull, accuracy: 0.001)
        XCTAssertGreaterThan(clear.bezelPull(atNormalizedDepth: 0.25), clear.bezelPull(atNormalizedDepth: 0.75))
        XCTAssertEqual(clear.bezelPull(atNormalizedDepth: 1), 0, accuracy: 0.001)

        // Sliding from clear to dense increases frost/body tint while softening dispersion.
        XCTAssertGreaterThan(dense.frostMix, clear.frostMix)
        XCTAssertGreaterThan(dense.bodyTintOpacity, clear.bodyTintOpacity)
        XCTAssertGreaterThan(clear.dispersion, dense.dispersion)
        XCTAssertGreaterThan(clear.refractionPull, dense.refractionPull)
    }

    func testPrismLensSpringSettlesAndStretchesWithVelocity() {
        var spring = PrismLensSpring(position: 0, velocity: 0)
        var peakVelocity = 0.0
        var settled = false
        for _ in 0..<180 {
            let stillMoving = spring.step(target: 320, omega: 20, zeta: 0.72, dt: 1.0 / 60.0)
            peakVelocity = max(peakVelocity, abs(spring.velocity))
            if !stillMoving {
                settled = true
                break
            }
        }
        XCTAssertTrue(settled)
        XCTAssertEqual(spring.position, 320, accuracy: 0.5)
        XCTAssertGreaterThan(peakVelocity, 500)

        let stretch = PrismLensSpring.dropletStretch(velocityX: peakVelocity)
        XCTAssertGreaterThan(stretch.scaleX, 1.08)
        XCTAssertLessThan(stretch.scaleY, 1.0)
    }
}

final class MusicUpNextTests: XCTestCase {
    func testParsesNextTracksOfThePlaylist() {
        let sep = "\u{1F}"
        let text = [
            "晴天\(sep)周杰倫\(sep)269.5\(sep)5",
            "Radio Song\(sep)\(sep)0\(sep)6",
            "\(sep)nobody\(sep)100\(sep)7",
            "broken line",
        ].joined(separator: "\n")
        let items = MusicUpNextOutput.parse(text)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0], UpNextItem(id: "music-index:5", title: "晴天", artist: "周杰倫", duration: 269.5, playlistIndex: 5))
        XCTAssertNil(items[1].duration)
        XCTAssertEqual(items[1].playlistIndex, 6)
    }

    func testCommaDecimalsFromOtherLocales() {
        let sep = "\u{1F}"
        XCTAssertEqual(MusicUpNextOutput.parse("A\(sep)B\(sep)200,25\(sep)2").first?.duration, 200.25)
    }

    func testSpotifyQueueItemCarriesPlayableURI() {
        let queueItem = SpotifyQueueItem(uri: "spotify:track:abc123", title: "Stay With Me", artist: "CHANYEOL, Punch", duration: 192)
        let upNext = queueItem.upNext
        XCTAssertEqual(upNext.uri, "spotify:track:abc123")
        XCTAssertTrue(upNext.isPlayable)
        XCTAssertFalse(UpNextItem(id: "plain", title: "T", artist: "A").isPlayable)
    }
}

final class ArtistArchiveAndWallpaperTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    func testOrganizeTranslationsByArtistKeepsZeroCostLookup() async throws {
        let store = LyricsStore(rootDirectory: directory, groupByArtist: false)
        await store.storeTranslations(
            ["Hugs and kisses": "拥抱与亲吻"],
            lyricsKey: "hugskisses|jisoo|188",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-jisoo",
            title: "Hugs & Kisses",
            artist: "JISOO"
        )
        await store.storeTranslations(
            ["Unforgiven": "不可原谅"],
            lyricsKey: "unforgiven|lesserafim|181",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-lesserafim",
            title: "UNFORGIVEN (feat. Nile Rodgers)",
            artist: "LE SSERAFIM, Nile Rodgers"
        )

        let moved = await store.organizeTranslationsByArtist()
        XCTAssertEqual(moved, 2)

        let root = LyricsStore.defaultTranslationDirectory(in: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("JISOO").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("LE SSERAFIM").path))

        // Cold-boot a fresh store to prove recursive subfolder indexing works on launch.
        let reloaded = LyricsStore(rootDirectory: directory, groupByArtist: true)
        let count = await reloaded.translationCount()
        XCTAssertEqual(count, 2)

        let hit1 = await reloaded.archivedTranslations(
            lyricsKey: "hugskisses|jisoo|188",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-jisoo"
        )
        XCTAssertEqual(hit1.first?.translations, ["Hugs and kisses": "拥抱与亲吻"])

        let directKey = "unforgiven|lesserafim|181|openai:https://api.deepseek.com|deepseek-flash|zh-Hans"
        let hit2 = await reloaded.translations(for: directKey, fingerprint: "fp-lesserafim")
        XCTAssertEqual(hit2, ["Unforgiven": "不可原谅"])
    }

    func testLaunchOrganizeMovesOnlyLooseFilesAndLeavesUserFoldersAlone() async throws {
        let store = LyricsStore(rootDirectory: directory, groupByArtist: false)
        for (title, artist, key) in [("Flowers", "Miley Cyrus", "flowers|mileycyrus|200"), ("Seven", "Jung Kook", "seven|jungkook|184")] {
            await store.storeTranslations(
                [title: title + "（译）"],
                lyricsKey: key,
                identity: "anthropic|claude-haiku-5-5",
                targetLanguage: "zh-Hans",
                fingerprint: "fp-" + key,
                title: title,
                artist: artist
            )
        }
        let fm = FileManager.default
        let root = LyricsStore.defaultTranslationDirectory(in: directory)
        let loose = try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(loose.count, 2)
        // The user keeps one song in a folder of their own.
        let picks = root.appendingPathComponent("My Picks", isDirectory: true)
        try fm.createDirectory(at: picks, withIntermediateDirectories: true)
        let kept = try XCTUnwrap(loose.first { $0.hasPrefix("Seven") })
        try fm.moveItem(at: root.appendingPathComponent(kept), to: picks.appendingPathComponent(kept))

        let launchMoved = await store.organizeTranslationsByArtist(looseFilesOnly: true)
        XCTAssertEqual(launchMoved, 1)
        XCTAssertTrue(fm.fileExists(atPath: picks.appendingPathComponent(kept).path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("Miley Cyrus").path))

        // The full pass from settings still files it under the artist.
        let fullMoved = await store.organizeTranslationsByArtist()
        XCTAssertEqual(fullMoved, 1)
        XCTAssertFalse(fm.fileExists(atPath: picks.path), "the emptied folder is tidied away")
        let hit = await store.archivedTranslations(lyricsKey: "seven|jungkook|184", targetLanguage: "zh-Hans", fingerprint: "fp-seven|jungkook|184")
        XCTAssertEqual(hit.first?.translations, ["Seven": "Seven（译）"])
    }

    func testArchivedTranslationsMatchAcrossPlayerDurationDifferenceWhenFingerprintMatches() async {
        let store = LyricsStore(rootDirectory: directory, groupByArtist: true)
        await store.storeTranslations(
            ["In my city": "在我的城市"],
            lyricsKey: "powertrip|jennie|175",
            identity: "anthropic|claude-haiku-5-5",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-exact-lyrics",
            title: "Power Trip",
            artist: "JENNIE"
        )

        // Apple Music reports 176s instead of 175s, changing lyricsKey, while lyrics fingerprint is identical.
        let appleMusicHit = await store.archivedTranslations(
            lyricsKey: "powertrip|jennie|176",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-exact-lyrics"
        )
        XCTAssertEqual(appleMusicHit.first?.translations, ["In my city": "在我的城市"])

        let directAppleMusicKey = "powertrip|jennie|176|anthropic|claude-haiku-5-5|zh-Hans"
        let directHit = await store.translations(for: directAppleMusicKey, fingerprint: "fp-exact-lyrics")
        XCTAssertEqual(directHit, ["In my city": "在我的城市"])

        // Different lyric fingerprint never falsely matches.
        let wrongLyrics = await store.archivedTranslations(
            lyricsKey: "powertrip|jennie|176",
            targetLanguage: "zh-Hans",
            fingerprint: "fp-different-version"
        )
        XCTAssertTrue(wrongLyrics.isEmpty)
    }

    func testIslandPanelContainsExpandedQueueRect() {
        let display = DisplayDescriptor(
            id: 1,
            name: "Built-in Retina Display",
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
            notch: CGSize(width: 185, height: 32),
            isBuiltIn: true,
            hasMenuBar: true
        )
        let panel = IslandLayout.panelFrame(on: display, metrics: .standard)
        let withQueue = IslandLayout.islandRect(on: display, metrics: .standard, expanded: true, showsQueue: true)
        XCTAssertTrue(panel.contains(withQueue))
    }

    func testLegacyWallpaperStyleDecodesToCard() throws {
        let data = Data(#""wallpaper""#.utf8)
        let decoded = try JSONDecoder().decode(OverlayStyle.self, from: data)
        XCTAssertEqual(decoded, .card)
    }
}
