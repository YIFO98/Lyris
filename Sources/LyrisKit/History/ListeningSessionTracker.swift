import Foundation

/// Pure-value state machine that decides when a song counts as a valid local play.
///
/// Rules:
/// - Only actual playing time counts (paused time and forward seek jumps are ignored).
/// - A play qualifies once accumulated playing time reaches **30 seconds** or **50% of
///   the song's duration**, whichever is shorter (so short tracks < 60s qualify at 50%,
///   and rapid skipping never pollutes the history).
/// - After qualifying, further listening in the same cycle updates that play's
///   `listenedSeconds` so total listening time stays accurate.
/// - With single-track repeat (or restarting the song from the beginning after a
///   qualified cycle), wrapping back to the beginning starts a fresh cycle that adds +1
///   once it reaches the threshold again.
public struct ListeningSessionTracker: Equatable, Sendable {
    public static let standardThresholdSeconds: TimeInterval = 30.0
    public static let shortTrackFraction: Double = 0.5
    public static let durationFlushStepSeconds: TimeInterval = 15.0

    public enum Action: Equatable, Sendable {
        case recordPlay(track: Track, source: PlayerSource, playedAt: Date, listenedSeconds: Double)
        case updatePlayDuration(key: String, playedAt: Date, listenedSeconds: Double)
    }

    private struct ActiveSession: Equatable, Sendable {
        var track: Track
        var source: PlayerSource
        var key: String
        var lastState: PlayerState
        var lastPosition: TimeInterval
        var lastUptime: TimeInterval
        var cycleListenedSeconds: Double
        var qualifiedPlayedAt: Date?
        var lastFlushedSeconds: Double
    }

