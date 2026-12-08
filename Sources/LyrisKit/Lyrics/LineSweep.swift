import Foundation

/// "Light up as it is sung" without word timing: estimates how long the
/// singer takes over a line, so the highlight follows the voice instead of
/// stretching over a long instrumental gap before the next line.
public enum LineSweep {
    /// Longest time one syllable is held, plus a little breathing room.
    static let secondsPerSyllable: TimeInterval = 0.55
    static let lead: TimeInterval = 0.4
    /// The sweep ends a moment before the next line starts.
    static let share = 0.9
    static let shortest: TimeInterval = 0.3

    /// Rough syllable count: one per Chinese, Japanese or Korean character,
    /// one per vowel group in other words.
    public static func syllables(in text: String) -> Int {
        var count = 0
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            count += latinSyllables(in: word)
            word = ""
        }
        for scalar in text.unicodeScalars {
            if let syllabic = eastAsianSyllable(scalar) {
                flush()
                if syllabic { count += 1 }
            } else if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                word.unicodeScalars.append(scalar)
            } else if scalar == "'" || scalar == "’" {
                continue
            } else {
                flush()
            }
        }
        flush()
        return count
    }

    /// Seconds the highlight takes to cross the line.
    /// - Parameter interval: seconds until the next line starts.
    public static func duration(for text: String, interval: TimeInterval) -> TimeInterval {
        let sung = Double(max(1, syllables(in: text))) * secondsPerSyllable + lead
        return max(shortest, min(interval * share, sung))
    }

    /// 0...1 of the line to light up, `elapsed` seconds after it started.
    public static func progress(for text: String, elapsed: TimeInterval, interval: TimeInterval) -> Double {
        guard interval > 0 else { return 1 }
        let length = duration(for: text, interval: interval)
        return min(1, max(0, elapsed / length))
    }

    /// nil for characters outside Chinese, Japanese and Korean scripts.
    private static func eastAsianSyllable(_ scalar: Unicode.Scalar) -> Bool? {
        switch scalar.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D: // kana
            // Small kana and the long vowel mark join the sound before them.
            return !"ぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮー".unicodeScalars.contains(scalar)
        case 0xAC00...0xD7AF: // hangul syllables
            return true
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: // han
            return true
        case 0x1100...0x11FF, 0x3130...0x318F: // hangul letters
            return false
        default:
            return nil
        }
    }

    private static func latinSyllables(in word: String) -> Int {
        let folded = word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        if folded.allSatisfy(\.isNumber) { return max(1, folded.count) }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var groups = 0
        var previousWasVowel = false
        for character in folded {
            let isVowel = vowels.contains(character)
            if isVowel && !previousWasVowel { groups += 1 }
            previousWasVowel = isVowel
        }
        // A silent final "e", as in "love" or "time".
        if groups > 1, folded.hasSuffix("e"), !folded.hasSuffix("le"), !folded.hasSuffix("ee") {
            groups -= 1
        }
        return max(1, groups)
    }
}

extension LyricsDocument {
    /// How much of the active line to light up for the karaoke sweep.
    public func sweepProgress(at position: TimeInterval, trackDuration: TimeInterval) -> Double {
        guard let index = activeLineIndex(at: position) else { return 0 }
        let line = lines[index]
        let end = index + 1 < lines.count ? lines[index + 1].time : max(line.time + 1, trackDuration)
        return LineSweep.progress(for: line.text, elapsed: position - line.time, interval: end - line.time)
    }
}
