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

    private static let chapterWordNumbers: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
        "eighteen", "nineteen", "twenty",
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth",
        "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth",
        "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth",
    ]

    private static let chapterHeads: Set<String> = [
        "part", "pt", "act", "scene", "vol", "volume", "chapter", "ch",
        "section", "sec", "disc", "disk", "cd", "side", "mov", "movement",
        "preludio", "prelude", "interlude", "book", "canto", "episode", "ep",
    ]

    private static let exactChapterCJK: Set<String> = [
        "上", "下", "中", "上篇", "下篇", "中篇", "前篇", "后篇",
        "上部", "下部", "中部", "前部", "后部",
        "上编", "下编", "中编", "前编", "后编",
        "上卷", "下卷", "中卷", "上集", "下集", "中集",
        "序章", "终章", "序幕", "终幕",
        "壹", "贰", "叁", "肆", "伍", "陆", "柒", "捌", "玖", "拾",
    ]

    private static func isRomanNumeral(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 7 else { return false }
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
        var total = 0
        var prev = 0
        for ch in token.reversed() {
            guard let v = values[ch] else { return false }
            if v < prev { total -= v } else { total += v; prev = v }
        }
        return (1...100).contains(total)
    }

    private static func isChapterIndexToken(_ token: String) -> Bool {
        if token.allSatisfy(\.isNumber) { return !token.isEmpty }
        if token.count == 1, token.allSatisfy(\.isLetter) { return true }
        if isRomanNumeral(token) { return true }
        if chapterWordNumbers.contains(token) { return true }
        // Ordinals such as `1st`, `2nd`, `3rd`, `4th`.
        if token.count >= 3,
           ["st", "nd", "rd", "th"].contains(where: { token.hasSuffix($0) }),
           token.dropLast(2).allSatisfy(\.isNumber) {
            return true
        }
        return false
    }

    private static func isChapterOrPartClause(_ value: String) -> Bool {
        let trimmed = toSimplified(value.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: invisibleTrimSet)
        guard !trimmed.isEmpty else { return false }
        if exactChapterCJK.contains(trimmed) { return true }
        if trimmed.hasPrefix("第"),
           ["章", "篇", "部", "回", "卷", "集", "幕", "乐章", "节"].contains(where: { trimmed.hasSuffix($0) }),
           trimmed.count <= 8 {
            return true
        }
        let tokens = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !tokens.isEmpty else { return false }
        if tokens.count == 1 {
            return ["intro", "outro", "prologue", "epilogue", "finale", "interlude"].contains(tokens[0])
        }
        if tokens.count == 2 {
            if chapterHeads.contains(tokens[0]), isChapterIndexToken(tokens[1]) { return true }
            if chapterWordNumbers.contains(tokens[0]),
               ["part", "act", "scene", "chapter", "movement", "mov", "section", "book", "disc", "side"].contains(tokens[1]) {
                return true
            }
            if ["opening", "end", "closing"].contains(tokens[0]),
               ["credits", "theme", "title"].contains(tokens[1]) {
                return true
            }
        }
        if tokens.count == 3, chapterHeads.contains(tokens[0]), isChapterIndexToken(tokens[1]) {
            return true
        }
        return false
    }

    /// True when a clause either is a chapter/part designator or starts with
    /// an explicit chapter/part prefix (e.g. `Part 1 Acoustic Version`,
    /// `Chapter 1: Spring`, `Part 1 - Remastered 2019`, `Act 1, Scene 2`).
    private static func hasLeadingChapterOrPart(_ value: String) -> Bool {
        if isChapterOrPartClause(value) { return true }
        let trimmed = toSimplified(value.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: invisibleTrimSet)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("第"),
           ["章", "篇", "部", "回", "卷", "集", "幕", "乐章", "节"].contains(where: { trimmed.contains($0) }) {
            return true
        }
        let tokens = trimmed.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard tokens.count >= 2 else { return false }
        if chapterHeads.contains(tokens[0]), isChapterIndexToken(tokens[1]) { return true }
        if chapterWordNumbers.contains(tokens[0]),
           ["part", "act", "scene", "chapter", "movement", "mov", "section"].contains(tokens[1]) {
            return true
        }
        return false
    }

    private static func isCreditQualifier(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if lowered.isEmpty || lowered.allSatisfy(\.isNumber) { return true }
        if isChapterOrPartClause(value) { return true }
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
        // Strip guest clauses and recording qualifiers inside artist brackets
        // while keeping performer disambiguators like `Orchestra (London, feat. Moss)`
        // or `乐团（上海，feat. 林）` intact.
        for note in bracketedParts(artist) {
            let listed = annotatedGuests(note)
            guard !listed.isEmpty else { continue }
            guests += listed
            let cleaned = stripGuestClausesForManualVerification("(\(note))")
            let keptDisambiguators: [String]
            if cleaned.hasPrefix("("), cleaned.hasSuffix(")") {
                let inner = String(cleaned.dropFirst().dropLast())
                keptDisambiguators = inner.components(separatedBy: ", ")
                    .map { $0.trimmingCharacters(in: invisibleTrimSet) }
                    .filter { !$0.isEmpty && !isCreditQualifier($0) }
            } else {
                keptDisambiguators = []
            }
            for (open, close) in [("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}")] {
                let target = open + note + close
                guard base.contains(target) else { continue }
                let replacement = keptDisambiguators.isEmpty
                    ? " "
                    : open + keptDisambiguators.joined(separator: " ") + close
                base = base.replacingOccurrences(of: target, with: replacement)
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

    /// Keep distinct parenthetical names available to strict cover matching
    /// before the ordinary search path de-duplicates on comparisonKey.
    private static func rawRecordingCreditNames(title: String, artist: String) -> [String] {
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
        return names
    }

    private static func recordingCredits(title: String, artist: String) -> (names: [String], keys: [String]) {
        let names = rawRecordingCreditNames(title: title, artist: artist)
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

    /// Remove exact matches first, even when the catalogue reversed the billing.
    /// Each remaining explicit guest needs a distinct possible cross-script
    /// translation on the other side (e.g. `Jon Hopkins` ↔ `乔恩・霍普金斯`),
    /// while same-script substitutions (`Pine` vs `Moss`, `Анна` vs `Ирина`)
    /// and non-Latin cross-swaps (`Жан, 张三` vs `Иван, 李四`) are rejected.
    /// Also supports title-only guest comparison when both artist fields are empty.
    public static func hasConflictingAliasGuests(
        title lhsTitle: String, artist lhsArtist: String,
        otherTitle rhsTitle: String, otherArtist rhsArtist: String
    ) -> Bool {
        let lhsArtistEmpty = lhsArtist.trimmingCharacters(in: invisibleTrimSet).isEmpty
        let rhsArtistEmpty = rhsArtist.trimmingCharacters(in: invisibleTrimSet).isEmpty
        let wanted = recordingCreditKeys(title: lhsTitle, artist: lhsArtist)
        let found = recordingCreditKeys(title: rhsTitle, artist: rhsArtist)
        let missing: Set<String>
        let added: Set<String>
        if lhsArtistEmpty || rhsArtistEmpty {
            let lhsDrop = lhsArtistEmpty ? 0 : (!wanted.isEmpty && found.contains(wanted[0]) ? 0 : 1)
            let rhsDrop = rhsArtistEmpty ? 0 : (!found.isEmpty && wanted.contains(found[0]) ? 0 : 1)
            let wantedGuests = Set(wanted.dropFirst(lhsDrop))
            let foundGuests = Set(found.dropFirst(rhsDrop))
            guard !wantedGuests.isEmpty, !foundGuests.isEmpty else { return false }
            missing = wantedGuests.subtracting(foundGuests)
            added = foundGuests.subtracting(wantedGuests)
        } else {
            guard wanted.count > 1, found.count > 1 else { return false }
            let sharedLead = found.contains(wanted[0]) || wanted.contains(found[0])
            missing = Set(wanted.dropFirst(sharedLead ? 0 : 1)).subtracting(found)
            added = Set(found.dropFirst(sharedLead ? 0 : 1)).subtracting(wanted)
        }
        guard !missing.isEmpty, !added.isEmpty else { return false }

        let missingNonLatin = missing.reduce(into: Set<ScriptFamily>()) { acc, item in
            acc.formUnion(scriptFamilies(in: item))
        }.subtracting([.latin])
        let addedNonLatin = added.reduce(into: Set<ScriptFamily>()) { acc, item in
            acc.formUnion(scriptFamilies(in: item))
        }.subtracting([.latin])
        let sharedNonLatin = missingNonLatin.intersection(addedNonLatin)

        let (guests, partners) = missing.count <= added.count ? (missing, added) : (added, missing)
        var paired: [String: String] = [:]
        func assign(_ guest: String, visited: inout Set<String>) -> Bool {
            let guestScripts = scriptFamilies(in: guest)
            for partner in partners {
                guard !visited.contains(partner),
                      !(guest.utf8.allSatisfy({ $0 < 128 }) && partner.utf8.allSatisfy({ $0 < 128 })),
                      !hasConflictingSameScriptArtists(wanted: guest, found: partner) else { continue }
                // When both sides already carry unmatched guests in the same
                // non-Latin script(s) (e.g. Cyrillic+Han vs Cyrillic+Han), only
                // Latin <-> non-Latin translations may pair across scripts;
                // never treat Cyrillic <-> Han as a cross-swap translation.
                if !sharedNonLatin.isEmpty {
                    let partnerScripts = scriptFamilies(in: partner)
                    let involvesLatin = guestScripts.contains(.latin) || partnerScripts.contains(.latin)
                    if !involvesLatin { continue }
                }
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

    private enum ScriptFamily: Hashable {
        case latin, han, kana, hangul, cyrillic, greek, arabic, thai, hebrew, devanagari
        case other(UInt32)
    }

    private static func scriptFamilies(in text: String) -> Set<ScriptFamily> {
        var scripts: Set<ScriptFamily> = []
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
                || (0x00C0...0x024F).contains(v) || (0x1E00...0x1EFF).contains(v) {
                scripts.insert(.latin)
            } else if isHan(Character(scalar)) {
                scripts.insert(.han)
            } else if (0x3041...0x3096).contains(v) || (0x30A1...0x30FA).contains(v)
                        || (0x31F0...0x31FF).contains(v) || (0xFF66...0xFF9D).contains(v) {
                scripts.insert(.kana)
            } else if (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v)
                        || (0xAC00...0xD7AF).contains(v) {
                scripts.insert(.hangul)
            } else if (0x0400...0x052F).contains(v) || (0x2DE0...0x2DFF).contains(v)
                        || (0xA640...0xA69F).contains(v) {
                scripts.insert(.cyrillic)
            } else if (0x0370...0x03FF).contains(v) || (0x1F00...0x1FFF).contains(v) {
                scripts.insert(.greek)
            } else if (0x0600...0x06FF).contains(v) || (0x0750...0x077F).contains(v)
                        || (0x08A0...0x08FF).contains(v) || (0xFB50...0xFDFF).contains(v)
                        || (0xFE70...0xFEFF).contains(v) {
                scripts.insert(.arabic)
            } else if (0x0E00...0x0E7F).contains(v) {
                scripts.insert(.thai)
            } else if (0x0590...0x05FF).contains(v) {
                scripts.insert(.hebrew)
            } else if (0x0900...0x097F).contains(v) {
                scripts.insert(.devanagari)
            } else if Character(scalar).isLetter {
                scripts.insert(.other(v >> 7))
            }
        }
        return scripts
    }

    static func hasConflictingSameScriptArtists(wanted: String, found: String) -> Bool {
        let wantedSimp = toSimplified(wanted).lowercased()
        let foundSimp = toSimplified(found).lowercased()
        let genericCredits = ["群星", "合辑", "原声", "影视", "various", "soundtrack", "original cast", "unknown"]
        if genericCredits.contains(where: { wantedSimp.contains($0) || foundSimp.contains($0) }) {
            return false
        }
        if wanted.contains("?") || wanted.contains("？") || found.contains("?") || found.contains("？") {
            return false
        }
        let wantedScripts = scriptFamilies(in: wantedSimp)
        let foundScripts = scriptFamilies(in: foundSimp)
        guard !wantedScripts.isEmpty, !foundScripts.isEmpty else {
            return isPlainLatinArtist(wanted) && isPlainLatinArtist(found)
        }
        let shared = wantedScripts.intersection(foundScripts)
        guard !shared.isEmpty else { return false }
        // Require a minimal length only for pure-Latin names so short Latin
        // abbreviations don't over-trigger while all accented/non-Latin scripts
        // (Cyrillic, Arabic, Thai, Greek, Hangul, Kana, Han, accented Latin)
        // conflict cleanly when sharing a script.
        if shared == [.latin], wantedScripts == [.latin], foundScripts == [.latin] {
            let wKey = comparisonKey(primaryArtist(wanted))
            let fKey = comparisonKey(primaryArtist(found))
            return (wKey.count >= 3 || (!wKey.isEmpty && wKey.allSatisfy(\.isNumber)))
                && (fKey.count >= 3 || (!fKey.isEmpty && fKey.allSatisfy(\.isNumber)))
        }
        return true
    }

    private static func isPlainLatinArtist(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("?"),
              !trimmed.contains("？"),
              trimmed.unicodeScalars.allSatisfy(\.isASCII) else {
            return false
        }
        let key = comparisonKey(primaryArtist(trimmed))
        return key.count >= 3 || (!key.isEmpty && key.allSatisfy(\.isNumber))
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

    /// Historical modes are only used for proving the origin of older manual files.
    enum AngleBracketMode {
        case none, shortLegacy, extendedLegacy, singleClause, current

        var usesOriginalCreditRules: Bool {
            self == .none || self == .shortLegacy || self == .extendedLegacy
        }
    }

    private static let tieInMarkers = [
        "主題歌", "主题歌", "挿入歌", "插入歌", "テーマ曲", "テーマソング",
        "エンディング", "オープニング", "イメージソング", "タイアップ",
    ]

    /// Do not let a credit swallow the next edition, or split a work name
    /// such as `from 「One / Karaoke / Two」` into separate edition clauses.
    static func recordingClauses(
        _ text: String, mode: AngleBracketMode, instrumental: Bool = false
    ) -> [String] {
        let spaces = CharacterSet.whitespacesAndNewlines
        guard mode == .current else {
            let separators = instrumental ? ",;，；/／" : ",;，；"
            return text.split(whereSeparator: { separators.contains($0) })
                .map { String($0).trimmingCharacters(in: spaces) }.filter { !$0.isEmpty }
        }

        let quotes: [Character: Character] = ["「": "」", "『": "』", "“": "”", "《": "》", "\"": "\""]
        var closer: Character?
        var field = ""
        var parts: [String] = []
        func appendField() {
            let trimmed = field.trimmingCharacters(in: spaces)
            if !trimmed.isEmpty { parts.append(trimmed) }
            field = ""
        }
        for i in text.indices {
            let c = text[i]
            if let close = closer {
                if c == close {
                    closer = nil
                } else if instrumental {
                    // A venue called 「Karaoke Club」 is not a backing track.
                    continue
                }
            } else if let end = quotes[c] {
                closer = end
            } else if ",;，；".contains(c) {
                appendField()
                continue
            } else if "/／".contains(c) {
                if field.trimmingCharacters(in: spaces).lowercased() == "w" {
                    field = "w/" // A billing abbreviation, not a separator.
                    continue
                }
                if instrumental || isCreditOrSourceClause(field) || isChapterOrPartClause(field) {
                    appendField()
                    continue
                }
            } else if "-–—".contains(c), field.last?.isWhitespace == true,
                      text.index(after: i) < text.endIndex, text[text.index(after: i)].isWhitespace,
                      instrumental || isCreditOrSourceClause(field) || isChapterOrPartClause(field) {
                // Keep plain producer and venue labels such as "Pine - Remix",
                // while separating chapters like "Part 1 - Remastered 2019".
                appendField()
                continue
            } else if (c.isWhitespace || c == "・"),
                      tieInMarkers.contains(where: field.hasSuffix) ||
                      (field.last.map { "」』”》".contains($0) } == true && isCreditOrSourceClause(field)) {
                // A new version after a media role, as in 主題歌・カラオケ.
                appendField()
                continue
            }
            field.append(c)
        }
        appendField()
        var splitParts: [String] = []
        splitParts.reserveCapacity(parts.count)
        for clause in parts {
            // Split an embedded guest credit following an edition/location
            // inside the same clause (e.g. `Live in Paris feat. Pine` or
            // `Acoustic feat. Pine`) while preserving ordinary phrases like
            // `Live with Me` via `.suffix` rules.
            if let marker = creditMarker(in: clause, field: .suffix),
               marker.lowerBound > clause.startIndex {
                let prefix = String(clause[..<marker.lowerBound]).trimmingCharacters(in: spaces)
                let tail = String(clause[marker.lowerBound...]).trimmingCharacters(in: spaces)
                if !prefix.isEmpty { splitParts.append(prefix) }
                if !tail.isEmpty { splitParts.append(tail) }
            } else {
                splitParts.append(clause)
            }
        }
        return splitParts
    }

    /// True when a qualifier sub-clause describes a song's media origin/tie-in
    /// (e.g. `映画「カラオケに行こう」主題歌`, `from カラオケ行こう`, `配信番組…テーマ曲`)
    /// or a featured-artist / producer credit (`feat. カラオケ少年`, `prod. オフボーカルP`,
    /// `with カラオケ部`) rather than a recording version/edition.
    static func isCreditOrSourceClause(_ raw: String, mode: AngleBracketMode = .current) -> Bool {
        if mode.usesOriginalCreditRules {
            return ["feat.", "feat ", "ft.", "ft ", "featuring ", "with ", "prod.", "prod ", "from "]
                .contains { raw.hasPrefix($0) }
        }
        let normalized = raw.precomposedStringWithCompatibilityMapping
        let simplified = toSimplified(normalized)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !simplified.isEmpty else { return false }
        let prefixes = [
            "feat.", "feat ", "ft.", "ft ", "featuring ",
            "with ", "w/ ", "w/", "prod.", "prod ", "produced by ",
            "from ", "from:", "theme from ", "ost from ", "soundtrack from ",
            "inspired by ", "cv.", "cv ", "starring ",
        ]
        if prefixes.contains(where: { simplified.hasPrefix($0) }) { return true }
        if mode == .current,
           ["live at ", "live in ", "live from ", "instrumental from ", "off vocal from ", "karaoke from "]
            .contains(where: simplified.hasPrefix) { return false }
        let tieInQuotes = ["「", "」", "『", "』"]
        if tieInQuotes.contains(where: { normalized.contains($0) }) { return true }
        if tieInMarkers.contains(where: { simplified.contains($0) }) { return true }
        if simplified.hasSuffix("より"), simplified.count > 2 { return true }
        return false
    }

    /// True when a qualifier segment explicitly marks an instrumental / karaoke /
    /// off-vocal backing-track edition (never matching tie-ins, credits, or
    /// unrelated derivatives like `Instrumentalist` / `KaraokeClub`).
    private static func isInstrumentalQualifierClause(_ raw: String, mode: AngleBracketMode) -> Bool {
        let nfkc = raw.precomposedStringWithCompatibilityMapping
        let simplified = toSimplified(nfkc)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !simplified.isEmpty else { return false }

        let subClauses = recordingClauses(simplified, mode: mode, instrumental: true)

        let separators = CharacterSet(charactersIn: "-‐‑‒–—―−_.・･\u{3000}")
            .union(.whitespacesAndNewlines)

        for clause in subClauses {
            if isCreditOrSourceClause(clause, mode: mode) { continue }
            var spaced = ""
            spaced.reserveCapacity(clause.count)
            var lastWasSpace = true
            for scalar in clause.unicodeScalars {
                if separators.contains(scalar) {
                    if !lastWasSpace {
                        spaced.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    spaced.unicodeScalars.append(scalar)
                    lastWasSpace = false
                }
            }
            spaced = spaced.trimmingCharacters(in: .whitespaces)
            guard !spaced.isEmpty else { continue }

            // Bounded ASCII / mixed backing-track markers.
            let asciiPhrases = [
                "off vocal", "backing track", "minus one",
                "no vocal", "no vocals", "without vocal", "without vocals",
                "卡拉ok",
            ]
            if asciiPhrases.contains(where: { containsBoundedPhrase($0, in: spaced) }) {
                return true
            }
            if containsASCIIWord("instrumental", in: spaced)
                || containsASCIIWord("inst", in: spaced)
                || containsASCIIWord("karaoke", in: spaced) {
                return true
            }
            if containsASCIIWord("offvocal", in: spaced) {
                return true
            }

            // Bounded Chinese / Japanese backing-track edition terms.
            let compact = spaced.replacingOccurrences(of: " ", with: "")
            if ["伴奏", "纯音乐", "伴奏版", "纯音乐版", "无人声", "去人声", "无人声版", "去人声版"]
                .contains(where: { compact == $0 || compact.hasPrefix($0) && compact.count <= $0.count + 4 }) {
                return true
            }

            // Peel known edition prefix/suffix modifiers and match exact core
            // katakana/Chinese backing-track nouns so verb/noun phrases like
            // `カラオケに行こう` or `カラオケ少年` never false-positive.
            var core = compact
            let joint = mode == .current ? ["ショート", "acoustic", "unplugged", "live"] : []
            let leadingMods = joint + ["オリジナル", "original", "tvsize", "tv", "short", "full", "纯", "純"]
            let trailingMods = joint + (mode == .current ? ["tvsize", "short"] : []) + [
                "version", "ver", "バージョン", "版", "音源", "トラック", "track",
                "mix", "edit", "size", "instrumental", "inst", "karaoke", "offvocal",
            ]
            var changed = true
            while changed {
                changed = false
                for prefix in leadingMods where core.hasPrefix(prefix) && core.count > prefix.count {
                    core.removeFirst(prefix.count)
                    changed = true
                }
                for suffix in trailingMods where core.hasSuffix(suffix) && core.count > suffix.count {
                    core.removeLast(suffix.count)
                    changed = true
                }
            }
            let exactJapaneseCores: Set<String> = [
                "カラオケ", "オフボーカル", "オフヴォーカル",
                "インストゥルメンタル", "インストルメンタル", "インスト",
                "伴奏", "纯音乐", "无人声", "去人声",
            ]
            if exactJapaneseCores.contains(core) { return true }
        }
        return false
    }

    private static func containsBoundedPhrase(_ phrase: String, in spaced: String) -> Bool {
        var searchStart = spaced.startIndex
        while let range = spaced.range(of: phrase, range: searchStart..<spaced.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == spaced.startIndex {
                beforeOK = true
            } else {
                let ch = spaced[spaced.index(before: range.lowerBound)]
                beforeOK = !(ch.isASCII && (ch.isLetter || ch.isNumber))
            }
            let afterOK: Bool
            if range.upperBound == spaced.endIndex {
                afterOK = true
            } else {
                let ch = spaced[range.upperBound]
                afterOK = !(ch.isASCII && (ch.isLetter || ch.isNumber))
            }
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    /// True when `title` explicitly marks an instrumental / backing-track
    /// edition (`伴奏`, `纯音乐`, `Off Vocal`, `Karaoke`, `Instrumental`),
    /// plus Japanese backing-track qualifiers (`カラオケ`, `オリジナルカラオケ`,
    /// `オフボーカル`, `オフヴォーカル`, `インストゥルメンタル`, `インストルメンタル`,
    /// `インスト`, compact `offvocal`, half-width `ｵﾌﾎﾞｰｶﾙ`, Unicode dashes/spaces)
    /// when they appear inside an explicit edition qualifier segment (excluding
    /// media tie-ins, work titles, and featured-artist / producer credits).
    public static func hasInstrumentalMarker(_ title: String) -> Bool {
        hasInstrumentalMarker(title, angleMode: .current)
    }

    static func hasInstrumentalMarker(_ title: String, angleMode: AngleBracketMode) -> Bool {
        // Older writers scanned entire titles, including guest and movie names.
        // Preserve those mistaken keys only when locating a confirmed old file.
        if angleMode.usesOriginalCreditRules {
            if hasOriginalMarker(toSimplified(title).lowercased()) { return true }
            guard angleMode == .extendedLegacy else { return false }
            return qualifierSegments(of: title, angleMode: angleMode).contains { part in
                let folded = toSimplified(part).folding(
                    options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
                ).lowercased()
                return ["カラオケ", "オフボーカル", "インストゥルメンタル"].contains(where: folded.contains)
                    || containsASCIIWord("offvocal", in: folded)
            }
        }
        for rawSegment in qualifierSegments(of: title, angleMode: angleMode) {
            if isInstrumentalQualifierClause(rawSegment, mode: angleMode) { return true }
        }
        // Only the original English and Chinese terms apply to bare titles.
        let angle = extractAngleBracketEditions(from: title, mode: angleMode)
        var bare = removeBracketed(angle.stripped).trimmingCharacters(in: .whitespacesAndNewlines)
        while let wrapped = peelWrappedSuffix(bare) {
            bare = wrapped.prefix
        }
        let dashes = [" - ", " — ", " – ", " -", " —", " –"]
        while true {
            var matchedRange: Range<String.Index>?
            for dash in dashes {
                if let range = bare.range(of: dash, options: .backwards) {
                    if matchedRange == nil || range.lowerBound > matchedRange!.lowerBound {
                        matchedRange = range
                    }
                }
            }
            guard let range = matchedRange else { break }
            bare = String(bare[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let simplifiedBare = toSimplified(bare.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        return hasOriginalMarker(simplifiedBare)
    }

    private static func hasOriginalMarker(_ simplifiedBare: String) -> Bool {
        let phraseMarkers = [
            "伴奏", "纯音乐", "卡拉ok", "off vocal", "off-vocal", "backing track",
        ]
        if phraseMarkers.contains(where: { simplifiedBare.contains($0) }) { return true }
        return containsASCIIWord("instrumental", in: simplifiedBare)
            || containsASCIIWord("inst", in: simplifiedBare)
            || containsASCIIWord("karaoke", in: simplifiedBare)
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
        languageEdition(title, angleMode: .current)
    }

    static func languageEdition(_ title: String, includeAngleBrackets: Bool) -> String? {
        languageEdition(title, angleMode: includeAngleBrackets ? .current : .none)
    }

    static func languageEdition(_ title: String, angleMode: AngleBracketMode) -> String? {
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
        for rawSegment in qualifierSegments(of: simplified, angleMode: angleMode) {
            let outerTrimmed = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !outerTrimmed.isEmpty else { continue }
            // Split comma/semicolon-grouped clauses BEFORE skipping `feat.` so
            // `(feat. Pine, KR Ver.)` skips only `feat. Pine` and still detects `KR Ver.`.
            for segment in recordingClauses(outerTrimmed, mode: angleMode) {
                if angleMode == .current {
                    if isCreditOrSourceClause(segment) { continue }
                } else if creditPrefixes.contains(where: { segment.hasPrefix($0) }) {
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

    /// Bracketed notes (`(...)`, `[...]`, `{...}`, `（...）`, `【...】`),
    /// explicit angle-bracket edition suffixes (`<...>`, `〈...〉`, `＜...＞`),
    /// plus iteratively peeled wrapped (`-…-`, `～…～`) and trailing dash
    /// (` - `, ` — `, ` – `, ` -`) suffix segments of `title`.
    public static func qualifierSegments(of title: String) -> [String] {
        qualifierSegments(of: title, angleMode: .current)
    }

    static func qualifierSegments(of title: String, includeAngleBrackets: Bool) -> [String] {
        qualifierSegments(of: title, angleMode: includeAngleBrackets ? .current : .none)
    }

    static func qualifierSegments(of title: String, angleMode: AngleBracketMode) -> [String] {
        let angle = angleMode == .none ? (segments: [], stripped: title) : extractAngleBracketEditions(from: title, mode: angleMode)
        var segments = bracketedParts(title) + angle.segments
        var current = removeBracketed(angle.stripped).trimmingCharacters(in: .whitespacesAndNewlines)
        let dashes = [" - ", " — ", " – ", " -", " —", " –"]

        if angleMode == .current {
            for dashItem in splitPreservingDashes(current) {
                let segment = dashItem.text
                if let marker = creditMarker(in: segment, field: .title) {
                    let tailClauses = unbracketedQualifiersAfterGuest(String(segment[marker.upperBound...]))
                    segments.append(contentsOf: tailClauses)
                }
            }
        }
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
        "這個們來時說會對為過還愛與見無麼給讓從開關點長頭問題實發現樣經當應東車門書馬魚鳥電話學習認識記憶夢聲聽歡陽風飛雲淚戀幾邊離誰隨難處熱寫張臉嗎歲語覺親紅靜戲傷憂請讀錯號懷變遠勝負輕謝萬傑倫潔瑩樂廣盧蓮楊灑鹽別髮孫蕭亞軒劉陳黃鄧聖韋禮蘇綠國榮華鋒謙呂棟樑極雙棲動隱該謊轉視劇傳場帶獨遺溫願終結純墜麵粵斷韓詠壞飄線爭師暉將賴沒揚澤濱團兒興蘭絲爾瑪寶藍顏韻詩詞畫樓煙燈殘舊鐵鋼銀鏡鐘閃陰際霧響頁頃類養餘驚體鬧鬱鮮麗麥齊齒龍龜島嶼峽歸編後節貳參陸葉蒼拋棄歎橋組觸較樹談鬥隕種備著於凱劃講"
    )
    static let fallbackSimplifiedCharacters = Array(
        "这个们来时说会对为过还爱与见无么给让从开关点长头问题实发现样经当应东车门书马鱼鸟电话学习认识记忆梦声听欢阳风飞云泪恋几边离谁随难处热写张脸吗岁语觉亲红静戏伤忧请读错号怀变远胜负轻谢万杰伦洁莹乐广卢莲杨洒盐别发孙萧亚轩刘陈黄邓圣韦礼苏绿国荣华锋谦吕栋梁极双栖动隐该谎转视剧传场带独遗温愿终结纯坠面粤断韩咏坏飘线争师晖将赖没扬泽滨团儿兴兰丝尔玛宝蓝颜韵诗词画楼烟灯残旧铁钢银镜钟闪阴际雾响页顷类养余惊体闹郁鲜丽麦齐齿龙龟岛屿峡归编后节贰参陆叶苍抛弃叹桥组触较树谈斗陨种备着于凯划讲"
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

    /// Extracts top-level angle-bracket pairs (`<...>`, `〈...〉`, `＜...＞`)
    /// outside ordinary brackets ONLY when their contents name an explicit
    /// recording edition/version and non-whitespace title text remains outside.
    /// Frozen `matchKey` never calls this helper, so disk lookup keys stay 100%
    /// invariant while version checks stop bypassing `<Live>` / `<Director's Edit. Version>`.
    private static func extractAngleBracketEditions(
        from text: String,
        mode: AngleBracketMode = .current
    ) -> (segments: [String], stripped: String) {
        guard mode != .none else { return ([], text) }
        let regularPairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        let anglePairs: [(Character, Character)] = [
            ("<", ">"), ("〈", "〉"), ("＜", "＞"),
        ]
        let chars = Array(text)
        var extracted: [(range: Range<Int>, content: String)] = []
        var regularClosers: [Character] = []
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if let pair = regularPairs.first(where: { $0.0 == ch }) {
                regularClosers.append(pair.1)
                index += 1
                continue
            }
            if !regularClosers.isEmpty {
                if ch == regularClosers.last { regularClosers.removeLast() }
                index += 1
                continue
            }
            if let angle = anglePairs.first(where: { $0.0 == ch }) {
                var closeIdx: Int?
                if mode == .shortLegacy {
                    // The first short-angle parser abandoned a pair at another opener.
                    for scan in (index + 1)..<chars.count {
                        if chars[scan] == angle.0 { break }
                        if chars[scan] == angle.1 {
                            closeIdx = scan
                            break
                        }
                    }
                } else {
                    var depth = 1
                    var scan = index + 1
                    while scan < chars.count {
                        let s = chars[scan]
                        if s == angle.0 {
                            depth += 1
                        } else if s == angle.1 {
                            depth -= 1
                            if depth == 0 {
                                closeIdx = scan
                                break
                            }
                        }
                        scan += 1
                    }
                }
                if let end = closeIdx {
                    let inner = String(chars[(index + 1)..<end])
                    if isAngleBracketEditionClause(inner, mode: mode) {
                        extracted.append((index..<(end + 1), inner))
                        index = end + 1
                        continue
                    }
                }
            }
            index += 1
        }
        guard !extracted.isEmpty else { return ([], text) }
        var stripped = ""
        stripped.reserveCapacity(text.count)
        var cursor = 0
        for item in extracted {
            if cursor < item.range.lowerBound {
                stripped.append(contentsOf: chars[cursor..<item.range.lowerBound])
            }
            cursor = item.range.upperBound
        }
        if cursor < chars.count {
            stripped.append(contentsOf: chars[cursor..<chars.count])
        }
        // Never strip an entire title enclosed in angle brackets (e.g. "<Live>").
        guard !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ([], text)
        }
        return (extracted.map(\.content), stripped)
    }

    /// True when the content inside `<...>` / `〈...〉` / `＜...＞` explicitly
    /// names a recording edition, mix, version, instrumental, cover, or language
    /// variant (and is not an arbitrary symbol like `<3`, `A < B`, or credit note).
    private static func isAngleBracketEditionClause(_ raw: String, mode: AngleBracketMode = .current) -> Bool {
        let maxChars = mode == .shortLegacy ? 80 : (mode == .extendedLegacy ? 240 : 1_200)
        let maxWords = mode == .shortLegacy ? 8 : (mode == .extendedLegacy ? 32 : 160)
        let nfkc = mode.usesOriginalCreditRules ? raw : raw.precomposedStringWithCompatibilityMapping
        let simplified = toSimplified(nfkc)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !simplified.isEmpty, simplified.count <= maxChars else { return false }

        if !mode.usesOriginalCreditRules && isInstrumentalQualifierClause(raw, mode: mode) {
            return true
        }

        let editionWords: Set<String> = [
            "live", "acoustic", "unplugged", "remix", "remixed", "remixes",
            "vip", "mashup", "bootleg", "mix", "extended", "demo",
            "nightcore", "slowed", "short", "radio", "edit", "ver", "version",
            "rerecord", "rerecorded", "instrumental", "inst", "karaoke", "cover",
            "mono", "stereo", "remaster", "remastered",
        ]
        let editionPhrases = [
            "sped up", "tv size", "off vocal", "off-vocal", "backing track",
            "taylor's", "taylors version", "re-record", "club mix", "radio edit",
            "japanese ver", "chinese ver", "mandarin ver", "cantonese ver",
            "english ver", "korean ver",
            "现场", "演唱会", "不插电", "dj版", "混音", "试听版", "加速版", "降速版",
            "重制", "合唱版", "独唱版", "钢琴版", "吉他版", "木吉他版", "摇滚版",
            "交响版", "管弦版", "纯享版", "伴奏", "纯音乐", "卡拉ok", "翻唱", "翻自", "原唱",
            "日文版", "日语版", "粤语版", "广东版", "广东话版", "中文版", "国语版",
            "普通话版", "华语版", "英文版", "英语版", "韩文版", "韩语版",
        ]
        let exactLangTags: Set<String> = [
            "国", "国语", "普通话", "中文", "华语",
            "粤", "粤语", "广东", "广东话", "白话",
            "日", "日语", "日文", "英", "英语", "英文", "韩", "韩语", "韩文",
        ]

        for clause in recordingClauses(simplified, mode: mode) {
            if isCreditOrSourceClause(clause, mode: mode) { continue }
            // Early angle parsers ignored w/ guests even before the general
            // recording-qualifier parser learned that abbreviation.
            if mode.usesOriginalCreditRules && clause.hasPrefix("w/ ") { continue }
            if mode == .extendedLegacy,
               ["カラオケ", "オフボーカル", "インストゥルメンタル"].contains(where: clause.contains) { return true }
            if exactLangTags.contains(clause) { return true }
            if editionPhrases.contains(where: { clause.contains($0) }) { return true }
            let tokens = clause
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
            guard !tokens.isEmpty, tokens.count <= maxWords else { continue }
            if !editionWords.isDisjoint(with: tokens)
                || (mode == .extendedLegacy && tokens.contains("offvocal")) { return true }
        }
        return false
    }

    /// Strict normalized identity key for manual cover verification that keeps
    /// parenthetical chapters/subtitles/locations intact (`Part 1` vs `Part 2`,
    /// `上` vs `下`, `London` vs `Paris`, `<Live at <Tokyo>>` vs `<Live at <Kyoto>>`)
    /// while stripping only explicit guest-credit clauses (`feat.` / `with`) so
    /// `"Clouds (feat. Pine)"` still aligns with `"Clouds"` by `"Arden & Pine"`.
    static func strictManualTitleKey(_ title: String) -> String {
        let stripped = stripGuestClausesForManualVerification(title)
        return strictManualNameKey(stripped)
    }

    /// Strict normalized key for a single artist/performer name that preserves
    /// parenthetical disambiguators such as `"Orchestra (London)"` vs
    /// `"Orchestra (Paris)"`, while normalizing full-width/simplified/casing.
    static func strictManualNameKey(_ text: String) -> String {
        let nfkc = text.precomposedStringWithCompatibilityMapping
        let folded = toSimplified(nfkc)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
        return folded.filter { $0.isLetter || $0.isNumber }
    }

    /// Strict set of all normalized performer credits (lead + guests) preserving
    /// parenthetical artist disambiguators so missing/extra guests or
    /// `(London)` vs `(Paris)` never masquerade as a verified match.
    static func strictManualCreditKeys(title: String, artist: String) -> [String] {
        var keys: [String] = []
        for name in rawRecordingCreditNames(title: title, artist: artist) {
            let k = strictManualNameKey(name)
            guard !k.isEmpty, !keys.contains(k) else { continue }
            keys.append(k)
        }
        return keys
    }

    /// Canonical identity key for `LyricsStore` manual/cache ownership that
    /// preserves chapters, subtitles, venues, remaster years, and guests while
    /// unifying confirmed synonymous edition labels (e.g. `(Live)` ↔ `(Live版)` /
    /// `(现场版)` / `(Live Version)`, `(Acoustic)` ↔ `(Acoustic Version)`,
    /// `(Instrumental)` ↔ `(伴奏)` / `(Instrumental Version)`, `(Live at Tokyo)`
    /// ↔ `(Live in Tokyo)`, `(Radio Edit)` ↔ `(Radio Edit Version)`, and
    /// reordered language + edition pairs such as `(Acoustic, JP Ver.)` ↔
    /// `(JP Ver., Acoustic)` or `(JP Ver.) (Acoustic)` ↔ `(日文版) (Acoustic)`).
    static func canonicalStoredTitleIdentity(_ title: String) -> String {
        let stripped = stripGuestClausesForManualVerification(title)
        let angle = extractAngleBracketEditions(from: stripped, mode: .current)
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        var outside = ""
        var bracketGroups: [String] = []
        let chars = Array(angle.stripped)
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if let pair = pairs.first(where: { $0.0 == ch }) {
                var depth = 1
                var closers: [Character] = [pair.1]
                var cursor = index + 1
                while cursor < chars.count, depth > 0 {
                    let c = chars[cursor]
                    if let nested = pairs.first(where: { $0.0 == c }) {
                        depth += 1
                        closers.append(nested.1)
                    } else if c == closers.last {
                        depth -= 1
                        closers.removeLast()
                    }
                    cursor += 1
                }
                if depth == 0 {
                    bracketGroups.append(String(chars[(index + 1)..<(cursor - 1)]))
                    index = cursor
                    continue
                }
            }
            outside.append(ch)
            index += 1
        }
        bracketGroups.append(contentsOf: angle.segments)

        var canonicalEditions: Set<String> = []
        // Peel trailing dash edition suffixes ONLY when the suffix is a pure
        // canonical edition label (e.g. `Echo -JP Ver.`, `Echo - Live`).
        var remainingOutside = outside.trimmingCharacters(in: invisibleTrimSet)
        let dashes = [" - ", " — ", " – ", " -", " —", " –"]
        while true {
            var matchedRange: Range<String.Index>?
            for dash in dashes {
                if let range = remainingOutside.range(of: dash, options: .backwards) {
                    if matchedRange == nil || range.lowerBound > matchedRange!.lowerBound {
                        matchedRange = range
                    }
                }
            }
            guard let range = matchedRange else { break }
            let suffix = String(remainingOutside[range.upperBound...]).trimmingCharacters(in: invisibleTrimSet)
            if let token = canonicalPureEditionToken(suffix) {
                canonicalEditions.insert(token)
                remainingOutside = String(remainingOutside[..<range.lowerBound]).trimmingCharacters(in: invisibleTrimSet)
            } else {
                break
            }
        }

        var nonEditionParts: [String] = []
        for group in bracketGroups {
            let clauses = recordingClauses(group, mode: .current)
            var pendingLiveTokens: [String]? = nil
            func flushPendingLive() {
                guard let tokens = pendingLiveTokens else { return }
                pendingLiveTokens = nil
                if tokens.isEmpty {
                    canonicalEditions.insert("ed:live")
                } else {
                    canonicalEditions.insert("ed:live:" + tokens.joined())
                }
            }
            for clause in clauses {
                if pendingLiveTokens != nil,
                   isLiveContinuationDetail(clause) {
                    let extra = liveVenueTokens(clause)
                    if !extra.isEmpty {
                        pendingLiveTokens?.append(contentsOf: extra)
                        continue
                    }
                }
                flushPendingLive()
                if let liveTokens = canonicalLiveEditionTokens(clause) {
                    pendingLiveTokens = liveTokens
                } else if let token = canonicalPureEditionToken(clause) {
                    canonicalEditions.insert(token)
                } else {
                    let key = strictManualNameKey(clause)
                    if !key.isEmpty { nonEditionParts.append(key) }
                }
            }
            flushPendingLive()
        }

        let base = strictManualNameKey(remainingOutside) + nonEditionParts.joined()
        guard !canonicalEditions.isEmpty else { return base }
        return base + "|" + canonicalEditions.sorted().joined(separator: ",")
    }

    /// True when both titles carry explicit differing non-edition, non-guest,
    /// non-packaging, non-bilingual-alias parenthetical subtitles or chapters
    /// (such as `Overture (Part 1)` vs `Overture (Part 2)`, `序曲（上）` vs
    /// `序曲（下）`, or `Suite feat. Pine (Tokyo)` vs `Suite feat. Pine (Kyoto)`).
    public static func hasConflictingTitleSubtitle(_ lhs: String, _ rhs: String) -> Bool {
        let left = nonEditionTitleSubtitles(lhs)
        let right = nonEditionTitleSubtitles(rhs)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left != right
    }

    /// True when two recordings share a performer credit whose same-script
    /// trailing parenthetical disambiguator explicitly contradicts the other
    /// (such as `Orchestra (London)` vs `Orchestra (Paris)`,
    /// `Orchestra (London) & Orchestra (Rome)` vs `Orchestra (Paris) & Orchestra (Rome)`,
    /// `Atlas (LA)` vs `Atlas (NY)`, `(N)Nova (East)` vs `(N)Nova (West)`),
    /// while keeping bilingual aliases like `Uu(刘梦妤)` and stylized names like
    /// `(N)Nova` / `[Alexandros]` intact.
    public static func hasConflictingCreditDisambiguator(
        title lhsTitle: String, artist lhsArtist: String,
        otherTitle rhsTitle: String, otherArtist rhsArtist: String
    ) -> Bool {
        let leftMap = creditDisambiguatorMap(title: lhsTitle, artist: lhsArtist)
        guard !leftMap.isEmpty else { return false }
        let rightMap = creditDisambiguatorMap(title: rhsTitle, artist: rhsArtist)
        guard !rightMap.isEmpty else { return false }
        for (baseKey, leftGroups) in leftMap {
            if let rightGroups = rightMap[baseKey], leftGroups != rightGroups {
                return true
            }
        }
        return false
    }

    private static func creditDisambiguatorMap(title: String, artist: String) -> [String: [[String]]] {
        var map: [String: [[String]]] = [:]
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        for credit in rawRecordingCreditNames(title: title, artist: artist) {
            let trimmed = credit.trimmingCharacters(in: invisibleTrimSet)
            guard !trimmed.isEmpty else { continue }
            let chars = Array(trimmed)
            var outsidePieces = ""
            var trailingParts: [String] = []
            var index = 0
            while index < chars.count {
                let ch = chars[index]
                if let pair = pairs.first(where: { $0.0 == ch }) {
                    var depth = 1
                    var closers: [Character] = [pair.1]
                    var cursor = index + 1
                    while cursor < chars.count, depth > 0 {
                        let c = chars[cursor]
                        if let nested = pairs.first(where: { $0.0 == c }) {
                            depth += 1
                            closers.append(nested.1)
                        } else if c == closers.last {
                            depth -= 1
                            closers.removeLast()
                        }
                        cursor += 1
                    }
                    if depth == 0 {
                        let inner = String(chars[(index + 1)..<(cursor - 1)])
                        if index == 0 {
                            // Keep a leading stylized bracket prefix like `(N)`
                            // or `[Echo]` as part of the performer's base name.
                            outsidePieces.append(contentsOf: chars[index..<cursor])
                        } else {
                            trailingParts.append(inner)
                        }
                        index = cursor
                        continue
                    }
                }
                outsidePieces.append(ch)
                index += 1
            }
            let outside = outsidePieces.trimmingCharacters(in: invisibleTrimSet)
            let outsideKey = strictManualNameKey(outside)
            guard !outsideKey.isEmpty, !trailingParts.isEmpty else { continue }
            let outsideHasCJK = outside.contains(where: isCJK)
            var tags: [String] = []
            for part in trailingParts {
                guard annotatedGuests(part).isEmpty else { continue }
                let partHasCJK = part.contains(where: isCJK)
                if partHasCJK != outsideHasCJK { continue }
                let key = strictManualNameKey(part)
                guard !key.isEmpty, key != outsideKey else { continue }
                tags.append(key)
            }
            if !tags.isEmpty {
                let baseKey = strictManualNameKey(outside)
                if !baseKey.isEmpty {
                    map[baseKey, default: []].append(tags)
                }
            }
        }
        return map.mapValues { groups in
            groups.sorted { lhs, rhs in lhs.lexicographicallyPrecedes(rhs) }
        }
    }

    private static func nonEditionTitleSubtitles(_ title: String) -> [String] {
        let stripped = stripGuestClausesForManualVerification(title)
        let angle = extractAngleBracketEditions(from: stripped, mode: .current)
        let outside = removeBracketed(angle.stripped)
        let outsideHasCJK = outside.contains(where: isCJK)
        var subtitles: [String] = []
        for group in bracketedParts(angle.stripped) {
            var seenLive = false
            for clause in recordingClauses(group, mode: .current) {
                let trimmed = clause.trimmingCharacters(in: invisibleTrimSet)
                guard !trimmed.isEmpty else { continue }
                if isCreditOrSourceClause(trimmed) {
                    seenLive = false
                    continue
                }
                if hasLeadingChapterOrPart(trimmed) {
                    seenLive = false
                    let key = strictManualNameKey(trimmed)
                    if !key.isEmpty { subtitles.append(key) }
                    continue
                }
                if seenLive && isLiveContinuationDetail(trimmed) {
                    continue
                }
                if canonicalLiveEditionTokens(trimmed) != nil {
                    seenLive = true
                    continue
                }
                seenLive = false
                if canonicalPureEditionToken(trimmed) != nil {
                    continue
                }
                if isPackagingTitleClause(trimmed) { continue }
                if isAngleBracketEditionClause(trimmed, mode: .current) {
                    continue
                }
                // Cross-script bilingual title alias (e.g. `告白气球 (Love Confession)`).
                if trimmed.filter(\.isLetter).count >= 2,
                   trimmed.contains(where: isCJK) != outsideHasCJK {
                    continue
                }
                let key = strictManualNameKey(trimmed)
                if !key.isEmpty { subtitles.append(key) }
            }
        }
        // Also capture trailing unbracketed chapter/part suffixes separated by
        // dash or middot (e.g. `Suite feat. Pine - Part 1`, `Overture (Live) - Part 1`).
        let dashParts = splitPreservingDashes(outside)
        for item in dashParts.dropFirst() {
            let trimmed = item.text.trimmingCharacters(in: invisibleTrimSet)
            if hasLeadingChapterOrPart(trimmed) {
                let key = strictManualNameKey(trimmed)
                if !key.isEmpty { subtitles.append(key) }
            }
        }
        return subtitles
    }

    private static func isPackagingTitleClause(_ clause: String) -> Bool {
        let lowered = toSimplified(clause.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: invisibleTrimSet)
        let tokens = lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !tokens.isEmpty else { return true }
        let packagingWords: Set<String> = [
            "remaster", "remastered", "deluxe", "bonus", "explicit", "clean", "anniversary",
            "edition", "track", "digital", "master", "mono", "stereo", "single", "album",
            "original", "standard", "official", "audio", "video", "version", "ver",
        ]
        var sawPackagingWord = false
        for token in tokens {
            if packagingWords.contains(token) {
                sawPackagingWord = true
            } else if token.count == 4, token.allSatisfy(\.isNumber),
                      let year = Int(token), (1900...2099).contains(year) {
                continue
            } else {
                return false
            }
        }
        return sawPackagingWord
    }

    private static func canonicalPureEditionToken(_ rawClause: String) -> String? {
        let normalized = toSimplified(rawClause.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: invisibleTrimSet)
        guard !normalized.isEmpty else { return nil }
        let compact = normalized.filter { $0.isLetter || $0.isNumber }
        guard !compact.isEmpty else { return nil }

        // 1. Pure language edition tags (no extra chapter/edition words).
        let langMap: [String: String] = [
            "日": "ja", "日语": "ja", "日文": "ja", "日文版": "ja", "日语版": "ja",
            "jpver": "ja", "jpversion": "ja", "jpnver": "ja", "jpnversion": "ja",
            "japanesever": "ja", "japaneseversion": "ja",
            "国": "zh", "国语": "zh", "普通话": "zh", "中文": "zh", "华语": "zh",
            "中文版": "zh", "国语版": "zh", "普通话版": "zh", "华语版": "zh",
            "chinesever": "zh", "chineseversion": "zh", "mandarinver": "zh", "mandarinversion": "zh",
            "chnver": "zh", "chnversion": "zh", "zhver": "zh", "zhversion": "zh",
            "粤": "yue", "粤语": "yue", "广东": "yue", "广东话": "yue", "白话": "yue",
            "粤语版": "yue", "广东版": "yue", "广东话版": "yue",
            "cantonesever": "yue", "cantoneseversion": "yue",
            "英": "en", "英语": "en", "英文": "en", "英文版": "en", "英语版": "en",
            "enver": "en", "enversion": "en", "engver": "en", "engversion": "en",
            "englishver": "en", "englishversion": "en",
            "韩": "ko", "韩语": "ko", "韩文": "ko", "韩文版": "ko", "韩语版": "ko",
            "krver": "ko", "krversion": "ko", "korver": "ko", "korversion": "ko",
            "koreanver": "ko", "koreanversion": "ko",
        ]
        if let lang = langMap[compact] {
            return "ed:lang:\(lang)"
        }

        // 2. Pure Live edition (without venue).
        let liveSet: Set<String> = [
            "live", "livever", "liveversion", "live版", "现场", "现场版", "演唱会", "演唱会版",
        ]
        if liveSet.contains(compact) {
            return "ed:live"
        }

        // 3. Pure Acoustic / Unplugged edition.
        let acousticSet: Set<String> = [
            "acoustic", "acousticver", "acousticversion", "acoustic版",
            "unplugged", "unpluggedver", "unpluggedversion", "不插电", "不插电版",
        ]
        if acousticSet.contains(compact) {
            return "ed:acoustic"
        }

        // 4. Pure Instrumental / Backing-track synonyms (`(Instrumental)` ↔ `(伴奏)` ↔ `(Instrumental Version)`).
        let instrumentalSet: Set<String> = [
            "instrumental", "instrumentalver", "instrumentalversion",
            "inst", "instver", "instversion",
            "伴奏", "伴奏版", "纯音乐", "纯音乐版",
        ]
        if instrumentalSet.contains(compact) {
            return "ed:instrumental"
        }

        // 5. Pure Off Vocal (`(Off Vocal)` ↔ `(Off-Vocal)`).
        if compact == "offvocal" || compact == "offvocalver" || compact == "offvocalversion" {
            return "ed:offvocal"
        }

        // 6. Pure Radio Edit (`(Radio Edit)` ↔ `(Radio Edit Version)`).
        let radioEditSet: Set<String> = [
            "radioedit", "radioeditver", "radioeditversion", "radioversion", "radiover",
        ]
        if radioEditSet.contains(compact) {
            return "ed:radioedit"
        }

        return nil
    }

    private static func canonicalLiveEditionTokens(_ rawClause: String) -> [String]? {
        let normalized = toSimplified(rawClause.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: invisibleTrimSet)
        guard !normalized.isEmpty else { return nil }
        let tokens = splitScriptTokens(normalized)
        let tokenSet = Set(tokens)
        let marksLive = tokenSet.contains("live") || normalized.contains("现场") || normalized.contains("演唱会")
        guard marksLive else { return nil }
        // Reject hybrid clauses that mix another distinct edition word (e.g. `Live Acoustic`).
        let otherEditions: Set<String> = [
            "acoustic", "unplugged", "不插电", "remix", "remixed", "vip", "mashup",
            "bootleg", "demo", "instrumental", "inst", "karaoke", "cover", "radio",
            "short", "extended", "slowed", "nightcore", "伴奏", "纯音乐", "カラオケ",
        ]
        guard tokenSet.isDisjoint(with: otherEditions),
              languageEdition("(\(normalized))") == nil else {
            return nil
        }
        return liveVenueTokens(normalized)
    }

    private static func isLiveContinuationDetail(_ rawClause: String) -> Bool {
        let normalized = toSimplified(rawClause.precomposedStringWithCompatibilityMapping)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: invisibleTrimSet)
        guard !normalized.isEmpty,
              !isCreditOrSourceClause(normalized),
              !isChapterOrPartClause(normalized),
              canonicalPureEditionToken(normalized) == nil,
              languageEdition("(\(normalized))") == nil else {
            return false
        }
        let tokens = Set(splitScriptTokens(normalized))
        let blocked: Set<String> = [
            "remaster", "remastered", "deluxe", "bonus", "explicit", "clean", "anniversary",
            "acoustic", "unplugged", "remix", "remixed", "extended", "vip", "mashup",
            "bootleg", "demo", "short", "radio", "instrumental", "inst", "karaoke", "cover",
            "ver", "version", "mix", "edit",
        ]
        return tokens.isDisjoint(with: blocked) && !normalized.contains("版") && !normalized.contains("不插电")
    }

    private static func liveVenueTokens(_ normalizedClause: String) -> [String] {
        let generic: Set<String> = [
            "live", "ver", "version", "edit", "mix", "recording", "recorded", "performance",
            "session", "sessions", "at", "in", "on", "from", "the", "of", "and",
            "现场", "现场版", "演唱会", "演唱会版", "版", "纯享", "纯享版",
        ]
        return splitScriptTokens(normalizedClause).filter { !generic.contains($0) }
    }

    private static func splitScriptTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsASCII: Bool?
        for ch in text {
            guard ch.isLetter || ch.isNumber else {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                    currentIsASCII = nil
                }
                continue
            }
            let isASCII = ch.unicodeScalars.allSatisfy(\.isASCII)
            if let prev = currentIsASCII, prev != isASCII, !current.isEmpty {
                tokens.append(current)
                current = ""
            }
            current.append(ch)
            currentIsASCII = isASCII
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func trailingQualifierAfterGuest(_ text: String) -> String? {
        let separators = [" - ", " — ", " – ", " / ", " ／ ", " · ", "・"]
        for sep in separators {
            if let range = text.range(of: sep) {
                let tail = String(text[range.upperBound...]).trimmingCharacters(in: invisibleTrimSet)
                if !tail.isEmpty, isCreditQualifier(tail) {
                    return tail
                }
            }
        }
        return nil
    }

    /// Extracts trailing chapter/subtitle/edition qualifiers that follow an
    /// unbracketed guest credit list (e.g. `Suite feat. Pine, Part 1`,
    /// `序曲 feat. Pine；上篇`, `Suite feat. Pine / Part 1`,
    /// `Suite feat. Pine, 2015 Remaster`, `Suite feat. Pine, Live`), while
    /// discarding pure guest names (`Suite feat. Pine, Moss`).
    private static func unbracketedQualifiersAfterGuest(_ afterMarker: String) -> [String] {
        let normalized = creditList(afterMarker)
        let semiClauses = normalized.split(whereSeparator: { $0 == ";" || $0 == "；" }).map {
            String($0).trimmingCharacters(in: invisibleTrimSet)
        }
        var kept: [String] = []
        if let firstClause = semiClauses.first, !firstClause.isEmpty {
            var readingGuests = true
            let commaParts = firstClause.components(separatedBy: ", ")
            for (idx, raw) in commaParts.enumerated() {
                let part = raw.trimmingCharacters(in: invisibleTrimSet)
                guard !part.isEmpty else { continue }
                if readingGuests {
                    if idx > 0, isCreditQualifier(part) {
                        readingGuests = false
                        kept.append(part)
                    } else if let tail = trailingQualifierAfterGuest(part) {
                        readingGuests = false
                        kept.append(tail)
                    }
                } else {
                    kept.append(part)
                }
            }
        }
        for extra in semiClauses.dropFirst() where !extra.isEmpty {
            kept.append(extra)
        }
        return kept
    }

    private static func stripGuestClausesForManualVerification(_ title: String) -> String {
        let pairs: [(Character, Character)] = [
            ("(", ")"), ("[", "]"), ("（", "）"), ("【", "】"), ("{", "}"),
        ]
        let chars = Array(title)
        enum Piece { case text(String), bracket(String) }
        var pieces: [Piece] = []
        var currentText = ""
        var index = 0
        func flushText() {
            if !currentText.isEmpty {
                pieces.append(.text(currentText))
                currentText = ""
            }
        }
        while index < chars.count {
            let ch = chars[index]
            if let pair = pairs.first(where: { $0.0 == ch }) {
                var depth = 1
                var closers: [Character] = [pair.1]
                var cursor = index + 1
                while cursor < chars.count, depth > 0 {
                    let c = chars[cursor]
                    if let nested = pairs.first(where: { $0.0 == c }) {
                        depth += 1
                        closers.append(nested.1)
                    } else if c == closers.last {
                        depth -= 1
                        closers.removeLast()
                    }
                    cursor += 1
                }
                if depth == 0 {
                    flushText()
                    let inner = String(chars[(index + 1)..<(cursor - 1)])
                    // Preserve chapter/subtitle/edition prefixes before `feat.`
                    // AND trailing edition qualifiers after `feat. Guest - ...`
                    // inside the same bracket group (e.g. `(Part 1 feat. Pine)`,
                    // `(feat. Pine - 2011 Remaster)`, `(Live in Paris feat. Pine)`).
                    var strippedGuest = false
                    var retained: [String] = []
                    for clause in creditList(inner).split(separator: ";") {
                        var readingGuests = false
                        for raw in clause.components(separatedBy: ", ") {
                            let part = raw.trimmingCharacters(in: invisibleTrimSet)
                            guard !part.isEmpty else { continue }
                            if let marker = creditMarker(in: part, field: .note) {
                                strippedGuest = true
                                let prefix = String(part[..<marker.lowerBound])
                                    .trimmingCharacters(in: invisibleTrimSet.union(CharacterSet(charactersIn: ",-/·•")))
                                if !prefix.isEmpty {
                                    retained.append(prefix)
                                }
                                let after = String(part[marker.upperBound...])
                                if let tail = trailingQualifierAfterGuest(after) {
                                    retained.append(tail)
                                    readingGuests = false
                                } else {
                                    readingGuests = true
                                }
                                continue
                            }
                            if !annotatedGuests(part).isEmpty {
                                strippedGuest = true
                                let cleaned = stripGuestClausesForManualVerification(part)
                                if !cleaned.isEmpty { retained.append(cleaned) }
                                readingGuests = false
                                continue
                            }
                            if readingGuests, !isCreditQualifier(part) { continue }
                            readingGuests = false
                            retained.append(part)
                        }
                    }
                    if strippedGuest {
                        if !retained.isEmpty {
                            pieces.append(.bracket(String(pair.0) + retained.joined(separator: ", ") + String(pair.1)))
                        }
                    } else {
                        pieces.append(.bracket(String(chars[index..<cursor])))
                    }
                    index = cursor
                    continue
                }
                flushText()
                pieces.append(.bracket(String(chars[index..<cursor])))
                index = cursor
                continue
            }
            currentText.append(ch)
            index += 1
        }
        flushText()

        // Strip unbracketed guest credits while preserving any trailing
        // chapter, language, venue, remaster, or live qualifiers after
        // `,` / `;` / `；` / `、` / `/` / `·` (e.g. `Suite feat. Pine, Part 1`,
        // `序曲 feat. Pine；上篇`, `Suite feat. Pine / Part 1`, `Suite feat. Pine, Live`).
        var output = ""
        output.reserveCapacity(chars.count)
        var seenText = false
        for piece in pieces {
            switch piece {
            case .bracket(let content):
                output.append(content)
            case .text(let segment):
                let dashParts = splitPreservingDashes(segment)
                for (partIndex, item) in dashParts.enumerated() {
                    if let sep = item.separator {
                        output.append(sep)
                    }
                    let field: CreditField = (!seenText && partIndex == 0) ? .title : .suffix
                    let body = item.text
                    if let marker = creditMarker(in: body, field: field) {
                        let before = String(body[..<marker.lowerBound])
                            .trimmingCharacters(in: CharacterSet.whitespaces)
                        output.append(before)
                        let kept = unbracketedQualifiersAfterGuest(String(body[marker.upperBound...]))
                        if !kept.isEmpty {
                            if !output.isEmpty && !output.hasSuffix(" ") {
                                output.append(" ")
                            }
                            output.append("(\(kept.joined(separator: ", ")))")
                        }
                    } else {
                        output.append(body)
                    }
                }
                seenText = true
            }
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitPreservingDashes(_ text: String) -> [(separator: String?, text: String)] {
        let dashes = [" - ", " — ", " – ", " · "]
        var result: [(separator: String?, text: String)] = []
        var cursor = text.startIndex
        var pendingSep: String? = nil
        while cursor < text.endIndex {
            var earliest: (range: Range<String.Index>, sep: String)? = nil
            for dash in dashes {
                if let r = text.range(of: dash, range: cursor..<text.endIndex) {
                    if earliest == nil || r.lowerBound < earliest!.range.lowerBound {
                        earliest = (r, dash)
                    }
                }
            }
            if let hit = earliest {
                result.append((pendingSep, String(text[cursor..<hit.range.lowerBound])))
                pendingSep = hit.sep
                cursor = hit.range.upperBound
            } else {
                result.append((pendingSep, String(text[cursor...])))
                return result
            }
        }
        if pendingSep != nil {
            result.append((pendingSep, ""))
        }
        return result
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
