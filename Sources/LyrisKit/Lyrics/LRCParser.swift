import Foundation

/// Parses and writes LRC lyrics.
///
/// Supported: several timestamps per line, `[mm:ss]`, `[mm:ss.xx]`,
/// `[mm:ss:xx]`, the `[offset:±ms]` tag, enhanced-LRC word tags (stripped),
/// and bilingual files that repeat a timestamp for the translated line.
public enum LRCParser {
    public static func parse(_ text: String, source: String) -> LyricsDocument {
        var offset: TimeInterval = 0
        var entries: [(time: TimeInterval, text: String, order: Int)] = []
        var plainLines: [String] = []
        var order = 0

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            var remainder = Substring(line)
            var times: [TimeInterval] = []
            var consumedTag = false
            while remainder.hasPrefix("["), let close = remainder.firstIndex(of: "]") {
                let tag = remainder[remainder.index(after: remainder.startIndex)..<close]
                remainder = remainder[remainder.index(after: close)...]
                consumedTag = true
                if let time = timestamp(tag) {
                    times.append(time)
                } else if let value = metadataValue(tag, key: "offset"),
                          let milliseconds = Double(value.replacingOccurrences(of: "+", with: "")) {
                    offset = milliseconds / 1000
                }
            }

            let lyric = stripWordTags(String(remainder)).trimmingCharacters(in: .whitespaces)
            if times.isEmpty {
                // A metadata-only line, or plain text in an unsynced file.
                if !consumedTag { plainLines.append(lyric) }
                continue
            }
            for time in times {
                entries.append((time, lyric, order))
                order += 1
            }
        }

        if entries.isEmpty {
            let lines = plainLines.enumerated().map {
                LyricLine(id: $0.offset, time: 0, text: $0.element)
            }
            return LyricsDocument(kind: .unsynced, lines: lines, source: source)
        }

        entries.sort { $0.time == $1.time ? $0.order < $1.order : $0.time < $1.time }

        var lines: [LyricLine] = []
        for entry in entries {
            let time = max(0, entry.time - offset)
            if let last = lines.last,
               abs(last.time - time) < 0.001,
               !last.text.isEmpty,
               last.translation == nil,
               !entry.text.isEmpty {
                // Bilingual LRC: the second line at the same time is the
                // translation of the first.
                lines[lines.count - 1].translation = entry.text
                continue
            }
            lines.append(LyricLine(id: lines.count, time: time, text: entry.text))
        }
        return LyricsDocument(kind: .synced, lines: lines, source: source)
    }

    /// Writes a document as LRC. Translations are written on a second line
    /// with the same timestamp, which most players read as bilingual.
    public static func serialize(_ document: LyricsDocument) -> String {
        switch document.kind {
        case .unsynced, .instrumental:
            return document.lines.map(\.text).joined(separator: "\n")
        case .synced:
            var output: [String] = []
            for line in document.lines {
                let stamp = format(line.time)
                output.append("[\(stamp)]\(line.text)")
                if let translation = line.translation, !translation.isEmpty {
                    output.append("[\(stamp)]\(translation)")
                }
            }
            return output.joined(separator: "\n")
        }
    }

    static func format(_ time: TimeInterval) -> String {
        let centiseconds = Int((max(0, time) * 100).rounded())
        let minutes = centiseconds / 6000
        let seconds = (centiseconds / 100) % 60
        let hundredths = centiseconds % 100
        return String(format: "%02d:%02d.%02d", minutes, seconds, hundredths)
    }

    /// `mm:ss`, `mm:ss.f+`, or `mm:ss:ff`.
    static func timestamp<S: StringProtocol>(_ tag: S) -> TimeInterval? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              let minutes = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              minutes >= 0 else { return nil }
        var secondsText = String(parts[1])
        if parts.count == 3 {
            secondsText += "." + parts[2]
        }
        guard let seconds = Double(secondsText.trimmingCharacters(in: .whitespaces)),
              seconds >= 0, seconds < 60 else {
            return nil
        }
        return TimeInterval(minutes) * 60 + seconds
    }

    private static func metadataValue<S: StringProtocol>(_ tag: S, key: String) -> String? {
        guard let colon = tag.firstIndex(of: ":") else { return nil }
        let name = tag[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard name == key else { return nil }
        return tag[tag.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }

    private static func stripWordTags(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var output = ""
        var inside = false
        var buffer = ""
        for character in text {
            if character == "<" {
                inside = true
                buffer = "<"
                continue
            }
            if inside {
                buffer.append(character)
                if character == ">" {
                    inside = false
                    let body = buffer.dropFirst().dropLast()
                    if timestamp(body) == nil { output += buffer }
                    buffer = ""
                }
                continue
            }
            output.append(character)
        }
        return output + buffer
    }
}
