import Foundation

/// A non-destructive correction to a particular recording and a particular
/// set of line times. A positive offset moves lyrics later. The device-wide
/// display delay is applied separately, in playback seconds.
public struct LyricTiming: Equatable, Sendable {
    public let offset: TimeInterval
    public let rate: Double

    public static let original = LyricTiming(offset: 0)!

    public init?(offset: TimeInterval, rate: Double = 1) {
        guard (-60...60).contains(offset), (0.92...1.08).contains(rate) else { return nil }
        self.offset = offset
        self.rate = rate
    }

    public func playbackTime(for lineTime: TimeInterval) -> TimeInterval {
        lineTime * rate + offset
    }

    public func lyricTime(at playbackTime: TimeInterval) -> TimeInterval {
        (playbackTime - offset) / rate
    }

    public struct Anchor: Equatable, Sendable {
        public let lineTime: TimeInterval
        public let playbackTime: TimeInterval

        public init(lineTime: TimeInterval, playbackTime: TimeInterval) {
            self.lineTime = lineTime
            self.playbackTime = playbackTime
        }
    }

    /// One tap moves the whole song. Only two explicit, widely separated taps
    /// can change the tempo. The difference in track lengths is never a cue.
    public static func aligned(to first: Anchor, and second: Anchor? = nil) -> Self? {
        guard first.lineTime >= 0 else { return nil }
        guard let second else { return Self(offset: first.playbackTime - first.lineTime) }
        let span = second.lineTime - first.lineTime
        guard second.lineTime >= 0, abs(span) >= 20 else { return nil }
        let rate = (second.playbackTime - first.playbackTime) / span
        return Self(offset: first.playbackTime - first.lineTime * rate, rate: rate)
    }

    /// Do not put track metadata or lyric text in defaults. Include original
    /// times and full credits, but ignore translations and changing artwork.
    public static func key(for track: Track, document: LyricsDocument) -> String? {
        guard document.kind == .synced, !document.lines.isEmpty,
              track.duration.isFinite else { return nil }
        var bytes = Data()
        func append(_ field: String) {
            bytes.append(contentsOf: "\(field.utf8.count):".utf8)
            bytes.append(contentsOf: field.utf8)
        }
        let seconds = track.duration.rounded()
        for value in [track.id, track.title, track.artist, track.album, String(seconds == 0 ? 0.0 : seconds)] {
            append(value)
        }
        for line in document.lines {
            guard line.time.isFinite, line.time >= 0 else { return nil }
            append(String(line.time == 0 ? 0 : line.time.bitPattern))
            append(line.text)
        }
        return UpdateVerifier.sha256Hex(of: bytes)
    }
}

/// Short-lived, on-device speech observations. No audio, recognition text or
/// lyric lines are needed to persist a correction.
public enum LyricAlignment {
    public struct Heard: Sendable {
        public let text: String
        /// Seconds on the player's timeline, not time of recognition.
        public let start: TimeInterval

        public init(_ text: String, at start: TimeInterval) {
            self.text = text
            self.start = start
        }
    }

    public struct Suggestion: Equatable, Sendable {
        public let timing: LyricTiming
        public let matchedLines: Int
    }

    public struct Selection: Equatable, Sendable {
        public let index: Int
        public let suggestion: Suggestion
    }

    public enum MatchOutcome: Equatable, Sendable {
        case matched(Selection)
        /// Multiple distinct drafts tied on matched lines but differ in full
        /// text or timeline beyond the equivalence window; highlight them for
        /// manual review instead of auto-picking or falsely reporting no match.
        case ambiguous([Selection])
        case noMatch
    }

    public struct LanguagePlan<Engine> {
        public struct Selected {
            public let base: String
            public let identifier: String
            public let engine: Engine
        }

        public let selected: [Selected]
        /// Detected candidate base language codes that had no installed offline model.
        public let skipped: [String]
    }

    // Decimal timestamps such as 0.40 − 0.35 can straddle the 50 ms
    // boundary by a fraction of a nanosecond.
    private static let roundingTolerance: TimeInterval = 1e-9
    private static let jitter: TimeInterval = 0.05 + roundingTolerance

