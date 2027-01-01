import Foundation

public struct LyricLine: Equatable, Hashable, Sendable, Codable, Identifiable {
    public var id: Int
    /// Start time in seconds. Unsynced lyrics use 0 for every line.
    public var time: TimeInterval
    public var text: String
    /// A second-language line that belongs to this line, when the source
    /// ships one (bilingual LRC) or a translation was added.
    public var translation: String?

    public init(id: Int, time: TimeInterval, text: String, translation: String? = nil) {
        self.id = id
        self.time = time
        self.text = text
        self.translation = translation
    }

    /// Lines that only mark an instrumental gap.
    public var isInterlude: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct LyricsDocument: Equatable, Sendable, Codable {
    public enum Kind: String, Equatable, Sendable, Codable {
        /// Every line has a start time.
        case synced
        /// Plain text without timing.
        case unsynced
        /// The source marks the track as having no vocals.
        case instrumental
    }

    public var kind: Kind
    public var lines: [LyricLine]
    /// Where the lyrics came from, for display ("LRCLIB", "本地导入").
    public var source: String

    // Only a direct import can grant permission to remove or compare-and-swap a file.
    // This transient opaque receipt is never part of provider caches or exported files.
    public struct ManualOrigin: Equatable, Sendable {
        let file: URL
        let key: String
        let bytes: Data
    }

    var manualOrigin: ManualOrigin?
    public var manualDraftOrigin: ManualOrigin? { manualOrigin }
    private enum CodingKeys: String, CodingKey { case kind, lines, source }

    public var canRemoveManualLyrics: Bool {
        source == Self.manualSource && manualOrigin != nil
    }

    func borrowedManualCopy() -> Self {
        var copy = self
        copy.manualOrigin = nil
        return copy
    }

    public init(kind: Kind, lines: [LyricLine], source: String) {
        self.kind = kind
        self.lines = lines
        self.source = source
    }

    public var hasTranslation: Bool {
        lines.contains { ($0.translation?.isEmpty == false) }
    }

    /// Index of the line being sung at `position`, or nil before the first
    /// line starts and for lyrics without timing.
    public func activeLineIndex(at position: TimeInterval) -> Int? {
        guard kind == .synced, !lines.isEmpty, position >= lines[0].time else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lines[middle].time <= position {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }

    /// 0...1 progress through the active line, used for gentle emphasis.
    /// The last line is treated as lasting until `trackDuration`.
    public func lineProgress(
        at position: TimeInterval,
        trackDuration: TimeInterval
    ) -> Double {
        guard let index = activeLineIndex(at: position) else { return 0 }
        let start = lines[index].time
        let end = index + 1 < lines.count
            ? lines[index + 1].time
            : max(start + 1, trackDuration)
        guard end > start else { return 1 }
        return min(1, max(0, (position - start) / (end - start)))
    }
}
