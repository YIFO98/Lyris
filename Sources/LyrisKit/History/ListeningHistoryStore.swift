import Foundation

/// Pure-local, per-song JSON storage under `~/Library/Application Support/Lyris/History/`.
///
/// - One song per player source gets one human-readable, pretty-printed `.json` file
///   named with `StoredFileName` (e.g. `晴天 - 周杰伦 [AppleMusic·1a2b3c4d].json`).
/// - Users can move unwanted song files straight to the Trash in Finder and click
///   **Refresh** in Lyris; `reloadFromDisk()` rebuilds the entire state from the files
///   currently on disk.
/// - Clearing records (either one song or a time window after export) always routes
///   original files through the system Trash (`FileManager.trashItem`) and never calls
///   `removeItem` to permanently destroy user history.
public actor ListeningHistoryStore {
    public struct StoredEntry: Equatable, Sendable {
        public var fileURL: URL
        public var record: ListeningTrackRecord

        public init(fileURL: URL, record: ListeningTrackRecord) {
            self.fileURL = fileURL
            self.record = record
        }
    }

    public struct ClearResult: Equatable, Sendable {
        public var removedPlays: Int
        public var trashedFiles: Int
        public var keptPartialTracks: Int

        public init(removedPlays: Int = 0, trashedFiles: Int = 0, keptPartialTracks: Int = 0) {
            self.removedPlays = removedPlays
            self.trashedFiles = trashedFiles
            self.keptPartialTracks = keptPartialTracks
        }
    }

    public nonisolated let directory: URL
    /// Optional Trash destination override used on non-macOS platforms (Linux CI) or deterministic tests.
    private let fallbackTrashDirectory: URL?
    private let fileManager = FileManager.default
    private var loaded = false
    private var byKey: [String: StoredEntry] = [:]

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public init(directory: URL, fallbackTrashDirectory: URL? = nil) {
        self.directory = directory.standardizedFileURL
        self.fallbackTrashDirectory = fallbackTrashDirectory?.standardizedFileURL
    }

    /// Returns all in-memory entries, loading from disk on first access.
    public func entries() -> [StoredEntry] {
        ensureLoaded()
        return sortedEntries()
    }

    /// Re-scans `History/` from disk so manual deletions or edits in Finder take effect immediately.
    @discardableResult
    public func reloadFromDisk() -> [StoredEntry] {
        loaded = true
        byKey.removeAll()

        let files = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        for url in files where url.pathExtension.lowercased() == "json" {
            let standardized = url.standardizedFileURL
            guard let data = try? Data(contentsOf: standardized),
                  var record = try? decoder.decode(ListeningTrackRecord.self, from: data) else {
                continue
            }
            let canonicalKey = record.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ListeningTrackRecord.makeKey(title: record.title, artist: record.artist, source: record.source)
                : record.key
            record.key = canonicalKey
            record.plays.sort { $0.playedAt < $1.playedAt }
            record.totalPlays = record.plays.count
            guard !record.plays.isEmpty else { continue }

            if let existing = byKey[canonicalKey] {
                // Merge if two files ever share the same canonical key.
                var combined = existing.record.plays + record.plays
                combined.sort { $0.playedAt < $1.playedAt }
                var deduped: [ListeningPlayEvent] = []
                for event in combined {
                    if let last = deduped.last, abs(last.playedAt.timeIntervalSince(event.playedAt)) < 0.001 {
                        deduped[deduped.count - 1].listenedSeconds = max(last.listenedSeconds, event.listenedSeconds)
                    } else {
                        deduped.append(event)
                    }
                }
                record.plays = deduped
                record.totalPlays = deduped.count
            }
            byKey[canonicalKey] = StoredEntry(fileURL: standardized, record: record)
        }

        return sortedEntries()
    }

    /// Appends one qualified play event and writes the song's human-readable JSON file.
    @discardableResult
    public func recordPlay(
        track: Track,
        source: PlayerSource,
        playedAt: Date = Date(),
        listenedSeconds: Double
    ) -> StoredEntry? {
        ensureLoaded()
        let cleanTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }
        let cleanArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ListeningTrackRecord.makeKey(title: cleanTitle, artist: cleanArtist, source: source)
        let event = ListeningPlayEvent(
            playedAt: playedAt,
            listenedSeconds: (max(0, listenedSeconds) * 10).rounded() / 10
        )

        var record: ListeningTrackRecord
        let previousURL = byKey[key]?.fileURL
        if var existing = byKey[key]?.record {
            existing.title = cleanTitle
            if !cleanArtist.isEmpty { existing.artist = cleanArtist }
            if !cleanAlbum.isEmpty { existing.album = cleanAlbum }
            if !track.id.isEmpty { existing.trackID = track.id }
            if track.duration > 0 { existing.durationSeconds = (track.duration * 10).rounded() / 10 }
            existing.plays.append(event)
            existing.plays.sort { $0.playedAt < $1.playedAt }
            existing.totalPlays = existing.plays.count
            record = existing
        } else {
            record = ListeningTrackRecord(
                key: key,
                title: cleanTitle,
                artist: cleanArtist,
                album: cleanAlbum,
                source: source,
                trackID: track.id.isEmpty ? nil : track.id,
                durationSeconds: track.duration > 0 ? (track.duration * 10).rounded() / 10 : nil,
                totalPlays: 1,
                plays: [event]
            )
        }

        return writeRecord(record, previousURL: previousURL)
    }

    /// Updates `listenedSeconds` of an already-recorded play event as the user keeps listening.
    /// Does nothing if the user already deleted the file in Finder and refreshed.
    @discardableResult
    public func updatePlayDuration(
        key: String,
        playedAt: Date,
        listenedSeconds: Double
    ) -> StoredEntry? {
        ensureLoaded()
        guard var entry = byKey[key],
              fileManager.fileExists(atPath: entry.fileURL.path) else {
            byKey[key] = nil
            return nil
        }
        guard let index = entry.record.plays.lastIndex(where: { abs($0.playedAt.timeIntervalSince(playedAt)) < 0.001 }) else {
            return nil
        }
        let updated = max(entry.record.plays[index].listenedSeconds, (max(0, listenedSeconds) * 10).rounded() / 10)
        guard updated > entry.record.plays[index].listenedSeconds else {
            return entry
        }
        entry.record.plays[index].listenedSeconds = updated
        entry.record.totalPlays = entry.record.plays.count
        return writeRecord(entry.record, previousURL: entry.fileURL)
    }

    /// Moves a single song's JSON original to the Trash.
    @discardableResult
    public func trashTrack(key: String, now: Date = Date()) -> URL? {
        ensureLoaded()
        guard let entry = byKey[key] else { return nil }
        byKey[key] = nil
        guard fileManager.fileExists(atPath: entry.fileURL.path) else { return nil }
        return moveToTrash(entry.fileURL, now: now)
    }

    /// Clears plays matching `range` and `sourceFilter`.
    ///
    /// - Original `.json` files touched by the clear are ALWAYS moved to the Trash via
    ///   `trashItem` (never `removeItem`), so nothing is permanently destroyed.
    /// - When a song also has plays outside `range` (e.g. clearing "Today" or "Last 7 Days"),
    ///   only the timestamps inside `range` are deducted and the earlier plays are rewritten
    ///   cleanly to `History/`.
    @discardableResult
    public func clearRecords(
        in range: ListeningTimeRange,
        sourceFilter: ListeningSourceFilter = .all,
        relativeTo now: Date = Date(),
        calendar: Calendar = .current
    ) -> ClearResult {
        _ = reloadFromDisk()
        var removedPlays = 0
        var trashedFiles = 0
        var keptPartialTracks = 0

        let snapshot = Array(byKey.values)
        for entry in snapshot {
            guard sourceFilter.matches(entry.record.source) else { continue }
            var kept: [ListeningPlayEvent] = []
            var removed = 0
            for play in entry.record.plays {
                if range.contains(play.playedAt, relativeTo: now, calendar: calendar) {
                    removed += 1
                } else {
                    kept.append(play)
                }
            }
            guard removed > 0 else { continue }
            removedPlays += removed

            if fileManager.fileExists(atPath: entry.fileURL.path),
               moveToTrash(entry.fileURL, now: now) != nil {
                trashedFiles += 1
            }
            byKey[entry.record.key] = nil

            if !kept.isEmpty {
                var updated = entry.record
                updated.plays = kept
                updated.totalPlays = kept.count
                if writeRecord(updated, previousURL: nil) != nil {
                    keptPartialTracks += 1
                }
            }
        }

        return ClearResult(
            removedPlays: removedPlays,
            trashedFiles: trashedFiles,
            keptPartialTracks: keptPartialTracks
        )
    }

    // MARK: - Helpers

    private func ensureLoaded() {
        if !loaded {
            _ = reloadFromDisk()
        }
    }

    private func sortedEntries() -> [StoredEntry] {
        byKey.values.sorted { lhs, rhs in
            let leftLast = lhs.record.plays.last?.playedAt ?? .distantPast
            let rightLast = rhs.record.plays.last?.playedAt ?? .distantPast
            if leftLast != rightLast { return leftLast > rightLast }
            return lhs.record.key < rhs.record.key
        }
    }

    private func writeRecord(_ record: ListeningTrackRecord, previousURL: URL?) -> StoredEntry? {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory
            .appendingPathComponent(ListeningTrackRecord.fileName(for: record))
            .standardizedFileURL
        guard let data = try? encoder.encode(record),
              (try? data.write(to: destination, options: .atomic)) != nil else {
            return nil
        }
        if let previousURL,
           previousURL.standardizedFileURL != destination,
           fileManager.fileExists(atPath: previousURL.path),
           !isSameFile(previousURL, destination) {
            _ = moveToTrash(previousURL, now: Date())
        }
        let stored = StoredEntry(fileURL: destination, record: record)
        byKey[record.key] = stored
        return stored
    }

    private func moveToTrash(_ url: URL, now: Date) -> URL? {
        if let fallbackTrashDirectory {
            return moveIntoFallbackTrash(url, trashRoot: fallbackTrashDirectory, now: now)
        }
        #if os(macOS)
        var trashed: NSURL?
        if (try? fileManager.trashItem(at: url, resultingItemURL: &trashed)) != nil {
            return (trashed as URL?) ?? url
        }
        #endif
        let asideRoot = directory.deletingLastPathComponent()
            .appendingPathComponent("History-Trash", isDirectory: true)
        return moveIntoFallbackTrash(url, trashRoot: asideRoot, now: now)
    }

    private func moveIntoFallbackTrash(_ url: URL, trashRoot: URL, now: Date) -> URL? {
        try? fileManager.createDirectory(at: trashRoot, withIntermediateDirectories: true)
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var candidate = trashRoot.appendingPathComponent(url.lastPathComponent)
        if fileManager.fileExists(atPath: candidate.path) {
            let stamp = Int(now.timeIntervalSince1970 * 1000)
            let stamped = ext.isEmpty ? "\(baseName)-\(stamp)" : "\(baseName)-\(stamp).\(ext)"
            candidate = trashRoot.appendingPathComponent(stamped)
        }
        guard (try? fileManager.moveItem(at: url, to: candidate)) != nil else {
            return nil
        }
        return candidate
    }

    private func isSameFile(_ a: URL, _ b: URL) -> Bool {
        guard let first = try? fileManager.attributesOfItem(atPath: a.path),
              let second = try? fileManager.attributesOfItem(atPath: b.path),
              let firstNumber = first[.systemFileNumber] as? NSNumber,
              let secondNumber = second[.systemFileNumber] as? NSNumber,
              let firstDevice = first[.systemNumber] as? NSNumber,
              let secondDevice = second[.systemNumber] as? NSNumber else {
            return false
        }
        return firstNumber == secondNumber && firstDevice == secondDevice
    }
}
