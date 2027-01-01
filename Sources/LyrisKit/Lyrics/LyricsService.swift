import Foundation

/// Propagates the active alias opt-in predicate across provider wrappers so
/// nested supplemental providers stop sending alias-derived requests as soon as
/// the user turns off alternate-name lookups.
enum AliasLookupContext {
    @TaskLocal static var isAllowed: (@Sendable () async -> Bool)? = nil
}

/// Finds lyrics for a track: imported lyrics first, then synced embedded
/// lyrics from the local player, then the disk cache, then the primary
/// provider (LRCLIB), iTunes name aliases, and any supplemental provider.
/// Cancelled lookups never write to the cache.
public struct LyricsService: Sendable {
    public static let embeddedSource = "音乐 App"

    private let provider: LyricsProvider
    private let store: LyricsStore
    private let aliases: TrackAliasResolver?
    private let supplemental: LyricsProvider?

    public init(
        provider: LyricsProvider,
        store: LyricsStore,
        aliases: TrackAliasResolver? = nil,
        supplemental: LyricsProvider? = nil
    ) {
        self.provider = provider
        self.store = store
        self.aliases = aliases
        self.supplemental = supplemental
    }

    public func lyrics(
        for track: Track,
        embeddedLyrics: String? = nil,
        refresh: Bool = false
    ) async throws -> LyricsLookupResult {
        if track.isSpotifyNonMusic { return .notFound }
        let baseKey = track.lyricsKey
        let editionKey = track.editionStorageKey
        let editionQualifiers = MusicLibraryMatcher.recordingQualifiers(forTitle: track.title)
        if let manual = await store.manualDocument(for: track, refreshIndex: refresh) {
            return .found(manual)
        }

        var embeddedUnsynced: LyricsDocument?
        if let rawEmbedded = embeddedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawEmbedded.isEmpty {
            let parsed = LRCParser.parse(rawEmbedded, source: Self.embeddedSource)
            if !parsed.lines.isEmpty {
                if parsed.kind == .synced {
                    return .found(parsed)
                }
                embeddedUnsynced = parsed
            }
        }

        let expectsInstrumental = TextNormalizer.hasInstrumentalMarker(track.title)
        let aliasesAllowedAtStart = if let aliases { await aliases.isEnabled() } else { false }
        let supplementalAllowedAtStart = if let supplemental { await supplemental.isEnabled() } else { false }
        if !refresh,
           let cached = await store.cachedEntry(
               for: editionKey,
               legacyBaseKey: editionKey == baseKey ? nil : baseKey,
               expectedEditionQualifiers: editionQualifiers,
               aliasesEnabled: aliasesAllowedAtStart,
               supplementalEnabled: supplementalAllowedAtStart,
               sourceTitle: track.title,
               sourceArtist: track.artist
           ) {
            switch cached {
            case .document(let document):
                return .found(document)
            case .notFound:
                return embeddedUnsynced.map(LyricsLookupResult.found) ?? .notFound
            }
        }
        var result: LyricsLookupResult = .notFound
        var primaryError: Error?
        var resultIsProvisional = false
        do {
            if let lrclib = provider as? LRCLIBProvider {
                let outcome = try await lrclib.lyricsOutcome(for: track)
                result = outcome.result
                resultIsProvisional = !outcome.cacheable
            } else {
                result = try await provider.lyrics(for: track)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            guard supplemental != nil else { throw error }
            primaryError = error
        }
        try Task.checkCancellation()

        var resolvedAliases: [TrackAlias] = []
        var aliasesActuallyAttempted = false
        var aliasFailedTransiently = false
        var aliasOptedOut = false
        if !Self.isTerminalResult(result, expectsInstrumental: expectsInstrumental), let aliases {
            if await aliases.isEnabled() {
                aliasesActuallyAttempted = true
            }
            let aliasOutcome = try await resolveAliases(for: track, aliases: aliases)
            resolvedAliases = aliasOutcome.aliases
            aliasFailedTransiently = aliasOutcome.failedTransiently
            try Task.checkCancellation()
            let aliasStillAllowed: @Sendable () async -> Bool = { await aliases.isEnabled() }
            if primaryError == nil {
                do {
                    let aliasOutcome = try await lyricsUnderAliases(
                        resolvedAliases,
                        for: track,
                        expectsInstrumental: expectsInstrumental,
                        isAllowed: aliasStillAllowed,
                        using: provider
                    )
                    try Task.checkCancellation()
                    if aliasOutcome.optedOut {
                        aliasOptedOut = true
                    } else if case .found(let doc) = aliasOutcome.result,
                              doc.source == LyricsDocument.manualSource {
                        if let borrowed = try await borrowedManual(doc, for: track) {
                            return borrowed
                        }
                        aliasOptedOut = true
                    } else {
                        if !aliasOutcome.cacheable {
                            aliasFailedTransiently = true
                        }
                        let merged = Self.preferringTimed(
                            current: result,
                            candidate: aliasOutcome.result,
                            expectsInstrumental: expectsInstrumental
                        )
                        if merged != result {
                            result = merged
                            resultIsProvisional = !aliasOutcome.cacheable
                        } else if merged == aliasOutcome.result, aliasOutcome.cacheable {
                            resultIsProvisional = false
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    // A transient error on the alias lyrics lookup must mark
                    // aliases as not completed so a primary plain/instrumental
                    // fallback is not frozen with `triedAliases = true`.
                    aliasFailedTransiently = true
                    if result == .notFound {
                        guard supplemental != nil else { throw error }
                        primaryError = error
                    }
                }
            } else {
                for alias in resolvedAliases {
                    guard await aliasStillAllowed() else {
                        aliasOptedOut = true
                        break
                    }
                    let renamed = Self.aliasTrack(from: alias, original: track)
                    if let manual = await store.manualDocument(for: renamed),
                       let borrowed = try await borrowedManual(manual, for: track) {
                        return borrowed
                    }
                }
            }
        }

        var supplementalActuallyAttempted = false
        var supplementalFailedTransiently = false
        if !Self.isTerminalResult(result, expectsInstrumental: expectsInstrumental), let supplemental {
            if await supplemental.isEnabled() {
                supplementalActuallyAttempted = true
            }
            let aliasAllowedForSupplemental: (@Sendable () async -> Bool)?
            if let aliases {
                aliasAllowedForSupplemental = { await aliases.isEnabled() }
            } else {
                aliasAllowedForSupplemental = nil
            }
            let (supplementalResult, failed) = try await lyricsFromSupplemental(
                for: track,
                aliases: aliasOptedOut ? [] : resolvedAliases,
                expectsInstrumental: expectsInstrumental,
                isAliasAllowed: aliasAllowedForSupplemental,
                supplemental: supplemental
            )
            try Task.checkCancellation()
            supplementalFailedTransiently = failed
            if case .found(let doc) = supplementalResult, doc.source == LyricsDocument.manualSource {
                // A manual file may have appeared while the primary provider was running.
                if let borrowed = try await borrowedManual(doc, for: track) {
                    return borrowed
                }
                aliasOptedOut = true
            } else {
                let merged = Self.preferringTimed(
                    current: result,
                    candidate: supplementalResult,
                    expectsInstrumental: expectsInstrumental
                )
                if merged != result {
                    result = merged
                    resultIsProvisional = false
                }
            }
        }

        if result == .notFound, let primaryError {
            if let embeddedUnsynced {
                return .found(embeddedUnsynced)
            }
            throw primaryError
        }

        let aliasesStillAllowed = if let aliases { await aliases.isEnabled() } else { false }
        let supplementalStillAllowed = if let supplemental { await supplemental.isEnabled() } else { false }
        let shouldCache = track.duration > 0 || result != .notFound
        let skipCachingTransientMiss = result == .notFound
            && (supplementalFailedTransiently || primaryError != nil || aliasFailedTransiently)
        if shouldCache && !skipCachingTransientMiss && !resultIsProvisional && !aliasOptedOut {
            let triedAliases = (aliasesActuallyAttempted || aliasesAllowedAtStart)
                && aliasesStillAllowed && !aliasFailedTransiently
            let triedSupplemental = (supplementalActuallyAttempted || supplementalAllowedAtStart)
                && supplementalStillAllowed && !supplementalFailedTransiently
            await store.storeProviderResult(
                result,
                for: editionKey,
                title: track.title,
                artist: track.artist,
                triedAliases: triedAliases,
                triedSupplemental: triedSupplemental
            )
        }

        if result == .notFound, let embeddedUnsynced {
            return .found(embeddedUnsynced)
        }
        return result
    }

    private static func isTerminalResult(_ result: LyricsLookupResult, expectsInstrumental: Bool) -> Bool {
        guard case .found(let document) = result else { return false }
        if document.kind == .synced { return true }
        return document.kind == .instrumental && expectsInstrumental
    }

    private static func preferringTimed(
        current: LyricsLookupResult,
        candidate: LyricsLookupResult,
        expectsInstrumental: Bool
    ) -> LyricsLookupResult {
        guard case .found(let nextDoc) = candidate else { return current }
        if nextDoc.kind == .synced {
            return .found(nextDoc)
        }
        if nextDoc.kind == .instrumental {
            if expectsInstrumental || current == .notFound {
                return .found(nextDoc)
            }
            return current
        }
        if current == .notFound {
            return .found(nextDoc)
        }
        if !expectsInstrumental, case .found(let currentDoc) = current, currentDoc.kind == .instrumental {
            return .found(nextDoc)
        }
        return current
    }

    /// A failure of the alias service is not a failure to find lyrics: the
    /// primary provider already answered, and that answer stands — but a
    /// transient failure or mid-flight toggle off prevents caching `.notFound`.
    private func resolveAliases(
        for track: Track,
        aliases: TrackAliasResolver
    ) async throws -> (aliases: [TrackAlias], failedTransiently: Bool) {
        do {
            let resolved = try await aliases.aliases(for: track)
            // Apply the same guard before any local or supplemental lookup,
            // including when a custom resolver supplies the alternate names.
            return (resolved.filter {
                !LyricsMatcher.hasConflictingAliasGuests(track, title: $0.title, artist: $0.artist)
                    && !TextNormalizer.hasConflictingTitleSubtitle(track.title, $0.title)
                    && !TextNormalizer.hasConflictingCreditDisambiguator(
                        title: track.title, artist: track.artist,
                        otherTitle: $0.title, otherArtist: $0.artist
                    )
            }, false)
        } catch is CancellationError {
            if Task.isCancelled { throw CancellationError() }
            return ([], true)
        } catch {
            try Task.checkCancellation()
            return ([], true)
        }
    }

    /// A refresh bypassed the playing track's old miss or copied document. Invalidate
    /// only that service result so it cannot hide the alias's live manual file next time.
    private func borrowedManual(_ document: LyricsDocument, for track: Track) async throws -> LyricsLookupResult? {
        guard let aliases, await aliases.isEnabled() else { return nil }
        try Task.checkCancellation()
        await store.invalidateProviderCache(for: track)
        guard await aliases.isEnabled() else { return nil }
        try Task.checkCancellation()
        return .found(document.borrowedManualCopy())
    }

    private static func aliasTrack(from alias: TrackAlias, original track: Track) -> Track {
        var renamed = track
        renamed.title = titlePreservingLanguageEdition(alias.title, from: track.title)
        if !alias.artist.isEmpty {
            renamed.artist = alias.artist
        } else if !TextNormalizer.guestCreditKeys(title: renamed.title, artist: "").isEmpty {
            // The regional title already supplies the translated guest names.
            renamed.artist = TextNormalizer.primaryArtist(track.artist)
        }
        renamed.album = alias.album
        // If a storefront omitted the guests, preserve the player's credit even
        // when it appeared only in the title. Apply it to local imports too.
        if !track.artist.isEmpty,
           TextNormalizer.guestCreditKeys(title: renamed.title, artist: renamed.artist).isEmpty {
            let guests = TextNormalizer.recordingCreditNames(title: track.title, artist: track.artist).dropFirst()
            if !guests.isEmpty { renamed.artist += " feat. " + guests.joined(separator: " & ") }
        }
        return renamed
    }

    /// Match either catalogue spelling without presenting a combined cast to a provider.
    private static func alternateArtist(for renamed: Track, original track: Track) -> String? {
        guard !TextNormalizer.primaryArtist(track.artist).isEmpty else { return nil }
        var original = TextNormalizer.recordingCreditNames(title: track.title, artist: track.artist)
        let regional = TextNormalizer.recordingCreditNames(title: renamed.title, artist: renamed.artist)
        if original.count == 1, regional.count > 1 {
            // Changing the lead's spelling must not weaken an explicit guest constraint.
            original.append(contentsOf: regional.dropFirst())
        }
        guard original.map(TextNormalizer.comparisonKey) != regional.map(TextNormalizer.comparisonKey) else {
            return nil
        }
        return original.joined(separator: ", ")
    }

    private static func titlePreservingLanguageEdition(
        _ aliasTitle: String,
        from originalTitle: String
    ) -> String {
        guard let wantedLang = TextNormalizer.languageEdition(originalTitle),
              TextNormalizer.languageEdition(aliasTitle) == nil else {
            return aliasTitle
        }
        let suffix: String
        switch wantedLang {
        case "ja": suffix = "(Japanese Ver.)"
        case "zh": suffix = "(Chinese Ver.)"
        case "yue": suffix = "(Cantonese Ver.)"
        case "en": suffix = "(English Ver.)"
        case "ko": suffix = "(Korean Ver.)"
        default: return aliasTitle
        }
        return "\(aliasTitle) \(suffix)"
    }

    private func lyricsUnderAliases(
        _ resolved: [TrackAlias],
        for track: Track,
        expectsInstrumental: Bool,
        isAllowed: (@Sendable () async -> Bool)? = nil,
        using targetProvider: LyricsProvider
    ) async throws -> (result: LyricsLookupResult, cacheable: Bool, optedOut: Bool) {
        var fallback: LyricsLookupResult = .notFound
        var fallbackCacheable = true
        var anyTransientFailure = false
        for alias in resolved {
            try Task.checkCancellation()
            if let isAllowed, !(await isAllowed()) {
                return (.notFound, false, true)
            }
            let renamed = Self.aliasTrack(from: alias, original: track)
            if let manual = await store.manualDocument(for: renamed) {
                if let isAllowed, !(await isAllowed()) {
                    return (.notFound, false, true)
                }
                return (.found(manual), false, false)
            }

            let candidate: LyricsLookupResult
            let candidateCacheable: Bool
            if let lrclib = targetProvider as? LRCLIBProvider {
                do {
                    let outcome = try await lrclib.lyricsOutcome(
                        for: renamed,
                        shouldContinue: isAllowed,
                        alternateArtist: Self.alternateArtist(for: renamed, original: track)
                    )
                    candidate = outcome.result
                    candidateCacheable = outcome.cacheable
                } catch is CancellationError {
                    if Task.isCancelled { throw CancellationError() }
                    return (.notFound, false, true)
                }
            } else {
                do {
                    candidate = try await AliasLookupContext.$isAllowed.withValue(isAllowed) {
                        try await targetProvider.lyrics(for: renamed)
                    }
                    candidateCacheable = true
                } catch is CancellationError {
                    if Task.isCancelled { throw CancellationError() }
                    return (.notFound, false, true)
                }
            }
            if let isAllowed, !(await isAllowed()) {
                return (.notFound, false, true)
            }
            if !candidateCacheable {
                anyTransientFailure = true
            }
            if Self.isTerminalResult(candidate, expectsInstrumental: expectsInstrumental) {
                return (candidate, candidateCacheable, false)
            }
            let merged = Self.preferringTimed(
                current: fallback,
                candidate: candidate,
                expectsInstrumental: expectsInstrumental
            )
            if merged != fallback {
                fallback = merged
                fallbackCacheable = candidateCacheable
            } else if merged == candidate, candidateCacheable {
                fallbackCacheable = true
            }
        }
        return (fallback, fallbackCacheable && !anyTransientFailure, false)
    }

    private func lyricsFromSupplemental(
        for track: Track,
        aliases: [TrackAlias],
        expectsInstrumental: Bool,
        isAliasAllowed: (@Sendable () async -> Bool)? = nil,
        supplemental: LyricsProvider
    ) async throws -> (result: LyricsLookupResult, failedTransiently: Bool) {
        let boundedAliases = Array(aliases.prefix(3))
        let preferAliasesFirst = !boundedAliases.isEmpty && Self.aliasesAddCJKContext(boundedAliases, over: track)
        var found: LyricsLookupResult = .notFound
        var failedTransiently = false

        if preferAliasesFirst {
            do {
                let aliasOutcome = try await lyricsUnderAliases(
                    boundedAliases,
                    for: track,
                    expectsInstrumental: expectsInstrumental,
                    isAllowed: isAliasAllowed,
                    using: supplemental
                )
                if !aliasOutcome.optedOut {
                    found = aliasOutcome.result
                    if Self.isTerminalResult(found, expectsInstrumental: expectsInstrumental) {
                        return (found, false)
                    }
                }
            } catch is CancellationError {
                if Task.isCancelled { throw CancellationError() }
                return (.notFound, true)
            } catch let error as LyricsProviderError where error == .server(status: 429) {
                return (.notFound, true)
            } catch {
                try Task.checkCancellation()
                failedTransiently = true
            }
        }

        do {
            try Task.checkCancellation()
            let direct = try await supplemental.lyrics(for: track)
            found = Self.preferringTimed(
                current: found,
                candidate: direct,
                expectsInstrumental: expectsInstrumental
            )
        } catch is CancellationError {
            if Task.isCancelled { throw CancellationError() }
            return (found, true)
        } catch let error as LyricsProviderError where error == .server(status: 429) {
            return (found, true)
        } catch {
            try Task.checkCancellation()
            failedTransiently = true
        }

        if !preferAliasesFirst,
           !Self.isTerminalResult(found, expectsInstrumental: expectsInstrumental),
           !boundedAliases.isEmpty {
            do {
                try Task.checkCancellation()
                let aliasOutcome = try await lyricsUnderAliases(
                    boundedAliases,
                    for: track,
                    expectsInstrumental: expectsInstrumental,
                    isAllowed: isAliasAllowed,
                    using: supplemental
                )
                if !aliasOutcome.optedOut {
                    found = Self.preferringTimed(
                        current: found,
                        candidate: aliasOutcome.result,
                        expectsInstrumental: expectsInstrumental
                    )
                }
            } catch is CancellationError {
                if Task.isCancelled { throw CancellationError() }
                return (found, true)
            } catch {
                try Task.checkCancellation()
                failedTransiently = true
            }
        }
        return (found, failedTransiently)
    }

    private static func aliasesAddCJKContext(_ aliases: [TrackAlias], over track: Track) -> Bool {
        let trackTitleHasCJK = track.title.unicodeScalars.contains { !$0.isASCII && $0.properties.isAlphabetic }
        let trackArtistHasCJK = track.artist.unicodeScalars.contains { !$0.isASCII && $0.properties.isAlphabetic }
        if trackTitleHasCJK && trackArtistHasCJK { return false }
        return aliases.contains { alias in
            let aliasTitleHasCJK = alias.title.unicodeScalars.contains { !$0.isASCII && $0.properties.isAlphabetic }
            let aliasArtistHasCJK = alias.artist.unicodeScalars.contains { !$0.isASCII && $0.properties.isAlphabetic }
            return (!trackTitleHasCJK && aliasTitleHasCJK) || (!trackArtistHasCJK && aliasArtistHasCJK)
        }
    }
}