    /// Try one installed recognizer per candidate language, in result order.
    /// Missing models don't spend a slot and are reported in `skipped` so the
    /// UI never silently drops a language. Both Chinese scripts can share a
    /// recognizer because matching folds the transcript and the draft alike.
    public static func offlinePlan<Engine>(
        for detected: [String?], available: (String) -> Engine?
    ) -> LanguagePlan<Engine> {
        var seen = Set<String>()
        var selected: [LanguagePlan<Engine>.Selected] = []
        var skipped: [String] = []
        let languages = detected.compactMap { $0 }
        let hadUndetected = languages.count < detected.count
        for (idx, language) in (languages + (hadUndetected ? ["en"] : [])).enumerated() {
            let isFallbackEnglish = hadUndetected && idx == languages.count
            let code = language.lowercased().replacingOccurrences(of: "_", with: "-")
            guard let baseSub = code.split(separator: "-").first else { continue }
            let base = String(baseSub)
            guard seen.insert(base).inserted else { continue }
            let choices: [String]
            switch base {
            case "zh":
                let traditional = code.contains("hant") || code.hasSuffix("-tw") || code.hasSuffix("-hk")
                choices = traditional ? ["zh-TW", "zh-CN"] : ["zh-CN", "zh-TW"]
            case "en": choices = ["en-US"]
            case "ja": choices = ["ja-JP"]
            case "ko": choices = ["ko-KR"]
            default: choices = [language]
            }
            var matched: (String, Engine)?
            for identifier in choices {
                if let engine = available(identifier) {
                    matched = (identifier, engine)
                    break
                }
            }
            if let (identifier, engine) = matched {
                if selected.count < 3 {
                    selected.append(.init(base: base, identifier: identifier, engine: engine))
                }
            } else if !isFallbackEnglish {
                skipped.append(base)
            }
        }
        return LanguagePlan(selected: selected, skipped: skipped)
    }

    /// Try one installed recognizer per candidate language, in result order.
    /// Missing models don't spend a slot. Both Chinese scripts can share a
    /// recognizer because matching folds the transcript and the draft alike.
    public static func offlineRecognizers<Engine>(
        for detected: [String?], available: (String) -> Engine?
    ) -> [Engine] {
        offlinePlan(for: detected, available: available).selected.map(\.engine)
    }

    /// Human-readable bilingual label for a detected base language code.
    public static func languageDisplayName(for code: String) -> String {
        let base = code.lowercased().replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").first.map(String.init) ?? code.lowercased()
        switch base {
        case "ja": return tr("日语", "Japanese")
        case "ko": return tr("韩语", "Korean")
        case "zh": return tr("中文", "Chinese")
        case "en": return tr("英语", "English")
        case "fr": return tr("法语", "French")
        case "de": return tr("德语", "German")
        case "es": return tr("西班牙语", "Spanish")
        case "it": return tr("意大利语", "Italian")
        case "pt": return tr("葡萄牙语", "Portuguese")
        case "ru": return tr("俄语", "Russian")
        default:
            let locale = Locale(identifier: tr("zh-Hans", "en"))
            if let localized = locale.localizedString(forLanguageCode: base), !localized.isEmpty {
                return localized
            }
            return base.uppercased()
        }
    }

    /// Extracts short local lyric phrases near `playbackTime` to bias on-device
    /// speech recognition without sending anything off-device.
    public static func contextualPhrases(
        for documents: [LyricsDocument],
        around playbackTime: TimeInterval,
        limit: Int = 80
    ) -> [String] {
        guard limit > 0 else { return [] }
        let windowValid = playbackTime.isFinite && playbackTime >= 0
        let low = windowValid ? max(0, playbackTime - 25) : 0
        let high = windowValid ? playbackTime + 45 : Double.greatestFiniteMagnitude
        var seen = Set<String>()
        var phrases: [String] = []
        var totalChars = 0
        let maxTotalChars = 2_400

        func collect(withinWindow: Bool) {
            for document in documents where document.kind == .synced {
                for line in document.lines where !line.isInterlude {
                    if withinWindow, !(low...high).contains(line.time) { continue }
                    let cleaned = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard cleaned.count >= 2, cleaned.count <= 80,
                          !normalized(cleaned).isEmpty else { continue }
                    let key = normalized(cleaned)
                    guard seen.insert(key).inserted else { continue }
                    if phrases.count >= limit || totalChars + cleaned.count > maxTotalChars { return }
                    phrases.append(cleaned)
                    totalChars += cleaned.count
                }
            }
        }

        collect(withinWindow: windowValid)
        if phrases.isEmpty && windowValid {
            collect(withinWindow: false)
        }
        return phrases
    }

