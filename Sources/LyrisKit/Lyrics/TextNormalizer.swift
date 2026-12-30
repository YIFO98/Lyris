import Foundation

/// Normalizes track metadata so the same song matches across sources that
/// spell it differently ("Song (Remastered 2011)" vs "Song", "Beyoncé" vs
/// "Beyonce", full-width vs half-width characters, Simplified vs Traditional
/// Chinese, bilingual titles/artists).
public enum TextNormalizer {
    /// What `matchKey` strips. Frozen: every key on disk (lyric cache,
    /// manual imports, translation archive) was made with exactly these.
    private static let legacyVersionKeywords = [
        "remaster", "live", "version", "mix", "edit", "mono", "stereo",
        "acoustic", "instrumental", "demo", "radio", "deluxe", "bonus",
        "explicit", "clean", "single", "anniversary", "re-record", "taylor's",
    ]

    private static let versionKeywords = legacyVersionKeywords + [
        // Common Chinese soundtrack / live / edition subtitles after " - " or in brackets
        "電影", "电影", "電視劇", "电视剧", "偶像劇", "偶像剧", "網劇", "网剧",
        "劇集", "剧集", "連續劇", "连续剧", "韓劇", "韩剧", "日劇", "日剧",
        "影視", "影视", "遊戲", "游戏", "配樂", "配乐", "片中曲",
        "動畫", "动画", "動漫", "动漫", "主題曲", "主题曲", "片尾曲", "片頭曲",
        "片头曲", "插曲", "宣傳曲", "宣传曲", "推廣曲", "推广曲", "概念曲",
        "原聲帶", "原声带", "現場", "现场", "伴奏", "純音樂", "纯音乐",
        "獨唱", "独唱", "合唱版", "完整版", "重製", "重制", "soundtrack",
        "電視版", "电视版", "電影版", "电影版", "國語版", "国语版",
        "粵語版", "粤语版", "日文版", "英文版",
    ]

    private static let invisibleTrimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{FEFF}\u{200B}\u{200E}\u{200F}"))

    /// A stable cache/storage key: lowercase letters and digits only, without
    /// bracketed annotations, version suffixes or featured artists.
    /// Frozen: it keeps the script and strips only the original English
    /// suffixes after one " - ", so existing disk caches, manual imports and
    /// translation archives never change key across upgrades. Matching uses
    /// `comparisonKey`, which may keep improving.
    public static func matchKey(_ text: String) -> String {
        key(text, legacy: true)
    }

