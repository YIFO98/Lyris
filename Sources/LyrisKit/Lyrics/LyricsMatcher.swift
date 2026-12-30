import Foundation

/// Metadata of a lyrics search result, independent of the provider.
public struct LyricsCandidate: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval
    public var hasSyncedLyrics: Bool
    public var isInstrumental: Bool

    public init(
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval,
        hasSyncedLyrics: Bool,
        isInstrumental: Bool = false
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.hasSyncedLyrics = hasSyncedLyrics
        self.isInstrumental = isInstrumental
    }
}

/// Picks the search result that is most likely the playing recording.
/// Wrong lyrics are worse than none, so weak matches are rejected.
public enum LyricsMatcher {
    /// Results whose length differs by more than this are another recording.
    public static let maximumDurationDifference: TimeInterval = 4
    public static let minimumScore: Double = 5.5

    public static func score(_ candidate: LyricsCandidate, for track: Track) -> Double? {
        score(candidate, for: track, creditTitle: track.title)
    }

    private static func score(_ candidate: LyricsCandidate, for track: Track, creditTitle: String) -> Double? {
        var score: Double = 0

        let wantedInstrumental = TextNormalizer.hasInstrumentalMarker(track.title)
        let candidateTitleInstrumental = TextNormalizer.hasInstrumentalMarker(candidate.title)
        if wantedInstrumental {
            // Explicitly marked instrumental tracks must require an actual
            // instrumental record (never vocal lyrics whose title happens to include "Instrumental").
            guard candidate.isInstrumental else { return nil }
        } else if candidateTitleInstrumental {
            return nil
        }

        let wantedLanguageEdition = TextNormalizer.languageEdition(track.title)
        let foundLanguageEdition = TextNormalizer.languageEdition(candidate.title)
        if let wantedLanguageEdition, let foundLanguageEdition,
           wantedLanguageEdition != foundLanguageEdition {
            return nil
        }

        // Isolate non-language recording editions (Live, Acoustic, Remix, Cover,
        // Chorus vs Solo, custom versions/mixes) while keeping Remastered and
        // packaging labels compatible.
        let wantedNonLangQualifiers = nonLanguageRecordingQualifiers(forTitle: track.title)
        let foundNonLangQualifiers = nonLanguageRecordingQualifiers(forTitle: candidate.title)
        if wantedNonLangQualifiers != foundNonLangQualifiers {
            return nil
        }

        if track.duration > 0, candidate.duration > 0 {
            let difference = abs(candidate.duration - track.duration)
            guard difference <= maximumDurationDifference else { return nil }
            score += difference <= 1 ? 2 : 1
        }

        let wantedTitle = TextNormalizer.comparisonKey(track.title)
        let foundTitle = TextNormalizer.comparisonKey(candidate.title)
        let wantedTitleVariants = Set(TextNormalizer.titleVariants(track.title).map(TextNormalizer.comparisonKey))
        let foundTitleVariants = Set(TextNormalizer.titleVariants(candidate.title).map(TextNormalizer.comparisonKey))
        var matchedTitleKeys: Set<String> = []
        let exactFullTitleMatch = (wantedTitle == foundTitle)
        var isSubstringOnlyTitle = false
        if exactFullTitleMatch {
            score += 3
            matchedTitleKeys.insert(wantedTitle)
        } else if wantedTitleVariants.contains(foundTitle) {
            score += 3
            matchedTitleKeys.insert(foundTitle)
        } else if foundTitleVariants.contains(wantedTitle) {
            score += 3
            matchedTitleKeys.insert(wantedTitle)
        } else if !wantedTitleVariants.isDisjoint(with: foundTitleVariants) {
            score += 3
            matchedTitleKeys = wantedTitleVariants.intersection(foundTitleVariants)
        } else if !wantedTitle.isEmpty, !foundTitle.isEmpty,
                  allowsTitleSubstringMatch(
                      wantedKey: wantedTitle,
                      foundKey: foundTitle,
                      wantedRaw: track.title,
                      foundRaw: candidate.title
                  ),
                  wantedTitle.contains(foundTitle) || foundTitle.contains(wantedTitle) {
            // A substring-only title match (e.g. "Open Sky" vs "Open Sky Reprise")
            // cannot be trusted without verified duration agreement on both sides.
            guard track.duration > 0, candidate.duration > 0 else { return nil }
            score += 1.5
            isSubstringOnlyTitle = true
            matchedTitleKeys.insert(wantedTitle.count <= foundTitle.count ? wantedTitle : foundTitle)
        } else {
            return nil
        }

        let wantedArtistRaw = TextNormalizer.primaryArtist(track.artist)
        let wantedArtist = TextNormalizer.comparisonKey(wantedArtistRaw)
        let foundArtistRaw = TextNormalizer.primaryArtist(candidate.artist)
        let foundArtist = TextNormalizer.comparisonKey(foundArtistRaw)
        let wantedCreditKeys = Set(TextNormalizer.recordingCreditKeys(title: creditTitle, artist: track.artist))
        let foundCreditKeys = Set(TextNormalizer.recordingCreditKeys(title: candidate.title, artist: candidate.artist))
        guard !TextNormalizer.conflictingCreditKeys(wantedCreditKeys, foundCreditKeys) else { return nil }
        let wantedCollabKeys = Set(TextNormalizer.artistCollaborators(track.artist)
            .map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
        let foundCollabKeys = Set(TextNormalizer.artistCollaborators(candidate.artist)
            .map(TextNormalizer.comparisonKey).filter { !$0.isEmpty })
        var wantedArtistVariants = Set(TextNormalizer.artistVariants(wantedArtistRaw).map(TextNormalizer.comparisonKey))
        wantedArtistVariants.formUnion(wantedCollabKeys)
        wantedArtistVariants.formUnion(wantedCreditKeys)
        var foundArtistVariants = Set(TextNormalizer.artistVariants(candidate.artist).map(TextNormalizer.comparisonKey))
        foundArtistVariants.formUnion(foundCollabKeys)
        foundArtistVariants.formUnion(foundCreditKeys)
        var artistMatched = false
        let exactFullCreditMatch = !wantedCreditKeys.isEmpty && wantedCreditKeys == foundCreditKeys
        let leadMatched = wantedArtist == foundArtist
            || wantedArtistVariants.contains(foundArtist)
            || foundArtistVariants.contains(wantedArtist)
        let sharedCollaboratorAllowed = !wantedArtistVariants.isDisjoint(with: foundArtistVariants)
            && !hasConflictingSameScriptArtists(wanted: wantedArtistRaw, found: foundArtistRaw)
        // Admission uses flat base artist weight (`+2.0`) so ranking bonuses
        // never lift a weak substring-only candidate over `minimumScore`.
        var artistRankingBonus: Double = 0
        if exactFullCreditMatch {
            score += 2
            artistRankingBonus = 0.5
            artistMatched = true
        } else if leadMatched {
            score += 2
            artistRankingBonus = 0.2
            artistMatched = true
        } else if sharedCollaboratorAllowed {
            score += 2
            artistMatched = true
        } else if !wantedArtist.isEmpty, !foundArtist.isEmpty,
                  allowsArtistSubstringMatch(wantedKey: wantedArtist, foundKey: foundArtist, wantedRaw: wantedArtistRaw, foundRaw: foundArtistRaw),
                  wantedArtist.contains(foundArtist) || foundArtist.contains(wantedArtist) {
            score += 1.5
            artistMatched = true
        }

        let wantedAlbum = TextNormalizer.comparisonKey(track.album)
        let foundAlbum = TextNormalizer.comparisonKey(candidate.album)
        // A Single or EP named after the track itself ("Go - Single" / "Go")
        // provides no independent album confirmation when artists do not match.
        let isSelfTitledRelease = !wantedAlbum.isEmpty && (
            wantedAlbum == wantedTitle
                || wantedAlbum == foundTitle
                || wantedTitleVariants.contains(wantedAlbum)
                || foundTitleVariants.contains(wantedAlbum)
        )
        let albumMatched = !wantedAlbum.isEmpty && wantedAlbum == foundAlbum && !isSelfTitledRelease

        if !artistMatched {
            if !TextNormalizer.isCoverCredit(track.title),
               TextNormalizer.isCoverCredit(candidate.title) {
                return nil
            }
            if hasConflictingSameScriptArtists(wanted: track.artist, found: candidate.artist) {
                return nil
            }
            if !albumMatched,
               isAmbiguousMatchTitle(
                   wantedTitle: track.title,
                   wantedKey: wantedTitle,
                   foundTitle: candidate.title,
                   foundKey: foundTitle,
                   matchedKeys: matchedTitleKeys
               ) {
                return nil
            }
        }

        if albumMatched {
            score += 0.5
        }
        if let wantedLanguageEdition {
            if foundLanguageEdition == wantedLanguageEdition {
                score += 1.25
            }
        } else if foundLanguageEdition != nil {
            score -= 0.4
        }
        if candidate.hasSyncedLyrics {
            score += 1
        }

        // Penalize candidates whose native non-ASCII title half explicitly
        // contradicts the wanted track (e.g. "晨光 Dusk" vs "暮色 Dusk") so a
        // wrong bilingual track cannot outrank the exact title over minor album
        // or duration differences.
        if !exactFullTitleMatch {
            let wantedNonASCII = nonASCIIOnlyKey(track.title)
            let foundNonASCII = nonASCIIOnlyKey(candidate.title)
            if !wantedNonASCII.isEmpty, !foundNonASCII.isEmpty,
               wantedNonASCII != foundNonASCII,
               !wantedNonASCII.contains(foundNonASCII),
               !foundNonASCII.contains(wantedNonASCII) {
                score -= 1.5
            }
        }

        // Separate admission from ranking: only candidates that already pass
        // `minimumScore` on base evidence receive tie-breaking ranking bonuses.
        guard score >= minimumScore else {
            return score
        }
        if artistMatched, !isSubstringOnlyTitle {
            score += artistRankingBonus
            if exactFullTitleMatch {
                score += 0.25
            }
        }
        return score
    }

    private static func nonLanguageRecordingQualifiers(forTitle title: String) -> Set<String> {
        Set(
            MusicLibraryMatcher.recordingQualifiers(forTitle: title)
                .filter { !$0.hasPrefix("lang:") && $0 != "instrumental" }
        )
    }

    /// Prevents 1-character CJK titles ("一" inside "一加一") and short ASCII words
    /// ("If" inside "Life"/"Gift", "TA" inside "Stay") from matching longer unrelated titles.
    private static func allowsTitleSubstringMatch(
        wantedKey: String,
        foundKey: String,
        wantedRaw: String,
        foundRaw: String
    ) -> Bool {
        let shorter = wantedKey.count <= foundKey.count ? wantedKey : foundKey
        if shorter.unicodeScalars.allSatisfy(\.isASCII) {
            guard shorter.count >= 4 else { return false }
            if shorter.count <= 5 {
                let wantedTokens = Set(TextNormalizer.primaryTitle(wantedRaw).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                let foundTokens = Set(TextNormalizer.primaryTitle(foundRaw).lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                return !wantedTokens.isDisjoint(with: foundTokens)
            }
            return true
        }
        return shorter.count >= 2
    }

    /// Prevents band/stylized fragments ("AC/DC" -> "AC"/"DC", "K/DA" -> "DA",
    /// "HUNTR/X" -> "HUNTR", "10,000 Maniacs" -> "Maniacs", "(N)Nova" -> "Nova")
    /// and short Latin acronyms ("IU" in "Lexie Liu") from false artist matches,
    /// while preserving single-word given-name prefixes ("JOLIN" in "Jolin Tsai",
    /// "Tank" in "Tank Lu") and CJK substrings.
    private static func allowsArtistSubstringMatch(
        wantedKey: String,
        foundKey: String,
        wantedRaw: String,
        foundRaw: String
    ) -> Bool {
        let shorterKey = wantedKey.count <= foundKey.count ? wantedKey : foundKey
        if !shorterKey.unicodeScalars.allSatisfy(\.isASCII) {
            return shorterKey.count >= 2
        }
        guard shorterKey.count >= 4 else { return false }
        let wantedWords = wantedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let foundWords = foundRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let shorterWords = wantedWords.count <= foundWords.count ? wantedWords : foundWords
        let longerWords = wantedWords.count <= foundWords.count ? foundWords : wantedWords
        // Require a single plain alphabetic first name matching the first word
        // of a multi-word plain alphabetic name (e.g. "JOLIN" -> "Jolin Tsai").
        guard shorterWords.count == 1,
              longerWords.count >= 2,
              let firstShort = shorterWords.first,
              let firstLong = longerWords.first,
              firstShort.count >= 4,
              firstShort == firstLong,
              firstShort.allSatisfy(\.isLetter),
              longerWords.allSatisfy({ $0.allSatisfy(\.isLetter) }) else {
            return false
        }
        return true
    }

    /// Evaluates short-title ambiguity against the wanted title, candidate title,
    /// the matched variant keys, AND conflicting non-ASCII halves of bilingual
    /// titles so `"明天 Feeling"` cannot match `"昨天 Feeling"` via `"Feeling"`.
    private static func isAmbiguousMatchTitle(
        wantedTitle: String,
        wantedKey: String,
        foundTitle: String,
        foundKey: String,
        matchedKeys: Set<String>
    ) -> Bool {
        if isAmbiguousShortTitle(wantedTitle, key: wantedKey)
            || isAmbiguousShortTitle(foundTitle, key: foundKey) {
            return true
        }
        let wantedNonASCII = nonASCIIOnlyKey(wantedTitle)
        let foundNonASCII = nonASCIIOnlyKey(foundTitle)
        if !wantedNonASCII.isEmpty, !foundNonASCII.isEmpty,
           wantedNonASCII != foundNonASCII,
           !wantedNonASCII.contains(foundNonASCII),
           !foundNonASCII.contains(wantedNonASCII) {
            return true
        }
        let rawVariants = TextNormalizer.titleVariants(wantedTitle) + TextNormalizer.titleVariants(foundTitle)
        for key in matchedKeys where !key.isEmpty {
            if key.unicodeScalars.allSatisfy(\.isASCII) {
                if key.count <= 6 { return true }
                if key.count <= 10 {
                    let matchedSingleWord = rawVariants.contains { variant in
                        TextNormalizer.comparisonKey(variant) == key
                            && isAmbiguousShortTitle(variant, key: key)
                    }
                    if matchedSingleWord { return true }
                }
            } else if key.count <= 2 {
                return true
            }
        }
        return false
    }

    private static func nonASCIIOnlyKey(_ title: String) -> String {
        let primary = TextNormalizer.toSimplified(TextNormalizer.primaryTitle(title))
        let scalars = primary.unicodeScalars.filter { !$0.isASCII && CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Single plain words ("Feeling", "Gift", "Hello", "Leave") and 1–2 character
    /// CJK titles ("麻瓜", "一") collide frequently across unrelated artists of the
    /// same ~3–4 minute song length, so an unverified artist mismatch requires album confirmation.
    private static func isAmbiguousShortTitle(_ rawTitle: String, key: String) -> Bool {
        let cleaned = TextNormalizer.primaryTitle(rawTitle)
        if cleaned.contains("("), cleaned.contains(")") {
            return false
        }
        if cleaned.unicodeScalars.allSatisfy(\.isASCII) {
            let tokens = cleaned.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            return tokens.count <= 1 && key.count <= 10
        }
        return key.count <= 2
    }

    /// Remove exact matches first, even when the catalogue reversed the billing.
    /// Each remaining explicit guest needs a distinct possible translation on
    /// the other side. A single non-Latin name cannot explain two Latin changes.
    static func hasConflictingAliasGuests(_ track: Track, title: String, artist: String) -> Bool {
        let wanted = TextNormalizer.recordingCreditKeys(title: track.title, artist: track.artist)
        guard wanted.count > 1 else { return false }
        let found = TextNormalizer.recordingCreditKeys(title: title, artist: artist)
        guard found.count > 1 else { return false }
        let sharedLead = found.contains(wanted[0]) || wanted.contains(found[0])
        let missing = Set(wanted.dropFirst(sharedLead ? 0 : 1)).subtracting(found)
        let added = Set(found.dropFirst(sharedLead ? 0 : 1)).subtracting(wanted)
        guard !missing.isEmpty, !added.isEmpty else { return false }

        // A shorter credit can omit guests. Match every name on its side,
        // moving an earlier pairing if a later name has fewer possible partners.
        let (guests, partners) = missing.count <= added.count ? (missing, added) : (added, missing)
        var paired: [String: String] = [:]
        func assign(_ guest: String, visited: inout Set<String>) -> Bool {
            for partner in partners {
                // These are normalized, explicitly credited guests. Short
                // ASCII stage names are distinct too, unlike loose lead hints.
                guard !visited.contains(partner),
                      !(guest.utf8.allSatisfy({ $0 < 128 }) && partner.utf8.allSatisfy({ $0 < 128 })),
                      !hasConflictingSameScriptArtists(wanted: guest, found: partner) else { continue }
                visited.insert(partner)
                if let previous = paired[partner], !assign(previous, visited: &visited) { continue }
                paired[partner] = guest
                return true
            }
            return false
        }
        for guest in guests {
            var visited = Set<String>()
            if !assign(guest, visited: &visited) { return true }
        }
        return false
    }

    private static func hasConflictingSameScriptArtists(wanted: String, found: String) -> Bool {
        let wantedSimp = TextNormalizer.toSimplified(wanted).lowercased()
        let foundSimp = TextNormalizer.toSimplified(found).lowercased()
        let genericCredits = ["群星", "合辑", "原声", "影视", "various", "soundtrack", "original cast", "unknown"]
        if genericCredits.contains(where: { wantedSimp.contains($0) || foundSimp.contains($0) }) {
            return false
        }
        if containsHan(wantedSimp), containsHan(foundSimp) {
            return true
        }
        if containsHangul(wantedSimp), containsHangul(foundSimp) {
            return true
        }
        if containsKana(wantedSimp), containsKana(foundSimp) {
            return true
        }
        if isPlainLatinArtist(wanted), isPlainLatinArtist(found) {
            return true
        }
        return false
    }

    private static func isPlainLatinArtist(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("?"),
              !trimmed.contains("？"),
              trimmed.unicodeScalars.allSatisfy(\.isASCII) else {
            return false
        }
        let key = TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(trimmed))
        // A literal number is not an ambiguous initialism. Matching albums
        // cannot turn "10" into a credit for "10,000 Maniacs".
        return key.count >= 3 || (!key.isEmpty && key.allSatisfy(\.isNumber))
    }

    private static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3400...0x4DBF).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0xF900...0xFAFF).contains(scalar.value)
                || (0x20000...0x2FA1F).contains(scalar.value)
        }
    }

