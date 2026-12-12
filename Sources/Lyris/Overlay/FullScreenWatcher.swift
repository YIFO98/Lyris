import AppKit
import LyrisKit
import Observation

/// Looks for full-screen apps while "在全屏应用上方也显示" is off.
///
/// Lyris has no Dock icon, and the panels of such an app join every Space,
/// full-screen ones included, whatever their collection behavior says. So
/// with the setting off the overlay is taken down by hand on the displays a
/// full-screen app covers (`FullScreenCover` has the rules) and put back
/// when it leaves.
///
/// The list of windows on screen comes from the window server: where they
/// are and which app owns them, not their titles or what they show, so it
/// needs no screen recording permission.
@MainActor
@Observable
final class FullScreenWatcher {
    /// Displays a full-screen app covers now. Empty while not watching.
    private(set) var coveredDisplays: Set<UInt32> = []

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Displays whose menu bar has been seen since Lyris started.
    @ObservationIgnored private var menuBarSeen: Set<UInt32> = []
    /// Displays whose Finder desktop window has been seen since Lyris started.
    @ObservationIgnored private var desktopSeen: Set<UInt32> = []
    /// `LYRIS_FULLSCREEN_LOG=1`: every change, with the windows it was
    /// read from, goes to standard output. For finding out why a display
    /// was or was not taken for full screen. `LYRIS_FULLSCREEN_LOG=all`
    /// prints every look, changed or not.
    private let logs = ProcessInfo.processInfo.environment["LYRIS_FULLSCREEN_LOG"]
    @ObservationIgnored private var hasLogged = false

    /// A full-screen app is noticed at the latest this long after it
    /// covers the display. Entering a full-screen Space also posts a
    /// notification, which is acted on at once.
    private static let interval: TimeInterval = 0.75

    var isWatching: Bool { timer != nil }

    func setWatching(_ watching: Bool) {
        guard watching != isWatching else { return }
        guard watching else {
            timer?.invalidate()
            timer = nil
            for observer in observers {
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
            }
            observers.removeAll()
            if !coveredDisplays.isEmpty { coveredDisplays = [] }
            return
        }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            let observer = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            observers.append(observer)
        }
        check()
    }

    func check() {
        let areas = NSScreen.screens.map { screen in
            ScreenArea(id: screen.displayID, bounds: CGDisplayBounds(screen.displayID), topInset: screen.safeAreaInsets.top)
        }
        let windows = Self.windowsOnScreen()
        let rawWindows = windows.map(\.window)
        let menuBars = FullScreenCover.menuBars(on: areas, windows: rawWindows)
        menuBarSeen.formUnion(menuBars)
        let desktops = FullScreenCover.desktops(on: areas, windows: rawWindows)
        desktopSeen.formUnion(desktops)
        let covered = FullScreenCover.coveredDisplays(
            areas,
            windows: rawWindows,
            menuBarSeen: menuBarSeen,
            desktopsNow: desktops,
            desktopSeen: desktopSeen
        )
        if let logs {
            let changed = covered != coveredDisplays || !hasLogged
            if changed || logs == "all" {
                hasLogged = true
                log(changed: changed, covered: covered, areas: areas, menuBars: menuBars, desktops: desktops, windows: windows)
            }
        }
        if covered != coveredDisplays { coveredDisplays = covered }
    }

    private struct ListedWindow {
        var window: ScreenWindow
        var owner: String
    }

    private static func windowsOnScreen() -> [ListedWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier
        var regular: Set<pid_t> = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            regular.insert(app.processIdentifier)
        }
        return list.compactMap { info in
            guard let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue
            else { return nil }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            return ListedWindow(
                window: ScreenWindow(
                    bounds: bounds,
                    layer: layer,
                    alpha: alpha,
                    isRegularApp: pid != own && regular.contains(pid),
                    ownerPID: pid
                ),
                owner: info[kCGWindowOwnerName as String] as? String ?? "?"
            )
        }
    }

    private func log(
        changed: Bool,
        covered: Set<UInt32>,
        areas: [ScreenArea],
        menuBars: Set<UInt32>,
        desktops: Set<UInt32>,
        windows: [ListedWindow]
    ) {
        func text(_ rect: CGRect) -> String {
            "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
        }
        var lines = [
            "FULLSCREEN-\(changed ? "CHANGE" : "SAME") covered=\(covered.sorted()) menuBarsNow=\(menuBars.sorted()) menuBarsSeen=\(menuBarSeen.sorted()) desktopsNow=\(desktops.sorted()) desktopSeen=\(desktopSeen.sorted())"
        ]
        for area in areas {
            lines.append("  display \(area.id) [\(text(area.bounds))] topInset=\(Int(area.topInset))")
        }
        // Windows large enough to matter, wide app strips (such as split
        // full-screen toolbars), menu bars, and Finder desktop windows;
        // front to back, as the window server lists them.
        for listed in windows {
            let window = listed.window
            let large = areas.contains { window.bounds.width >= $0.bounds.width * 0.5 && window.bounds.height >= $0.bounds.height * 0.5 }
            let wideApp = window.isRegularApp && areas.contains { window.bounds.width >= $0.bounds.width * 0.5 && window.bounds.height >= 24 }
            guard large
                || wideApp
                || window.layer == FullScreenCover.menuBarLayer
                || window.layer == FullScreenCover.desktopIconLayer
            else { continue }
            lines.append("  window layer=\(window.layer) alpha=\(window.alpha) app=\(window.isRegularApp ? "yes" : "no") pid=\(window.ownerPID) [\(text(window.bounds))] \(listed.owner)")
        }
        FileHandle.standardOutput.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}