    /// Check clip-relative times before adding the playback position. A
    /// missing timestamp otherwise looks just like a seek to the clip start.
    public static func timedWords(
        _ segments: [(text: String, timestamp: TimeInterval, duration: TimeInterval)],
        clipStart: TimeInterval, clipLength: TimeInterval
    ) -> [Heard] {
        guard clipStart.isFinite, clipLength.isFinite, clipLength > 0, segments.count <= 800 else { return [] }
        var result: [Heard] = []
        var previous: TimeInterval = 0
        for segment in segments {
            guard !normalized(segment.text).isEmpty else { continue }
            let time = segment.timestamp
            guard time.isFinite, time >= 0, segment.duration.isFinite, segment.duration >= 0 else { return [] }
            // A real onset at the very first frame can have a positive
            // duration. A pair of zeroes is not a usable timing anchor.
            if time == 0 && segment.duration == 0 { continue }
            guard time >= previous - jitter else { return [] }
            if time >= clipLength { continue }
            previous = max(time, previous)
            result.append(Heard(segment.text, at: max(0, clipStart + previous)))
        }
        return result
    }

    /// Compare the same observation against several manual results. Do not
    /// break a tie by track length: a cover can be closer to a different song.
    /// Equivalent drafts of the same timeline are safe to preview together.
    public static func select(in drafts: [LyricsDocument], heard: [Heard]) -> Selection? {
        select(in: drafts, observations: [heard])
    }

    /// Keep languages separate. Never splice two partial transcripts into
    /// one match, or let recognition callback order decide a tie.
    public static func select(in drafts: [LyricsDocument], observations: [[Heard]]) -> Selection? {
        if case .matched(let selection) = evaluate(in: drafts, observations: observations) {
            return selection
        }
        return nil
    }

    private enum DetailedOutcome: Equatable {
        case matched(Selection)
        case ambiguous([Selection])
        /// At least one draft produced a valid match in this tier, but
        /// competing observations conflicted on clock timing. Must block
        /// fallback to lower-priority alternative tiers.
        case conflicted
        /// No draft had enough matched lines in this tier.
        case insufficient
    }

    /// Evaluates candidate drafts across separate language observations,
    /// returning `.matched` when one unique timeline wins, `.ambiguous` when
    /// multiple distinct drafts tied on line matches (so UI can highlight them
    /// for manual review without auto-picking), or `.noMatch`.
    public static func evaluate(in drafts: [LyricsDocument], observations: [[Heard]]) -> MatchOutcome {
        switch evaluateDetailed(in: drafts, observations: observations) {
        case .matched(let selection): return .matched(selection)
        case .ambiguous(let selections): return .ambiguous(selections)
        case .conflicted, .insufficient: return .noMatch
        }
    }

    private static func evaluateDetailed(in drafts: [LyricsDocument], observations: [[Heard]]) -> DetailedOutcome {
        var leaders: [Selection] = []
        var maxConflictedLines = 0
        for (index, document) in drafts.enumerated() {
            for heard in observations {
                guard !Task.isCancelled else { return .insufficient }
                switch estimateDetailed(document, heard: heard) {
                case .suggestion(let suggestion):
                    let best = leaders.first?.suggestion.matchedLines ?? 0
                    if suggestion.matchedLines < best { continue }
                    if suggestion.matchedLines > best { leaders.removeAll() }
                    leaders.append(Selection(index: index, suggestion: suggestion))
                case .conflicted(let lines):
                    maxConflictedLines = max(maxConflictedLines, lines)
                case .insufficient:
                    continue
                }
            }
        }
        guard let first = leaders.first else {
            return maxConflictedLines > 0 ? .conflicted : .insufficient
        }
        // A stronger or equal repeated-passage conflict (e.g. 3 matched lines
        // at two incompatible offsets) cannot be silently overridden by a
        // weaker (2-line) or tied (3-line) draft in the same tier. Only a
        // strictly stronger draft (e.g. 4 verified lines > 3) may win.
        if maxConflictedLines >= first.suggestion.matchedLines {
            return .conflicted
        }
        if leaders.count == 1 { return .matched(first) }
        if areEquivalentTimelines(leaders, in: drafts) {
            return .matched(first)
        }
        // Group ties by draft index. If a single draft received internally
        // conflicting clocks from different observations, reject that draft
        // rather than offering an ambiguous offset.
        var byIndex: [Int: [Selection]] = [:]
        for item in leaders {
            byIndex[item.index, default: []].append(item)
        }
        var consistent: [Selection] = []
        for index in byIndex.keys.sorted() {
            guard let group = byIndex[index], let firstForDraft = group.first else { continue }
            let offsets = group.map(\.suggestion.timing.offset)
            guard let low = offsets.min(), let high = offsets.max(),
                  high - low < 0.35 - roundingTolerance else { continue }
            consistent.append(firstForDraft)
        }
        guard consistent.count >= 2 else { return .conflicted }
        return .ambiguous(consistent)
    }

