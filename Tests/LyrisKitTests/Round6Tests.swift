import XCTest
@testable import LyrisKit

/// Paid translations must never vanish: not through a clear, not through a
/// rename that fails half way.
final class ArchiveSafetyTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private var translationFolder: URL { LyricsStore.defaultTranslationDirectory(in: directory) }

    private func jsonFiles(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
            .sorted()
    }

    private func store(_ store: LyricsStore, text: String, title: String?) async {
        await store.storeTranslations(
            ["Hello": text],
            lyricsKey: "morninglight|lyris|200",
            identity: "openai:https://api.deepseek.com|deepseek-flash",
            targetLanguage: "zh-Hans",
            fingerprint: "f",
            title: title,
            artist: "Lyris"
        )
    }

    func testClearingSetsTheArchiveAsideInsteadOfDeleting() async throws {
        let store = LyricsStore(rootDirectory: directory)
        await self.store(store, text: "你好", title: "Morning Light")
        XCTAssertEqual(jsonFiles(in: translationFolder).count, 1)

        let cleared = await store.clearTranslations()
        let aside = try XCTUnwrap(cleared)
        XCTAssertEqual(jsonFiles(in: translationFolder).count, 0)
        XCTAssertEqual(jsonFiles(in: aside).count, 1, "the cleared files are kept elsewhere")
        let count = await store.translationCount()
        XCTAssertEqual(count, 0)

        // Putting the files back makes them readable again.
        try FileManager.default.createDirectory(at: translationFolder, withIntermediateDirectories: true)
        for name in jsonFiles(in: aside) {
            try FileManager.default.copyItem(at: aside.appendingPathComponent(name), to: translationFolder.appendingPathComponent(name))
        }
        let archived = await store.archivedTranslations(lyricsKey: "morninglight|lyris|200", targetLanguage: "zh-Hans", fingerprint: "f")
        XCTAssertEqual(archived.first?.translations, ["Hello": "你好"])
        try? FileManager.default.removeItem(at: aside)
    }

    func testOldFileStaysWhenTheNewOneCannotBeWritten() async throws {
        let store = LyricsStore(rootDirectory: directory)
        await self.store(store, text: "你好", title: nil)
        let before = jsonFiles(in: translationFolder)
        XCTAssertEqual(before.count, 1)

        // Block the readable name with a folder, so writing it fails.
        let key = "morninglight|lyris|200|openai:https://api.deepseek.com|deepseek-flash|zh-Hans"
        let readable = StoredFileName.make(title: "Morning Light", artist: "Lyris", tags: ["zh-Hans", "DeepSeek"], key: key, extension: "json")
        try FileManager.default.createDirectory(at: translationFolder.appendingPathComponent(readable), withIntermediateDirectories: true)

        await self.store(store, text: "哈喽", title: "Morning Light")
        XCTAssertEqual(jsonFiles(in: translationFolder).filter { $0 != readable }, before, "the old file is kept")
        let read = await LyricsStore(rootDirectory: directory).translations(for: key, fingerprint: "f")
        XCTAssertEqual(read, ["Hello": "你好"])
    }

    func testLongNamesFitInAFileName() async throws {
        let title = String(repeating: "很长的歌名", count: 30)
        let artist = String(repeating: "歌手", count: 40)
        let service = String(repeating: "自定义服务", count: 10)
        let name = StoredFileName.make(title: title, artist: artist, tags: ["zh-Hans", service, "诗意押韵"], key: "k", extension: "json")
        XCTAssertLessThanOrEqual(name.utf8.count, 255, name)
        XCTAssertEqual(StoredFileName.shortHash(ofName: name), StoredFileName.shortHash(of: "k"))
        XCTAssertTrue(name.hasPrefix("很长的歌名"))

        // And such a song is actually stored.
        let store = LyricsStore(rootDirectory: directory)
        await self.store(store, text: "你好", title: title)
        XCTAssertEqual(jsonFiles(in: translationFolder).count, 1)

        // Short names are unchanged.
        XCTAssertEqual(
            StoredFileName.make(title: "Morning Light", artist: "Lyris", tags: ["zh-Hans", "DeepSeek"], key: "k", extension: "json"),
            "Morning Light - Lyris [zh-Hans·DeepSeek·\(StoredFileName.shortHash(of: "k"))].json"
        )
    }
}

final class SameFileTests: XCTestCase {
    func testTwoNamesForOneFileAreRecognized() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lower = directory.appendingPathComponent("hello - adele [k].json")
        let upper = directory.appendingPathComponent("Hello - Adele [k].json")
        let other = directory.appendingPathComponent("other.json")
        try Data("{}".utf8).write(to: lower)
        try Data("{}".utf8).write(to: other)
        // A hard link stands in for a case-insensitive disk, where both
        // spellings open the same file.
        try FileManager.default.linkItem(at: lower, to: upper)
        let store = LyricsStore(rootDirectory: directory)
        let same = await store.isSameFile(lower, upper)
        let different = await store.isSameFile(lower, other)
        let missing = await store.isSameFile(lower, directory.appendingPathComponent("none.json"))
        XCTAssertTrue(same)
        XCTAssertFalse(different)
        XCTAssertFalse(missing)
    }
}
