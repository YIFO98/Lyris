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
    /// Bumped when provider lookup improves so stale "not found", unsynced, or
    /// unverified instrumental entries re-query automatically without clearing
    /// synced lyrics or translations.
    public static let currentLookupRevision = 8

    private let cacheDirectory: URL
    private let manualDirectory: URL
    private let manualBackupDirectory: URL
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
        manualBackupDirectory = rootDirectory.appendingPathComponent("ManualBackups", isDirectory: true)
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
            if (document.kind == .unsynced || document.kind == .instrumental),
               revision < Self.currentLookupRevision {
                return nil
            }
            return .document(document)
        }
        guard revision >= Self.currentLookupRevision,
              now.timeIntervalSince(record.storedAt) < Self.notFoundLifetime else { return nil }
        return .notFound(checkedAt: record.storedAt)
    }

    /// Reads an edition-scoped cache entry. Studio tracks reject legacy bare-key
    /// files whose readable title carries non-empty recording qualifiers (such as
    /// Live, Remix, JP Ver., or Instrumental) or whose pre-rev-8 filename was
    /// truncated (`…`) without a stored title, while explicit edition tracks fall
    /// back read-only to a pre-rev-8 bare-key synced record ONLY when its stored
    /// or readable title confirms the exact same qualifiers.
    /// When `aliasesEnabled` or `supplementalEnabled` is true and the cached
    /// miss / plain / unmarked-instrumental entry was recorded with that source
    /// disabled, returns `nil` so the newly enabled source gets one re-check.
    public func cachedEntry(
        for key: String,
        legacyBaseKey: String?,
        expectedEditionQualifiers: Set<String>,
        aliasesEnabled: Bool = false,
        supplementalEnabled: Bool = false,
        sourceTitle: String? = nil,
        sourceArtist: String? = nil,
        now: Date = Date()
    ) -> CachedEntry? {
        func evaluate(_ record: CacheRecord) -> CachedEntry? {
            let revision = record.lookupRevision ?? 1
            let newSourceAvailable = (aliasesEnabled && record.triedAliases == false)
                || (supplementalEnabled && record.triedSupplemental == false)
            if let document = record.document {
                if (document.kind == .unsynced || document.kind == .instrumental),
                   revision < Self.currentLookupRevision {
                    return nil
                }
                if newSourceAvailable {
                    if document.kind == .unsynced {
                        return nil
                    }
                    if document.kind == .instrumental, !expectedEditionQualifiers.contains("instrumental") {
                        return nil
                    }
                }
                return .document(document)
            }
            if newSourceAvailable {
                return nil
            }
            guard revision >= Self.currentLookupRevision,
                  now.timeIntervalSince(record.storedAt) < Self.notFoundLifetime else { return nil }
            return .notFound(checkedAt: record.storedAt)
        }

        if expectedEditionQualifiers.isEmpty, !key.contains("|ed:") {
            guard let matched = cacheRecord(
                for: key,
                matchingQualifiers: [],
                sourceTitle: sourceTitle,
                sourceArtist: sourceArtist
            ) else { return nil }
            return evaluate(matched.record)
        }
        if let matched = cacheRecord(
            for: key,
            matchingQualifiers: expectedEditionQualifiers,
            sourceTitle: sourceTitle,
            sourceArtist: sourceArtist
        ) {
            return evaluate(matched.record)
        }
        guard let legacyBaseKey,
              legacyBaseKey != key,
              !expectedEditionQualifiers.isEmpty,
              let legacy = cacheRecord(
                  for: legacyBaseKey,
                  matchingQualifiers: expectedEditionQualifiers,
                  sourceTitle: sourceTitle,
                  sourceArtist: sourceArtist
              ) else {
            return nil
        }
        let revision = legacy.record.lookupRevision ?? 1
        guard revision < Self.currentLookupRevision,
              let document = legacy.record.document,
              document.kind == .synced else {
            return nil
        }
        return .document(document)
    }

    /// Preserve the original credits to disambiguate recordings sharing a frozen key.
    public func storeProviderResult(
        _ result: LyricsLookupResult,
        for key: String,
        title: String? = nil,
        artist: String? = nil,
        triedAliases: Bool? = nil,
        triedSupplemental: Bool? = nil,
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
            lookupRevision: Self.currentLookupRevision,
            title: title,
            artist: artist,
            triedAliases: triedAliases,
            triedSupplemental: triedSupplemental
        )
        let hasArtist = Self.keyHasArtist(key)
        let baseName = StoredFileName.make(title: title, artist: artist, tags: [], key: key, extension: "json")
        let incomingQualifiers = title.map { MusicLibraryMatcher.recordingQualifiers(forTitle: $0) } ?? []
        let isBareStudioWrite = !key.contains("|ed:") && incomingQualifiers.isEmpty
        // Tag truncated bare-studio cache writes with `orig` so new studio hits
        // or negative caches never overwrite an unverifiable pre-rev-8 truncated
        // cache JSON on disk.
        var tags: [String] = []
        if isBareStudioWrite,
           StoredFileName.isTruncatedTitle(in: baseName, hasArtist: hasArtist, sourceTitle: title) {
            tags.append("orig")
        }
        // A legacy JSON without full artist metadata can have the same
        // shortened label as a solo recording. Leave that file in place.
        if StoredFileName.isTruncatedArtist(in: baseName, hasArtist: hasArtist, sourceArtist: artist) {
            tags.append("credits2")
        }
        let previous: URL?
        if isBareStudioWrite {
            previous = cacheRecord(
                for: key,
                matchingQualifiers: [],
                sourceTitle: title,
                sourceArtist: artist,
                includingManualCopies: true
            )?.url
        } else {
            previous = cacheRecord(
                for: key,
                matchingQualifiers: title != nil ? incomingQualifiers : nil,
                sourceTitle: title,
                sourceArtist: artist,
                includingManualCopies: true
            )?.url
        }
        let guests = TextNormalizer.guestCreditKeys(title: title ?? "", artist: artist ?? "")
        let guestTag = guests.isEmpty ? nil
            : "g-" + StoredFileName.hash(of: guests.map(\.precomposedStringWithCanonicalMapping).joined(separator: "\u{1F}"))
        var name = StoredFileName.make(title: title, artist: artist, tags: tags,
                                       disambiguator: guestTag, key: key, extension: "json")
        var url = cacheDirectory.appendingPathComponent(name)
        if fileManager.fileExists(atPath: url.path),
           previous.map({ $0.standardizedFileURL == url.standardizedFileURL || isSameFile($0, url) }) != true {
            // A different or unidentifiable edition record occupies this name.
            // Never overwrite it; write into a separate post-upgrade namespace
            // if our qualifiers are known, otherwise leave disk untouched.
            guard let title else { return }
            let identity = Self.recordingTag(key: key, title: title, artist: artist ?? "")
            let disambiguatedTags = tags + ["ed2", identity]
            name = StoredFileName.make(title: title, artist: artist, tags: disambiguatedTags,
                                       disambiguator: guestTag, key: key, extension: "json")
            url = cacheDirectory.appendingPathComponent(name)
            if fileManager.fileExists(atPath: url.path),
               previous.map({ $0.standardizedFileURL == url.standardizedFileURL || isSameFile($0, url) }) != true {
                return
            }
        }
        guard write(try? encoder.encode(record), to: url) else { return }
        noteWritten(url, for: key, in: cacheDirectory)
        if let previous, previous.standardizedFileURL != url.standardizedFileURL, !isSameFile(previous, url) {
            remove(previous, in: cacheDirectory)
        }
    }

    /// Only called when a fresh alias lookup returned a local manual draft.
    /// Do not persist a copy of that draft under the original recording.
    func invalidateProviderCache(for track: Track) {
        guard !Task.isCancelled else { return }
        let key = track.editionStorageKey
        let match = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)
        if let entry = cacheRecord(for: key, matchingQualifiers: match,
                                   sourceTitle: track.title, sourceArtist: track.artist, includingManualCopies: true) {
            // A local alias import may supersede a missed search or a stale
            // copy of itself. It does not invalidate an independent synced result.
            if let doc = entry.record.document, doc.kind == .synced,
               doc.source != LyricsDocument.manualSource { return }
            remove(entry.url, in: cacheDirectory)
        }
    }

    private static func keyHasArtist(_ key: String) -> Bool {
        let pieces = key.components(separatedBy: "|")
        guard pieces.count >= 2 else { return true }
        return !pieces[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func cacheRecord(
        for key: String,
        matchingQualifiers expectedQualifiers: Set<String>? = nil,
        sourceTitle: String? = nil,
        sourceArtist: String? = nil,
        includingManualCopies: Bool = false
    ) -> (url: URL, record: CacheRecord)? {
        let hasArtist = Self.keyHasArtist(key)
        let ordered = candidates(for: key, in: cacheDirectory).sorted { lhs, rhs in
            let leftOrig = StoredFileName.hasTag("orig", in: lhs.lastPathComponent)
            let rightOrig = StoredFileName.hasTag("orig", in: rhs.lastPathComponent)
            if leftOrig != rightOrig { return leftOrig }
            return lhs.lastPathComponent < rhs.lastPathComponent
        }
        for url in ordered {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(CacheRecord.self, from: data),
                  record.key == key else { continue }
            // A provider cache can contain a copy borrowed from a manual
            // import in older versions. Only Manual/ is authoritative, even
            // when falling back to a bare key for a Live or language edition.
            if !includingManualCopies, record.document?.source == LyricsDocument.manualSource { continue }
            if record.artist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
               StoredFileName.isTruncatedArtist(in: url.lastPathComponent, hasArtist: hasArtist,
                                                sourceArtist: sourceArtist) { continue }
            let legacy = StoredFileName.legacyParts(in: url.lastPathComponent, hasArtist: hasArtist,
                                                   artist: sourceArtist ?? "")
            let isTruncatedLegacyTitle = record.title == nil
                && StoredFileName.isTruncatedTitle(
                    in: url.lastPathComponent,
                    hasArtist: hasArtist,
                    sourceTitle: sourceTitle
                )
            if sourceArtist != nil || sourceTitle != nil {
                if isTruncatedLegacyTitle {
                    // Legacy pre-rev-8 filename lost its suffix to byte/char truncation
                    // and carries no stored title: fail closed rather than guessing.
                    continue
                }
                let requested = TextNormalizer.guestCreditKeys(title: sourceTitle ?? "", artist: sourceArtist ?? "")
                let saved = TextNormalizer.guestCreditKeys(title: record.title ?? legacy?.title ?? "",
                                                           artist: record.artist ?? legacy?.artist ?? "")
                if requested != saved { continue }
                // Verify chapters, editions, and artist disambiguators both on
                // full provider records AND on readable pre-metadata rev5 filenames
                // (`record.title == nil`) so `Suite (Part 1)` or `Unit (London)`
                // never cross-reads or gets overwritten by a different recording.
                if let sourceTitle, let savedTitle = record.title ?? legacy?.title {
                    let expectedTitle = record.title != nil ? sourceTitle : StoredFileName.clean(sourceTitle, limit: 60)
                    if Self.storedTitleIdentity(savedTitle) != Self.storedTitleIdentity(expectedTitle) {
                        continue
                    }
                }
                if let sourceTitle, let sourceArtist,
                   let savedTitle = record.title ?? legacy?.title,
                   let savedArtist = record.artist ?? legacy?.artist {
                    let expectedTitle = record.title != nil ? sourceTitle : StoredFileName.clean(sourceTitle, limit: 60)
                    let expectedArtist = record.artist != nil ? sourceArtist : StoredFileName.clean(sourceArtist, limit: 40)
                    if !Self.sameCredits(savedTitle, savedArtist, expectedTitle, expectedArtist) {
                        continue
                    }
                }
            }
            if let expectedQualifiers {
                if isTruncatedLegacyTitle {
                    // Legacy pre-rev-8 filename lost its suffix to byte/char truncation
                    // and carries no stored title: fail closed rather than guessing edition.
                    continue
                }
                let recordedTitle = record.title ?? legacy?.title
                if expectedQualifiers.isEmpty {
                    // Studio tracks reject legacy files whose title explicitly names another edition,
                    // while still accepting hash-only filenames (`recordedTitle == nil`).
                    if let recordedTitle,
                       !MusicLibraryMatcher.recordingQualifiers(forTitle: recordedTitle).isEmpty {
                        continue
                    }
                } else {
                    if key.contains("|ed:"), recordedTitle == nil {
                        // Hash-only or title-less `|ed:` cache record written by tests/older paths
                        // already encodes its edition in `record.key == key`; accept when untruncated.
                    } else {
                        guard let recordedTitle,
                              MusicLibraryMatcher.recordingQualifiers(forTitle: recordedTitle) == expectedQualifiers else {
                            continue
                        }
                    }
                }
            }
            return (url, record)
        }
        return nil
    }

    /// Clears cached `Manual/` directory lookups so files added, renamed, or
    /// removed outside this store instance are discovered on explicit refresh.
    public func invalidateManualIndex() {
        nameIndexes[manualDirectory] = nil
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

    // A key is enough for compatibility reads, but it does not identify
    // which of several files belongs to a caller. Never grant a receipt here.
    public func manualDocument(for key: String) -> LyricsDocument? {
        for candidate in manualCandidates(for: key) {
            let name = candidate.url.lastPathComponent
            let hasArtist = Self.keyHasArtist(candidate.key)
            // A clipped title cannot be verified from the bare key alone.
            if StoredFileName.hasTag("suffix", in: name) || StoredFileName.hasTag("orig", in: name)
                || StoredFileName.isTruncatedTitle(in: name, hasArtist: hasArtist) { continue }
            if !StoredFileName.hasTag("credits3", in: name),
               StoredFileName.isTruncatedArtist(in: name, hasArtist: hasArtist) { continue }
            if let document = readManual(candidate.url, ownedKey: nil) { return document }
        }
        return nil
    }

    private func readManual(_ url: URL, ownedKey: String?) -> LyricsDocument? {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var document = LRCParser.parse(text, source: LyricsDocument.manualSource)
        guard !document.lines.isEmpty else { return nil }
        if let ownedKey {
            document.manualOrigin = .init(file: url, key: ownedKey, bytes: data)
        }
        return document
    }

    // Keep the frozen lookup key at the end of the filename. The extra
    // tag distinguishes guest lineups even when the readable label is cut.
    // Canonicalize guest names to NFC so APFS/HFS+ NFD filename decomposition
    // (Japanese dakuten, Hangul syllables, Arabic hamza/madda) round-trips cleanly.
    private static func manualTag(key: String, title: String, artist: String) -> String {
        let guests = TextNormalizer.guestCreditKeys(title: title, artist: artist)
            .map(\.precomposedStringWithCanonicalMapping)
        return "m1-" + StoredFileName.hash(of: ([key] + guests).joined(separator: "\u{1F}"))
    }

    private static func rawManualTag(key: String, title: String, artist: String) -> String {
        let guests = TextNormalizer.guestCreditKeys(title: title, artist: artist)
        return "m1-" + StoredFileName.hash(of: ([key] + guests).joined(separator: "\u{1F}"))
    }

    private static func matchesManualTag(_ tag: String, key: String, title: String, artist: String) -> Bool {
        if tag == manualTag(key: key, title: title, artist: artist) { return true }
        if tag == rawManualTag(key: key, title: title, artist: artist) { return true }
        // Accept pre-existing NFD-input files written before NFC canonicalization.
        let decomposedGuests = TextNormalizer.guestCreditKeys(title: title, artist: artist)
            .map(\.decomposedStringWithCanonicalMapping)
        let nfdTag = "m1-" + StoredFileName.hash(of: ([key] + decomposedGuests).joined(separator: "\u{1F}"))
        return tag == nfdTag
    }

    /// Canonicalizes confirmed synonymous edition labels (language, live,
    /// live venue preposition, acoustic, instrumental, radio edit, and clause
    /// order) without losing chapters, venues, or remaster years.
    private static func storedTitleIdentity(_ title: String) -> String {
        TextNormalizer.canonicalStoredTitleIdentity(title)
    }

    /// Pre-canonical `ed3` identity kept strictly for recognizing previously
    /// saved truncated `ed3` files owned by the exact same recording.
    private static func legacyEd3StoredTitleIdentity(_ title: String) -> String {
        let value = TextNormalizer.strictManualTitleKey(title)
        guard let language = TextNormalizer.languageEdition(title) else { return value }
        let plain = value.replacingOccurrences(
            of: #"(?:日文|日语|英文|英语|韩文|韩语|华语|粤语|广东话?|普通话|中文|国语)版$|(?:japanese|jpn?|korean|ko?r|english|eng?|chinese|chn|mandarin|zh|cantonese)ver(?:sion)?$"#,
            with: "", options: .regularExpression
        )
        return plain + "|" + language
    }

    private static func sameCredits(_ title: String, _ artist: String, _ otherTitle: String, _ otherArtist: String) -> Bool {
        Set(TextNormalizer.strictManualCreditKeys(title: title, artist: artist))
            == Set(TextNormalizer.strictManualCreditKeys(title: otherTitle, artist: otherArtist))
    }

    /// A truncated label cannot attest to the missing part of the title.
    /// Include chapter names and full credits, independent of the frozen key.
    /// Moving an explicit guest between title and artist preserves identity.
    private static func recordingTag(key: String, title: String, artist: String) -> String {
        let identity = [key, storedTitleIdentity(title)]
            + TextNormalizer.strictManualCreditKeys(title: title, artist: artist).sorted()
        return "m1-" + StoredFileName.hash(of: identity.joined(separator: "\u{1F}"))
    }

    private static func legacyEd3RecordingTag(key: String, title: String, artist: String) -> String {
        let identity = [key, legacyEd3StoredTitleIdentity(title)]
            + TextNormalizer.strictManualCreditKeys(title: title, artist: artist).sorted()
        return "m1-" + StoredFileName.hash(of: identity.joined(separator: "\u{1F}"))
    }

    private static func matchesRecordingTag(_ tag: String, key: String, title: String, artist: String) -> Bool {
        tag == recordingTag(key: key, title: title, artist: artist)
            || tag == legacyEd3RecordingTag(key: key, title: title, artist: artist)
    }

    private static func matchesManual(
        _ url: URL, key: String, title: String, artist: String, legacyEdition: Bool = false
    ) -> Bool {
        let name = url.lastPathComponent
        let hasArtist = keyHasArtist(key)
        let tag = StoredFileName.manualTag(in: name)
        // Explicit truncation tags recorded by the writer (`suffix` or `orig`)
        // independently prove the original title was cut off, even if another
        // song's title literally ends with `"…"` and equals the visible prefix.
        let fileMarkedTruncated = StoredFileName.hasTag("suffix", in: name) || StoredFileName.hasTag("orig", in: name)
        let titleCut = fileMarkedTruncated || StoredFileName.isTruncatedTitle(in: name, hasArtist: hasArtist, sourceTitle: title)
        let expectedCleanTitle = StoredFileName.clean(title, limit: 60)
        let expectedCleanArtist = StoredFileName.clean(artist, limit: 40)
        if let tag, StoredFileName.hasTag("credits3", in: name) {
            if StoredFileName.hasTag("ed3", in: name) {
                return matchesRecordingTag(tag, key: key, title: title, artist: artist)
            }
            guard matchesManualTag(tag, key: key, title: title, artist: artist) else { return false }
            // The older ed2 key could mean either a soundtrack annotation
            // or an instrumental. If the label was clipped, keep its bytes
            // untouched; a matching visible prefix cannot prove ownership.
            guard !titleCut,
                  let parts = StoredFileName.visibleParts(
                      in: name, hasArtist: hasArtist, sourceTitle: title, sourceArtist: artist
                  ),
                  matchesManualTag(tag, key: key, title: parts.title, artist: artist),
                  MusicLibraryMatcher.recordingQualifiers(forTitle: parts.title)
                      == MusicLibraryMatcher.recordingQualifiers(forTitle: title),
                  TextNormalizer.matchKey(parts.title) == TextNormalizer.matchKey(expectedCleanTitle),
                  storedTitleIdentity(parts.title) == storedTitleIdentity(expectedCleanTitle)
            else { return false }
            return true
        }

        // Both early m1 and credits2 could lose a guest. A shortened
        // label cannot establish whether an apparently solo tag is correct.
        let artistCut = StoredFileName.isTruncatedArtist(in: name, hasArtist: hasArtist, sourceArtist: artist)
        // An old non-empty tag may still describe only one of two guests.
        guard !artistCut, !titleCut else { return false }
        if let tag, StoredFileName.hasTag("credits2", in: name) {
            // Dot-only labels can leave just the full key hash before the tags.
            if expectedCleanTitle.isEmpty && expectedCleanArtist.isEmpty {
                return matchesManualTag(tag, key: key, title: title, artist: artist)
                    && name == StoredFileName.make(title: title, artist: artist, tags: [tag, "credits2"],
                                                   key: key, extension: "lrc")
            }
            // Verify both visible credits AND full recording qualifiers so an
            // untruncated pre-upgrade angle-bracket draft recovers read-only for
            // its true song while never being claimed, removed or overwritten by
            // a same-key song with different edition tags (e.g. `Echo<Live>` vs `Echo Live`).
            guard matchesManualTag(tag, key: key, title: title, artist: artist),
                  let parts = StoredFileName.visibleParts(
                      in: name, hasArtist: hasArtist, sourceTitle: title, sourceArtist: artist
                  ),
                  matchesManualTag(tag, key: key, title: parts.title, artist: parts.artist),
                  MusicLibraryMatcher.recordingQualifiers(forTitle: parts.title)
                      == MusicLibraryMatcher.recordingQualifiers(forTitle: title),
                  TextNormalizer.matchKey(parts.title) == TextNormalizer.matchKey(expectedCleanTitle),
                  TextNormalizer.matchKey(parts.artist) == TextNormalizer.matchKey(expectedCleanArtist),
                  storedTitleIdentity(parts.title) == storedTitleIdentity(expectedCleanTitle),
                  sameCredits(parts.title, parts.artist, expectedCleanTitle, expectedCleanArtist)
            else { return false }
            return true
        }
        if let tag {
            guard !legacyEdition else { return false }
            let oldEmpty = "m1-" + StoredFileName.hash(of: key)
            guard tag == oldEmpty || matchesManualTag(tag, key: key, title: title, artist: artist) else { return false }
        }
        let expected = MusicLibraryMatcher.recordingQualifiers(forTitle: title)
        let wantedGuests = TextNormalizer.guestCreditKeys(title: title, artist: artist)
        guard let parts = StoredFileName.legacyParts(in: name, hasArtist: hasArtist, artist: artist) else {
            // Hash-only files contain no readable guest information. A compact
            // "Lead, Guest" credit can survive in the frozen artist key, but
            // "Lead feat. Guest" and title-only guests do not. In that case
            // neither borrow nor supersede an unidentified original.
            guard name == StoredFileName.hash(of: key) + ".lrc",
                  expected.isEmpty || key.contains("|ed:") else { return false }
            if wantedGuests.isEmpty { return true }
            let cast = TextNormalizer.recordingCreditNames(title: title, artist: artist)
            let pieces = key.components(separatedBy: "|")
            return pieces.count >= 3 && !artist.isEmpty && pieces[1] == cast.map(TextNormalizer.matchKey).joined()
        }
        if MusicLibraryMatcher.recordingQualifiers(forTitle: parts.title) != expected { return false }
        let oldGuests = TextNormalizer.guestCreditKeys(title: parts.title, artist: parts.artist)
        guard oldGuests == wantedGuests else { return false }
        // A short suffix alone is not proof of ownership.
        let expectedName = StoredFileName.make(title: title, artist: artist, tags: [], key: key, extension: "lrc")
        if StoredFileName.extractedTitle(from: name, hasArtist: false)
            == StoredFileName.extractedTitle(from: expectedName, hasArtist: false) { return true }
        return TextNormalizer.matchKey(parts.title) == TextNormalizer.matchKey(title)
            && TextNormalizer.matchKey(parts.artist) == TextNormalizer.matchKey(artist)
            && storedTitleIdentity(parts.title) == storedTitleIdentity(title)
            && sameCredits(parts.title, parts.artist, title, artist)
    }

    /// Reconstruct previously used edition keys for read-only recovery.
    /// Each candidate must still pass today's recording checks.
    private static func legacyManualLookupKeys(for track: Track) -> [String] {
        let key = track.editionStorageKey
        let base = track.lyricsKey
        var keys = [key]
        for era in MusicLibraryMatcher.legacyQualifierEras {
            let qualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title, era: era).sorted()
            let eraKey = qualifiers.isEmpty ? base : "\(base)|ed:\(qualifiers.joined(separator: ","))"
            if !keys.contains(eraKey) { keys.append(eraKey) }
        }
        if !keys.contains(base) { keys.append(base) }
        return keys
    }

    public func manualDocument(for track: Track, refreshIndex: Bool = false) -> LyricsDocument? {
        if refreshIndex {
            nameIndexes[manualDirectory] = nil
        }
        let key = track.editionStorageKey
        var recovered: URL?
        for lookupKey in Self.legacyManualLookupKeys(for: track) {
            for item in manualCandidates(for: lookupKey) {
                guard Self.matchesManual(item.url, key: item.key, title: track.title,
                                         artist: track.artist, legacyEdition: lookupKey != key) else {
                    if item.key == key, recovered == nil, Self.isStaleCreditLabel(item.url, for: track) {
                        recovered = item.url
                    }
                    continue
                }
                // Nearby durations and unverified legacy aliases are display-only.
                let owned = item.key == key && Self.isDirectImport(item.url, for: track)
                if let doc = readManual(item.url, ownedKey: owned ? key : nil) { return doc }
            }
        }
        // Never give a recovered label an ownership receipt or let it
        // shadow a fresh import. Saving ignores this display-only fallback.
        return recovered.flatMap { readManual($0, ownedKey: nil) }
    }

    private static func isStaleCreditLabel(_ url: URL, for track: Track) -> Bool {
        let name = url.lastPathComponent
        let key = track.editionStorageKey
        let hasArtist = keyHasArtist(key)
        guard StoredFileName.hasTag("credits2", in: name), let tag = StoredFileName.manualTag(in: name),
              !matchesManualTag(tag, key: key, title: track.title, artist: track.artist),
              !StoredFileName.isTruncatedArtist(in: name, hasArtist: hasArtist, sourceArtist: track.artist),
              !StoredFileName.isTruncatedTitle(in: name, hasArtist: hasArtist, sourceTitle: track.title),
              !TextNormalizer.guestCreditKeys(title: track.title, artist: track.artist).isEmpty else { return false }
        return name == StoredFileName.make(title: track.title, artist: track.artist, tags: [tag, "credits2"],
                                           key: key, extension: "lrc")
    }

    private static func isDirectImport(_ url: URL, for track: Track) -> Bool {
        let name = url.lastPathComponent
        if !StoredFileName.hasTag("credits3", in: name) {
            let hasArtist = keyHasArtist(track.editionStorageKey)
            guard !StoredFileName.isTruncatedArtist(in: name, hasArtist: hasArtist, sourceArtist: track.artist),
                  !StoredFileName.isTruncatedTitle(in: name, hasArtist: hasArtist, sourceTitle: track.title) else {
                return false
            }
        }
        if let tag = StoredFileName.manualTag(in: name) {
            if StoredFileName.hasTag("ed3", in: name) {
                return matchesRecordingTag(tag, key: track.editionStorageKey, title: track.title, artist: track.artist)
            }
            // A pre-upgrade empty tag with newly recognized guests is
            // display-only. New imports use the verified guest descriptor.
            return matchesManualTag(tag, key: track.editionStorageKey, title: track.title, artist: track.artist)
        }
        let expected = StoredFileName.make(title: track.title, artist: track.artist,
                                           tags: [], key: track.editionStorageKey, extension: "lrc")
        return name == expected && !StoredFileName.isLegacy(name)
    }

    private func manualFiles(for key: String) -> [URL] {
        candidates(for: key, in: manualDirectory).filter { url in
            guard url.pathExtension.lowercased() == "lrc",
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted {
            let leftCurrent = StoredFileName.hasTag("credits3", in: $0.lastPathComponent)
                || StoredFileName.hasTag("credits2", in: $0.lastPathComponent)
            let rightCurrent = StoredFileName.hasTag("credits3", in: $1.lastPathComponent)
                || StoredFileName.hasTag("credits2", in: $1.lastPathComponent)
            if leftCurrent != rightCurrent { return leftCurrent }
            let left = StoredFileName.manualTag(in: $0.lastPathComponent) != nil
            let right = StoredFileName.manualTag(in: $1.lastPathComponent) != nil
            if left != right { return left }
            return $0.lastPathComponent < $1.lastPathComponent
        }
    }

    private func manualCandidates(for key: String) -> [(key: String, url: URL)] {
        var result = manualFiles(for: key).map { (key, $0) }
        let pieces = key.components(separatedBy: "|")
        guard (pieces.count == 3 || pieces.count == 4), !pieces[0].isEmpty,
              let seconds = Int(pieces[2]), seconds > 0, seconds <= Int.max - 3 else { return result }
        let suffix = pieces.count == 4 ? "|" + pieces[3] : ""
        for delta in [-1, 1, -2, 2, -3, 3] where seconds + delta > 0 {
            let nearby = [pieces[0], pieces[1], String(seconds + delta)].joined(separator: "|") + suffix
            result += manualFiles(for: nearby).map { (nearby, $0) }
        }
        return result
    }

    /// Precondition verified atomically inside the `LyricsStore` actor before
    /// modifying `Manual/` so a stale UI confirmation (after external disk edit
    /// or concurrent save) can never silently overwrite a newer manual draft.
    public enum ExpectedManualDraft: Equatable, Sendable {
        /// Expect no direct manual file for this recording on disk.
        case absent
        /// Expect the exact reviewed manual file (same key, path bytes, and content bytes).
        case exact(LyricsDocument.ManualOrigin)
    }

    public enum ManualSaveConflictError: LocalizedError, Equatable, Sendable {
        case existingDraftChanged

        public var errorDescription: String? {
            tr(
                "本地手工歌词已更新，请重新核对后再保存。",
                "Local manual lyrics changed on disk. Review the latest draft before saving."
            )
        }
    }

    /// Saved as `Title - Artist [recording·hash].lrc`, backing up every overwritten or
    /// superseded prior manual draft into `ManualBackups/` under its own unique
    /// `.bak` filename so no user draft is ever lost. Any failure to read any
    /// affected existing draft, create `ManualBackups/`, or write any backup
    /// aborts the save before touching `Manual/`.
    public func saveManualLyrics(
        _ lrc: String,
        for key: String,
        title: String? = nil,
        artist: String? = nil,
        expectedExisting: ExpectedManualDraft? = nil
    ) throws {
        try fileManager.createDirectory(at: manualDirectory, withIntermediateDirectories: true)
        // Include the full recording's credit descriptor without changing
        // the legacy on-disk key or the bytes inside the user's LRC.
        nameIndexes[manualDirectory] = nil
        let hasArtist = Self.keyHasArtist(key)
        let baseName = StoredFileName.make(title: title, artist: artist, tags: [], key: key, extension: "lrc")
        let incomingTitle = title ?? ""
        let incomingArtist = artist ?? ""
        let qualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: incomingTitle)
        let isStudio = !key.contains("|ed:") && qualifiers.isEmpty
        var tags: [String] = []
        let titleCut = StoredFileName.isTruncatedTitle(in: baseName, hasArtist: hasArtist, sourceTitle: title)
        if isStudio && titleCut { tags.append("orig") }
        if title != nil && (isStudio || key.contains("|ed:")) {
            let artistCut = StoredFileName.isTruncatedArtist(in: baseName, hasArtist: hasArtist, sourceArtist: artist)
            if titleCut || artistCut {
                tags.append(Self.recordingTag(key: key, title: incomingTitle, artist: incomingArtist))
                tags.append("credits3")
                if titleCut { tags.append("suffix") }
                tags.append("ed3")
            } else {
                tags.append(Self.manualTag(key: key, title: incomingTitle, artist: incomingArtist))
                tags.append("credits2")
            }
        }
        let name = StoredFileName.make(title: title, artist: artist, tags: tags, key: key, extension: "lrc")
        let files = manualFiles(for: key)
        let previous = files.filter {
            Self.matchesManual($0, key: key, title: incomingTitle, artist: incomingArtist)
        }
        let destination = manualDirectory.appendingPathComponent(name)
        // Decide what we are allowed to replace *before* backing anything up.
        // A newly arrived target must never turn a create into an overwrite.
        let occupant = previous.first {
            $0.path.utf8.elementsEqual(destination.path.utf8) || isSameFile($0, destination)
        }
        if fileManager.fileExists(atPath: destination.path), occupant == nil {
            throw CocoaError(.fileWriteFileExists)
        }

        // Serialized compare-and-swap against the reviewed manual draft on disk.
        if let expectedExisting {
            switch expectedExisting {
            case .absent:
                guard previous.isEmpty else { throw ManualSaveConflictError.existingDraftChanged }
            case .exact(let origin):
                guard origin.key == key,
                      previous.count == 1,
                      let currentURL = previous.first,
                      currentURL.path.utf8.elementsEqual(origin.file.path.utf8),
                      let currentBytes = try? Data(contentsOf: currentURL),
                      currentBytes == origin.bytes else {
                    throw ManualSaveConflictError.existingDraftChanged
                }
            }
        }
        let incomingData = Data(lrc.utf8)

        // Collect EVERY existing draft that will be overwritten or removed,
        // deduplicated by identity, and read all of them before mutating disk.
        var affectedExisting: [URL] = []
        func appendAffected(_ url: URL) {
            guard fileManager.fileExists(atPath: url.path) else { return }
            let std = url.standardizedFileURL
            if affectedExisting.contains(where: { $0.standardizedFileURL == std || isSameFile($0, std) }) {
                return
            }
            affectedExisting.append(std)
        }
        for url in previous { appendAffected(url) }
        appendAffected(destination)
        // An explicitly named copy of the exact legacy file belongs to
        // its backup set. Never grant it read/remove rights from a prefix.
        // Once that original has been replaced, the copies stand alone.
        if previous.contains(where: { $0.lastPathComponent == baseName }) {
            for url in files where StoredFileName.isNamedCopy(url.lastPathComponent, of: baseName) {
                appendAffected(url)
            }
        }

        var pendingBackups: [(source: URL, data: Data)] = []
        var preBackupByPath: [URL: Data] = [:]
        for existingURL in affectedExisting {
            let existingData = try Data(contentsOf: existingURL)
            preBackupByPath[existingURL.standardizedFileURL] = existingData
            if existingData != incomingData {
                pendingBackups.append((existingURL, existingData))
            }
        }
        let prepared = try previous.map { file -> ManualDraftCommit.Original in
            guard let bytes = preBackupByPath[file.standardizedFileURL] else {
                throw ManualSaveConflictError.existingDraftChanged
            }
            if case .exact(let origin) = expectedExisting, bytes != origin.bytes {
                throw ManualSaveConflictError.existingDraftChanged
            }
            return .init(file: file, bytes: bytes)
        }
        if !pendingBackups.isEmpty {
            try fileManager.createDirectory(at: manualBackupDirectory, withIntermediateDirectories: true)
            for item in pendingBackups {
                try writeManualBackupSnapshot(for: item.source, data: item.data)
            }
        }

        defer { nameIndexes[manualDirectory] = nil }
        try ManualDraftCommit(
            destination: destination,
            incoming: incomingData,
            replacing: prepared.first { $0.file == occupant }?.bytes,
            retiring: prepared.filter { $0.file != occupant }
        ).perform {
            // A newly created matching file can have a different readable name.
            // Re-scan even when replacing a previously reviewed draft.
            nameIndexes[manualDirectory] = nil
            let unexpected = manualFiles(for: key).contains { file in
                !file.path.utf8.elementsEqual(destination.path.utf8)
                    && !isSameFile(file, destination)
                    && Self.matchesManual(file, key: key, title: incomingTitle, artist: incomingArtist)
            }
            if unexpected { throw ManualSaveConflictError.existingDraftChanged }
        }
    }

    private func writeManualBackupSnapshot(for source: URL, data: Data) throws {
        try fileManager.createDirectory(at: manualBackupDirectory, withIntermediateDirectories: true)
        let backupURL = manualBackupDirectory.appendingPathComponent(source.lastPathComponent + ".bak")
        if fileManager.fileExists(atPath: backupURL.path) {
            let properties = try backupURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
                throw CocoaError(.fileWriteFileExists)
            }
            let prior = try Data(contentsOf: backupURL)
            if prior == data { return }
            let history = manualBackupDirectory.appendingPathComponent("Earlier", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fileManager.createDirectory(at: history, withIntermediateDirectories: true)
            try prior.write(to: history.appendingPathComponent(backupURL.lastPathComponent), options: .atomic)
        }
        try data.write(to: backupURL, options: .atomic)
    }

    /// A frozen key alone never authorizes removal. Re-read the chosen file
    /// and verify its complete contents before moving it to recoverable storage.
    @discardableResult
    public func removeManualLyrics(for track: Track, displaying document: LyricsDocument) -> Bool {
        guard document.canRemoveManualLyrics, let selected = document.manualOrigin,
              selected.key == track.editionStorageKey else { return false }
        nameIndexes[manualDirectory] = nil
        // A directory scan can spell a literal ";" as "%3B". Compare the actual
        // path bytes once, without decoding literal percent escapes or following links.
        guard let current = manualDocument(for: track)?.manualOrigin,
              current.key == selected.key, current.bytes == selected.bytes,
              current.file.path.utf8.elementsEqual(selected.file.path.utf8) else { return false }
        return archiveRemovedManual(current)
    }

    /// Internal callers without a UI can request removal of this exact
    /// recording only. A nearby, legacy-alias or borrowed file is read-only.
    @discardableResult
    func removeManualLyrics(for track: Track) -> Bool {
        nameIndexes[manualDirectory] = nil
        guard let current = manualDocument(for: track) else { return false }
        return removeManualLyrics(for: track, displaying: current)
    }

    private func archiveRemovedManual(_ origin: LyricsDocument.ManualOrigin) -> Bool {
        // Move only the selected file. Use a unique folder so a previous
        // overwrite backup with the same name is never replaced.
        let folder = manualBackupDirectory.appendingPathComponent("Removed", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let held = folder.appendingPathComponent(origin.file.lastPathComponent)
            try fileManager.moveItem(at: origin.file, to: held)
            nameIndexes[manualDirectory] = nil
            guard ManualDraftCommit.matches(held, origin.bytes) else {
                ManualDraftCommit.restore(held, to: origin.file)
                return false
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: Translations

    /// Translations stay when the lyrics cache is cleared: an API engine
    /// would have to be paid again to rebuild them.
    public func translations(for key: String, fingerprint: String) -> [String: String]? {
        if let record = translationRecord(forKey: key, fingerprint: fingerprint)?.record {
            return record.translations
        }
        guard let parts = TranslationRecord.parts(ofKey: key) else { return nil }
        return archivedTranslations(
            lyricsKey: parts.lyricsKey,
            targetLanguage: parts.targetLanguage,
            fingerprint: fingerprint
        ).first(where: { $0.identity == parts.identity })?.translations
    }

    private func translationRecord(forKey key: String, fingerprint: String) -> (url: URL, record: TranslationRecord)? {
        for url in candidates(for: key, in: translationDirectory) {
            if let record = readTranslationRecord(at: url),
               record.key == key,
               record.fingerprint == fingerprint {
                return (url, record)
            }
        }
        return nil
    }

    /// False means the result can be shown but could not be archived.
    @discardableResult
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
    ) -> Bool {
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
        return save(record)
    }

    /// Writes a record under its readable name (and artist subfolder when
    /// enabled) and removes only an older file for the SAME lyric fingerprint,
    /// so distinct versions sharing a `lyricsKey` (e.g. Studio vs Live with
    /// different lyric text) coexist on disk instead of overwriting each other.
    @discardableResult
    private func save(_ record: TranslationRecord) -> Bool {
        let previous = translationRecord(forKey: record.key, fingerprint: record.fingerprint)?.url
        let baseDirectory: URL
        if groupByArtist {
            baseDirectory = translationDirectory
                .appendingPathComponent(Self.artistFolderName(for: record), isDirectory: true)
        } else if let previous {
            baseDirectory = previous.deletingLastPathComponent()
        } else {
            baseDirectory = translationDirectory
        }
        func isOccupiedByOtherFingerprint(_ url: URL) -> Bool {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                return false
            }
            guard let existing = readTranslationRecord(at: url) else {
                // Unknown or unreadable regular file at this slot: do not silently overwrite it.
                return true
            }
            return existing.fingerprint != record.fingerprint || existing.key != record.key
        }
        var destination = baseDirectory.appendingPathComponent(Self.translationFileName(for: record))
        if isOccupiedByOtherFingerprint(destination) {
            // Hash the full fingerprint so distinct opaque fingerprints sharing
            // a common prefix (e.g. "sample-A" vs "sample-B") never collide,
            // enforce strictly advancing paths even when readable labels clean
            // to empty, and bound retries so the shared store actor can never hang.
            let fpHash = StoredFileName.shortHash(of: record.fingerprint)
            var triedPaths: Set<String> = [destination.standardizedFileURL.path]
            var foundSlot = false
            for attempt in 1...1024 {
                let candidateTag = attempt == 1 ? fpHash : "\(fpHash)-\(attempt)"
                var candidateName = Self.translationFileName(for: record, fingerprintTag: candidateTag)
                var candidateURL = baseDirectory.appendingPathComponent(candidateName)
                if !triedPaths.insert(candidateURL.standardizedFileURL.path).inserted {
                    candidateName = "\(StoredFileName.hash(of: record.key))-\(candidateTag) [\(StoredFileName.shortHash(of: record.key))].json"
                    candidateURL = baseDirectory.appendingPathComponent(candidateName)
                    guard triedPaths.insert(candidateURL.standardizedFileURL.path).inserted else { continue }
                }
                if !isOccupiedByOtherFingerprint(candidateURL) {
                    destination = candidateURL
                    foundSlot = true
                    break
                }
            }
            guard foundSlot else { return false }
        }
        guard write(try? encoder.encode(record), to: destination) else { return false }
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
        return true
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
    static func translationFileName(for record: TranslationRecord, fingerprintTag: String? = nil) -> String {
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
            disambiguator: fingerprintTag,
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
            for (_, var record) in records
            where record.title == nil
                && record.fingerprint == fingerprint
                && record.parts?.lyricsKey == lyricsKey {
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
        var title: String? = nil
        var artist: String? = nil
        var triedAliases: Bool? = nil
        var triedSupplemental: Bool? = nil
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

    static func make(
        title: String?,
        artist: String?,
        tags: [String],
        disambiguator: String? = nil,
        key: String,
        extension ext: String
    ) -> String {
        let label = fit([clean(title, limit: 60), clean(artist, limit: 40)]
            .filter { !$0.isEmpty }
            .joined(separator: " - "), bytes: labelByteLimit)
        let cleanDisambiguator = clean(disambiguator, limit: 24)
        let reservedBytes = cleanDisambiguator.isEmpty ? 0 : (cleanDisambiguator.utf8.count + "·".utf8.count)
        let tagBudget = max(0, tagsByteLimit - reservedBytes)
        let rawTags = tags.map { clean($0, limit: 30) }.filter { !$0.isEmpty }.joined(separator: "·")
        let tagText = tagBudget > 0 ? fit(rawTags, bytes: tagBudget) : ""
        var inside: [String] = []
        if !tagText.isEmpty { inside.append(tagText) }
        if !cleanDisambiguator.isEmpty { inside.append(cleanDisambiguator) }
        if label.isEmpty {
            // Preserve hash-only legacy names when no tags/disambiguator exist;
            // otherwise keep tags and disambiguator inside `[...·shortHash]` so
            // fallback filenames for punctuation-only titles (e.g. "...") always advance.
            guard !inside.isEmpty else { return hash(of: key) + "." + ext }
            inside.append(shortHash(of: key))
            return "\(hash(of: key)) [\(inside.joined(separator: "·"))].\(ext)"
        }
        inside.append(shortHash(of: key))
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

    /// Recovers the song title prefix from a readable file name such as
    /// `Base (Instrumental) - Artist [1a2b3c4d].json`. When `hasArtist` is
    /// false (empty artist field in the key), returns the full label so titles
    /// containing `" - "` (such as `"Lake - Live"`) are not split as an artist.
    /// Returns nil for hash-only legacy file names whose title is unknown.
    static func extractedTitle(from name: String, hasArtist: Bool = true) -> String? {
        guard !isLegacy(name),
              let dot = name.lastIndex(of: ".") else { return nil }
        let base = name[..<dot]
        guard base.hasSuffix("]"), let open = base.lastIndex(of: "[") else { return nil }
        let label = String(base[..<open]).trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty else { return nil }
        if !hasArtist {
            return label
        }
        if let range = label.range(of: " - ", options: .backwards) {
            let titlePart = String(label[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            return titlePart.isEmpty ? label : titlePart
        }
        return label
    }

    /// True when the readable file name had its title portion shortened with
    /// `"…"` by `clean(_:limit: 60)` or `fit(_:bytes: 150)` so any trailing
    /// recording qualifier may have been cut off.
    /// Does not flag names where only the artist portion after `" - "` was
    /// truncated, or short titles that naturally end with `"…"` (e.g. `"Loading…"`).
    static func isTruncatedTitle(in name: String, hasArtist: Bool = true, sourceTitle: String? = nil) -> Bool {
        guard !isLegacy(name),
              let dot = name.lastIndex(of: ".") else { return false }
        let base = name[..<dot]
        guard base.hasSuffix("]"), let open = base.lastIndex(of: "[") else { return false }
        let label = String(base[..<open]).trimmingCharacters(in: .whitespaces)
        let labelHitByteLimit = label.utf8.count >= 140
        // The title has a separate character limit even when the complete
        // file name fits the byte budget. Never use the final delimiter alone:
        // the artist itself may be "Unit - Ensemble".
        if hasArtist, let end = label.range(of: "… - ") {
            let titlePart = String(label[...end.lowerBound])
            if (60...61).contains(titlePart.count) {
                let known = clean(sourceTitle, limit: 60)
                if titlePart != known || (sourceTitle?.count ?? 0) > 60 { return true }
            }
        }
        // A separator inside a long title can survive even when the real
        // artist separator and all evidence of the edition were cut off.
        // Test the prefix too: cutting off a multi-scalar character can leave
        // substantially fewer than 150 bytes in the shortened label.
        if label.hasSuffix("…"), let sourceTitle {
            let known = clean(sourceTitle, limit: 60)
            let cut = String(label.dropLast()).trimmingCharacters(in: .whitespaces)
            if known.hasPrefix(cut), known != label || sourceTitle.count > 60 || labelHitByteLimit {
                return true
            }
            if labelHitByteLimit, cut.hasPrefix(known), !label.hasPrefix(known + " - ") {
                return true
            }
        }
        if hasArtist {
            if let range = label.range(of: " - ", options: .backwards) {
                let titlePart = String(label[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                guard titlePart.hasSuffix("…") else { return false }
                if !labelHitByteLimit && titlePart.count < 60 {
                    return false
                }
                if let sourceTitle {
                    let cleanedSource = clean(sourceTitle, limit: 60)
                    if cleanedSource == titlePart,
                       sourceTitle.trimmingCharacters(in: .whitespaces).count <= 60,
                       !labelHitByteLimit {
                        return false
                    }
                }
                return true
            }
            // No " - " separator remained even though an artist was present:
            // `fit(..., bytes: 150)` cut off the artist and possibly the title suffix.
            return label.hasSuffix("…") && (labelHitByteLimit || label.count >= 60)
        }
        guard label.hasSuffix("…") else { return false }
        if !labelHitByteLimit && label.count < 60 {
            return false
        }
        if let sourceTitle {
            let cleanedSource = clean(sourceTitle, limit: 60)
            if cleanedSource == label,
               sourceTitle.trimmingCharacters(in: .whitespaces).count <= 60,
               !labelHitByteLimit {
                return false
            }
        }
        return true
    }

    /// A terminal ellipsis can come from either the artist's 40-character
    /// limit or the combined 150-byte budget. A very large grapheme can
    /// leave a surprisingly short prefix, so byte length alone is unsafe.
    static func isTruncatedArtist(in name: String, hasArtist: Bool, sourceArtist: String? = nil) -> Bool {
        guard hasArtist, let label = extractedTitle(from: name, hasArtist: false),
              label.hasSuffix("…") else { return false }
        // Preserve a short, literal ellipsis in a known complete artist.
        if let sourceArtist {
            let literal = clean(sourceArtist, limit: Int.max)
            if literal.count < 40, literal.hasSuffix("…"), label.utf8.count < 140,
               label.hasSuffix(" - " + literal) { return false }
        }
        return true
    }

    static func isNamedCopy(_ name: String, of original: String) -> Bool {
        guard name.hasSuffix(" " + original) else { return false }
        let prefix = name.dropLast(original.count + 1).lowercased().split(separator: " ")
        guard let marker = prefix.first else { return false }
        return ["copy", "duplicate", "拷贝", "副本"].contains(marker)
    }

    static func manualTag(in name: String) -> String? {
        guard let start = name.lastIndex(of: "["), let end = name.lastIndex(of: "]"), start < end else { return nil }
        return name[name.index(after: start)..<end].split(separator: "·")
            .first(where: { $0.hasPrefix("m1-") }).map(String.init)
    }

    /// Splits the readable label into `(title, artist)`, accounting for cases
    /// where `clean(...)` emptied a dot-only title (`"..."` / `"."`) or artist
    /// (`"..."`) so the file name legitimately omitted `" - "`.
    static func visibleParts(
        in name: String,
        hasArtist: Bool,
        sourceTitle: String,
        sourceArtist: String
    ) -> (title: String, artist: String)? {
        guard let label = extractedTitle(from: name, hasArtist: false) else { return nil }
        guard hasArtist else { return (label, "") }
        let cleanTitle = clean(sourceTitle, limit: 60)
        let cleanArtist = clean(sourceArtist, limit: 40)
        if cleanTitle.isEmpty, !cleanArtist.isEmpty, label == cleanArtist {
            return ("", label)
        }
        if cleanArtist.isEmpty, !cleanTitle.isEmpty, label == cleanTitle {
            return (label, "")
        }
        return legacyParts(in: name, hasArtist: hasArtist, artist: sourceArtist)
    }

    /// When the artist contains " - " itself, prefer its known full suffix
    /// over guessing that the last separator begins the artist name.
    static func legacyParts(in name: String, hasArtist: Bool, artist: String) -> (title: String, artist: String)? {
        guard let label = extractedTitle(from: name, hasArtist: false) else { return nil }
        guard hasArtist else { return (label, "") }
        let suffix = clean(artist, limit: 40)
        if !suffix.isEmpty, label.hasSuffix(" - " + suffix) {
            return (String(label.dropLast(suffix.count + 3)), suffix)
        }
        guard let split = label.range(of: " - ", options: .backwards) else { return (label, "") }
        return (String(label[..<split.lowerBound]), String(label[split.upperBound...]))
    }

    static func hasTag(_ tag: String, in name: String) -> Bool {
        guard !isLegacy(name),
              let dot = name.lastIndex(of: ".") else { return false }
        let base = name[..<dot]
        guard base.hasSuffix("]"), let open = base.lastIndex(of: "[") else { return false }
        let inside = base[base.index(after: open)..<base.index(before: base.endIndex)]
        let parts = inside.split(separator: "·").map(String.init)
        guard parts.count >= 2 else { return false }
        return parts.dropLast().contains(tag)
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
