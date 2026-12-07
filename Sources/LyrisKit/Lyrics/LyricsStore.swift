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
    /// Bumped when provider lookup improves so stale "not found" or unsynced
    /// entries re-query automatically without clearing synced lyrics or translations.
    public static let currentLookupRevision = 3

    private let cacheDirectory: URL
    private let manualDirectory: URL
    private var translationDirectory: URL
    /// Song and language → file names of its stored translations, built on
    /// first use by reading the folder once.
    private var archiveIndex: [String: Set<String>]?
    /// Per folder: short hash of a key → names of files that may hold it.
    /// File names carry that hash, so a key finds its file without
    /// reading the others.
    private var nameIndexes: [URL: [String: [String]]] = [:]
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
        guard let record = cacheRecord(for: key)?.record else { return nil }
        let revision = record.lookupRevision ?? 1
        if let document = record.document {
            if document.kind == .unsynced, revision < Self.currentLookupRevision {
                return nil
            }
            return .document(document)
        }
        guard revision >= Self.currentLookupRevision,
              now.timeIntervalSince(record.storedAt) < Self.notFoundLifetime else { return nil }
        return .notFound(checkedAt: record.storedAt)
    }

    /// `title` and `artist` only name the file, so it can be found in Finder.
    public func storeProviderResult(
        _ result: LyricsLookupResult,
        for key: String,
        title: String? = nil,
        artist: String? = nil,
        now: Date = Date()
    ) {
        let document: LyricsDocument?
        switch result {
        case .found(let found): document = found
        case .notFound: document = nil
        }
        let record = CacheRecord(
            key: key,
            storedAt: now,
            document: document,
            lookupRevision: Self.currentLookupRevision
        )
        let name = StoredFileName.make(title: title, artist: artist, tags: [], key: key, extension: "json")
        let previous = cacheRecord(for: key)?.url
        let url = cacheDirectory.appendingPathComponent(name)
        guard write(try? encoder.encode(record), to: url) else { return }
        noteWritten(name, for: key, in: cacheDirectory)
        if let previous, previous.lastPathComponent != name, !isSameFile(previous, url) {
            remove(previous, in: cacheDirectory)
        }
    }

    private func cacheRecord(for key: String) -> (url: URL, record: CacheRecord)? {
        for url in candidates(for: key, in: cacheDirectory) {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(CacheRecord.self, from: data),
                  record.key == key else { continue }
            return (url, record)
        }
        return nil
    }

    public func clearCache() {
        try? fileManager.removeItem(at: cacheDirectory)
        nameIndexes[cacheDirectory] = nil
    }

    /// Bytes used by the provider cache.
    public func cacheSize() -> Int {
        directorySize(cacheDirectory)
    }

    // MARK: Manual lyrics

    public func manualDocument(for key: String) -> LyricsDocument? {
        for url in candidates(for: key, in: manualDirectory) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let document = LRCParser.parse(text, source: LyricsDocument.manualSource)
            return document.lines.isEmpty ? nil : document
        }
        return nil
    }

    /// Saved as `Title - Artist [hash].lrc`, replacing an earlier import.
    public func saveManualLyrics(_ lrc: String, for key: String, title: String? = nil, artist: String? = nil) throws {
        try fileManager.createDirectory(at: manualDirectory, withIntermediateDirectories: true)
        let name = StoredFileName.make(title: title, artist: artist, tags: [], key: key, extension: "lrc")
        let previous = candidates(for: key, in: manualDirectory)
        let destination = manualDirectory.appendingPathComponent(name)
        try Data(lrc.utf8).write(to: destination, options: .atomic)
        noteWritten(name, for: key, in: manualDirectory)
        for url in previous where url.lastPathComponent != name && !isSameFile(url, destination) {
            remove(url, in: manualDirectory)
        }
    }

    public func removeManualLyrics(for key: String) {
        for url in candidates(for: key, in: manualDirectory) {
            remove(url, in: manualDirectory)
        }
    }

    // MARK: Translations

    /// Translations stay when the lyrics cache is cleared: an API engine
    /// would have to be paid again to rebuild them.
    public func translations(for key: String, fingerprint: String) -> [String: String]? {
        guard let record = translationRecord(forKey: key)?.record,
              record.fingerprint == fingerprint else { return nil }
        return record.translations
    }

    private func translationRecord(forKey key: String) -> (url: URL, record: TranslationRecord)? {
        for url in candidates(for: key, in: translationDirectory) {
            if let record = readTranslationRecord(at: url), record.key == key {
                return (url, record)
            }
        }
        return nil
    }

    /// Stores one engine's translation of one song.
    public func storeTranslations(
        _ translations: [String: String],
        lyricsKey: String,
        identity: String,
        targetLanguage: String,
        fingerprint: String,
        title: String? = nil,
        artist: String? = nil,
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
            targetLanguage: targetLanguage,
            title: title,
            artist: artist
        )
        save(record)
    }

    /// Writes a record under its readable name and removes the file it had
    /// before, if the name changed and the new file was written. Nothing
    /// else is touched.
    private func save(_ record: TranslationRecord) {
        let name = Self.translationFileName(for: record)
        let previous = translationRecord(forKey: record.key)?.url
        let destination = translationDirectory.appendingPathComponent(name)
        guard write(try? encoder.encode(record), to: destination) else { return }
        noteWritten(name, for: record.key, in: translationDirectory)
        let song = record.parts.map { Self.songKey($0.lyricsKey, $0.targetLanguage) }
        if let song, archiveIndex != nil {
            archiveIndex?[song, default: []].insert(name)
        }
        if let previous, previous.lastPathComponent != name {
            // On a Mac's usual disk "hello - adele" and "Hello - Adele" are
            // one file: the write above replaced it, so it must stay.
            if !isSameFile(previous, destination) {
                remove(previous, in: translationDirectory)
            }
            if let song { archiveIndex?[song]?.remove(previous.lastPathComponent) }
        }
    }

    /// `Title - Artist [zh-Hans·DeepSeek·1a2b3c4d].json`. Records from before
    /// titles were stored use the song key's title and artist.
    static func translationFileName(for record: TranslationRecord) -> String {
        let parts = record.parts
        let pieces = parts?.lyricsKey.components(separatedBy: "|") ?? []
        var tags: [String] = []
        if let parts {
            tags.append(parts.targetLanguage)
            let style = TranslationIdentity.style(of: parts.identity)
            tags.append(TranslationIdentity.serviceName(of: parts.identity))
            if style != .natural { tags.append(style.title) }
        }
        return StoredFileName.make(
            title: record.title ?? pieces.first,
            artist: record.artist ?? (pieces.count > 1 ? pieces[1] : nil),
            tags: tags,
            key: record.key,
            extension: "json"
        )
    }

    /// Every stored translation of these lyrics into `targetLanguage`, from
    /// any engine, newest first. Translations of other lyrics for the same
    /// song (a different fingerprint) are left out.
    /// `title` and `artist`, when given, rename older files of this song so
    /// they show the song's real name.
    public func archivedTranslations(
        lyricsKey: String,
        targetLanguage: String,
        fingerprint: String,
        title: String? = nil,
        artist: String? = nil
    ) -> [ArchivedTranslation] {
        let names = index()[Self.songKey(lyricsKey, targetLanguage)] ?? []
        let records = names.compactMap { readTranslationRecord(at: translationDirectory.appendingPathComponent($0)) }
        if let title {
            for var record in records where record.title == nil && record.parts?.lyricsKey == lyricsKey {
                record.title = title
                record.artist = artist
                save(record)
            }
        }
        return records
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

    /// Takes the archive out of use without deleting it: it goes to the
    /// Trash, so a mistaken clear can be put back from Finder. Where there
    /// is no Trash, the folder is renamed aside. Returns where it went.
    @discardableResult
    public func clearTranslations(now: Date = Date()) -> URL? {
        defer {
            archiveIndex = nil
            nameIndexes[translationDirectory] = nil
        }
        guard fileManager.fileExists(atPath: translationDirectory.path) else { return nil }
        #if os(macOS)
        var trashed: NSURL?
        if (try? fileManager.trashItem(at: translationDirectory, resultingItemURL: &trashed)) != nil {
            return trashed as URL?
        }
        #endif
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        let stamp = formatter.string(from: now)
        let aside = translationDirectory.deletingLastPathComponent()
            .appendingPathComponent(translationDirectory.lastPathComponent + " 已清空 " + stamp, isDirectory: true)
        guard (try? fileManager.moveItem(at: translationDirectory, to: aside)) != nil else { return nil }
        return aside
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

    /// Reads the folder once. Files with the old hash-only names are
    /// renamed to readable ones on the way; their contents stay as they are.
    private func index() -> [String: Set<String>] {
        if let archiveIndex { return archiveIndex }
        var built: [String: Set<String>] = [:]
        var renamed = false
        for file in translationFiles(in: translationDirectory) {
            guard let record = readTranslationRecord(at: file), let parts = record.parts else { continue }
            var name = file.lastPathComponent
            if StoredFileName.isLegacy(name) {
                let readable = Self.translationFileName(for: record)
                let destination = translationDirectory.appendingPathComponent(readable)
                if readable != name, !fileManager.fileExists(atPath: destination.path),
                   (try? fileManager.moveItem(at: file, to: destination)) != nil {
                    name = readable
                    renamed = true
                }
            }
            built[Self.songKey(parts.lyricsKey, parts.targetLanguage), default: []].insert(name)
        }
        if renamed { nameIndexes[translationDirectory] = nil }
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

    /// Files in `directory` whose name carries the short hash of `key`.
    /// Callers check the key inside, since short hashes can collide.
    private func candidates(for key: String, in directory: URL) -> [URL] {
        let names = nameIndex(of: directory)[StoredFileName.shortHash(of: key)] ?? []
        return names.map { directory.appendingPathComponent($0) }
    }

    private func nameIndex(of directory: URL) -> [String: [String]] {
        if let index = nameIndexes[directory] { return index }
        var built: [String: [String]] = [:]
        let files = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for file in files {
            let name = file.lastPathComponent
            if let hash = StoredFileName.shortHash(ofName: name) {
                built[hash, default: []].append(name)
            }
        }
        nameIndexes[directory] = built
        return built
    }

    private func noteWritten(_ name: String, for key: String, in directory: URL) {
        guard nameIndexes[directory] != nil else { return }
        let hash = StoredFileName.shortHash(of: key)
        if nameIndexes[directory]?[hash]?.contains(name) != true {
            nameIndexes[directory]?[hash, default: []].append(name)
        }
    }

    private func remove(_ url: URL, in directory: URL) {
        try? fileManager.removeItem(at: url)
        let name = url.lastPathComponent
        if let hash = StoredFileName.shortHash(ofName: name) {
            nameIndexes[directory]?[hash]?.removeAll { $0 == name }
        }
    }

    /// True when both names lead to the same file, as names differing only
    /// in case or Unicode form do on a case-insensitive disk.
    func isSameFile(_ a: URL, _ b: URL) -> Bool {
        guard let first = try? fileManager.attributesOfItem(atPath: a.path),
              let second = try? fileManager.attributesOfItem(atPath: b.path),
              let firstNumber = first[.systemFileNumber] as? NSNumber,
              let secondNumber = second[.systemFileNumber] as? NSNumber,
              let firstDevice = first[.systemNumber] as? NSNumber,
              let secondDevice = second[.systemNumber] as? NSNumber else { return false }
        return firstNumber == secondNumber && firstDevice == secondDevice
    }

    @discardableResult
    private func write(_ data: Data?, to url: URL) -> Bool {
        guard let data else { return false }
        try? fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        return (try? data.write(to: url, options: .atomic)) != nil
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
        // Written since round 5, for readable file names.
        var title: String? = nil
        var artist: String? = nil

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
        var lookupRevision: Int?
    }
}

/// File names people can read in Finder, such as
/// `Morning Light - Lyris [zh-Hans·DeepSeek·1a2b3c4d].json`. The last tag is
/// the first 8 hex digits of the key's FNV-1a hash, which is how a key finds
/// its file. Files from before round 5 are named by the full 16-digit hash.
enum StoredFileName {
    static func hash(of key: String) -> String {
        LyricsStore.fileName(for: key)
    }

    static func shortHash(of key: String) -> String {
        String(hash(of: key).prefix(8))
    }

    /// macOS allows 255 bytes in a file name; Chinese and Japanese take three
    /// bytes a character, so the parts are also cut by bytes.
    static let labelByteLimit = 150
    static let tagsByteLimit = 60

    static func make(title: String?, artist: String?, tags: [String], key: String, extension ext: String) -> String {
        let label = fit([clean(title, limit: 60), clean(artist, limit: 40)]
            .filter { !$0.isEmpty }
            .joined(separator: " - "), bytes: labelByteLimit)
        guard !label.isEmpty else { return hash(of: key) + "." + ext }
        let tagText = fit(tags.map { clean($0, limit: 30) }.filter { !$0.isEmpty }.joined(separator: "·"), bytes: tagsByteLimit)
        let inside = (tagText.isEmpty ? [] : [tagText]) + [shortHash(of: key)]
        return "\(label) [\(inside.joined(separator: "·"))].\(ext)"
    }

    /// `text`, shortened with "…" to at most `bytes` bytes of UTF-8.
    static func fit(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var value = text
        while !value.isEmpty, value.utf8.count + "…".utf8.count > bytes {
            value.removeLast()
        }
        value = value.trimmingCharacters(in: .whitespaces)
        while value.hasSuffix("·") { value.removeLast() }
        return value + "…"
    }

    /// The short hash a file name carries, or nil for other files.
    static func shortHash(ofName name: String) -> String? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        let base = name[..<dot]
        if isHex(base, count: 16) { return String(base.prefix(8)) }
        guard base.hasSuffix("]"), let open = base.lastIndex(of: "[") else { return nil }
        let inside = base[base.index(after: open)..<base.index(before: base.endIndex)]
        guard let last = inside.split(separator: "·").last, isHex(last, count: 8) else { return nil }
        return String(last)
    }

    /// Named only by the full hash, as before round 5.
    static func isLegacy(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return isHex(name[..<dot], count: 16)
    }

    private static func isHex<S: StringProtocol>(_ text: S, count: Int) -> Bool {
        text.count == count && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Safe in a file name on macOS: no "/" or ":", no brackets (they mark
    /// the tags), no control characters, no leading dot.
    static func clean(_ text: String?, limit: Int) -> String {
        guard let text else { return "" }
        var value = text
            .replacingOccurrences(of: "/", with: "／")
            .replacingOccurrences(of: ":", with: "：")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "·", with: " ")
        value = String(String.UnicodeScalarView(value.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : $0
        }))
        value = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while value.hasPrefix(".") { value.removeFirst() }
        value = value.trimmingCharacters(in: .whitespaces)
        if value.count > limit {
            value = String(value.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return value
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