    private static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x1100...0x11FF).contains(scalar.value)
                || (0x3130...0x318F).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    private static func containsKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x3041...0x3096).contains(scalar.value)
                || (0x30A1...0x30FA).contains(scalar.value)
                || (0x31F0...0x31FF).contains(scalar.value)
                || (0xFF66...0xFF9D).contains(scalar.value)
        }
    }

    // A localized credit and its original spelling identify the same recording.
    // Choose the matching spelling before scoring, never combine the two casts
    // or allow an explicit guest conflict to fall back to a title-only match.
    static func score(_ candidate: LyricsCandidate, for track: Track, alternateArtist: String?) -> Double? {
        guard let alternateArtist, !alternateArtist.isEmpty else { return score(candidate, for: track) }
        let found = TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(candidate.artist))
        let primary = TextNormalizer.comparisonKey(TextNormalizer.primaryArtist(track.artist))
        let alternateKeys = Set(TextNormalizer.fullArtistCreditKeys(alternateArtist))
        let foundKeys = Set(TextNormalizer.recordingCreditKeys(title: candidate.title, artist: candidate.artist))
        let matchesAlternate = foundKeys.count > 1 && foundKeys.isSubset(of: alternateKeys)
        let useAlternate: Bool
        if foundKeys.count > 1, !matchesAlternate {
            let regionalKeys = Set(TextNormalizer.recordingCreditKeys(title: track.title, artist: track.artist))
            // Partial credits may use one catalogue's cast, never their union.
            if (alternateKeys.count > 1 || regionalKeys.count > 1), !foundKeys.isSubset(of: regionalKeys) {
                return nil
            }
            // Two solo listings can omit a guest. Check the whole billing for
            // the original lead, keeping the regional spelling when both occur.
            useAlternate = alternateKeys.count == 1 && regionalKeys.count == 1
                && foundKeys.isDisjoint(with: regionalKeys) && !foundKeys.isDisjoint(with: alternateKeys)
        } else {
            useAlternate = !found.isEmpty && alternateKeys.contains(found) && (found != primary || matchesAlternate)
        }
        guard useAlternate else { return score(candidate, for: track) }
        var alternate = track
        alternate.artist = alternateArtist
        // Keep the localized song title and edition for matching. Its guest
        // names belong to the other spelling, not to this complete credit.
        return score(candidate, for: alternate, creditTitle: "")
    }

    /// Index of the best acceptable candidate.
    public static func bestIndex(_ candidates: [LyricsCandidate], for track: Track) -> Int? {
        bestIndex(candidates, for: track, alternateArtist: nil)
    }

    static func bestIndex(_ candidates: [LyricsCandidate], for track: Track, alternateArtist: String?) -> Int? {
        var best: (index: Int, score: Double)?
        for (index, candidate) in candidates.enumerated() {
            guard let score = score(candidate, for: track, alternateArtist: alternateArtist),
                  score >= minimumScore else { continue }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }
}