    /// Evaluates ranked transcript alternatives per language run, keeping exact
    /// tier slots intact (index 0 is always primary; empty primaries never get
    /// promoted from lower alternatives). Only falls through to alternative
    /// tiers when the higher tier had `.insufficient` evidence — a clock
    /// `.conflicted` outcome stops evaluation and returns `.noMatch`.
    public static func evaluateRanked(
        in drafts: [LyricsDocument],
        runs: [[[Heard]]]
    ) -> MatchOutcome {
        let maxDepth = min(3, runs.map(\.count).max() ?? 0)
        guard maxDepth > 0 else { return .noMatch }
        for tier in 0..<maxDepth {
            let tierObs = runs.compactMap { run -> [Heard]? in
                guard run.indices.contains(tier), !run[tier].isEmpty else { return nil }
                return run[tier]
            }
            guard !tierObs.isEmpty else { continue }
            switch evaluateDetailed(in: drafts, observations: tierObs) {
            case .matched(let selection): return .matched(selection)
            case .ambiguous(let selections): return .ambiguous(selections)
            case .conflicted: return .noMatch
            case .insufficient: continue
            }
        }
        return .noMatch
    }

    private static func areEquivalentTimelines(_ leaders: [Selection], in drafts: [LyricsDocument]) -> Bool {
        guard let first = leaders.first else { return false }
        let lines = drafts[first.index].lines.filter { !$0.isInterlude }
        var earliest = lines.map { $0.time + first.suggestion.timing.offset }
        var latest = earliest
        for other in leaders.dropFirst() {
            let alternatives = drafts[other.index].lines.filter { !$0.isInterlude }
            guard lines.count == alternatives.count else { return false }
            for index in lines.indices {
                let a = lines[index], b = alternatives[index]
                guard !Task.isCancelled, a.time.isFinite, b.time.isFinite,
                      a.text == b.text || (a.text.utf8.count <= 4_096 && b.text.utf8.count <= 4_096
                          && normalized(a.text, limit: 4_096) == normalized(b.text, limit: 4_096)) else { return false }
                let time = b.time + other.suggestion.timing.offset
                earliest[index] = min(earliest[index], time)
                latest[index] = max(latest[index], time)
                // A middle draft cannot bridge two mutually incompatible
                // timelines, regardless of the ranking or language order.
                guard latest[index] - earliest[index] < 0.35 - roundingTolerance else { return false }
            }
        }
        return true
    }

    private struct Match {
        var linePhrase: String
        var verifiedPhrase: String
        var heardSlice: String
        var start: Int
        var end: Int
        var lineTime: TimeInterval
        var offset: TimeInterval
    }

    private enum EstimateResult {
        case suggestion(Suggestion)
        /// A single transcript matched `matchedLines` distinct lines equally
        /// well at incompatible offsets (>0.5 s apart, e.g. repeated chorus).
        /// Must NOT be treated as insufficient evidence or overridden by a
        /// weaker/tied draft in the same tier.
        case conflicted(matchedLines: Int)
        case insufficient
    }

