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
    private let translationDirectory: URL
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

    public init(rootDirectory: URL) {
        cacheDirectory = rootDirectory.appendingPathComponent("Cache", isDirectory: true)
        manualDirectory = rootDirectory.appendingPathComponent("Manual", isDirectory: true)
        translationDirectory = rootDirectory.appendingPathComponent("Translations", isDirectory: true)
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
        guard let data = try? Data(contentsOf: translationURL(for: key)),
              let record = try? decoder.decode(TranslationRecord.self, from: data),
              record.key == key, record.fingerprint == fingerprint else { return nil }
        return record.translations
    }

    public func storeTranslations(_ translations: [String: String], for key: String, fingerprint: String, now: Date = Date()) {
        let record = TranslationRecord(key: key, fingerprint: fingerprint, storedAt: now, translations: translations)
        write(try? encoder.encode(record), to: translationURL(for: key))
    }

    public func clearTranslations() {
        try? fileManager.removeItem(at: translationDirectory)
    }

    /// Bytes used by stored translations.
    public func translationsSize() -> Int {
        directorySize(translationDirectory)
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

    private struct TranslationRecord: Codable {
        var key: String
        var fingerprint: String
        var storedAt: Date
        var translations: [String: String]
    }

    private struct CacheRecord: Codable {
        var key: String
        var storedAt: Date
        var document: LyricsDocument?
    }
}

extension LyricsDocument {
    public static let manualSource = "本地导入"
}