    public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                active = nil
            }
        }
    }

    private var active: ActiveSession?

    public init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    /// Required actual playing seconds for a track of `duration` seconds to count as 1 valid play.
    public static func qualifyingSeconds(forDuration duration: TimeInterval) -> TimeInterval {
        guard duration > 0 else { return standardThresholdSeconds }
        return min(standardThresholdSeconds, max(0.5, duration * shortTrackFraction))
    }

    /// Position near `0:00` considered a track restart / loop once a cycle has already qualified.
    static func restartPositionCeiling(forDuration duration: TimeInterval) -> TimeInterval {
        guard duration > 0 else { return 10.0 }
        return min(15.0, max(3.0, duration * 0.25))
    }

    /// Observes a player snapshot captured at monotonic `uptime` and wall-clock `now`.
    public mutating func observe(
        _ snapshot: PlayerSnapshot,
        source: PlayerSource,
        at uptime: TimeInterval,
        now: Date = Date()
    ) -> [Action] {
        guard isEnabled else {
            active = nil
            return []
        }

        guard snapshot.state != .stopped,
              let incomingTrack = snapshot.track,
              Self.isTrackRecordable(incomingTrack) else {
            return finalizeAndClear()
        }

        let newKey = ListeningTrackRecord.makeKey(
            title: incomingTrack.title,
            artist: incomingTrack.artist,
            source: source
        )

        guard var session = active, session.key == newKey else {
            let actions = finalizeAndClear()
            active = ActiveSession(
                track: incomingTrack,
                source: source,
                key: newKey,
                lastState: snapshot.state,
                lastPosition: max(0, snapshot.position),
                lastUptime: uptime,
                cycleListenedSeconds: 0,
                qualifiedPlayedAt: nil,
                lastFlushedSeconds: 0
            )
            return actions
        }

        session.track = Self.mergedMetadata(existing: session.track, incoming: incomingTrack)
        var actions: [Action] = []
        let rawDt = max(0, uptime - session.lastUptime)
        let duration = session.track.duration
        let threshold = Self.qualifyingSeconds(forDuration: duration)

        if session.lastState == .playing, rawDt > 0 {
            let currentPos = max(0, snapshot.position)
            let didWrapOrRestart = session.qualifiedPlayedAt != nil
                && currentPos + 3.0 < session.lastPosition
                && (
                    currentPos <= Self.restartPositionCeiling(forDuration: duration)
                        || (duration > 0 && rawDt >= max(1.0, (duration - session.lastPosition) + currentPos - 3.0))
                )

            if didWrapOrRestart {
                let postWrap = snapshot.state == .playing ? min(rawDt, currentPos) : 0
                let preWrapLimit = duration > session.lastPosition
                    ? (duration - session.lastPosition)
                    : max(0, rawDt - postWrap)
                let preWrap = max(0, min(rawDt - postWrap, preWrapLimit))
                session.cycleListenedSeconds += preWrap

                if let playedAt = session.qualifiedPlayedAt {
                    let finalRounded = Self.roundSeconds(session.cycleListenedSeconds)
                    if finalRounded > session.lastFlushedSeconds {
                        actions.append(.updatePlayDuration(
                            key: session.key,
                            playedAt: playedAt,
                            listenedSeconds: finalRounded
                        ))
                    }
                }

                // Start a fresh cycle for the single-track repeat / restart.
                session.cycleListenedSeconds = postWrap
                session.qualifiedPlayedAt = nil
                session.lastFlushedSeconds = 0

                if session.cycleListenedSeconds + 1e-6 >= threshold {
                    let rounded = Self.roundSeconds(session.cycleListenedSeconds)
                    session.qualifiedPlayedAt = now
                    session.lastFlushedSeconds = rounded
                    actions.append(.recordPlay(
                        track: session.track,
                        source: source,
                        playedAt: now,
                        listenedSeconds: rounded
                    ))
                }
            } else {
                let posDelta = currentPos - session.lastPosition
                let creditedDt: TimeInterval
                if duration > 0, posDelta >= 0 {
                    // Rejects forward scrub jumps (`posDelta >> rawDt` takes `rawDt`)
                    // and macOS sleep gaps (`rawDt >> posDelta` takes `max(posDelta + 3, 5)`).
                    creditedDt = min(rawDt, max(posDelta + 3.0, 5.0))
                } else {
                    creditedDt = rawDt > 60.0 ? 5.0 : rawDt
                }

                session.cycleListenedSeconds += creditedDt

                if session.qualifiedPlayedAt == nil {
                    if session.cycleListenedSeconds + 1e-6 >= threshold {
                        let rounded = Self.roundSeconds(session.cycleListenedSeconds)
                        session.qualifiedPlayedAt = now
                        session.lastFlushedSeconds = rounded
                        actions.append(.recordPlay(
                            track: session.track,
                            source: source,
                            playedAt: now,
                            listenedSeconds: rounded
                        ))
                    }
                } else if let playedAt = session.qualifiedPlayedAt {
                    let shouldFlush = snapshot.state != .playing
                        || (session.cycleListenedSeconds - session.lastFlushedSeconds) >= Self.durationFlushStepSeconds
                    if shouldFlush {
                        let rounded = Self.roundSeconds(session.cycleListenedSeconds)
                        if rounded > session.lastFlushedSeconds {
                            session.lastFlushedSeconds = rounded
                            actions.append(.updatePlayDuration(
                                key: session.key,
                                playedAt: playedAt,
                                listenedSeconds: rounded
                            ))
                        }
                    }
                }
            }
        }

        session.lastState = snapshot.state
        session.lastPosition = max(0, snapshot.position)
        session.lastUptime = uptime
        active = session
        return actions
    }

    /// Flushes any accumulated duration on the currently qualified play (for example on app quit).
    public mutating func flush() -> [Action] {
        guard var session = active,
              let playedAt = session.qualifiedPlayedAt else {
            return []
        }
        let rounded = Self.roundSeconds(session.cycleListenedSeconds)
        guard rounded > session.lastFlushedSeconds else { return [] }
        session.lastFlushedSeconds = rounded
        active = session
        return [.updatePlayDuration(key: session.key, playedAt: playedAt, listenedSeconds: rounded)]
    }

    private mutating func finalizeAndClear() -> [Action] {
        let actions = flush()
        active = nil
        return actions
    }

    private static func isTrackRecordable(_ track: Track) -> Bool {
        let cleanTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return false }
        if track.id.hasPrefix("spotify:ad:") { return false }
        return true
    }

    private static func mergedMetadata(existing: Track, incoming: Track) -> Track {
        var merged = incoming
        if merged.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !existing.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.album = existing.album
        }
        if merged.duration <= 0, existing.duration > 0 {
            merged.duration = existing.duration
        }
        if merged.artworkURL == nil {
            merged.artworkURL = existing.artworkURL
        }
        return merged
    }

    private static func roundSeconds(_ value: Double) -> Double {
        (max(0, value) * 10).rounded() / 10
    }
}