    /// Match line *onsets*, never an arbitrary word halfway through a line.
    /// Require distinct phrases with a common displacement. A short sample
    /// does not establish a tempo, and a repeated chorus can be ambiguous.
    public static func estimate(_ document: LyricsDocument, heard: [Heard]) -> Suggestion? {
        if case .suggestion(let suggestion) = estimateDetailed(document, heard: heard) {
            return suggestion
        }
        return nil
    }

    private static func estimateDetailed(_ document: LyricsDocument, heard: [Heard]) -> EstimateResult {
        guard document.kind == .synced, (2...800).contains(heard.count),
              document.lines.count <= 3_000 else { return .insufficient }
        var stream: [Character] = []
        var starts: [(index: Int, time: TimeInterval)] = []
        for (index, segment) in heard.enumerated() {
            let letters = normalized(segment.text)
            guard !letters.isEmpty else { continue }
            guard segment.start.isFinite, segment.start >= 0, starts.count < 800 else { return .insufficient }
            let previous = starts.last?.time ?? 0
            if segment.start < previous - jitter {
                // Older pre-timed observations have no duration field. Only
                // discard a solitary, non-anchor suffix stamped *before* the
                // entire sequence. Actual audio is validated by timedWords.
                guard index == heard.count - 1, letters.count < 4, starts.count >= 3,
                      let first = starts.first, segment.start < first.time else { return .insufficient }
                continue
            }
            starts.append((stream.count, max(previous, segment.start)))
            stream.append(contentsOf: letters)
        }
        guard let first = starts.first, let last = starts.last,
              (2...32).contains(last.time - first.time) else { return .insufficient }

        var matches: [Match] = []
        for line in document.lines where (first.time - 20...last.time + 20).contains(line.time) {
            let phrase = normalized(line.text)
            let minimum = phrase.contains(where: { !$0.isASCII }) ? 4 : 8
            guard phrase.count >= minimum, Set(phrase).count >= 3 else { continue }
            let prefix = Array(phrase.prefix(20))
            let tailSuffix = phrase.count > 20 ? Array(phrase.dropFirst(20).prefix(60)) : nil
            for start in starts where abs(start.time - line.time) <= 20 {
                guard stream[start.index] == prefix[0],
                      var consumed = prefixMatch(prefix, in: stream[start.index...]) else { continue }
                // Extend verification past the 20-char onset. If the audio stream
                // continues past the onset and explicitly contradicts the lyric
                // line's distinguishing tail (e.g. `"four"` vs `"five"` or `"四"`
                // vs `"五"`), reject the match instead of emitting a prefix-only
                // hit that could manufacture a false independent anchor.
                let verifiedPrefixCount = min(prefix.count, stream.count - start.index)
                var verifiedPhrase = String(prefix.prefix(verifiedPrefixCount))
                if let tailSuffix {
                    let afterPrefix = start.index + consumed
                    let remaining = stream.count - afterPrefix
                    if remaining > 0 {
                        let expectedTail = remaining >= tailSuffix.count
                            ? tailSuffix
                            : Array(tailSuffix.prefix(remaining))
                        guard let tailConsumed = suffixMatch(expectedTail, in: stream[afterPrefix...]) else {
                            continue
                        }
                        consumed += tailConsumed
                        let verifiedCount = min(expectedTail.count, tailConsumed)
                        verifiedPhrase += String(expectedTail.prefix(verifiedCount))
                    }
                }
                let endIndex = min(stream.count, start.index + consumed)
                let heardSlice = String(stream[start.index..<endIndex])
                matches.append(Match(
                    linePhrase: phrase,
                    verifiedPhrase: verifiedPhrase,
                    heardSlice: heardSlice,
                    start: start.index,
                    end: endIndex,
                    lineTime: line.time,
                    offset: start.time - line.time
                ))
                // Bounded work even on pathological, highly repetitive input.
                if matches.count > 180 { return .insufficient }
            }
        }

        var groups: [(count: Int, center: Double)] = []
        for candidate in matches {
            var aligned: [Match] = []
            for match in matches where abs(match.offset - candidate.offset) <= 0.45 {
                if let previous = aligned.last, match.start < previous.end || match.lineTime <= previous.lineTime { continue }
                let duplicateEvidence = aligned.contains { existing in
                    existing.linePhrase == match.linePhrase
                        || existing.verifiedPhrase == match.verifiedPhrase
                        || existing.verifiedPhrase.hasPrefix(match.verifiedPhrase)
                        || match.verifiedPhrase.hasPrefix(existing.verifiedPhrase)
                        || existing.heardSlice == match.heardSlice
                        || existing.heardSlice.hasPrefix(match.heardSlice)
                        || match.heardSlice.hasPrefix(existing.heardSlice)
                }
                if !duplicateEvidence {
                    aligned.append(match)
                }
            }
            guard aligned.count >= 2, let a = aligned.first, let b = aligned.last,
                  b.lineTime - a.lineTime >= 2 else { continue }
            let offsets = aligned.map(\.offset).sorted()
            let middle = (offsets[(offsets.count - 1) / 2] + offsets[offsets.count / 2]) / 2
            groups.append((aligned.count, middle))
        }
        guard let maxCount = groups.map(\.count).max() else { return .insufficient }
        let topGroups = groups.filter { $0.count == maxCount }
        guard let minCenter = topGroups.map(\.center).min(),
              let maxCenter = topGroups.map(\.center).max() else { return .insufficient }
        if maxCenter - minCenter > 0.5 {
            return .conflicted(matchedLines: maxCount)
        }
        let center = (minCenter + maxCenter) / 2
        guard let timing = LyricTiming(offset: center) else { return .insufficient }
        return .suggestion(Suggestion(timing: timing, matchedLines: maxCount))
    }

