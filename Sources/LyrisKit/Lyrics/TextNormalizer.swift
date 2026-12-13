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
        // Common Chinese soundtrack / live / edition subtitles after " - "
        "電影", "电影", "電視劇", "电视剧", "偶像劇", "偶像剧", "網劇", "网剧",
        "動畫", "动画", "動漫", "动漫", "主題曲", "主题曲", "片尾曲", "片頭曲",
        "片头曲", "插曲", "宣傳曲", "宣传曲", "推廣曲", "推广曲", "概念曲",
        "原聲帶", "原声带", "現場", "现场", "伴奏", "純音樂", "纯音乐",
        "獨唱", "独唱", "合唱版", "完整版", "重製", "重制",
        "電視版", "电视版", "電影版", "电影版", "國語版", "国语版",
        "粵語版", "粤语版", "日文版", "英文版",
    ]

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
        value = removeBracketed(value)
        value = legacy ? removeLegacyVersionSuffix(value) : removeVersionSuffix(value)
        value = removeFeaturing(value)
        let scalars = value.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        let key = String(String.UnicodeScalarView(scalars))
        // Titles made only of punctuation or symbols still need a key.
        return key.isEmpty ? text.lowercased() : key
    }

    /// Script-normalized key for matching across sources that mix Simplified
    /// and Traditional Chinese (e.g. "被風吹過的夏天" vs "被风吹过的夏天").
    public static func comparisonKey(_ text: String) -> String {
        key(toSimplified(text), legacy: false)
    }

    /// The title without "(Remastered 2011)", " - Live", " - 電影主題曲" or
    /// "feat." parts, keeping the original spelling for search queries.
    public static func primaryTitle(_ title: String) -> String {
        let cleaned = removeFeaturing(removeVersionSuffix(removeBracketed(title)))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title : cleaned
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
        return ["feat", "ft.", "with ", "prod", "from "].contains { lowered.hasPrefix($0) }
    }

    private static func containsVersionWord(_ lowered: String) -> Bool {
        if versionKeywords.contains(where: { lowered.contains($0) }) { return true }
        // "ver." on its own; not the "ver" in "forever" or "river".
        return lowered.split(whereSeparator: { !$0.isLetter }).contains("ver")
    }

    /// Splits a bilingual CJK + Latin artist name (e.g. "TANK 吕建忠" ->
    /// ["TANK", "吕建忠"], "JOLIN蔡依林" -> ["JOLIN", "蔡依林"],
    /// "周杰伦 Jay Chou" -> ["周杰伦", "Jay Chou"]) into script-pure variants
    /// so LRCLIB matches when it indexes only one script.
    /// Returns empty for single-script artist names.
    public static func artistVariants(_ artist: String) -> [String] {
        let cleaned = removeBracketed(primaryArtist(artist)).trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return [] }
        return splitBilingualScripts(cleaned, preferCJKFirst: false, minGluedLatin: 2)
            .filter { !$0.isEmpty && $0 != cleaned }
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
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/-·•|—–"))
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
        "這個們來時說會對為過還愛與見無麼給讓從開關點長頭問題實發現樣經當應東車門書馬魚鳥電話學習認識記憶夢聲聽歡陽風飛雲淚戀幾邊離誰隨難處熱寫張臉嗎歲語覺親紅靜戲傷憂請讀錯號懷變遠勝負輕謝萬傑倫潔瑩樂廣盧憶蓮楊灑鹽別髮孫蕭亞軒劉陳黃鄧聖韋禮蘇綠學國榮華鋒謙呂棟樑極雙棲動隱該謊轉視劇傳場帶獨遺溫願終結始純音樂"
    )
    static let fallbackSimplifiedCharacters = Array(
        "这个们来时说会对为过还爱与见无么给让从开关点长头问题实发现样经当应东车门书马鱼鸟电话学习认识记忆梦声听欢阳风飞云泪恋几边离谁随难处热写张脸吗岁语觉亲红静戏伤忧请读错号怀变远胜负轻谢万杰伦洁莹乐广卢忆莲杨洒盐别发孙萧亚轩刘陈黄邓圣韦礼苏绿学国荣华锋谦吕栋梁极双栖动隐该谎转视剧传场带独遗温愿终结始纯音乐"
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

    /// The primary artist when the player joins several with commas or "&".
    public static func primaryArtist(_ artist: String) -> String {
        let normalized = normalizeCJKAmpersand(artist)
        let separators = [", ", "，", " & ", " / ", " x ", " × ", "、", " feat. ", " ft. ", " featuring "]
        var result = normalized
        for separator in separators {
            if let range = result.range(of: separator, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Additional artist credits for multi-artist collaborations (the full
    /// collaboration string plus secondary co-artists and their bilingual
    /// variants), excluding `primaryArtist(artist)`. Empty for solo credits.
    public static func artistCollaborators(_ artist: String) -> [String] {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let primary = primaryArtist(trimmed)
        let normalized = normalizeCJKAmpersand(trimmed)
        guard normalized.caseInsensitiveCompare(primary) != .orderedSame,
              trimmed.caseInsensitiveCompare(primary) != .orderedSame else {
            return []
        }

        let separators = [" feat. ", " ft. ", " featuring ", ", ", "，", " & ", " / ", " x ", " × ", "、"]
        var pieces = [normalized]
        for separator in separators {
            pieces = pieces.flatMap { segment -> [String] in
                var parts: [String] = []
                var cursor = segment.startIndex
                while let range = segment.range(of: separator, options: .caseInsensitive, range: cursor..<segment.endIndex) {
                    parts.append(String(segment[cursor..<range.lowerBound]))
                    cursor = range.upperBound
                }
                parts.append(String(segment[cursor..<segment.endIndex]))
                return parts
            }
        }

        var results: [String] = []
        var seen: Set<String> = [primary.lowercased()]
        func add(_ value: String) {
            let clean = removeBracketed(value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { return }
            results.append(clean)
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

    /// Expands compact `A&B` to `A & B` only when at least one adjacent character
    /// is CJK (e.g. "古巨基&吕爵安"), leaving Latin tokens like "R&B" intact.
    private static func normalizeCJKAmpersand(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let chars = Array(text)
        var out = ""
        out.reserveCapacity(text.count + 2)
        for index in chars.indices {
            let ch = chars[index]
            if ch == "&" {
                let leftCJK = index > 0 && isCJK(chars[index - 1])
                let rightCJK = index + 1 < chars.count && isCJK(chars[index + 1])
                if (leftCJK || rightCJK),
                   !(index > 0 && chars[index - 1].isWhitespace),
                   !(index + 1 < chars.count && chars[index + 1].isWhitespace) {
                    out.append(" & ")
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

    /// A version note wrapped in dashes or tildes at the end, the way
    /// Japanese releases write it: "Nirvana -Shangri-la edit-" -> "Nirvana",
    /// "夜に駆ける ～Acoustic ver.～" -> "夜に駆ける". The opening mark has to
    /// start a word, so the hyphen inside "Shangri-la" is not taken for it.
    private static func removeWrappedVersionSuffix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last, wrapMarks.contains(last) else { return text }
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
        guard let open, open > body.startIndex else { return text }
        let inner = body[body.index(after: open)...]
        guard containsVersionWord(inner.lowercased()) else { return text }
        return String(body[..<open]).trimmingCharacters(in: .whitespaces)
    }

    private static func removeVersionSuffix(_ text: String) -> String {
        let dashes = [" - ", " — ", " – "]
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
            if versionKeywords.contains(where: { suffix.contains($0) }) {
                current = String(current[..<range.lowerBound])
            } else {
                break
            }
        }
        return current
    }

    private static func removeFeaturing(_ text: String) -> String {
        for marker in [" feat. ", " feat ", " ft. ", " featuring "] {
            if let range = text.range(of: marker, options: .caseInsensitive) {
                return String(text[..<range.lowerBound])
            }
        }
        return text
    }
}