    private static func key(_ text: String, legacy: Bool) -> String {
        var value = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        let stripped = legacy ? removeBracketed(value) : removeBracketedPreservingLeadingStagePrefix(value)
        if !legacy, !stripped.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
            // Names enclosed entirely in brackets ("[Alexandros]", "(sic)") keep their inner letters.
            value = unwrapOuterBrackets(value)
        } else {
            value = stripped
        }
        value = legacy ? removeLegacyVersionSuffix(value) : removeVersionSuffix(value)
        value = legacy ? removeLegacyFeaturing(value) : removeFeaturing(value)
        let scalars = value.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        let key = String(String.UnicodeScalarView(scalars))
        // Titles made only of punctuation or symbols still need a key.
        return key.isEmpty ? text.lowercased() : key
    }

    private enum CreditField { case title, suffix, artist, note }

    // Match whole role markers. Dotted ft./feat. and w/ can directly precede a name.
    private static let featureMarker = try! NSRegularExpression(
        pattern: #"(?i)(?<!\S)(?:feat(?:uring)?\s+|(?:feat|ft)[.．]\s*|ft\s+|w\s*[/／]\s*|with\s+)(?=\S)"#
    )
    private static let creditSeparators = [", ", ";", "；", " & ", " ＆ ", " / ", " ／ ", " x ", " × ", "、"]

    private static func creditMarker(in value: String, field: CreditField) -> Range<String.Index>? {
        let range = NSRange(value.startIndex..., in: value)
        for match in featureMarker.matches(in: value, range: range) {
            guard let marker = Range(match.range, in: value) else { continue }
            let prefix = value[..<marker.lowerBound].trimmingCharacters(in: invisibleTrimSet)
            if prefix.isEmpty && (field == .title || field == .artist) { continue }
            let token = value[marker].trimmingCharacters(in: invisibleTrimSet).lowercased()
            if token == "with" {
                // Only an explicit edition suffix can introduce a bare
                // "with" credit. Preserve ordinary subtitles like Live With Me.
                if field == .title { continue }
                if field == .suffix {
                    guard !prefix.isEmpty, isCreditQualifier(prefix),
                          !["me", "you", "us", "him", "her", "them", "myself"].contains(
                              value[marker.upperBound...].prefix(while: { $0.isLetter }).lowercased()
                          ) else { continue }
                }
                if field == .note, !prefix.isEmpty, !isCreditQualifier(prefix) { continue }
                if field == .artist, prefix.last != ",", prefix.last != ";" {
                    let following = value[marker.upperBound...].split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    // Preserve prepositional band names regardless of case.
                    // A suffix such as "ing" alone would also exclude Sting.
                    if following.count > 1 && ["a", "an", "no", "my", "your"].contains(following[0].lowercased()) {
                        continue
                    }
                    if prefix.hasSuffix(" &") || prefix.hasSuffix(" ＆") { continue }
                    if creditNames(prefix).last?.lowercased() == "sleeping",
                       following.first?.lowercased().trimmingCharacters(in: .punctuationCharacters) == "sirens" {
                        continue
                    }
                }
            }
            if token == "ft", field == .title, prefix.last?.isNumber == true { continue }
            return marker
        }
        return nil
    }

    private static func isCreditQualifier(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered.isEmpty || lowered.allSatisfy(\.isNumber) { return true }
        let tokens = Set(lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if !tokens.isDisjoint(with: [
            "live", "remaster", "remastered", "mix", "remix", "edit", "version", "ver",
            "acoustic", "unplugged", "extended", "vip", "demo", "instrumental", "inst",
            "karaoke", "radio", "stereo", "mono", "deluxe", "bonus", "slowed", "nightcore",
            "explicit", "clean", "single", "prod", "from", "ost", "ep",
        ]) || lowered.contains("sped up") { return true }
        return lowered.hasSuffix("版") || lowered.contains("现场") || lowered.contains("現場")
            || lowered.contains("伴奏") || languageEdition("(\(value))") != nil
    }

    /// Compact delimiters follow the same rules throughout. Numeric commas
    /// and slash bands such as "10,000 Maniacs" and "AC/DC" stay intact.
    private static func creditNames(_ raw: String) -> [String] {
        let spaces = raw.replacingOccurrences(of: "　", with: " ")
        var names = normalizeCompactArtistSeparators(spaces.replacingOccurrences(of: "，", with: ","))
        for separator in creditSeparators {
            names = names.replacingOccurrences(of: separator, with: "\u{1F}", options: .caseInsensitive)
        }
        return names.split(separator: "\u{1F}").compactMap {
            let name = $0.trimmingCharacters(in: invisibleTrimSet)
            return name.isEmpty ? nil : name
        }
    }

    // Give role detection the same word boundaries in both fields. The
    // compact separator parser preserves numeric commas (10,000 Maniacs).
    private static func creditList(_ text: String) -> String {
        normalizeCompactArtistSeparators(text
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ", ")
            .replacingOccurrences(of: "；", with: ";")
            .replacingOccurrences(of: ";", with: "; "))
    }

    // Split only bracketed credits into separate clauses. Ordinary brackets
    // still belong to names such as (N)Nova and [Alexandros]. An explicit
    // stack handles mixed and deeply nested pairs without recursive calls.
    private static func creditClauses(_ note: String) -> String {
        let text = creditList(note)
        guard text.contains(where: { "([（【{".contains($0) }) else { return text }
        let pairs: [Character: Character] = ["(": ")", "[": "]", "（": "）", "【": "】", "{": "}"]
        var stack: [(start: Int, close: Character, body: String)] = []
        var chars = Array(text)
        for i in chars.indices {
            let ch = chars[i]
            if let close = pairs[ch] {
                // A bracketed stage name can itself follow "feat.". Keep
                // the delimiters as a placeholder and scan each level once.
                if !stack.isEmpty { stack[stack.count - 1].body += String(ch) + String(close) }
                stack.append((i, close, ""))
            } else if ch == stack.last?.close {
                let group = stack.removeLast()
                // Evaluate "with" in its own clause. An outer "Live"
                // must not turn "Dancing With Myself" into a credit.
                let range = NSRange(group.body.startIndex..., in: group.body)
                if featureMarker.firstMatch(in: group.body, range: range) != nil {
                    chars[group.start] = ";"
                    chars[i] = ";"
                }
            } else if !stack.isEmpty {
                stack[stack.count - 1].body.append(ch)
            }
        }
        return String(chars)
    }

    // Commas may separate guests or start a new edition. Semicolons always
    // start a new clause. Only an explicit credit introduces a guest list.
    private static func annotatedGuests(_ note: String) -> [String] {
        let normalized = creditClauses(note)
        var names: [String] = []
        for clause in normalized.split(whereSeparator: { $0 == ";" || $0 == "；" }) {
            var readingNames = false
            for raw in clause.components(separatedBy: ", ") {
                let piece = raw.trimmingCharacters(in: invisibleTrimSet)
                if let marker = creditMarker(in: piece, field: .note) {
                    readingNames = true
                    var list = String(piece[marker.upperBound...]).replacingOccurrences(of: "－", with: "-")
                    if let dash = list.range(of: " - "), isCreditQualifier(String(list[dash.upperBound...])) {
                        list = String(list[..<dash.lowerBound])
                    }
                    // Preserve repeated guest markers in the same clause.
                    while let next = creditMarker(in: list, field: .artist) {
                        names += creditNames(String(list[..<next.lowerBound]))
                        list = String(list[next.upperBound...])
                    }
                    // A separated edition marker can end a guest list
                    // without a comma (e.g. "ft Pine / JP Ver.").
                    for (index, credit) in creditNames(removeVersionSuffix(list)).enumerated() {
                        if index > 0 && isCreditQualifier(credit) {
                            readingNames = false
                            break
                        }
                        names.append(credit)
                    }
                } else if readingNames {
                    if isCreditQualifier(piece) { readingNames = false }
                    else { names += creditNames(piece) }
                }
            }
        }
        return names
    }

    private static func artistCredits(_ artist: String) -> [String] {
        var base = artist
        var guests: [String] = []
        // Strip only credit-bearing groups: "(N)Nova", "[Alexandros]" and
        // bilingual aliases remain intact even next to a separate guest note.
        for note in bracketedParts(artist) {
            let listed = annotatedGuests(note)
            guard !listed.isEmpty else { continue }
            guests += listed
            for (open, close) in [("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}")] {
                base = base.replacingOccurrences(of: open + note + close, with: " ")
            }
        }
        base = creditList(base)
        if let marker = creditMarker(in: base, field: .artist) {
            guests = annotatedGuests(String(base[marker.lowerBound...])) + guests
            base = String(base[..<marker.lowerBound])
        }
        return creditNames(base) + guests
    }

    /// A guest may be listed in the title, in the artist field, or in both.
    /// Keep original spelling for provider queries, with the lead first.
    public static func recordingCreditNames(title: String, artist: String) -> [String] {
        recordingCredits(title: title, artist: artist).names
    }

    private static func recordingCredits(title: String, artist: String) -> (names: [String], keys: [String]) {
        var names = artistCredits(artist)
        for note in bracketedParts(title) {
            names += annotatedGuests(note)
        }
        let segments = creditList(removeBracketed(title)).components(separatedBy: " - ")
        for (index, segment) in segments.enumerated() {
            if let marker = creditMarker(in: segment, field: index == 0 ? .title : .suffix) {
                names += annotatedGuests(String(segment[marker.lowerBound...]))
            }
        }
        var keys: [String] = []
        let unique = names.filter { name in
            let key = comparisonKey(name)
            guard !key.isEmpty, !keys.contains(key) else { return false }
            keys.append(key)
            return true
        }
        return (unique, keys)
    }

    public static func recordingCreditKeys(title: String, artist: String) -> [String] {
        recordingCredits(title: title, artist: artist).keys
    }

    public static func fullArtistCreditKeys(_ artist: String) -> [String] {
        recordingCreditKeys(title: "", artist: artist)
    }

    public static func guestCreditKeys(title: String, artist: String) -> [String] {
        let keys = recordingCreditKeys(title: title, artist: artist)
        return keys.dropFirst(artist.trimmingCharacters(in: invisibleTrimSet).isEmpty ? 0 : 1).sorted()
    }

    /// A missing credit is inconclusive. Explicitly different performers on
    /// both sides are a conflict, including substitutions in a larger group.
    public static func hasConflictingCredits(
        title: String, artist: String, otherTitle: String, otherArtist: String
    ) -> Bool {
        conflictingCreditKeys(
            Set(recordingCreditKeys(title: title, artist: artist)),
            Set(recordingCreditKeys(title: otherTitle, artist: otherArtist))
        )
    }

    static func conflictingCreditKeys(_ left: Set<String>, _ right: Set<String>) -> Bool {
        guard left.count > 1, right.count > 1 else { return false }
        return !left.isSubset(of: right) && !right.isSubset(of: left)
    }

    /// Script-normalized key for matching across sources that mix Simplified
    /// and Traditional Chinese (e.g. "被風吹過的夏天" vs "被风吹过的夏天").
    public static func comparisonKey(_ text: String) -> String {
        key(toSimplified(text), legacy: false)
    }

    /// The title without "(Remastered 2011)", " - Live", " - 電影主題曲" or
    /// "feat." parts, keeping the original spelling for search queries.
    /// Mid-word stylized parentheses like "Ho(l)e" and bracket-wrapped names
    /// like "[Alexandros]" stay intact so search engines find the real title.
    public static func primaryTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: invisibleTrimSet)
        let debracketed = removeAnnotationBrackets(trimmed)
        let cleaned = removeFeaturing(removeVersionSuffix(debracketed))
            .trimmingCharacters(in: invisibleTrimSet)
        return cleaned.isEmpty ? trimmed : cleaned
    }

    /// Normalizes curly apostrophes to ASCII `'` and replaces decorative
    /// wrapper symbols (`～`, `《》`, `「」`, smart quotes) with spaces so
    /// search engines whose tokenizer glues full-width symbols onto words
    /// still match. Returns nil when identical to `primaryTitle(title)`.
    public static func searchCleanedTitle(_ title: String) -> String? {
        let base = primaryTitle(title)
        guard !base.isEmpty else { return nil }
        let apostrophes: Set<Character> = ["’", "‘", "ʼ", "´", "`"]
        let spaceSeparators: Set<Character> = [
            "～", "〜", "~", "《", "》", "〈", "〉", "「", "」", "『", "』",
            "“", "”", "【", "】", "〔", "〕",
        ]
        var buffer = ""
        buffer.reserveCapacity(base.count)
        for ch in base {
            if apostrophes.contains(ch) {
                buffer.append("'")
            } else if spaceSeparators.contains(ch) {
                buffer.append(" ")
            } else {
                buffer.append(ch)
            }
        }
        let collapsed = buffer
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty, collapsed != base else { return nil }
        return collapsed
    }

    /// True when `title` explicitly marks an instrumental / backing-track
    /// edition (`伴奏`, `纯音乐`, `Off Vocal`, `Karaoke`, `Instrumental`).
    /// Uses ASCII word boundaries so ordinary English words like
    /// `"Instrumentalist"` or `"Instrumentalists"` are never misclassified.
    public static func hasInstrumentalMarker(_ title: String) -> Bool {
        let simplified = toSimplified(title).lowercased()
        let phraseMarkers = [
            "伴奏", "纯音乐", "卡拉ok", "off vocal", "off-vocal", "backing track",
        ]
        if phraseMarkers.contains(where: { simplified.contains($0) }) { return true }
        return containsASCIIWord("instrumental", in: simplified)
            || containsASCIIWord("inst", in: simplified)
            || containsASCIIWord("karaoke", in: simplified)
    }

    private static func containsASCIIWord(_ word: String, in text: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: word, range: searchStart..<text.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == text.startIndex {
                beforeOK = true
            } else {
                let ch = text[text.index(before: range.lowerBound)]
                beforeOK = !(ch.isASCII && (ch.isLetter || ch.isNumber))
            }
            let afterOK: Bool
            if range.upperBound == text.endIndex {
                afterOK = true
            } else {
                let ch = text[range.upperBound]
                afterOK = !(ch.isASCII && (ch.isLetter || ch.isNumber))
            }
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    /// True when `title` explicitly credits another singer's original
    /// (`cover`, `翻唱`, `翻自`, `原唱`), used to avoid matching amateur covers
    /// of identical length when searching by title.
    public static func isCoverCredit(_ title: String) -> Bool {
        let simplified = toSimplified(title).lowercased()
        if ["翻唱", "翻自", "原唱"].contains(where: { simplified.contains($0) }) {
            return true
        }
        let tokens = simplified.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return tokens.contains("cover")
    }

    /// Explicit language-edition tag (`"ja"`, `"zh"`, `"yue"`, `"en"`, `"ko"`)
    /// when a title names a translated recording such as `"Japanese ver."`,
    /// `"BATTER UP -JP Ver."`, `"日文版"`, `"中文版"` or `"粵語版"`.
    /// Nil for unmarked originals (including titles whose base name happens to
    /// contain words like `"en"` in `"La Vie en Rose (Single Version)"` or
    /// `"JP"` in `"Song (feat. JP Cooper) [Acoustic Version]"`).
    public static func languageEdition(_ title: String) -> String? {
        let simplified = toSimplified(title).lowercased()

        if simplified.contains("日文版") || simplified.contains("日语版")
            || simplified.contains("japanese ver") {
            return "ja"
        }
        if simplified.contains("粤语版") || simplified.contains("广东版") || simplified.contains("广东话版")
            || simplified.contains("cantonese ver") {
            return "yue"
        }
        if simplified.contains("中文版") || simplified.contains("国语版") || simplified.contains("普通话版")
            || simplified.contains("华语版")
            || simplified.contains("chinese ver") || simplified.contains("mandarin ver") {
            return "zh"
        }
        if simplified.contains("英文版") || simplified.contains("英语版")
            || simplified.contains("english ver") {
            return "en"
        }
        if simplified.contains("韩文版") || simplified.contains("韩语版")
            || simplified.contains("korean ver") {
            return "ko"
        }

        let creditPrefixes = ["feat.", "feat ", "ft.", "ft ", "featuring ", "with ", "w/ ", "w／ ", "prod.", "prod ", "from "]
        for rawSegment in qualifierSegments(of: simplified) {
            let outerTrimmed = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !outerTrimmed.isEmpty else { continue }
            // Split comma/semicolon-grouped clauses BEFORE skipping `feat.` so
            // `(feat. Pine, KR Ver.)` skips only `feat. Pine` and still detects `KR Ver.`.
            let subClauses = outerTrimmed.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == "；" })
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for segment in subClauses {
                guard !creditPrefixes.contains(where: { segment.hasPrefix($0) }) else {
                    continue
                }
                switch segment {
                case "国", "国语", "普通话", "中文", "华语":
                    return "zh"
                case "粤", "粤语", "广东", "广东话", "白话":
                    return "yue"
                case "日", "日语", "日文":
                    return "ja"
                case "英", "英语", "英文":
                    return "en"
                case "韩", "韩语", "韩文":
                    return "ko"
                default:
                    break
                }
                let words = Set(segment.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                guard words.contains("ver") || words.contains("version") else { continue }
                if words.contains("jp") || words.contains("jpn") || words.contains("japanese") {
                    return "ja"
                }
                if words.contains("cantonese") {
                    return "yue"
                }
                if words.contains("chinese") || words.contains("mandarin") || words.contains("chn") || words.contains("zh") {
                    return "zh"
                }
                if words.contains("en") || words.contains("eng") || words.contains("english") {
                    return "en"
                }
                if words.contains("kr") || words.contains("kor") || words.contains("korean") {
                    return "ko"
                }
            }
        }
        return nil
    }

    /// Bracketed notes (`(...)`, `[...]`, `{...}`, `（...）`, `【...】`) plus
    /// iteratively peeled wrapped (`-…-`, `～…～`) and trailing dash
    /// (` - `, ` — `, ` – `, ` -`) suffix segments of `title`.
    public static func qualifierSegments(of title: String) -> [String] {
        var segments = bracketedParts(title)
        var current = removeBracketed(title).trimmingCharacters(in: .whitespacesAndNewlines)
        let dashes = [" - ", " — ", " – ", " -", " —", " –"]

        while !current.isEmpty {
            if let wrapped = peelWrappedSuffix(current) {
                segments.append(wrapped.inner)
                current = wrapped.prefix
                continue
            }
            var matchedRange: Range<String.Index>?
            for dash in dashes {
                if let range = current.range(of: dash, options: .backwards) {
                    if matchedRange == nil || range.lowerBound > matchedRange!.lowerBound {
                        matchedRange = range
                    }
                }
            }
            guard let range = matchedRange else { break }
            let suffix = String(current[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !suffix.isEmpty {
                segments.append(suffix)
            }
            current = String(current[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return segments
    }

    /// Strips a trailing romanized/pinyin/English subtitle appended after a
    /// CJK title (e.g. "別在傷口灑鹽 Bie Zai Shang Kou Sa Yan" -> "別在傷口灑鹽",
    /// "甲乙丙丁Strangers" -> "甲乙丙丁").
    /// Returns nil when the title has no leading CJK section or no trailing
    /// Latin suffix.
    public static func strippedLatinSuffix(_ title: String) -> String? {
        let cleaned = primaryTitle(title)
        var lastCJKIndex: String.Index?
        var cjkCount = 0
        for index in cleaned.indices {
            if isCJK(cleaned[index]) {
                cjkCount += 1
                lastCJKIndex = index
            }
        }
        guard cjkCount >= 2, let lastCJKIndex else { return nil }
        let afterCJK = cleaned.index(after: lastCJKIndex)
        guard afterCJK < cleaned.endIndex else { return nil }

        let suffix = cleaned[afterCJK...]
        let hasSeparator = suffix.first.map {
            $0.isWhitespace || $0 == "/" || $0 == "-" || $0 == "·" || $0 == "—" || $0 == "–"
        } ?? false
        let trimmedSuffix = suffix.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/-·—–"))
        )
        var latinLetters = 0
        for scalar in trimmedSuffix.unicodeScalars {
            if (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) {
                latinLetters += 1
            } else if scalar.properties.isAlphabetic {
                latinLetters += 1
            } else if scalar.value == 0x20 || scalar.value == 0x27 || scalar.value == 0x2D || scalar.value == 0x2E || scalar.value == 0x2C {
                continue
            } else {
                return nil
            }
        }
        // Require at least 3 Latin letters when glued directly onto CJK without
        // whitespace (e.g. "甲乙丙丁Strangers"), or 2 when separated.
        let minLatin = hasSeparator ? 2 : 3
        guard latinLetters >= minLatin else { return nil }
        let prefix = String(cleaned[...lastCJKIndex]).trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty, prefix != cleaned else { return nil }
        return prefix
    }

    /// Alternative script-pure titles extracted from a bilingual CJK + Latin
    /// title (e.g. "別在傷口灑鹽 Bie Zai Shang Kou Sa Yan" -> ["別在傷口灑鹽", ...],
    /// "甲乙丙丁Strangers" -> ["甲乙丙丁", "Strangers"],
    /// "Red Scarf 如果可以" -> ["如果可以", "Red Scarf"]).
    /// CJK parts come first so Chinese primary titles are queried before
    /// romanized/English subtitles. Returns empty for single-script titles.
    public static func titleVariants(_ title: String) -> [String] {
        let cleaned = primaryTitle(title)
        guard !cleaned.isEmpty else { return [] }

        var results: [String] = []
        if let stripped = strippedLatinSuffix(cleaned) {
            results.append(stripped)
        }
        for part in splitBilingualScripts(cleaned, preferCJKFirst: true, minGluedLatin: 3) {
            if !results.contains(part) {
                results.append(part)
            }
        }
        for alias in bracketAliases(title) where !results.contains(alias) {
            results.append(alias)
        }
        if let unwrapped = unwrappedMidWordParentheses(cleaned), !results.contains(unwrapped) {
            results.append(unwrapped)
        }
        if let withoutHashtag = strippedTrailingHashtag(cleaned), !results.contains(withoutHashtag) {
            results.append(withoutHashtag)
        }
        return results.filter { !$0.isEmpty && $0 != cleaned }
    }

    /// The song's name in another script, given in brackets:
    /// "Nirvana (ニルヴァーナ)" -> ["ニルヴァーナ"],
    /// "告白气球 (Love Confession)" -> ["Love Confession"],
    /// "Nirvana -Shangri-la edit- (ニルヴァーナ -Shangri-la edit-)" -> ["ニルヴァーナ"].
    /// Version and credit notes ("(Shangri-La Edit)", "(feat. Drake)",
    /// "(Remastered 2011)") are not names, and a bracket in the same script
    /// as the rest of the title is left alone: it is usually a subtitle.
    public static func bracketAliases(_ title: String) -> [String] {
        let outsideHasCJK = removeBracketed(title).contains(where: isCJK)
        var aliases: [String] = []
        for content in bracketedParts(title) {
            let name = removeFeaturing(removeVersionSuffix(content))
                .trimmingCharacters(in: .whitespaces)
            guard name.filter({ $0.isLetter }).count >= 2,
                  !isVersionNote(name),
                  name.contains(where: isCJK) != outsideHasCJK,
                  !aliases.contains(name) else { continue }
            aliases.append(name)
        }
        return aliases
    }

    private static func isVersionNote(_ text: String) -> Bool {
        let lowered = text.lowercased()
        if containsVersionWord(lowered) { return true }
        return ["feat", "ft.", "ft ", "with ", "w/ ", "w／ ", "prod", "from "].contains { lowered.hasPrefix($0) }
    }

    private static func containsVersionWord(_ lowered: String) -> Bool {
        if versionKeywords.contains(where: { lowered.contains($0) }) { return true }
        // Whole-word version/release tokens only; never "ver" in "forever",
        // "ep" in "deep"/"keep", or "ost" in "ghost"/"lost".
        let words = lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains("ver") || words.contains("ep") || words.contains("ost")
    }

    /// Splits a bilingual CJK + Latin artist name (e.g. "TANK 吕建忠" ->
    /// ["TANK", "吕建忠"], "JOLIN蔡依林" -> ["JOLIN", "蔡依林"],
    /// "周杰伦 Jay Chou" -> ["周杰伦", "Jay Chou"], "Uu(刘梦妤)" -> ["Uu", "刘梦妤"])
    /// into script-pure variants so LRCLIB and Kugou match when they index
    /// only one script. Returns empty for single-script artist names without
    /// a known stage alias.
    public static func artistVariants(_ artist: String) -> [String] {
        let primary = primaryArtist(artist)
        let cleaned = removeBracketedPreservingLeadingStagePrefix(primary).trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return [] }
        var results: [String] = []
        if cleaned != primary, !hasLeadingStagePrefix(primary) {
            results.append(cleaned)
        }
        for part in splitBilingualScripts(cleaned, preferCJKFirst: false, minGluedLatin: 2)
            where !part.isEmpty && part != cleaned && !results.contains(part) {
            results.append(part)
        }
        for alias in bracketAliases(primary) where !alias.isEmpty && alias != primary && !results.contains(alias) {
            results.append(alias)
        }
        let loweredPrimary = primary.lowercased()
        let loweredCleaned = cleaned.lowercased()
        if loweredCleaned == "whyte", !results.contains("?te") {
            results.append("?te")
        } else if loweredCleaned == "?te" || loweredCleaned == "？te"
            || loweredPrimary.contains("?te") || loweredPrimary.contains("？te") {
            if loweredCleaned != "?te", !results.contains("?te") {
                results.append("?te")
            }
            if !results.contains("Whyte") {
                results.append("Whyte")
            }
        }
        return results.filter { $0 != primary }
    }

    /// Converts Traditional Chinese characters to Simplified Chinese.
    /// Uses Apple's full ICU transform on macOS and a built-in pairing table
    /// on Linux so `LyrisKit` tests stay consistent across platforms.
    public static func toSimplified(_ text: String) -> String {
        guard text.contains(where: isHan) else { return text }
        #if os(macOS)
        if let converted = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) {
            return converted
        }
        #endif
        return mapCharacters(text, table: traditionalToSimplifiedMap)
    }

    /// Converts Simplified Chinese characters to Traditional Chinese.
    public static func toTraditional(_ text: String) -> String {
        guard text.contains(where: isHan) else { return text }
        #if os(macOS)
        if let converted = text.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) {
            return converted
        }
        #endif
        return mapCharacters(text, table: simplifiedToTraditionalMap)
    }

    /// Returns the opposite Chinese script form when `text` contains Han
    /// characters that differ between Simplified and Traditional (e.g.
    /// "被風吹過的夏天" -> "被风吹过的夏天", "行走的鱼" -> "行走的魚").
    /// Returns nil for non-Chinese text or characters identical in both scripts.
    public static func scriptVariant(_ text: String) -> String? {
        guard text.contains(where: isHan) else { return nil }
        let simplified = toSimplified(text)
        if simplified != text { return simplified }
        let traditional = toTraditional(text)
        if traditional != text { return traditional }
        return nil
    }

    private static func splitBilingualScripts(
        _ cleaned: String,
        preferCJKFirst: Bool,
        minGluedLatin: Int
    ) -> [String] {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/-·•|—–?？"))
        var cjkParts: [String] = []
        var latinParts: [String] = []
        var current = ""
        var currentIsCJK: Bool?
        var firstScriptIsCJK: Bool?
        var sawBoundarySeparator = false
        var previousWasSeparator = false

        func flush() {
            let trimmed = current.trimmingCharacters(in: trimSet)
            defer { current = "" }
            guard !trimmed.isEmpty, let isCJKPart = currentIsCJK else { return }
            if isCJKPart {
                cjkParts.append(trimmed)
            } else {
                latinParts.append(trimmed)
            }
        }

        for character in cleaned {
            if isCJK(character) {
                if currentIsCJK == false {
                    if previousWasSeparator { sawBoundarySeparator = true }
                    flush()
                }
                currentIsCJK = true
                if firstScriptIsCJK == nil { firstScriptIsCJK = true }
                current.append(character)
                previousWasSeparator = false
            } else if isLatinLetter(character) {
                if currentIsCJK == true {
                    if previousWasSeparator { sawBoundarySeparator = true }
                    flush()
                }
                currentIsCJK = false
                if firstScriptIsCJK == nil { firstScriptIsCJK = false }
                current.append(character)
                previousWasSeparator = false
            } else {
                previousWasSeparator = character.isWhitespace || "/-·•|—–".contains(character)
                current.append(character)
            }
        }
        flush()

        let cjk = cjkParts.joined(separator: " ").trimmingCharacters(in: trimSet)
        let latin = latinParts.joined(separator: " ").trimmingCharacters(in: trimSet)
        let cjkCount = cjk.filter(isCJK).count
        let latinCount = latin.filter(isLatinLetter).count
        let minLatin = sawBoundarySeparator ? 2 : minGluedLatin
        guard cjkCount >= 2, latinCount >= minLatin else { return [] }

        if preferCJKFirst || firstScriptIsCJK == true {
            return [cjk, latin]
        }
        return [latin, cjk]
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x41...0x5A).contains(scalar.value)
                || (0x61...0x7A).contains(scalar.value)
                || (0x00C0...0x024F).contains(scalar.value)
        }
    }

    private static func isHan(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
                return true
            default:
                return false
            }
        }
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D,
                 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF,
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
                return true
            default:
                return false
            }
        }
    }

    /// Paired fallback characters for Linux environments without Apple's ICU
    /// Traditional-Simplified transform.
    static let fallbackTraditionalCharacters = Array(
        "這個們來時說會對為過還愛與見無麼給讓從開關點長頭問題實發現樣經當應東車門書馬魚鳥電話學習認識記憶夢聲聽歡陽風飛雲淚戀幾邊離誰隨難處熱寫張臉嗎歲語覺親紅靜戲傷憂請讀錯號懷變遠勝負輕謝萬傑倫潔瑩樂廣盧蓮楊灑鹽別髮孫蕭亞軒劉陳黃鄧聖韋禮蘇綠國榮華鋒謙呂棟樑極雙棲動隱該謊轉視劇傳場帶獨遺溫願終結純墜麵粵斷韓詠壞飄線爭師暉將賴沒揚澤濱團兒興蘭絲爾瑪寶藍顏韻詩詞畫樓煙燈殘舊鐵鋼銀鏡鐘閃陰際霧響頁頃類養餘驚體鬧鬱鮮麗麥齊齒龍龜島嶼峽歸"
    )
    static let fallbackSimplifiedCharacters = Array(
        "这个们来时说会对为过还爱与见无么给让从开关点长头问题实发现样经当应东车门书马鱼鸟电话学习认识记忆梦声听欢阳风飞云泪恋几边离谁随难处热写张脸吗岁语觉亲红静戏伤忧请读错号怀变远胜负轻谢万杰伦洁莹乐广卢莲杨洒盐别发孙萧亚轩刘陈黄邓圣韦礼苏绿国荣华锋谦吕栋梁极双栖动隐该谎转视剧传场带独遗温愿终结纯坠面粤断韩咏坏飘线争师晖将赖没扬泽滨团儿兴兰丝尔玛宝蓝颜韵诗词画楼烟灯残旧铁钢银镜钟闪阴际雾响页顷类养余惊体闹郁鲜丽麦齐齿龙龟岛屿峡归"
    )

    private static let traditionalToSimplifiedMap: [Character: Character] = Dictionary(
        zip(fallbackTraditionalCharacters, fallbackSimplifiedCharacters),
        uniquingKeysWith: { first, _ in first }
    )

    private static let simplifiedToTraditionalMap: [Character: Character] = Dictionary(
        zip(fallbackSimplifiedCharacters, fallbackTraditionalCharacters),
        uniquingKeysWith: { first, _ in first }
    )

    private static func mapCharacters(_ text: String, table: [Character: Character]) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            result.append(table[character] ?? character)
        }
        return result
    }

    /// The primary artist when the player joins several with commas, semicolons, "/" or "&".
    public static func primaryArtist(_ artist: String) -> String {
        artistCredits(artist).first ?? artist.trimmingCharacters(in: invisibleTrimSet)
    }

    /// The complete credit plus individual collaborators and their aliases.
    public static func artistCollaborators(_ artist: String) -> [String] {
        let trimmed = artist.trimmingCharacters(in: invisibleTrimSet)
        let pieces = artistCredits(trimmed)
        guard pieces.count > 1, let primary = pieces.first else { return [] }

        var results: [String] = []
        var seen: Set<String> = [primary.lowercased()]
        func add(_ value: String) {
            let stripped = removeAnnotationBrackets(value).trimmingCharacters(in: invisibleTrimSet)
            guard !stripped.isEmpty, seen.insert(stripped.lowercased()).inserted else { return }
            results.append(stripped)
        }

        add(trimmed)
        for piece in pieces {
            add(piece)
            for variant in artistVariants(piece) {
                add(variant)
            }
        }
        return results
    }

    /// Expands compact multi-artist delimiters (`古巨基&吕爵安`, `金莎/林俊杰`,
    /// `VaVa毛衍七 (VAVA)/Aaron Gordon`, `JISOO/ZAYN`, `周杰伦,张惠妹`) while
    /// keeping stylized single-act names (`R&B`, `HUNTR/X`, `K/DA`, `AC/DC`,
    /// `10,000 Maniacs`) intact.
    private static func normalizeCompactArtistSeparators(_ text: String) -> String {
        guard text.contains(where: { "&＆/／,".contains($0) }) else { return text }
        let chars = Array(text)
        let closingBrackets: Set<Character> = [")", "]", "）", "】", "}"]
        let boundaryChars: Set<Character> = [" ", "\t", ",", "，", ";", "；", "&", "＆", "/", "／", "、"]
        var out = ""
        out.reserveCapacity(text.count + 4)

        func sideLetterInfo(from start: Int, step: Int) -> (letters: Int, hasCJK: Bool) {
            var idx = start
            var letters = 0
            var sawCJK = false
            while idx >= 0, idx < chars.count, !boundaryChars.contains(chars[idx]) {
                let c = chars[idx]
                if isCJK(c) {
                    sawCJK = true
                    letters += 1
                } else if c.isLetter {
                    letters += 1
                }
                idx += step
            }
            return (letters, sawCJK)
        }

        for index in chars.indices {
            let ch = chars[index]
            let leftSpace = index > 0 && chars[index - 1].isWhitespace
            let rightSpace = index + 1 < chars.count && chars[index + 1].isWhitespace

            if ch == "&" || ch == "＆", !leftSpace, !rightSpace {
                let leftCJK = index > 0 && isCJK(chars[index - 1])
                let rightCJK = index + 1 < chars.count && isCJK(chars[index + 1])
                if leftCJK || rightCJK {
                    out.append(" & ")
                    continue
                }
            } else if ch == "/" || ch == "／", !leftSpace, !rightSpace, index > 0, index + 1 < chars.count {
                let leftInfo = sideLetterInfo(from: index - 1, step: -1)
                let rightInfo = sideLetterInfo(from: index + 1, step: 1)
                let leftClosedBracket = closingBrackets.contains(chars[index - 1]) && leftInfo.letters >= 2
                if leftInfo.hasCJK || rightInfo.hasCJK || leftClosedBracket
                    || (leftInfo.letters >= 3 && rightInfo.letters >= 3) {
                    out.append(" / ")
                    continue
                }
            } else if ch == ",", !rightSpace, index > 0, index + 1 < chars.count {
                let bothDigits = chars[index - 1].isWholeNumber && chars[index + 1].isWholeNumber
                if !bothDigits {
                    out.append(", ")
                    continue
                }
            }
            out.append(ch)
        }
        return out
    }

    /// What each top-level bracket pair holds, in order.
    private static func bracketedParts(_ text: String) -> [String] {
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        var parts: [String] = []
        var current = ""
        var closers: [Character] = []
        for character in text {
            if let pair = pairs.first(where: { $0.0 == character }) {
                if !closers.isEmpty { current.append(character) }
                closers.append(pair.1)
                continue
            }
            guard !closers.isEmpty else { continue }
            if character == closers.last {
                closers.removeLast()
                if closers.isEmpty {
                    parts.append(current)
                    current = ""
                } else {
                    current.append(character)
                }
                continue
            }
            current.append(character)
        }
        return parts
    }

    /// True when `text` starts with a short stylized stage-name prefix glued
    /// directly onto the rest of the name, such as `(N)Nova` or `(G)I-DLE`.
    /// Trailing bilingual brackets like `Uu(林雨)` return false.
    private static func hasLeadingStagePrefix(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: invisibleTrimSet)
        let chars = Array(trimmed)
        guard chars.count >= 4, chars[0] == "(" || chars[0] == "[" else { return false }
        let closer: Character = chars[0] == "(" ? ")" : "]"
        guard let closeIdx = chars.firstIndex(of: closer), closeIdx > 1, closeIdx + 1 < chars.count else {
            return false
        }
        let inner = chars[1..<closeIdx]
        guard (1...3).contains(inner.count),
              inner.allSatisfy({ $0.isLetter || $0.isNumber }),
              !chars[closeIdx + 1].isWhitespace else {
            return false
        }
        let innerHasCJK = inner.contains(where: isCJK)
        let afterHasCJK = chars[(closeIdx + 1)...].contains(where: isCJK)
        return innerHasCJK == afterHasCJK
    }

    /// Removes parenthetical annotations while keeping a leading stylized stage
    /// prefix like `(N)Nova` or `(G)I-DLE` intact so `(N)Nova` never collapses
    /// to `Nova`. Used only by non-legacy `comparisonKey` and `artistVariants`;
    /// frozen `matchKey` continues to call `removeBracketed`.
    private static func removeBracketedPreservingLeadingStagePrefix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: invisibleTrimSet)
        guard hasLeadingStagePrefix(trimmed) else { return removeBracketed(text) }
        let chars = Array(trimmed)
        let closer: Character = chars[0] == "(" ? ")" : "]"
        guard let closeIdx = chars.firstIndex(of: closer), closeIdx + 1 < chars.count else {
            return removeBracketed(text)
        }
        let prefix = String(chars[1..<closeIdx])
        let remainder = removeBracketed(String(chars[(closeIdx + 1)...]))
        return prefix + remainder
    }

    private static func removeBracketed(_ text: String) -> String {
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        var output = ""
        var depth = 0
        var closers: [Character] = []
        for character in text {
            if let pair = pairs.first(where: { $0.0 == character }) {
                depth += 1
                closers.append(pair.1)
                continue
            }
            if depth > 0 {
                if character == closers.last {
                    depth -= 1
                    closers.removeLast()
                }
                continue
            }
            output.append(character)
        }
        return output
    }

    /// The suffix rule `matchKey` has always used: one " - " part with an
    /// English version word.
    private static func removeLegacyVersionSuffix(_ text: String) -> String {
        guard let range = text.range(of: " - ", options: .backwards) else { return text }
        let suffix = text[range.upperBound...].lowercased()
        if legacyVersionKeywords.contains(where: { suffix.contains($0) }) {
            return String(text[..<range.lowerBound])
        }
        return text
    }

    private static let wrapMarks: Set<Character> = ["-", "–", "—", "~", "〜", "～"]

    private static func peelWrappedSuffix(_ text: String) -> (prefix: String, inner: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, wrapMarks.contains(last) else { return nil }
        let body = trimmed.dropLast()
        var open: Substring.Index?
        var index = body.endIndex
        while index > body.startIndex {
            index = body.index(before: index)
            guard wrapMarks.contains(body[index]) else { continue }
            let startsWord = index == body.startIndex
                || body[body.index(before: index)].isWhitespace
                || isCJK(body[body.index(before: index)])
                || (body[index] != "-" && body[index] != "–" && body[index] != "—")
            if startsWord {
                open = index
                break
            }
        }
        guard let open, open > body.startIndex else { return nil }
        let inner = String(body[body.index(after: open)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(body[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty, !prefix.isEmpty else { return nil }
        return (prefix, inner)
    }

    /// A version note wrapped in dashes or tildes at the end, the way
    /// Japanese releases write it: "Nirvana -Shangri-la edit-" -> "Nirvana",
    /// "夜に駆ける ～Acoustic ver.～" -> "夜に駆ける". The opening mark has to
    /// start a word, so the hyphen inside "Shangri-la" is not taken for it.
    private static func removeWrappedVersionSuffix(_ text: String) -> String {
        guard let peeled = peelWrappedSuffix(text),
              containsVersionWord(peeled.inner.lowercased()) else {
            return text
        }
        return peeled.prefix
    }

    private static func removeVersionSuffix(_ text: String) -> String {
        let dashes = [" - ", " — ", " – ", " -", " —", " –"]
        var current = removeWrappedVersionSuffix(text)
        while true {
            var matchedRange: Range<String.Index>?
            for dash in dashes {
                if let range = current.range(of: dash, options: .backwards) {
                    if matchedRange == nil || range.lowerBound > matchedRange!.lowerBound {
                        matchedRange = range
                    }
                }
            }
            guard let range = matchedRange else { break }
            let suffix = current[range.upperBound...].lowercased()
            if containsVersionWord(suffix) {
                current = String(current[..<range.lowerBound])
            } else {
                break
            }
        }
        return current
    }

    private static func removeAnnotationBrackets(_ text: String) -> String {
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        let chars = Array(text)
        var output = ""
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if let pair = pairs.first(where: { $0.0 == ch }) {
                var depth = 1
                var closers: [Character] = [pair.1]
                var cursor = index + 1
                while cursor < chars.count, depth > 0 {
                    let current = chars[cursor]
                    if let nested = pairs.first(where: { $0.0 == current }) {
                        depth += 1
                        closers.append(nested.1)
                    } else if current == closers.last {
                        depth -= 1
                        closers.removeLast()
                    }
                    cursor += 1
                }
                if depth == 0,
                   ch == "(",
                   index > 0, isLatinLetter(chars[index - 1]),
                   cursor < chars.count, isLatinLetter(chars[cursor]) {
                    let inner = chars[(index + 1)..<(cursor - 1)]
                    if (1...3).contains(inner.count), inner.allSatisfy(isLatinLetter) {
                        output.append(contentsOf: chars[index..<cursor])
                        index = cursor
                        continue
                    }
                }
                index = depth == 0 ? cursor : chars.count
                continue
            }
            output.append(ch)
            index += 1
        }
        return output
    }

    private static func unwrapOuterBrackets(_ text: String) -> String {
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        var current = text.trimmingCharacters(in: invisibleTrimSet)
        while let first = current.first,
              let last = current.last,
              pairs.contains(where: { $0.0 == first && $0.1 == last }),
              current.count >= 2 {
            current = String(current.dropFirst().dropLast()).trimmingCharacters(in: invisibleTrimSet)
        }
        return current
    }

    private static func unwrappedMidWordParentheses(_ text: String) -> String? {
        guard text.contains("("), text.contains(")") else { return nil }
        let chars = Array(text)
        var output = ""
        var changed = false
        var index = 0
        while index < chars.count {
            if chars[index] == "(",
               index > 0, isLatinLetter(chars[index - 1]),
               let closeOffset = chars[(index + 1)...].firstIndex(of: ")"),
               closeOffset + 1 < chars.count, isLatinLetter(chars[closeOffset + 1]) {
                let inner = chars[(index + 1)..<closeOffset]
                if (1...3).contains(inner.count), inner.allSatisfy(isLatinLetter) {
                    output.append(contentsOf: inner)
                    index = closeOffset + 1
                    changed = true
                    continue
                }
            }
            output.append(chars[index])
            index += 1
        }
        return changed ? output : nil
    }

    private static func strippedTrailingHashtag(_ text: String) -> String? {
        guard let hashIndex = text.lastIndex(of: "#"), hashIndex > text.startIndex else { return nil }
        let beforeHash = text.index(before: hashIndex)
        guard text[beforeHash].isWhitespace else { return nil }
        let tag = text[text.index(after: hashIndex)...]
        guard tag.count >= 2, !tag.contains(where: \.isWhitespace) else { return nil }
        let prefix = String(text[..<beforeHash]).trimmingCharacters(in: invisibleTrimSet)
        return prefix.isEmpty ? nil : prefix
    }

    private static func removeLegacyFeaturing(_ text: String) -> String {
        for marker in [" feat. ", " feat ", " ft. ", " featuring "] {
            if let range = text.range(of: marker, options: .caseInsensitive) {
                return String(text[..<range.lowerBound])
            }
        }
        return text
    }

    private static func removeFeaturing(_ text: String) -> String {
        for marker in [" feat. ", " feat.", " feat ", " ft. ", " ft.", " featuring "] {
            if let range = text.range(of: marker, options: .caseInsensitive) {
                return String(text[..<range.lowerBound])
            }
        }
        return text
    }
}
