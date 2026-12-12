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
    public static let currentLookupRevision = 4

    private let cacheDirectory: URL
    private let manualDirectory: URL
    private var translationDirectory: URL
    private var groupByArtist: Bool
    /// Song and language → file URLs of its stored translations, built on
    /// first use by reading the folder (and any subfolders) once.
    private var archiveIndex: [String: Set<URL>]?
    /// Per folder: short hash of a key → URLs of files that may hold it.
    /// File names carry that hash, so a key finds its file without
    /// reading the others.
    private var nameIndexes: [URL: [String: [URL]]] = [:]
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
    public init(rootDirectory: URL, translationDirectory: URL? = nil, groupByArtist: Bool = false) {
        cacheDirectory = rootDirectory.appendingPathComponent("Cache", isDirectory: true)
        manualDirectory = rootDirectory.appendingPathComponent("Manual", isDirectory: true)
        self.translationDirectory = translationDirectory ?? Self.defaultTranslationDirectory(in: rootDirectory)
        self.groupByArtist = groupByArtist
    }

    public func setGroupTranslationsByArtist(_ enabled: Bool) {
        groupByArtist = enabled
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
        noteWritten(url, for: key, in: cacheDirectory)
        if let previous, previous.standardizedFileURL != url.standardizedFileURL, !isSameFile(previous, url) {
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
        for url in manualCandidateURLs(for: key) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let document = LRCParser.parse(text, source: LyricsDocument.manualSource)
            if !document.lines.isEmpty { return document }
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
        noteWritten(destination, for: key, in: manualDirectory)
        for url in previous where url.standardizedFileURL != destination.standardizedFileURL && !isSameFile(url, destination) {
            remove(url, in: manualDirectory)
        }
    }

    public func removeManualLyrics(for key: String) {
        for url in manualCandidateURLs(for: key) {
            remove(url, in: manualDirectory)
        }
    }

    /// Finds manual LRC files for `key`, tolerating a 1–3 second duration
    /// difference so an LRC imported while playing in Spotify also matches
    /// the same recording in Apple Music (and vice versa).
    private func manualCandidateURLs(for key: String) -> [URL] {
        let exact = candidates(for: key, in: manualDirectory)
        if !exact.isEmpty { return exact }
        let pieces = key.components(separatedBy: "|")
        guard pieces.count == 3, !pieces[0].isEmpty, let seconds = Int(pieces[2]) else { return [] }
        for delta in [-1, 1, -2, 2, -3, 3] where seconds + delta > 0 {
            let nearbyKey = "\(pieces[0])|\(pieces[1])|\(seconds + delta)"
            let matches = candidates(for: nearbyKey, in: manualDirectory)
            if !matches.isEmpty { return matches }
        }
        return []
    }

    // MARK: Translations

    /// Translations stay when the lyrics cache is cleared: an API engine
    /// would have to be paid again to rebuild them.
    public func translations(for key: String, fingerprint: String) -> [String: String]? {
        if let record = translationRecord(forKey: key)?.record,
           record.fingerprint == fingerprint {
            return record.translations
        }
        guard let parts = TranslationRecord.parts(ofKey: key) else { return nil }
        return archivedTranslations(
            lyricsKey: parts.lyricsKey,
            targetLanguage: parts.targetLanguage,
            fingerprint: fingerprint
        ).first(where: { $0.identity == parts.identity })?.translations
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
        source: String? = nil,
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
            artist: artist,
            source: source
        )
        save(record)
    }

    /// Writes a record under its readable name (and artist subfolder when
    /// enabled) and removes the file it had before, if the path changed and
    /// the new file was written. Nothing else is touched.
    private func save(_ record: TranslationRecord) {
        let name = Self.translationFileName(for: record)
        let previous = translationRecord(forKey: record.key)?.url
        let destination: URL
        if groupByArtist {
            destination = translationDirectory
                .appendingPathComponent(Self.artistFolderName(for: record), isDirectory: true)
                .appendingPathComponent(name)
        } else if let previous {
            destination = previous.deletingLastPathComponent().appendingPathComponent(name)
        } else {
            destination = translationDirectory.appendingPathComponent(name)
        }
        guard write(try? encoder.encode(record), to: destination) else { return }
        noteWritten(destination, for: record.key, in: translationDirectory)
        let song = record.parts.map { Self.songKey($0.lyricsKey, $0.targetLanguage) }
        if let song, archiveIndex != nil {
            archiveIndex?[song, default: []].insert(destination.standardizedFileURL)
            if let loose = Self.looseSongKey(lyricsKey: record.parts?.lyricsKey ?? "", targetLanguage: record.parts?.targetLanguage ?? "") {
                archiveIndex?[loose, default: []].insert(destination.standardizedFileURL)
            }
        }
        let text = record.parts.map { Self.lyricsTextKey(fingerprint: record.fingerprint, targetLanguage: $0.targetLanguage) }
        if let text, archiveIndex != nil {
            archiveIndex?[text, default: []].insert(destination.standardizedFileURL)
        }
        if let previous, previous.standardizedFileURL != destination.standardizedFileURL {
            // On a Mac's usual disk "hello - adele" and "Hello - Adele" in the
            // same directory are one file: the write above replaced it, so it must stay.
            if !isSameFile(previous, destination) {
                remove(previous, in: translationDirectory)
            }
            if let song {
                archiveIndex?[song]?.remove(previous.standardizedFileURL)
                if let loose = Self.looseSongKey(lyricsKey: record.parts?.lyricsKey ?? "", targetLanguage: record.parts?.targetLanguage ?? "") {
                    archiveIndex?[loose]?.remove(previous.standardizedFileURL)
                }
            }
            if let text {
                archiveIndex?[text]?.remove(previous.standardizedFileURL)
            }
        }
    }

    static func artistFolderName(for record: TranslationRecord) -> String {
        let pieces = record.parts?.lyricsKey.components(separatedBy: "|") ?? []
        let rawArtist = record.artist ?? (pieces.count > 1 ? pieces[1] : nil) ?? ""
        let primary = TextNormalizer.primaryArtist(rawArtist)
        let cleaned = StoredFileName.clean(primary.isEmpty ? rawArtist : primary, limit: 40)
        if cleaned.isEmpty || cleaned.caseInsensitiveCompare("Explanations") == .orderedSame {
            return "_未分类"
        }
        return cleaned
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
    /// song (a different fingerprint) are left out. The same lyric text
    /// counts whatever the song is called: Spotify and Apple Music spell
    /// titles differently ("(feat. …)" in the title or not, another
    /// edition's name), and a second name must not mean paying twice.
    /// `title` and `artist`, when given, rename older files of this song so
    /// they show the song's real name.
    public func archivedTranslations(
        lyricsKey: String,
        targetLanguage: String,
        fingerprint: String,
        title: String? = nil,
        artist: String? = nil
    ) -> [ArchivedTranslation] {
        let builtIndex = index()
        var urls = builtIndex[Self.songKey(lyricsKey, targetLanguage)] ?? []
        if let loose = Self.looseSongKey(lyricsKey: lyricsKey, targetLanguage: targetLanguage),
           let looseURLs = builtIndex[loose] {
            urls.formUnion(looseURLs)
        }
        if let sameText = builtIndex[Self.lyricsTextKey(fingerprint: fingerprint, targetLanguage: targetLanguage)] {
            urls.formUnion(sameText)
        }
        let records = urls.compactMap { url -> (URL, TranslationRecord)? in
            guard let record = readTranslationRecord(at: url) else { return nil }
            return (url, record)
        }
        if let title {
            for (_, var record) in records where record.title == nil && record.parts?.lyricsKey == lyricsKey {
                record.title = title
                record.artist = artist
                save(record)
            }
        }
        return records
            .compactMap { _, record -> ArchivedTranslation? in
                guard record.fingerprint == fingerprint,
                      let parts = record.parts,
                      parts.targetLanguage == targetLanguage else { return nil }
                return ArchivedTranslation(identity: parts.identity, storedAt: record.storedAt, translations: record.translations)
            }
            .sorted { $0.storedAt > $1.storedAt }
    }

    // MARK: Shared translation pack

    /// Merges a static `SharedTranslationPack` into `translationDirectory` without
    /// ever overwriting the user's own non-system (paid API) translations.
    public func importSharedPack(
        _ pack: SharedTranslationPack,
        now: Date = Date()
    ) -> (imported: Int, skippedExisting: Int) {
        var imported = 0
        var skippedExisting = 0
        guard pack.isReadable else { return (imported: 0, skippedExisting: 0) }

        for entry in pack.entries {
            let fingerprint = entry.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetLanguage = entry.targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fingerprint.isEmpty, !targetLanguage.isEmpty, !entry.translations.isEmpty else {
                continue
            }

            let rawLyricsKey = entry.lyricsKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveLyricsKey = rawLyricsKey.isEmpty
                ? Track(id: "shared", title: entry.title ?? "", artist: entry.artist ?? "", album: "", duration: 0).lyricsKey
                : rawLyricsKey

            let builtIndex = index()
            var matchingURLs = builtIndex[Self.lyricsTextKey(fingerprint: fingerprint, targetLanguage: targetLanguage)] ?? []
            if let songURLs = builtIndex[Self.songKey(effectiveLyricsKey, targetLanguage)] {
                matchingURLs.formUnion(songURLs)
            }
            if let loose = Self.looseSongKey(lyricsKey: effectiveLyricsKey, targetLanguage: targetLanguage),
               let looseURLs = builtIndex[loose] {
                matchingURLs.formUnion(looseURLs)
            }

            let existingRecords = matchingURLs.compactMap { url -> (url: URL, record: TranslationRecord, parts: TranslationRecord.Parts)? in
                guard let record = readTranslationRecord(at: url),
                      let parts = record.parts,
                      record.fingerprint == fingerprint,
                      parts.targetLanguage == targetLanguage else { return nil }
                return (url, record, parts)
            }

            let hasPersonalTranslation = existingRecords.contains { item in
                !item.parts.identity.lowercased().hasPrefix("apple")
                    && !TranslationIdentity.isSharedPack(item.parts.identity)
            }
            if hasPersonalTranslation {
                skippedExisting += 1
                continue
            }

            let targetIdentity = TranslationIdentity.sharedPackIdentity(style: entry.style)
            let hasIdenticalShared = existingRecords.contains { item in
                TranslationIdentity.isSharedPack(item.parts.identity)
                    && item.parts.identity == targetIdentity
                    && item.record.translations == entry.translations
            }
            if hasIdenticalShared {
                skippedExisting += 1
                continue
            }

            let newKey = Self.translationKey(
                lyricsKey: effectiveLyricsKey,
                identity: targetIdentity,
                targetLanguage: targetLanguage
            )
            for item in existingRecords where TranslationIdentity.isSharedPack(item.parts.identity) && item.record.key != newKey {
                removeIndexedTranslation(at: item.url, record: item.record)
            }

            storeTranslations(
                entry.translations,
                lyricsKey: effectiveLyricsKey,
                identity: targetIdentity,
                targetLanguage: targetLanguage,
                fingerprint: fingerprint,
                title: entry.title,
                artist: entry.artist,
                source: nil,
                now: now
            )
            imported += 1
        }

        return (imported: imported, skippedExisting: skippedExisting)
    }

    /// Exports all non-system (`!apple`) translations as a sanitized static pack
    /// with zero timestamps (`storedAt`), zero player `source`, and deterministic
    /// `artist` / `title` ordering. Original lines are replaced by
    /// `SharedLineKey` hashes, so the file holds no lyric text.
    public func exportSanitizedPack(generatedOn: String) -> SharedTranslationPack {
        struct Candidate {
            var storedAt: Date
            var isPersonal: Bool
            var identity: String
            var entry: SharedTranslationPack.Entry
        }

        var bestByPair: [String: Candidate] = [:]
        for file in translationFiles(in: translationDirectory) {
            guard let record = readTranslationRecord(at: file),
                  let parts = record.parts else { continue }
            let identity = parts.identity.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identity.lowercased().hasPrefix("apple") else { continue }

            let fingerprint = record.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetLanguage = parts.targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedTranslations = record.translations.reduce(into: [String: String]()) { acc, pair in
                let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
                // A line "translated" to itself (names, "oh oh") is never
                // shown and would put the lyric text back in the file.
                if !key.isEmpty, !value.isEmpty, value != key {
                    acc[pair.key] = value
                }
            }
            guard !fingerprint.isEmpty, !targetLanguage.isEmpty, !cleanedTranslations.isEmpty else {
                continue
            }

            let keyPieces = parts.lyricsKey.components(separatedBy: "|")
            let cleanTitle = Self.nonEmptyTrimmed(record.title)
                ?? (keyPieces.count >= 1 ? Self.nonEmptyTrimmed(keyPieces[0]) : nil)
            let cleanArtist = Self.nonEmptyTrimmed(record.artist)
                ?? (keyPieces.count >= 2 ? Self.nonEmptyTrimmed(keyPieces[1]) : nil)
            let style = TranslationIdentity.style(of: identity).rawValue

            let entry = SharedTranslationPack.Entry(
                lyricsKey: parts.lyricsKey,
                targetLanguage: targetLanguage,
                fingerprint: fingerprint,
                title: cleanTitle,
                artist: cleanArtist,
                style: style,
                translations: SharedLineKey.hashed(cleanedTranslations)
            )
            let candidate = Candidate(
                storedAt: record.storedAt,
                isPersonal: !TranslationIdentity.isSharedPack(identity),
                identity: identity,
                entry: entry
            )
            let dedupKey = "\(fingerprint)\u{1F}\(targetLanguage)"
            if let existing = bestByPair[dedupKey] {
                let isNewer = candidate.storedAt > existing.storedAt
                let sameTimeBetterTier = candidate.storedAt == existing.storedAt
                    && ((candidate.isPersonal && !existing.isPersonal)
                        || (candidate.isPersonal == existing.isPersonal && candidate.identity > existing.identity))
                if isNewer || sameTimeBetterTier {
                    bestByPair[dedupKey] = candidate
                }
            } else {
                bestByPair[dedupKey] = candidate
            }
        }

        let sortedEntries = bestByPair.values.map(\.entry).sorted { lhs, rhs in
            let leftArtist = (lhs.artist ?? "").lowercased()
            let rightArtist = (rhs.artist ?? "").lowercased()
            if leftArtist != rightArtist { return leftArtist < rightArtist }

            let leftTitle = (lhs.title ?? "").lowercased()
            let rightTitle = (rhs.title ?? "").lowercased()
            if leftTitle != rightTitle { return leftTitle < rightTitle }

            if lhs.lyricsKey != rhs.lyricsKey { return lhs.lyricsKey < rhs.lyricsKey }
            if lhs.targetLanguage != rhs.targetLanguage { return lhs.targetLanguage < rhs.targetLanguage }
            return lhs.fingerprint < rhs.fingerprint
        }

        return SharedTranslationPack(
            formatVersion: SharedTranslationPack.currentFormatVersion,
            generatedOn: generatedOn,
            count: sortedEntries.count,
            entries: sortedEntries
        )
    }

    private func removeIndexedTranslation(at url: URL, record: TranslationRecord) {
        let standardized = url.standardizedFileURL
        remove(standardized, in: translationDirectory)
        if let parts = record.parts {
            archiveIndex?[Self.songKey(parts.lyricsKey, parts.targetLanguage)]?.remove(standardized)
            if let loose = Self.looseSongKey(lyricsKey: parts.lyricsKey, targetLanguage: parts.targetLanguage) {
                archiveIndex?[loose]?.remove(standardized)
            }
            archiveIndex?[Self.lyricsTextKey(fingerprint: record.fingerprint, targetLanguage: parts.targetLanguage)]?.remove(standardized)
        }
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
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
        let sourceRoot = translationDirectory.standardizedFileURL
        guard directory != sourceRoot else { return 0 }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var copied = 0
        let prefix = sourceRoot.path.hasSuffix("/") ? sourceRoot.path : sourceRoot.path + "/"
        for file in translationFiles(in: translationDirectory) {
            let full = file.standardizedFileURL.path
            let relative = full.hasPrefix(prefix) ? String(full.dropFirst(prefix.count)) : file.lastPathComponent
            let destination = directory.appendingPathComponent(relative)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: file, to: destination)
            copied += 1
        }
        let oldExplanations = translationDirectory.appendingPathComponent("Explanations", isDirectory: true)
        let newExplanations = directory.appendingPathComponent("Explanations", isDirectory: true)
        let explanationFiles = flatJSONFiles(in: oldExplanations)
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
        nameIndexes[sourceRoot] = nil
        nameIndexes[translationDirectory] = nil
        return copied
    }

    /// Moves stored translations into `<Artist>/<Title - Artist […]>.json`
    /// subfolders without altering their contents or keys. Returns how many
    /// files moved. `looseFilesOnly` looks only at files lying directly in the
    /// archive folder: cheap enough for every launch, and it leaves folders
    /// the user arranged alone. The full pass is for the settings button.
    @discardableResult
    public func organizeTranslationsByArtist(looseFilesOnly: Bool = false) -> Int {
        var moved = 0
        let files = looseFilesOnly
            ? flatJSONFiles(in: translationDirectory).map(\.standardizedFileURL)
            : translationFiles(in: translationDirectory)
        for file in files {
            guard let record = readTranslationRecord(at: file) else { continue }
            let name = Self.translationFileName(for: record)
            let folder = translationDirectory.appendingPathComponent(Self.artistFolderName(for: record), isDirectory: true)
            let destination = folder.appendingPathComponent(name)
            guard file.standardizedFileURL != destination.standardizedFileURL else { continue }
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: destination.path),
               (try? fileManager.moveItem(at: file, to: destination)) != nil {
                moved += 1
                cleanEmptyArtistDirectory(file.deletingLastPathComponent())
            }
        }
        if moved > 0 {
            archiveIndex = nil
            nameIndexes[translationDirectory] = nil
        }
        return moved
    }

    /// Reads the folder (and any subfolders) once. Files with the old
    /// hash-only names are renamed to readable ones on the way; their
    /// contents stay as they are.
    private func index() -> [String: Set<URL>] {
        if let archiveIndex { return archiveIndex }
        var built: [String: Set<URL>] = [:]
        var renamed = false
        for file in translationFiles(in: translationDirectory) {
            guard let record = readTranslationRecord(at: file), let parts = record.parts else { continue }
            var currentURL = file.standardizedFileURL
            let name = currentURL.lastPathComponent
            if StoredFileName.isLegacy(name) {
                let readable = Self.translationFileName(for: record)
                let destination = currentURL.deletingLastPathComponent().appendingPathComponent(readable)
                if readable != name, !fileManager.fileExists(atPath: destination.path),
                   (try? fileManager.moveItem(at: currentURL, to: destination)) != nil {
                    currentURL = destination.standardizedFileURL
                    renamed = true
                }
            }
            built[Self.songKey(parts.lyricsKey, parts.targetLanguage), default: []].insert(currentURL)
            if let loose = Self.looseSongKey(lyricsKey: parts.lyricsKey, targetLanguage: parts.targetLanguage) {
                built[loose, default: []].insert(currentURL)
            }
            built[Self.lyricsTextKey(fingerprint: record.fingerprint, targetLanguage: parts.targetLanguage), default: []].insert(currentURL)
        }
        if renamed { nameIndexes[translationDirectory] = nil }
        archiveIndex = built
        return built
    }

    /// Recursively finds all translation `.json` files under `directory`,
    /// excluding `Explanations/` and hidden files/folders.
    private func translationFiles(in directory: URL) -> [URL] {
        let root = directory.standardizedFileURL
        let explanationsPath = root.appendingPathComponent("Explanations", isDirectory: true).standardizedFileURL.path
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator {
            let standardized = url.standardizedFileURL
            if standardized.path == explanationsPath {
                enumerator.skipDescendants()
                continue
            }
            let isDir = (try? standardized.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir, standardized.pathExtension.lowercased() == "json" {
                result.append(standardized)
            }
        }
        return result
    }

    private func flatJSONFiles(in directory: URL) -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.filter { $0.pathExtension.lowercased() == "json" }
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

    /// Key for "these exact lyric lines, into this language".
    private static func lyricsTextKey(fingerprint: String, targetLanguage: String) -> String {
        "text:\(fingerprint)\u{1F}\(targetLanguage)"
    }

    /// Duration-independent song key (`comparisonTitle|comparisonArtist␟target`)
    /// used only when the lyric `fingerprint` also matches line-for-line, so
    /// switching between Spotify and Apple Music (1s duration difference) or
    /// Simplified/Traditional metadata reuses existing paid translations.
    private static func looseSongKey(lyricsKey: String, targetLanguage: String) -> String? {
        let pieces = lyricsKey.components(separatedBy: "|")
        guard pieces.count >= 2, !pieces[0].isEmpty else { return nil }
        let titleKey = TextNormalizer.comparisonKey(pieces[0])
        let artistKey = TextNormalizer.comparisonKey(pieces[1])
        return "loose:\(titleKey)|\(artistKey)\u{1F}\(targetLanguage)"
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
        nameIndex(of: directory)[StoredFileName.shortHash(of: key)] ?? []
    }

    private func nameIndex(of directory: URL) -> [String: [URL]] {
        if let index = nameIndexes[directory] { return index }
        var built: [String: [URL]] = [:]
        let files: [URL]
        if directory.standardizedFileURL == translationDirectory.standardizedFileURL {
            files = translationFiles(in: directory)
        } else {
            files = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
        }
        for file in files {
            let standardized = file.standardizedFileURL
            if let hash = StoredFileName.shortHash(ofName: standardized.lastPathComponent) {
                built[hash, default: []].append(standardized)
            }
        }
        nameIndexes[directory] = built
        return built
    }

    private func noteWritten(_ url: URL, for key: String, in directory: URL) {
        guard nameIndexes[directory] != nil else { return }
        let standardized = url.standardizedFileURL
        let hash = StoredFileName.shortHash(of: key)
        if nameIndexes[directory]?[hash]?.contains(standardized) != true {
            nameIndexes[directory]?[hash, default: []].append(standardized)
        }
    }

    private func remove(_ url: URL, in directory: URL) {
        let standardized = url.standardizedFileURL
        try? fileManager.removeItem(at: standardized)
        if let hash = StoredFileName.shortHash(ofName: standardized.lastPathComponent) {
            nameIndexes[directory]?[hash]?.removeAll { $0.standardizedFileURL == standardized }
        }
        if directory.standardizedFileURL == translationDirectory.standardizedFileURL {
            cleanEmptyArtistDirectory(standardized.deletingLastPathComponent())
        }
    }

    private func cleanEmptyArtistDirectory(_ directory: URL) {
        let parent = directory.standardizedFileURL
        let root = translationDirectory.standardizedFileURL
        // "Translations-old" also starts with "Translations": compare whole components.
        guard parent != root, parent.path.hasPrefix(root.path + "/") else { return }
        let remaining = (try? fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        if remaining.isEmpty {
            try? fileManager.removeItem(at: parent)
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
        /// Written since round 10: the player the song was playing in when
        /// this was translated ("spotify", "appleMusic"). A note for
        /// people reading the archive; lookups never depend on it.
        var source: String? = nil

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
