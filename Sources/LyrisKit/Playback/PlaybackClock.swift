import Foundation

/// Smooth playback position between player readings.
///
/// The player is read about once a second, but lyrics need a position on
/// every frame. The clock keeps an anchor (position at a monotonic time) and
/// extrapolates while playing. Readings only move the anchor when they
/// disagree by more than `driftTolerance`, so small reading jitter never
/// makes lyrics jump back and forth.
public struct PlaybackClock: Equatable, Sendable {
    public static let driftTolerance: TimeInterval = 0.4
    /// After Lyris itself seeks or toggles playback, readings that were
    /// taken before the player applied the command are ignored this long.
    public static let commandSettleTime: TimeInterval = 1.5

    public private(set) var trackID: String?
    public private(set) var isPlaying = false
    public private(set) var duration: TimeInterval = 0

    private var anchorPosition: TimeInterval = 0
    private var anchorTime: TimeInterval = 0
    private var lastReading: TimeInterval?
    private var settleDeadline: TimeInterval = 0

    public init() {}

    /// Position at monotonic time `now`, clamped to the track length.
    public func position(at now: TimeInterval) -> TimeInterval {
        let raw = isPlaying ? anchorPosition + max(0, now - anchorTime) : anchorPosition
        return clamp(raw)
    }

    /// Feeds a player reading captured at monotonic time `now`.
    public mutating func apply(_ snapshot: PlayerSnapshot, at now: TimeInterval) {
        let id = snapshot.track?.id
        let playing = snapshot.state == .playing
        duration = snapshot.track?.duration ?? 0

        if id != trackID {
            trackID = id
            isPlaying = playing
            anchor(snapshot.position, at: now)
            lastReading = snapshot.position
            settleDeadline = 0
            return
        }

        let projected = position(at: now)
        if now < settleDeadline {
            // Accept the reading early once it agrees with the command.
            if playing == isPlaying, abs(snapshot.position - projected) <= Self.driftTolerance {
                settleDeadline = 0
            }
            lastReading = snapshot.position
            return
        }

        defer { lastReading = snapshot.position }

        if playing != isPlaying {
            isPlaying = playing
            anchor(snapshot.position, at: now)
            return
        }

        // Spotify sometimes repeats the same reading while audio keeps
        // playing. Keep extrapolating instead of freezing the lyrics.
        if playing, let lastReading, lastReading == snapshot.position {
            return
        }

        if abs(projected - snapshot.position) > Self.driftTolerance {
            anchor(snapshot.position, at: now)
        }
    }

    /// Lyris asked the player to seek.
    public mutating func seek(to position: TimeInterval, at now: TimeInterval) {
        anchor(clamp(position), at: now)
        settleDeadline = now + Self.commandSettleTime
    }

    /// Lyris asked the player to play or pause.
    public mutating func setPlaying(_ playing: Bool, at now: TimeInterval) {
        let current = position(at: now)
        isPlaying = playing
        anchor(current, at: now)
        settleDeadline = now + Self.commandSettleTime
    }

    private mutating func anchor(_ position: TimeInterval, at now: TimeInterval) {
        anchorPosition = max(0, position)
        anchorTime = now
    }

    private func clamp(_ position: TimeInterval) -> TimeInterval {
        let lower = max(0, position)
        return duration > 0 ? min(lower, duration) : lower
    }
}
