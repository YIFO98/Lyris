import Foundation

/// Lyrics kept on disk, keyed by `Track.lyricsKey`.
///
/// - `Cache/` holds what a provider returned, including "not found" so the
///   network is not asked again for every replay.
/// - `Manual/` holds LRC files the user imported. They always win and are
///   never cleared together with the cache.
public actor LyricsStore {
    public enum CachedEntry: Equatable, Sendable {
        case document(LyricsDocument)
        case notFound(checkedAt: Date)
    }

    /// How long a "not found" answer is trusted before asking again.
    public static let notFoundLifetime: TimeInterval = 3 * 24 * 60 * 60

    private let cacheDirectory: URL
    private let manualDirectory: URL
    private var translationDirectory: URL
    /// Song and language → file names of its stored translations, built on
    /// first use by reading the folder once.
    private var archiveIndex: [String: Set<String>]?
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// `translationDirectory` moves stored translations elsewhere, such as
    /// a folder in iCloud Drive. Without it they live under `rootDirectory`.
    public init(rootDirectory: URL, translationDirectory: URL? = nil) {
        cacheDirectory = rootDirectory.appendingPathComponent("Cache", isDirectory: true)
        manualDirectory = rootDirectory.appendingPathComponent("Manual", isDirectory: true)
        self.translationDirectory = translationDirectory ?? Self.defaultTranslationDirectory(in: rootDirectory)
    }

    public static func defaultTranslationDirectory(in rootDirectory: URL) -> URL {
        rootDirectory.appendingPathComponent("Translations", isDirectory: true)
    }

    // MARK: Provider cache

    public func cachedEntry(for key: String, now: Date = Date()) -> CachedEntry? {
        guard let data = try? Data(contentsOf: cacheURL(for: key)),
              let record = try? decoder.decode(CacheRecord.self, from: data),
              record.key == key else { return nil }
        if let document = record.document {
            return .document(document)
        }
        guard now.timeIntervalSince(record.storedAt) < Self.notFoundLifetime else { return nil }
        return .notFound(checkedAt: record.storedAt)
    }

    public func storeProviderResult(_ result: LyricsLookupResult, for key: String, now: Date = Date()) {
        let document: LyricsDocument?
        switch result {
        case .found(let found): document = found
        case .notFound: document = nil
        }
        let record = CacheRecord(key: key, storedAt: now, document: document)
        write(try? encoder.encode(record), to: cacheURL(for: key))
    }

    public func clearCache() {
        try? fileManager.removeItem(at: cacheDirectory)
    }

    /// Bytes used by the provider cache.
    public func cacheSize() -> Int {
        directorySize(cacheDirectory)
    }

    // MARK: Manual lyrics

    public func manualDocument(for key: String) -> LyricsDocument? {
        guard let text = try? String(contentsOf: manualURL(for: key), encoding: .utf8) else {
            return nil
        }
        let document = LRCParser.parse(text, source: LyricsDocument.manualSource)
        return document.lines.isEmpty ? nil : document
    }

    public func saveManualLyrics(_ lrc: String, for key: String) throws {
        try fileManager.createDirectory(at: manualDirectory, withIntermediateDirectories: true)
        try Data(lrc.utf8).write(to: manualURL(for: key), options: .atomic)
    }

    public func removeManualLyrics(for key: String) {
        try? fileManager.removeItem(at: manualURL(for: key))
    }

    // MARK: Translations

    /// Translations stay when the lyrics cache is cleared: an API engine
    /// would have to be paid again to rebuild them.
    public func translations(for key: String, fingerprint: String) -> [String: String]? {
        guard let record = readTranslationRecord(at: translationURL(for: key)),
              record.key == key, record.fingerprint == fingerprint else { return nil }
        return record.translations
    }

    /// Stores one engine's translation of one song.
    public func storeTranslations(
        _ translations: [String: String],
        lyricsKey: String,
        identity: String,
        targetLanguage: String,
        fingerprint: String,
        now: Date = Date()
    ) {
        let key = Self.translationKey(lyricsKey: lyricsKey, identity: identity, targetLanguage: targetLanguage)
        let record = TranslationRecord(
            key: key,
            fingerprint: fingerprint,
            storedAt: now,
            translations: translations,
            lyricsKey: lyricsKey,
            identity: identity,
            targetLanguage: targetLanguage
        )
        let url = translationURL(for: key)
        write(try? encoder.encode(record), to: url)
        if archiveIndex != nil {
            archiveIndex?[Self.songKey(lyricsKey, targetLanguage), default: []].insert(url.lastPathComponent)
        }
    }

    /// Every stored translation of these lyrics into `targetLanguage`, from
    /// any engine, newest first. Translations of other lyrics for the same
    /// song (a different fingerprint) are left out.
    public func archivedTranslations(
        lyricsKey: String,
        targetLanguage: String,
        fingerprint: String
    ) -> [ArchivedTranslation] {
        let names = index()[Self.songKey(lyricsKey, targetLanguage)] ?? []
        return names
            .compactMap { readTranslationRecord(at: translationDirectory.appendingPathComponent($0)) }
            .compactMap { record -> ArchivedTranslation? in
                guard record.fingerprint == fingerprint,
                      let parts = record.parts,
                      parts.lyricsKey == lyricsKey,
                      parts.targetLanguage == targetLanguage else { return nil }
                return ArchivedTranslation(identity: parts.identity, storedAt: record.storedAt, translations: record.translations)
            }
            .sorted { $0.storedAt > $1.storedAt }
    }

    // MARK: Explanations

    /// A stored explanation of one line. Kept next to the translations, so
    /// it moves with them and is never paid for twice.
    public func explanation(for key: String) -> String? {
        guard let data = try? Data(contentsOf: explanationURL(for: key)),
              let record = try? decoder.decode(ExplanationRecord.self, from: data),
              record.key == key else { return nil }
        return record.text
    }

    public func storeExplanation(_ text: String, for key: String, now: Date = Date()) {
        let record = ExplanationRecord(key: key, storedAt: now, text: text)
        write(try? encoder.encode(record), to: explanationURL(for: key))
    }

    private func explanationURL(for key: String) -> URL {
        translationDirectory
            .appendingPathComponent("Explanations", isDirectory: true)
            .appendingPathComponent(Self.fileName(for: key) + ".json")
    }

    private struct ExplanationRecord: Codable {
        var key: String
        var storedAt: Date
        var text: String
    }

    public func clearTranslations() {
        try? fileManager.removeItem(at: translationDirectory)
        archiveIndex = [:]
    }

    /// Bytes used by stored translations.
    public func translationsSize() -> Int {
        directorySize(translationDirectory)
    }

    /// Number of stored translation files.
    public func translationCount() -> Int {
        translationFiles(in: translationDirectory).count
    }

    public var currentTranslationDirectory: URL { translationDirectory }

    /// Moves future reads and writes to `directory`. Stored translations are
    /// copied there first; a file already in `directory` is kept. Nothing is
    /// deleted from the old folder. Returns how many files were copied.
    @discardableResult
    public func useTranslationDirectory(_ directory: URL) throws -> Int {
        let directory = directory.standardizedFileURL
        guard directory != translationDirectory.standardizedFileURL else { return 0 }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var copied = 0
        for file in translationFiles(in: translationDirectory) {
            let destination = directory.appendingPathComponent(file.lastPathComponent)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            try fileManager.copyItem(at: file, to: destination)
            copied += 1
        }
        let oldExplanations = translationDirectory.appendingPathComponent("Explanations", isDirectory: true)
        let newExplanations = directory.appendingPathComponent("Explanations", isDirectory: true)
        let explanationFiles = translationFiles(in: oldExplanations)
        if !explanationFiles.isEmpty {
            try fileManager.createDirectory(at: newExplanations, withIntermediateDirectories: true)
            for file in explanationFiles {
                let destination = newExplanations.appendingPathComponent(file.lastPathComponent)
                guard !fileManager.fileExists(atPath: destination.path) else { continue }
                try fileManager.copyItem(at: file, to: destination)
            }
        }
        translationDirectory = directory
        archiveIndex = nil
        return copied
    }

    private func index() -> [String: Set<String>] {
        if let archiveIndex { return archiveIndex }
        var built: [String: Set<String>] = [:]
        for file in translationFiles(in: translationDirectory) {
            guard let parts = readTranslationRecord(at: file)?.parts else { continue }
            built[Self.songKey(parts.lyricsKey, parts.targetLanguage), default: []].insert(file.lastPathComponent)
        }
        archiveIndex = built
        return built
    }

    private func translationFiles(in directory: URL) -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.filter { $0.pathExtension == "json" }
    }

    private func readTranslationRecord(at url: URL) -> TranslationRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(TranslationRecord.self, from: data)
    }

    static func translationKey(lyricsKey: String, identity: String, targetLanguage: String) -> String {
        "\(lyricsKey)|\(identity)|\(targetLanguage)"
    }

    private static func songKey(_ lyricsKey: String, _ targetLanguage: String) -> String {
        lyricsKey + "\u{1F}" + targetLanguage
    }

    // MARK: Files

    private func directorySize(_ directory: URL) -> Int {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total = 0
        for case let url as URL in enumerator {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }

    private func translationURL(for key: String) -> URL {
        translationDirectory.appendingPathComponent(Self.fileName(for: key) + ".json")
    }

    private func write(_ data: Data?, to url: URL) {
        guard let data else { return }
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    private func cacheURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent(Self.fileName(for: key) + ".json")
    }

    private func manualURL(for key: String) -> URL {
        manualDirectory.appendingPathComponent(Self.fileName(for: key) + ".lrc")
    }

    /// FNV-1a 64-bit: stable across launches and platforms, unlike
    /// `Hasher`, and short enough for a file name.
    static func fileName(for key: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    struct TranslationRecord: Codable {
        var key: String
        var fingerprint: String
        var storedAt: Date
        var translations: [String: String]
        // Written since 2.0 round 3. Older records only have `key`.
        var lyricsKey: String?
        var identity: String?
        var targetLanguage: String?

        struct Parts: Equatable {
            var lyricsKey: String
            var identity: String
            var targetLanguage: String
        }

        var parts: Parts? {
            if let lyricsKey, let identity, let targetLanguage {
                return Parts(lyricsKey: lyricsKey, identity: identity, targetLanguage: targetLanguage)
            }
            return Self.parts(ofKey: key)
        }

        /// Splits `title|artist|duration|identity|language`. An identity can
        /// contain "|" itself, so it is everything between the song and the
        /// language.
        static func parts(ofKey key: String) -> Parts? {
            let pieces = key.components(separatedBy: "|")
            guard pieces.count >= 5 else { return nil }
            return Parts(
                lyricsKey: pieces[0..<3].joined(separator: "|"),
                identity: pieces[3..<(pieces.count - 1)].joined(separator: "|"),
                targetLanguage: pieces[pieces.count - 1]
            )
        }
    }

    private struct CacheRecord: Codable {
        var key: String
        var storedAt: Date
        var document: LyricsDocument?
    }
}

/// One engine's stored translation of a song.
public struct ArchivedTranslation: Equatable, Sendable {
    /// The engine's `cacheIdentity`.
    public var identity: String
    public var storedAt: Date
    public var translations: [String: String]

    public init(identity: String, storedAt: Date, translations: [String: String]) {
        self.identity = identity
        self.storedAt = storedAt
        self.translations = translations
    }
}

extension LyricsDocument {
    public static let manualSource = "本地导入"
}
