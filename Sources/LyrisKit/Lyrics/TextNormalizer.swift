import Foundation

/// Normalizes track metadata so the same song matches across sources that
/// spell it differently ("Song (Remastered 2011)" vs "Song", "Beyoncé" vs
/// "Beyonce", full-width vs half-width characters).
public enum TextNormalizer {
    private static let versionKeywords = [
        "remaster", "live", "version", "mix", "edit", "mono", "stereo",
        "acoustic", "instrumental", "demo", "radio", "deluxe", "bonus",
        "explicit", "clean", "single", "anniversary", "re-record", "taylor's",
    ]

    /// A compact comparison key: lowercase letters and digits only, without
    /// bracketed annotations, version suffixes or featured artists.
    public static func matchKey(_ text: String) -> String {
        var value = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        value = removeBracketed(value)
        value = removeVersionSuffix(value)
        value = removeFeaturing(value)
        let scalars = value.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        let key = String(String.UnicodeScalarView(scalars))
        // Titles made only of punctuation or symbols still need a key.
        return key.isEmpty ? text.lowercased() : key
    }

    /// The title without "(Remastered 2011)", " - Live" or "feat." parts,
    /// keeping the original spelling for search queries.
    public static func primaryTitle(_ title: String) -> String {
        let cleaned = removeFeaturing(removeVersionSuffix(removeBracketed(title)))
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title : cleaned
    }

    /// The primary artist when the player joins several with commas or "&".
    public static func primaryArtist(_ artist: String) -> String {
        let separators = [", ", " & ", " x ", " × ", "、", " feat. ", " ft. "]
        var result = artist
        for separator in separators {
            if let range = result.range(of: separator, options: .caseInsensitive) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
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

    private static func removeVersionSuffix(_ text: String) -> String {
        guard let range = text.range(of: " - ", options: .backwards) else { return text }
        let suffix = text[range.upperBound...].lowercased()
        if versionKeywords.contains(where: { suffix.contains($0) }) {
            return String(text[..<range.lowerBound])
        }
        return text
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