    private static func normalized(_ text: String, limit: Int = 200) -> String {
        let folded = String(text.prefix(limit)).folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return TextNormalizer.toSimplified(folded).filter { $0.isLetter || $0.isNumber }
    }

    /// Ignore punctuation, spacing, and a small number of recognition
    /// mistakes after an exact onset. The last words may be outside the clip.
    private static func prefixMatch(_ phrase: [Character], in heard: ArraySlice<Character>) -> Int? {
        let count = min(phrase.count, heard.count)
        guard count >= min(phrase.count, 12),
              heard.prefix(3).elementsEqual(phrase.prefix(3)) else { return nil }
        let budget = count / 8
        if heard.prefix(count).elementsEqual(phrase.prefix(count)) { return count }
        guard budget > 0 else { return nil }
        let observed = Array(heard.prefix(count + budget))
        var previous = Array(0...observed.count)
        for (index, character) in phrase.prefix(count).enumerated() {
            var row = [index + 1]
            for (j, other) in observed.enumerated() {
                row.append(min(previous[j] + (character == other ? 0 : 1), previous[j + 1] + 1, row[j] + 1))
            }
            previous = row
        }
        let ends = (count - budget)...observed.count
        guard let end = ends.min(by: { lhs, rhs in
            if previous[lhs] != previous[rhs] { return previous[lhs] < previous[rhs] }
            return abs(lhs - count) < abs(rhs - count)
        }), previous[end] <= budget else { return nil }
        return end
    }

    /// Verifies the trailing characters beyond the 20-char onset prefix with
    /// an independent edit budget (`count / 8`), requiring exact match on
    /// short suffixes (< 8 chars) so `"numberfive"` cannot fuzzy-match `"numbernine"`.
    private static func suffixMatch(_ suffix: [Character], in heard: ArraySlice<Character>) -> Int? {
        guard !suffix.isEmpty, heard.count >= suffix.count else { return nil }
        let count = suffix.count
        if heard.prefix(count).elementsEqual(suffix) { return count }
        let budget = count / 8
        guard budget > 0 else { return nil }
        let observed = Array(heard.prefix(count + budget))
        var previous = Array(0...observed.count)
        for (index, character) in suffix.enumerated() {
            var row = [index + 1]
            for (j, other) in observed.enumerated() {
                row.append(min(previous[j] + (character == other ? 0 : 1), previous[j + 1] + 1, row[j] + 1))
            }
            previous = row
        }
        let ends = (count - budget)...observed.count
        guard let end = ends.min(by: { lhs, rhs in
            if previous[lhs] != previous[rhs] { return previous[lhs] < previous[rhs] }
            return abs(lhs - count) < abs(rhs - count)
        }), previous[end] <= budget else { return nil }
        return end
    }
}

extension LyricAlignment.LanguagePlan: Sendable where Engine: Sendable {}
extension LyricAlignment.LanguagePlan.Selected: Sendable where Engine: Sendable {}
