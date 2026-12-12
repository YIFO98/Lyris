import AppKit
import LyrisKit

/// Checks that need the real window server and real Apple events, which the
/// unit tests cannot have. CI runs them through `scripts/fullscreen-check.sh`
/// and `scripts/events-check.sh`; each prints lines the script reads.
@MainActor
enum SystemProbes {
    /// Straight to the log, so nothing is held back in a buffer.
    nonisolated private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func seconds(_ name: String, default fallback: TimeInterval) -> TimeInterval {
        ProcessInfo.processInfo.environment[name].flatMap(TimeInterval.init) ?? fallback
    }

    // MARK: Full screen

    /// `LYRIS_PREVIEW_SET=fullscreen`: runs the watcher that takes the
    /// overlays down under full-screen apps and prints what it sees twice
    /// a second, while the script puts a window into full screen and back.
    static func watchFullScreen() {
        let watcher = FullScreenWatcher()
        watcher.setWatching(true)
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                say("FULLSCREEN-STATE covered=\(watcher.coveredDisplays.sorted())")
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        RunLoop.current.run(until: Date().addingTimeInterval(seconds("LYRIS_PROBE_HOLD", default: 60)))
        timer.invalidate()
        watcher.setWatching(false)
    }

    // MARK: Apple events

    /// `LYRIS_PREVIEW_SET=events`: sends Apple events the way `PlayerBridge`
    /// does, to an app every Mac has (System Events, which the script has
    /// started and whose process ID it passes in `LYRIS_PROBE_PID`), then
    /// kills that app and keeps sending. An event addressed to a process
    /// ID must fail and must not bring the app back: that is what stops
    /// Lyris from reopening a player the user has just quit. The script
    /// looks for the process afterwards.
    ///
    /// With `LYRIS_PROBE_MUSIC=1` the same is done with the Music app
    /// through `PlayerBridge` itself.
    static func checkAppleEvents() {
        checkSystemEvents()
        if ProcessInfo.processInfo.environment["LYRIS_PROBE_MUSIC"] != nil {
            let flag = Flag()
            Task { @MainActor in
                await checkMusic()
                flag.isSet = true
            }
            let limit = Date().addingTimeInterval(40)
            while !flag.isSet, Date() < limit {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            if !flag.isSet { say("MUSIC-PROBE did not finish") }
        }
    }

    private static func checkSystemEvents() {
        let listed = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systemevents").first?.processIdentifier
        let given = ProcessInfo.processInfo.environment["LYRIS_PROBE_PID"].flatMap { pid_t($0) }
        guard let pid = given ?? listed else {
            say("EVENTS-PROBE skipped: System Events is not running")
            return
        }
        say("EVENTS-PROBE pid=\(pid) listedByAppKit=\(listed.map { "\($0)" } ?? "no")")
        let target = AppleEventTarget(processID: pid)
        let name = AppleEventTarget.property(fourCharCode("pnam"))
        do {
            let answer = try target.get(name).scriptText
            say("EVENTS-PROBE name=\(answer)")
            // An element by index, a property of it, and a count: the
            // three kinds of reference the bridge builds.
            let process = fourCharCode("prcs")
            let count = try target.count(process, of: NSAppleEventDescriptor.null())
            let first = try target.get(AppleEventTarget.property(fourCharCode("pnam"), of: AppleEventTarget.element(process, at: 1))).scriptText
            say("EVENTS-PROBE processes=\(count) first=\(first.isEmpty ? "empty" : "named")")
            // A property that does not exist: an error about that property
            // only, not one that ends the reading.
            do {
                _ = try target.get(AppleEventTarget.property(fourCharCode("zzZZ")))
                say("EVENTS-PROBE missing=answered")
            } catch let error as AppleEventError {
                say("EVENTS-PROBE missing=\(error.code) endsTheReading=\(error.endsTheReading)")
            }
        } catch let error as AppleEventError {
            say("EVENTS-PROBE error=\(error.code)\(error.code == AppleEventError.notPermitted ? " (not permitted on this machine)" : "")")
            return
        } catch {
            say("EVENTS-PROBE error=\(error)")
            return
        }

        // Gone, and asked again and again, as the poll would.
        kill(pid, SIGKILL)
        var codes: [Int] = []
        let until = Date().addingTimeInterval(2)
        while Date() < until {
            do {
                _ = try target.get(name)
                codes.append(0)
            } catch let error as AppleEventError {
                codes.append(error.code)
            } catch {
                codes.append(1)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        say("EVENTS-PROBE afterKill sends=\(codes.count) codes=\(Set(codes).sorted())")
    }

    @MainActor
    private final class Flag {
        var isSet = false
    }

    private static func checkMusic() async {
        let bridge = PlayerBridge(source: .appleMusic)
        guard let pid = PlayerBridge.runningProcess(.appleMusic) else {
            say("MUSIC-PROBE skipped: Music is not running")
            return
        }
        do {
            let reading = try await bridge.readState()
            let fields = reading.split(separator: SpotifyScriptOutput.separator, omittingEmptySubsequences: false)
            say("MUSIC-PROBE state=\(fields.first.map(String.init) ?? "") fields=\(fields.count)")
        } catch {
            say("MUSIC-PROBE read error=\(error)")
        }
        kill(pid, SIGKILL)
        var answers: [String] = []
        let until = Date().addingTimeInterval(2)
        while Date() < until {
            do {
                answers.append(try await bridge.readState() == "notrunning" ? "notrunning" : "answered")
            } catch {
                answers.append("\(error)")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .seconds(3))
        say("MUSIC-PROBE afterKill reads=\(answers.count) answers=\(Set(answers).sorted()) relaunched=\(PlayerBridge.isRunning(.appleMusic) ? "yes" : "no")")
    }
}
