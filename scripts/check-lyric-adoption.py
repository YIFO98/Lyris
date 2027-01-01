#!/usr/bin/env python3
"""Exercise the production adoption method without AppKit, a player, or user data."""
from pathlib import Path
import os
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[1]
controller = (repo / "Sources/Lyris/Lyrics/LyricsController.swift").read_text()
start = controller.index("    func useLyrics(")
method = controller[start:controller.index("\n    func exportLRC(", start)]
# Retain the task handle so every assertion runs after the actual completion path.
assert method.count("\n        Task {") == 1
method = method.replace("\n        Task {", "\n        pending = Task {")

fixture = r'''
import Foundation

@MainActor final class MemoryPreferences {
    var values: [String: LyricTiming] = [:]
    var revisions: [String: UInt64] = [:]
    func lyricTiming(for key: String) -> LyricTiming { values[key] ?? .original }
    func lyricTimingRevision(for key: String) -> UInt64 { revisions[key, default: 0] }
    func saveLyricTiming(_ value: LyricTiming, for key: String, manualEdit: Bool = true) {
        if manualEdit {
            revisions[key, default: 0] &+= 1
        }
        values[key] = value
    }
}

@MainActor final class FakeStore {
    var duringWrite: () async throws -> Void = {}
    func saveManualLyrics(_ body: String, for key: String, title: String, artist: String,
                          expectedExisting: LyricsStore.ExpectedManualDraft?) async throws {
        await Task.yield()
        try await duringWrite()
    }
}

@MainActor final class Controller {
    struct ManualAdoptionBaseline: Equatable {
        var existingState: ManualLyricsSearch.ExistingLyricsState = .synced
        var expectedManualDraft: LyricsStore.ExpectedManualDraft? = .absent
    }
    enum State { case idle, failed(String) }
    var state = State.idle
    let preferences = MemoryPreferences()
    let store = FakeStore()
    var track: Track?
    var trackGeneration: UInt = 1
    var adoptionGeneration: UInt64 = 0
    var appliedAdoptionTimingIDs: [String: UInt64] = [:]
    var task: Task<Void, Never>?
    var translationTask: Task<Void, Never>?
    var pending: Task<Void, Never>?
    var loads = 0
    func load(refresh: Bool) { loads += 1 }
    func manualAdoptionBaseline(for track: Track) -> ManualAdoptionBaseline { .init() }
    // PRODUCTION METHOD
}

@main struct Test {
    @MainActor static func main() async {
        let song = Track(id: "music:station", title: "A", artist: "Fixture", album: "", duration: 123)
        var other = song
        other.artist = "Same station, different artist"
        let hit = LyricsSearchHit(id: 1, title: song.title, artist: song.artist, album: "",
                                  duration: 123, isSynced: true, lrc: "[00:10]Synthetic line")
        let document = LRCParser.parse(hit.lrc, source: hit.source)
        let key = LyricTiming.key(for: song, document: document)!
        let old = LyricTiming(offset: -1.3, rate: 1.01)!
        let later = LyricTiming(offset: 1.5, rate: 0.99)!
        var failures = 0
        for test in ["original", "ordinary", "suggestion", "failure", "sameID", "roundTrip", "laterEdit", "equalReturn"] {
            let c = Controller()
            c.track = song
            c.preferences.saveLyricTiming(old, for: key)
            c.store.duringWrite = { [unowned c] in
                switch test {
                case "failure": throw CocoaError(.fileWriteNoPermission)
                case "sameID": c.track = other
                case "roundTrip":
                    c.track = other
                    c.track = song
                    c.trackGeneration += 2
                case "laterEdit": c.preferences.saveLyricTiming(later, for: key)
                case "equalReturn":
                    c.preferences.saveLyricTiming(later, for: key)
                    c.preferences.saveLyricTiming(old, for: key)
                default: break
                }
            }
            let requested: LyricTiming? = test == "ordinary" ? nil : test == "suggestion" ? later : .original
            precondition(c.useLyrics(hit, for: song, timing: requested, expectedBaseline: .init()))
            await c.pending?.value
            let expected = test == "original" ? .original : ["laterEdit", "suggestion"].contains(test) ? later : old
            let reloads = ["failure", "sameID", "roundTrip"].contains(test) ? 0 : 1
            let value = c.preferences.lyricTiming(for: key)
            let passed = value == expected && c.loads == reloads
            print(passed ? "PASS" : "FAIL", test, value, "reloads", c.loads)
            if !passed { failures += 1 }
        }
        // Consecutive queued adoptions on the same timing key (K1–K4): second
        // successful adoption supersedes first adoption's timing while a
        // conflicting second failure (Y2) preserves the first adoption's timing.
        for (name, firstReq, secondReq, secondFails, expected) in [
            ("queuedPairToOriginal", later, LyricTiming.original, false, LyricTiming.original),
            ("queuedPairToLater", LyricTiming.original, later, false, later),
            ("queuedSecondFails", later, LyricTiming.original, true, later),
        ] {
            let c = Controller()
            c.track = song
            c.preferences.saveLyricTiming(old, for: key)
            let revBefore = c.preferences.lyricTimingRevision(for: key)
            var callCount = 0
            var gate: CheckedContinuation<Void, Never>?
            c.store.duringWrite = {
                callCount += 1
                if callCount == 1 {
                    await withCheckedContinuation { cont in gate = cont }
                } else if secondFails {
                    throw CocoaError(.fileWriteFileExists)
                }
            }
            precondition(c.useLyrics(hit, for: song, timing: firstReq, expectedBaseline: .init()))
            let firstTask = c.pending
            while gate == nil { await Task.yield() }
            precondition(c.useLyrics(hit, for: song, timing: secondReq, expectedBaseline: .init()))
            let secondTask = c.pending
            gate?.resume()
            await firstTask?.value
            await secondTask?.value
            let value = c.preferences.lyricTiming(for: key)
            let revUnchanged = c.preferences.lyricTimingRevision(for: key) == revBefore
            let expectedFailed: Bool = secondFails
            let isFailed: Bool = if case .failed = c.state { true } else { false }
            let passed = value == expected && revUnchanged && isFailed == expectedFailed
            print(passed ? "PASS" : "FAIL", name, value, "rev", c.preferences.lyricTimingRevision(for: key), "failed", isFailed)
            if !passed { failures += 1 }
        }
        if failures != 0 { exit(1) }
    }
}
'''
work = Path(tempfile.mkdtemp(prefix="lyric-adoption-"))
src = work / "Check.swift"
src.write_text(fixture.replace("// PRODUCTION METHOD", method))
kit = sorted((repo / "Sources/LyrisKit").rglob("*.swift"))
binary = work / "check"
env = dict(os.environ, TMPDIR=str(work) + "/", CLANG_MODULE_CACHE_PATH=str(work / "cache"))
subprocess.run(["swiftc", "-j2", "-swift-version", "5", "-parse-as-library", "-module-name", "LyrisKit",
                "-module-cache-path", str(work / "cache"), *kit, src, "-o", binary], check=True, env=env)
subprocess.run([binary], check=True, env=env, timeout=20)
